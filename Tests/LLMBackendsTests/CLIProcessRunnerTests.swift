import CoreModels
import Darwin
import Foundation
import LLMBackends
import Testing

@Suite("CLIProcessRunner Hardening & Process-Group Teardown")
struct CLIProcessRunnerTests {
    @Test("Mode A enforces empty 0555 sandbox cwd and prevents writes")
    func enforcesEmpty0555SandboxCWD() async throws {
        let tempRoot = try MockFixtureHelper.makeTempDirectory(prefix: "sandbox")
        defer { MockFixtureHelper.cleanupDirectory(tempRoot) }

        let sandboxDir = tempRoot.appendingPathComponent("sandbox-empty", isDirectory: true)
        let probeScript = try MockFixtureHelper.writeExecutableScript(
            in: tempRoot,
            name: "probe_cwd.py",
            contents: #"""
            #!/usr/bin/env python3
            import json, os, stat, sys
            cwd = os.getcwd()
            mode = stat.S_IMODE(os.stat(cwd).st_mode)
            write_blocked = False
            try:
                with open(os.path.join(cwd, "escape.txt"), "w") as f:
                    f.write("should fail")
            except PermissionError:
                write_blocked = True
            print(json.dumps({"cwd": os.path.realpath(cwd), "mode": oct(mode), "write_blocked": write_blocked}))
            """#
        )

        let runner = CLIProcessRunner(
            configuration: .init(
                sandboxEmptyDirectory: sandboxDir,
                discoverLoginShellPath: false
            )
        )

        let result = try await runner.runOneShot(
            provider: .claudeCode,
            executablePath: probeScript.path,
            arguments: [],
            trustMode: .closedWorldNoTools,
            timeoutSeconds: 5.0
        )

        #expect(result.exitStatus.isSuccess)
        let payload = try #require(
            try JSONSerialization.jsonObject(with: result.stdout) as? [String: Any]
        )
        let resolvedSandbox: String = sandboxDir.path.withCString { cPath in
            guard let ptr = Darwin.realpath(cPath, nil) else { return sandboxDir.path }
            defer { free(ptr) }
            return String(cString: ptr)
        }
        #expect(payload["cwd"] as? String == resolvedSandbox)
        #expect(payload["mode"] as? String == "0o555")
        #expect(payload["write_blocked"] as? Bool == true)
    }

    @Test("Mode A rejects non-empty or symlink sandbox directories")
    func rejectsNonEmptyAndSymlinkSandbox() async throws {
        let tempRoot = try MockFixtureHelper.makeTempDirectory(prefix: "sandbox-reject")
        defer { MockFixtureHelper.cleanupDirectory(tempRoot) }

        // 1. Non-empty directory must throw securityPolicyViolation.
        let nonEmptyDir = tempRoot.appendingPathComponent("non-empty", isDirectory: true)
        try FileManager.default.createDirectory(at: nonEmptyDir, withIntermediateDirectories: true)
        try Data("untrusted".utf8).write(to: nonEmptyDir.appendingPathComponent("leak.txt"))

        let nonEmptyRunner = CLIProcessRunner(
            configuration: .init(sandboxEmptyDirectory: nonEmptyDir, discoverLoginShellPath: false)
        )
        await #expect(throws: DomainError.self) {
            _ = try await nonEmptyRunner.prepareModeASandboxDirectory()
        }

        // 2. Symlink directory must throw securityPolicyViolation.
        let targetDir = tempRoot.appendingPathComponent("real-target", isDirectory: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        let symlinkDir = tempRoot.appendingPathComponent("symlink-sandbox", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: symlinkDir, withDestinationURL: targetDir)

        let symlinkRunner = CLIProcessRunner(
            configuration: .init(sandboxEmptyDirectory: symlinkDir, discoverLoginShellPath: false)
        )
        await #expect(throws: DomainError.self) {
            _ = try await symlinkRunner.prepareModeASandboxDirectory()
        }
    }

    @Test("Sanitized minimal environment omits arbitrary parent variables")
    func sanitizedEnvironmentMinimal() async throws {
        let tempRoot = try MockFixtureHelper.makeTempDirectory(prefix: "env")
        defer { MockFixtureHelper.cleanupDirectory(tempRoot) }

        let envScript = try MockFixtureHelper.writeExecutableScript(
            in: tempRoot,
            name: "dump_env.py",
            contents: #"""
            #!/usr/bin/env python3
            import json, os
            print(json.dumps(dict(os.environ)))
            """#
        )

        let runner = CLIProcessRunner(
            configuration: .init(
                sandboxEmptyDirectory: tempRoot.appendingPathComponent("sandbox-empty", isDirectory: true),
                discoverLoginShellPath: false
            )
        )

        let res = try await runner.runOneShot(
            provider: .claudeCode,
            executablePath: envScript.path,
            arguments: [],
            timeoutSeconds: 5.0
        )
        #expect(res.exitStatus.isSuccess)

        let childEnv = try #require(
            try JSONSerialization.jsonObject(with: res.stdout) as? [String: String]
        )
        #expect(childEnv["LANG"] == "en_US.UTF-8")
        #expect(childEnv["NO_COLOR"] == "1")
        #expect(childEnv["TERM"] == "dumb")
        #expect(childEnv["HOME"] != nil)
        #expect(childEnv["PATH"]?.contains("/opt/homebrew/bin") == true)
        #expect(childEnv["PATH"]?.contains("/usr/local/bin") == true)
        #expect(childEnv["ANTHROPIC_API_KEY"] == nil)
        #expect(childEnv["OPENAI_API_KEY"] == nil)
        #expect(childEnv["AWS_SECRET_ACCESS_KEY"] == nil)
    }

    @Test("setpgid teardown cascade kills parent and grandchild sleep with zero orphans")
    func setpgidZeroOrphanTeardown() async throws {
        let tempRoot = try MockFixtureHelper.makeTempDirectory(prefix: "pgid")
        defer { MockFixtureHelper.cleanupDirectory(tempRoot) }

        // Spawns a background grandchild `sleep 60` and traps SIGINT so teardown escalates to SIGTERM,
        // proving both parent and grandchild die cleanly with 0 orphans in `-pgid`.
        let spawnerScript = try MockFixtureHelper.writeExecutableScript(
            in: tempRoot,
            name: "spawn_child.sh",
            contents: #"""
            #!/bin/sh
            trap '' INT
            sleep 60 &
            CHILD_PID=$!
            printf '{"parent_pid":%d,"child_pid":%d}\n' "$$" "$CHILD_PID"
            wait "$CHILD_PID"
            """#
        )

        let runner = CLIProcessRunner(
            configuration: .init(
                sandboxEmptyDirectory: tempRoot.appendingPathComponent("sandbox-empty", isDirectory: true),
                discoverLoginShellPath: false
            )
        )

        let proc = try await runner.spawn(
            provider: .claudeCode,
            executablePath: spawnerScript.path,
            arguments: []
        )

        let lineData = try #require(try await proc.nextNDJSONLine(timeoutSeconds: 3.0))
        let pids = try #require(try JSONSerialization.jsonObject(with: lineData) as? [String: Int])
        let parentPID = pid_t(try #require(pids["parent_pid"]))
        let childPID = pid_t(try #require(pids["child_pid"]))

        #expect(parentPID == proc.pid)
        #expect(MockFixtureHelper.isPIDAlive(parentPID))
        #expect(MockFixtureHelper.isPIDAlive(childPID))

        // Use fast grace periods (120 ms SIGINT -> 200 ms SIGTERM -> SIGKILL) to verify escalation quickly.
        let summary = await proc.terminateCascade(sigintGraceMs: 120, sigtermGraceMs: 250, sigkillWaitMs: 500)
        await runner.unregister(pid: proc.pid)

        #expect(summary.processGroupEmpty == true)
        #expect(summary.finalSignalSent == SIGTERM || summary.finalSignalSent == SIGKILL)
        #expect(!MockFixtureHelper.isPIDAlive(parentPID))
        #expect(!MockFixtureHelper.isPIDAlive(childPID))
        #expect(proc.isProcessGroupEmpty() == true)
    }

    @Test("NDJSON reader skips non-JSON banners, enforces max line cap, and 8 KB stderr ring buffer bounds tail")
    func ndjsonBannersMaxLineAndStderrRing() async throws {
        let tempRoot = try MockFixtureHelper.makeTempDirectory(prefix: "ndjson")
        defer { MockFixtureHelper.cleanupDirectory(tempRoot) }

        let bannerScript = try MockFixtureHelper.writeExecutableScript(
            in: tempRoot,
            name: "banners.py",
            contents: #"""
            #!/usr/bin/env python3
            import json, sys
            print("Fetching runtime banner...")
            print("[spinner] warming up")
            print("")
            print(json.dumps({"ok": True, "seq": 1}))
            print("non-json trailing notice")
            print(json.dumps({"ok": True, "seq": 2}))
            sys.stderr.write("X" * 10000 + "TAIL_MARKER_END")
            sys.stderr.flush()
            """#
        )

        let runner = CLIProcessRunner(
            configuration: .init(
                sandboxEmptyDirectory: tempRoot.appendingPathComponent("sandbox-empty", isDirectory: true),
                discoverLoginShellPath: false
            )
        )

        let proc = try await runner.spawn(
            provider: .claudeCode,
            executablePath: bannerScript.path,
            arguments: []
        )

        let frame1 = try #require(try await proc.nextNDJSONLine(timeoutSeconds: 3.0))
        let obj1 = try #require(try JSONSerialization.jsonObject(with: frame1) as? [String: Any])
        #expect(obj1["seq"] as? Int == 1)

        let frame2 = try #require(try await proc.nextNDJSONLine(timeoutSeconds: 3.0))
        let obj2 = try #require(try JSONSerialization.jsonObject(with: frame2) as? [String: Any])
        #expect(obj2["seq"] as? Int == 2)

        let eof = try await proc.nextNDJSONLine(timeoutSeconds: 3.0)
        #expect(eof == nil)
        _ = await proc.waitForExit()
        await runner.unregister(pid: proc.pid)

        // Allow stderr DispatchSource a brief moment to drain EOF.
        try await Task.sleep(nanoseconds: 30_000_000)
        let tail = proc.stderrTail()
        #expect(tail.utf8.count <= StderrRingBuffer.defaultCapacity)
        #expect(tail.hasSuffix("TAIL_MARKER_END"))

        // Verify max-line overflow rejects oversized lines cleanly.
        let hugeLineScript = try MockFixtureHelper.writeExecutableScript(
            in: tempRoot,
            name: "huge_line.py",
            contents: #"""
            #!/usr/bin/env python3
            print('{"blob":"' + ('A' * 4096) + '"}')
            """#
        )
        let boundedProc = try await runner.spawn(
            provider: .claudeCode,
            executablePath: hugeLineScript.path,
            arguments: [],
            maxLineBytes: 1024
        )
        await #expect(throws: ProviderError.self) {
            _ = try await boundedProc.nextNDJSONLine(timeoutSeconds: 3.0)
        }
        _ = await runner.terminate(boundedProc)
    }

    @Test("CLIErrorClassifier maps SIGKILL(137), auth failures, 403, and 429 quota windows")
    func errorClassifierTaxonomy() {
        let sigkill137 = CLIErrorClassifier.classify(
            provider: .claudeCode,
            exitStatus: ProcessExitStatus(exitCode: 137, terminationSignal: nil),
            stderrTail: "Killed: 9"
        )
        if case .processKilled(let provider, let signal, _) = sigkill137 {
            #expect(provider == .claudeCode)
            #expect(signal == SIGKILL)
        } else {
            Issue.record("Expected processKilled, got \(sigkill137)")
        }

        let authErr = CLIErrorClassifier.classify(
            provider: .claudeCode,
            exitStatus: nil,
            stderrTail: "",
            messageText: "Failed to authenticate: OAuth session expired",
            apiErrorCode: "authentication_failed"
        )
        if case .notAuthenticated(let provider, _) = authErr {
            #expect(provider == .claudeCode)
        } else {
            Issue.record("Expected notAuthenticated, got \(authErr)")
        }

        let forbidden = CLIErrorClassifier.classify(
            provider: .antigravity,
            exitStatus: ProcessExitStatus(exitCode: 1, terminationSignal: nil),
            stderrTail: "HTTP 403 Forbidden: policy rejected"
        )
        if case .forbiddenOrPolicyRejected(let provider, let status, _) = forbidden {
            #expect(provider == .antigravity)
            #expect(status == 403)
        } else {
            Issue.record("Expected forbiddenOrPolicyRejected, got \(forbidden)")
        }

        let quota = CLIErrorClassifier.classify(
            provider: .claudeCode,
            exitStatus: ProcessExitStatus(exitCode: 1, terminationSignal: nil),
            stderrTail: "HTTP 429: 5-hour rolling usage limit reached"
        )
        if case .quotaExhausted(let provider, let window, _) = quota {
            #expect(provider == .claudeCode)
            #expect(window == "5-hour rolling window")
        } else {
            Issue.record("Expected quotaExhausted, got \(quota)")
        }

        let rateLimit = CLIErrorClassifier.classify(
            provider: .antigravity,
            exitStatus: ProcessExitStatus(exitCode: 1, terminationSignal: nil),
            stderrTail: "HTTP 429 Too Many Requests; retry-after: 35s"
        )
        if case .rateLimited(let provider, let retry, _) = rateLimit {
            #expect(provider == .antigravity)
            #expect(retry == 35)
        } else {
            Issue.record("Expected rateLimited, got \(rateLimit)")
        }
    }

    @Test("Login-shell PATH discovery merges standard macOS dirs and respects user overrides")
    func pathDiscoveryAndBinaryOverrides() async throws {
        let tempRoot = try MockFixtureHelper.makeTempDirectory(prefix: "path")
        defer { MockFixtureHelper.cleanupDirectory(tempRoot) }

        let customBin = try MockFixtureHelper.writeExecutableScript(
            in: tempRoot,
            name: "my-claude",
            contents: "#!/bin/sh\necho ok\n"
        )

        let runner = CLIProcessRunner(
            configuration: .init(
                sandboxEmptyDirectory: tempRoot.appendingPathComponent("sandbox-empty", isDirectory: true),
                binaryOverrides: [.claudeCode: customBin.path],
                discoverLoginShellPath: true,
                loginShellTimeoutSeconds: 2.0
            )
        )

        let paths = await runner.resolvedSearchPaths()
        #expect(paths.contains("/opt/homebrew/bin"))
        #expect(paths.contains("/usr/local/bin"))
        let resolved = try await runner.resolveBinary(for: .claudeCode, defaultName: "claude")
        #expect(resolved == customBin.path)

        await #expect(throws: ProviderError.self) {
            _ = try await runner.resolveBinary(for: .antigravity, defaultName: "definitely-nonexistent-oln-binary-xyz")
        }
    }
}
