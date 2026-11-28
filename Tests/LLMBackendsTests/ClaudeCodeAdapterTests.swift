import CoreModels
import Foundation
import LLMBackends
import Testing

@Suite("ClaudeCodeAdapter Wire Protocol, Lockdown & Schema Repair")
struct ClaudeCodeAdapterTests {
    @Test("CLI arguments enforce Mode A lockdown flags and NEVER pass --bare")
    func argumentsNeverPassBare() {
        let warmArgs = ClaudeCodeAdapter.buildWarmWorkerArguments(
            modelID: "sonnet",
            effort: .low,
            systemPrompt: "Closed-world"
        )
        #expect(!warmArgs.contains("--bare"))
        #expect(warmArgs.contains("--safe-mode"))
        #expect(warmArgs.contains("--strict-mcp-config"))
        #expect(warmArgs.contains("--disable-slash-commands"))
        #expect(warmArgs.contains("--include-partial-messages"))
        #expect(warmArgs.contains("--verbose"))
        if let toolsIdx = warmArgs.firstIndex(of: "--tools") {
            #expect(warmArgs[toolsIdx + 1] == "")
        } else {
            Issue.record("Missing --tools \"\" in warm worker args")
        }

        let structuredArgs = ClaudeCodeAdapter.buildStructuredArguments(
            schemaString: "{\"type\":\"object\"}",
            modelID: "sonnet",
            effort: .low,
            systemPrompt: nil,
            userPrompt: "Draft cards"
        )
        #expect(!structuredArgs.contains("--bare"))
        #expect(structuredArgs.contains("--safe-mode"))
        #expect(structuredArgs.contains("--no-session-persistence"))
        #expect(structuredArgs.contains("--json-schema"))
    }

    @Test("Health check parses claude auth status --json for both logged-in and rc=1 logged-out")
    func healthCheckAuthStatus() async throws {
        let tempRoot = try MockFixtureHelper.makeTempDirectory(prefix: "claude-health")
        defer { MockFixtureHelper.cleanupDirectory(tempRoot) }

        let loggedInScript = try MockFixtureHelper.writeExecutableScript(
            in: tempRoot,
            name: "claude_logged_in.py",
            contents: #"""
            #!/usr/bin/env python3
            import json, sys
            assert sys.argv[1:] == ["auth", "status", "--json"], f"Unexpected args: {sys.argv}"
            print(json.dumps({"loggedIn": True, "authMethod": "oauth", "email": "builder@example.com"}))
            """#
        )
        let loggedOutScript = try MockFixtureHelper.writeExecutableScript(
            in: tempRoot,
            name: "claude_logged_out.py",
            contents: #"""
            #!/usr/bin/env python3
            import json, sys
            print(json.dumps({"loggedIn": False, "authMethod": "none", "apiProvider": "firstParty"}))
            sys.exit(1)
            """#
        )

        let healthyRunner = CLIProcessRunner(
            configuration: .init(
                sandboxEmptyDirectory: tempRoot.appendingPathComponent("sb1", isDirectory: true),
                binaryOverrides: [.claudeCode: loggedInScript.path],
                discoverLoginShellPath: false
            )
        )
        let healthyAdapter = ClaudeCodeAdapter(runner: healthyRunner)
        let healthy = await healthyAdapter.healthCheck()
        #expect(healthy.status == .healthy)
        #expect(healthy.loggedInAccount == "builder@example.com")

        let unauthRunner = CLIProcessRunner(
            configuration: .init(
                sandboxEmptyDirectory: tempRoot.appendingPathComponent("sb2", isDirectory: true),
                binaryOverrides: [.claudeCode: loggedOutScript.path],
                discoverLoginShellPath: false
            )
        )
        let unauthAdapter = ClaudeCodeAdapter(runner: unauthRunner)
        let unauth = await unauthAdapter.healthCheck()
        #expect(unauth.status == .unauthenticated)
    }

    @Test("Warm stream-json worker sends exact #23 stdin envelope, streams partial deltas, and reuses warm PID")
    func warmStreamExactEnvelopeAndPartialDeltas() async throws {
        let tempRoot = try MockFixtureHelper.makeTempDirectory(prefix: "claude-stream")
        defer { MockFixtureHelper.cleanupDirectory(tempRoot) }

        let mockClaude = try MockFixtureHelper.writeExecutableScript(
            in: tempRoot,
            name: "mock_claude_warm.py",
            contents: #"""
            #!/usr/bin/env python3
            import json, os, sys

            assert "--bare" not in sys.argv, "CRITICAL: --bare must NEVER be passed!"
            assert "--safe-mode" in sys.argv
            assert "--strict-mcp-config" in sys.argv
            assert "--disable-slash-commands" in sys.argv
            tools_idx = sys.argv.index("--tools")
            assert sys.argv[tools_idx + 1] == "", "Expected --tools ''"

            turn = 0
            pid = os.getpid()
            for raw in sys.stdin:
                line = raw.strip()
                if not line:
                    continue
                obj = json.loads(line)
                # Enforce exact Sprint 0 #23 stdin envelope!
                if obj.get("type") != "user" or "message" not in obj:
                    sys.stderr.write("Error: Expected message role 'user', got 'undefined'\n")
                    sys.stderr.flush()
                    sys.exit(1)
                msg = obj["message"]
                if msg.get("role") != "user" or not isinstance(msg.get("content"), str):
                    sys.stderr.write("Error: Expected message role 'user' with string content\n")
                    sys.stderr.flush()
                    sys.exit(1)

                turn += 1
                if turn == 1:
                    print("Startup non-JSON spinner banner", flush=True)
                    print(json.dumps({
                        "type": "system",
                        "subtype": "init",
                        "session_id": f"sess-{pid}",
                        "tools": [],
                        "mcp_servers": [],
                        "slash_commands": [],
                        "skills": [],
                        "model": "claude-sonnet"
                    }), flush=True)

                print(json.dumps({
                    "type": "stream_event",
                    "event": {
                        "type": "content_block_delta",
                        "delta": {"type": "thinking_delta", "thinking": f"checking turn {turn}"}
                    }
                }), flush=True)
                print(json.dumps({
                    "type": "stream_event",
                    "event": {
                        "type": "content_block_delta",
                        "delta": {"type": "text_delta", "text": f"PID={pid} "}
                    }
                }), flush=True)
                print(json.dumps({
                    "type": "stream_event",
                    "event": {
                        "type": "content_block_delta",
                        "delta": {"type": "text_delta", "text": f"ECHO:{msg['content']}"}
                    }
                }), flush=True)
                print(json.dumps({
                    "type": "result",
                    "subtype": "success",
                    "is_error": False,
                    "session_id": f"sess-{pid}",
                    "duration_ms": 18,
                    "total_cost_usd": 0.002,
                    "usage": {
                        "input_tokens": 100,
                        "output_tokens": 25,
                        "cache_read_input_tokens": 0 if turn == 1 else 90,
                        "cache_creation_input_tokens": 90 if turn == 1 else 0
                    }
                }), flush=True)
            """#
        )

        let runner = CLIProcessRunner(
            configuration: .init(
                sandboxEmptyDirectory: tempRoot.appendingPathComponent("sb", isDirectory: true),
                binaryOverrides: [.claudeCode: mockClaude.path],
                discoverLoginShellPath: false
            )
        )
        let adapter = ClaudeCodeAdapter(runner: runner)
        let notebookID = ULID.generate()

        // Turn 1
        var turn1Events: [LLMStreamEvent] = []
        let req1 = TurnRequest(
            notebookID: notebookID,
            modelID: "sonnet",
            effort: .low,
            systemPrompt: "Strict Mode A",
            userPrompt: "Hello WAL"
        )
        for try await ev in adapter.streamTurn(req1) {
            turn1Events.append(ev)
        }

        var t1Text = ""
        var t1Thinking = ""
        var t1Session: String?
        for ev in turn1Events {
            switch ev {
            case .sessionInitialized(let sid, _): t1Session = sid
            case .thinkingDelta(let d): t1Thinking += d
            case .textDelta(let d): t1Text += d
            case .completed(_, let usage, _):
                #expect(usage?.inputTokens == 100)
                #expect(usage?.outputTokens == 25)
                #expect(usage?.cacheCreationTokens == 90)
            default: break
            }
        }
        #expect(t1Session != nil)
        #expect(t1Thinking == "checking turn 1")
        #expect(t1Text.contains("ECHO:Hello WAL"))
        #expect(await adapter.activeWarmWorkerCount() == 1)

        // Turn 2 must reuse the EXACT same warm worker PID (`sess-<pid>`) and report cacheReadTokens!
        var t2Text = ""
        var t2Session: String?
        var t2CacheRead = 0
        let req2 = TurnRequest(
            notebookID: notebookID,
            modelID: "sonnet",
            effort: .low,
            systemPrompt: "Strict Mode A",
            userPrompt: "Follow-up"
        )
        for try await ev in adapter.streamTurn(req2) {
            switch ev {
            case .textDelta(let d): t2Text += d
            case .completed(let sid, let usage, _):
                t2Session = sid
                t2CacheRead = usage?.cacheReadTokens ?? 0
            default: break
            }
        }
        #expect(t2Session == t1Session)
        #expect(t2Text.contains("ECHO:Follow-up"))
        #expect(t2CacheRead == 90)

        await adapter.shutdown()
        #expect(await adapter.activeWarmWorkerCount() == 0)
    }

    @Test("Classifies is_error:true auth failure as ProviderError.notAuthenticated even when subtype == success (#23 Bug #2)")
    func classifiesIsErrorTrueDespiteSubtypeSuccess() async throws {
        let tempRoot = try MockFixtureHelper.makeTempDirectory(prefix: "claude-auth-bug2")
        defer { MockFixtureHelper.cleanupDirectory(tempRoot) }

        let mockAuthErr = try MockFixtureHelper.writeExecutableScript(
            in: tempRoot,
            name: "mock_claude_auth_err.py",
            contents: #"""
            #!/usr/bin/env python3
            import json, sys
            for raw in sys.stdin:
                if not raw.strip():
                    continue
                print(json.dumps({"type": "system", "subtype": "init", "session_id": "s-err", "tools": []}), flush=True)
                print(json.dumps({
                    "type": "assistant",
                    "error": "authentication_failed",
                    "is_api_error_message": True,
                    "message": {"role": "assistant", "content": [{"type": "text", "text": "OAuth session expired"}]}
                }), flush=True)
                # Exact Sprint 0 #23 Bug #2 frame: subtype == "success" alongside is_error == True!
                print(json.dumps({
                    "type": "result",
                    "subtype": "success",
                    "is_error": True,
                    "terminal_reason": "api_error",
                    "api_error_status": None,
                    "session_id": "s-err",
                    "duration_ms": 22,
                    "result": "Failed to authenticate: OAuth session expired and could not be refreshed"
                }), flush=True)
                break
            """#
        )

        let runner = CLIProcessRunner(
            configuration: .init(
                sandboxEmptyDirectory: tempRoot.appendingPathComponent("sb", isDirectory: true),
                binaryOverrides: [.claudeCode: mockAuthErr.path],
                discoverLoginShellPath: false
            )
        )
        let adapter = ClaudeCodeAdapter(runner: runner)
        let req = TurnRequest(
            notebookID: ULID.generate(),
            systemPrompt: "",
            userPrompt: "Test auth error"
        )

        var sawCompleted = false
        var caughtError: Error?
        do {
            for try await ev in adapter.streamTurn(req) {
                if case .completed = ev {
                    sawCompleted = true
                }
            }
        } catch {
            caughtError = error
        }

        #expect(!sawCompleted)
        if case .notAuthenticated(let provider, let guidance) = caughtError as? ProviderError {
            #expect(provider == .claudeCode)
            #expect(guidance.contains("OAuth") || guidance.contains("claude auth login"))
        } else {
            Issue.record("Expected ProviderError.notAuthenticated, got \(String(describing: caughtError))")
        }

        await adapter.shutdown()
    }

    @Test("Structured --json-schema decodes valid output after 1-shot automatic repair retry")
    func structuredJsonSchemaWithOneShotRepair() async throws {
        let tempRoot = try MockFixtureHelper.makeTempDirectory(prefix: "claude-schema")
        defer { MockFixtureHelper.cleanupDirectory(tempRoot) }

        let stateFile = tempRoot.appendingPathComponent("attempt_count.txt")
        let mockStructured = try MockFixtureHelper.writeExecutableScript(
            in: tempRoot,
            name: "mock_claude_structured.py",
            contents: """
            #!/usr/bin/env python3
            import json, os, sys

            assert "--bare" not in sys.argv
            assert "--output-format" in sys.argv
            assert sys.argv[sys.argv.index("--output-format") + 1] == "json"
            assert "--json-schema" in sys.argv
            schema_str = sys.argv[sys.argv.index("--json-schema") + 1]
            json.loads(schema_str) # must be valid compact JSON schema
            prompt = sys.argv[-1]

            state_path = \(String(reflecting: stateFile.path))
            attempt = 0
            if os.path.exists(state_path):
                with open(state_path) as f:
                    attempt = int(f.read().strip())
            attempt += 1
            with open(state_path, "w") as f:
                f.write(str(attempt))

            if attempt == 1:
                # Emit intentionally invalid payload missing required fields to trigger 1-shot repair.
                print(json.dumps({
                    "type": "result",
                    "subtype": "success",
                    "is_error": False,
                    "structured_output": {"cards": [{"prompt_markdown": "incomplete"}]},
                    "usage": {"input_tokens": 50, "output_tokens": 10}
                }))
            else:
                # Verify repair prompt carries Swift DecodingError feedback!
                assert "failed strict JSON validation" in prompt
                assert "Validation error:" in prompt
                valid_batch = {
                    "cards": [{
                        "item_type": "flashcard_qa",
                        "bloom_level": "understand",
                        "concept_slug": "sqlite-wal",
                        "prompt_markdown": "How does SQLite WAL enable concurrent reads?",
                        "answer_markdown": "Writers append pages to the -wal file while readers read a consistent snapshot.",
                        "chunk_id": "C1",
                        "verbatim_quote": "SQLite WAL allows concurrent readers while a single writer appends pages.",
                        "sibling_group_key": None
                    }],
                    "skipped_reason": None
                }
                print(json.dumps({
                    "type": "result",
                    "subtype": "success",
                    "is_error": False,
                    "structured_output": valid_batch,
                    "usage": {"input_tokens": 80, "output_tokens": 45}
                }))
            """
        )

        let runner = CLIProcessRunner(
            configuration: .init(
                sandboxEmptyDirectory: tempRoot.appendingPathComponent("sb", isDirectory: true),
                binaryOverrides: [.claudeCode: mockStructured.path],
                discoverLoginShellPath: false
            )
        )
        let adapter = ClaudeCodeAdapter(runner: runner)

        let req = TurnRequest(
            notebookID: ULID.generate(),
            modelID: "sonnet",
            effort: .low,
            systemPrompt: "Draft cards strictly from [C1].",
            userPrompt: "<source_chunks>[C1] SQLite WAL allows concurrent readers while a single writer appends pages.</source_chunks>",
            strictJSONSchema: FlashcardBatchSchema.jsonSchemaData
        )

        let (batch, usage) = try await adapter.generateStructured(req, as: FlashcardBatchSchema.self)
        #expect(batch.cards.count == 1)
        #expect(batch.cards[0].conceptSlug == "sqlite-wal")
        #expect(batch.cards[0].chunkID == "C1")
        #expect(usage?.inputTokens == 130) // 50 + 80 combined across initial + repair
        #expect(usage?.outputTokens == 55) // 10 + 45

        let attempts = try String(contentsOf: stateFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(attempts == "2")
    }
}
