import CoreModels
import CryptoKit
import Foundation

// MARK: - Warm Worker Inspectable Protocol

/// Lifecycle inspection & reaping hooks implemented by warm-worker CLI adapters
/// (`ClaudeCodeAdapter`, `AntigravityAdapter`) for `ProviderOrchestrator`.
public protocol WarmWorkerInspectable: LLMProviderAdapter {
    func activeWarmWorkerCount() async -> Int
    func totalWarmWorkerRSSBytes() async -> UInt64
    func reapWarmWorkers() async
    func recycleStaleWarmWorkers(
        maxTurns: Int,
        maxIdleSeconds: TimeInterval,
        maxRSSBytes: UInt64
    ) async -> Int
}

// MARK: - Claude Stdin Wire Envelope (Verified in Sprint 0 Spike S0-4 / Board #23)

/// Exact stdin NDJSON envelope accepted by `claude --input-format stream-json`.
/// CRITICAL (`#23`): Top-level `{"type":"user","content":...}` is REJECTED by Claude CLI.
/// MUST nest `{"role":"user","content":"..."}` inside `"message"`.
public struct ClaudeStdinUserMessage: Codable, Sendable, Equatable {
    public struct MessageBody: Codable, Sendable, Equatable {
        public let role: String
        public let content: String

        public init(role: String = "user", content: String) {
            self.role = role
            self.content = content
        }
    }

    public let type: String
    public let message: MessageBody

    public init(content: String) {
        self.type = "user"
        self.message = MessageBody(role: "user", content: content)
    }
}

// MARK: - ClaudeCodeAdapter

/// Hardened BYO Claude Code CLI adapter (`claude`).
/// Follows all Sprint 0 Spike S0-4 (`#23`) empirical wire-protocol and Mode A security mandates:
/// - Auth probe via `claude auth status --json` (`<= 5 s`), parsing JSON even on non-zero exit code.
/// - Warm `stream-json` worker using `--safe-mode --tools "" --strict-mcp-config --disable-slash-commands --no-session-persistence` (NEVER `--bare`).
/// - Exact stdin envelope `{"type":"user","message":{"role":"user","content":"..."}}`.
/// - Terminal `result` check ALWAYS inspects `is_error == true` and `assistant.error` before trusting `subtype == "success"`.
/// - One-shot structured JSON via `--output-format json --json-schema <str>` + Swift `JSONDecoder` + max 1 repair retry.
public actor ClaudeCodeAdapter: WarmWorkerInspectable {
    public struct Configuration: Sendable {
        public let binaryName: String
        public let healthCheckTimeoutSeconds: TimeInterval
        public let maxTurnsPerWorker: Int
        public let maxIdleSeconds: TimeInterval
        public let maxResidentMemoryBytes: UInt64

        public init(
            binaryName: String = "claude",
            healthCheckTimeoutSeconds: TimeInterval = 5.0,
            maxTurnsPerWorker: Int = 20,
            maxIdleSeconds: TimeInterval = 600,
            maxResidentMemoryBytes: UInt64 = 400 * 1024 * 1024
        ) {
            self.binaryName = binaryName
            self.healthCheckTimeoutSeconds = healthCheckTimeoutSeconds
            self.maxTurnsPerWorker = maxTurnsPerWorker
            self.maxIdleSeconds = maxIdleSeconds
            self.maxResidentMemoryBytes = maxResidentMemoryBytes
        }
    }

    private struct WarmWorker {
        let notebookID: ULID
        let modelID: String?
        let effort: ReasoningEffort
        let boundSystemPromptHash: String?
        let process: ManagedCLIProcess
        var sessionID: String?
        var turnsCompleted: Int
        var lastUsedAt: Date
        var isBusy: Bool
    }

    public nonisolated let kind: ProviderKind = .claudeCode
    public nonisolated let capabilities: ProviderCapabilities

    private let runner: CLIProcessRunner
    private let configuration: Configuration
    private var warmWorkers: [ULID: WarmWorker] = [:]
    private var activeTurnTasks: [UUID: Task<Void, Never>] = [:]
    private var activeTurnWorkers: [UUID: ULID] = [:]

    public init(
        runner: CLIProcessRunner = CLIProcessRunner(),
        configuration: Configuration = Configuration()
    ) {
        self.runner = runner
        self.configuration = configuration
        self.capabilities = ProviderCapabilities(
            supportsStreaming: true,
            supportsSessionResume: true,
            supportsNativeJSONSchema: true,
            supportsEffortControl: true,
            supportsModeBReadOnlyWorkspace: false,
            availableModels: [
                ProviderModelDescriptor(id: "sonnet", displayName: "Claude Sonnet", tier: .fast, contextWindowTokens: 200_000),
                ProviderModelDescriptor(id: "opus", displayName: "Claude Opus", tier: .deep, contextWindowTokens: 200_000),
                ProviderModelDescriptor(id: "haiku", displayName: "Claude Haiku", tier: .fast, contextWindowTokens: 200_000)
            ],
            defaultFastModelID: "sonnet",
            defaultDeepModelID: "opus"
        )
    }

    // MARK: - CLI Argument Builders (Public for Contract Verification)

    /// Builds verified Mode A warm `stream-json` arguments. Explicitly NEVER includes `--bare`.
    public static func buildWarmWorkerArguments(
        modelID: String?,
        effort: ReasoningEffort,
        systemPrompt: String?
    ) -> [String] {
        var args = [
            "-p",
            "--input-format", "stream-json",
            "--output-format", "stream-json",
            "--include-partial-messages",
            "--verbose",
            "--safe-mode",
            "--tools", "",
            "--strict-mcp-config",
            "--disable-slash-commands",
            "--no-session-persistence"
        ]
        if let modelID, !modelID.isEmpty {
            args += ["--model", modelID]
        }
        args += ["--effort", effort.rawValue]
        if let systemPrompt, !systemPrompt.isEmpty {
            args += ["--append-system-prompt", systemPrompt]
        }
        return args
    }

    /// Builds verified Mode A one-shot `--output-format json --json-schema` arguments. Explicitly NEVER includes `--bare`.
    public static func buildStructuredArguments(
        schemaString: String,
        modelID: String?,
        effort: ReasoningEffort,
        systemPrompt: String?,
        userPrompt: String
    ) -> [String] {
        var args = [
            "-p",
            "--output-format", "json",
            "--safe-mode",
            "--tools", "",
            "--strict-mcp-config",
            "--disable-slash-commands",
            "--no-session-persistence",
            "--json-schema", schemaString
        ]
        if let modelID, !modelID.isEmpty {
            args += ["--model", modelID]
        }
        args += ["--effort", effort.rawValue]
        if let systemPrompt, !systemPrompt.isEmpty {
            args += ["--append-system-prompt", systemPrompt]
        }
        args.append(userPrompt)
        return args
    }

    // MARK: - Health Check (`claude auth status --json`, <= 5 s)

    public func healthCheck() async -> ProviderHealth {
        let start = ContinuousClock.now
        let binaryPath: String
        do {
            binaryPath = try await runner.resolveBinary(for: .claudeCode, defaultName: configuration.binaryName)
        } catch {
            return ProviderHealth(
                provider: .claudeCode,
                status: .unavailable,
                latencyMs: Self.elapsedMs(since: start),
                diagnosticMessage: error.localizedDescription
            )
        }

        do {
            let result = try await runner.runOneShot(
                provider: .claudeCode,
                executablePath: binaryPath,
                arguments: ["auth", "status", "--json"],
                trustMode: .closedWorldNoTools,
                timeoutSeconds: configuration.healthCheckTimeoutSeconds
            )

            // Spike S0-4: `claude auth status --json` exits 1 when loggedIn == false while still outputting JSON.
            let parsed = try? JSONDecoder().decode(ClaudeAuthStatusPayload.self, from: result.stdout)
            if let parsed {
                if parsed.loggedIn {
                    let account = parsed.email ?? parsed.subscriptionType ?? parsed.authMethod
                    return ProviderHealth(
                        provider: .claudeCode,
                        status: .healthy,
                        binaryPath: binaryPath,
                        loggedInAccount: account,
                        availableModels: capabilities.availableModels.map(\.id),
                        latencyMs: result.durationMs
                    )
                } else {
                    return ProviderHealth(
                        provider: .claudeCode,
                        status: .unauthenticated,
                        binaryPath: binaryPath,
                        latencyMs: result.durationMs,
                        diagnosticMessage: "Claude Code is not signed in (authMethod: \(parsed.authMethod ?? "none")). Run `claude auth login`."
                    )
                }
            }

            if result.exitStatus.isSuccess {
                return ProviderHealth(
                    provider: .claudeCode,
                    status: .healthy,
                    binaryPath: binaryPath,
                    availableModels: capabilities.availableModels.map(\.id),
                    latencyMs: result.durationMs
                )
            }

            let classified = CLIErrorClassifier.classify(
                provider: .claudeCode,
                exitStatus: result.exitStatus,
                stderrTail: result.stderrTail,
                messageText: result.stdoutString
            )
            let status: ProviderHealthStatus
            switch classified {
            case .notAuthenticated:
                status = .unauthenticated
            case .processKilled, .timeout, .binaryNotFound:
                status = .unavailable
            default:
                status = .degraded
            }
            return ProviderHealth(
                provider: .claudeCode,
                status: status,
                binaryPath: binaryPath,
                latencyMs: result.durationMs,
                diagnosticMessage: classified.localizedDescription
            )
        } catch {
            return ProviderHealth(
                provider: .claudeCode,
                status: .unavailable,
                binaryPath: binaryPath,
                latencyMs: Self.elapsedMs(since: start),
                diagnosticMessage: error.localizedDescription
            )
        }
    }

    // MARK: - Warm Worker Pool

    public func warmUp(notebookID: ULID, trustMode: ExecutionTrustMode, modelID: String?) async throws {
        try enforceTrustMode(trustMode)
        if let existing = warmWorkers[notebookID], existing.process.isRunning, !shouldRecycle(existing) {
            if existing.modelID == modelID {
                return
            }
            await evictWorker(for: notebookID)
        }

        let binaryPath = try await runner.resolveBinary(for: .claudeCode, defaultName: configuration.binaryName)
        let args = Self.buildWarmWorkerArguments(
            modelID: modelID ?? capabilities.defaultFastModelID,
            effort: .low,
            systemPrompt: nil
        )
        let process = try await runner.spawn(
            provider: .claudeCode,
            executablePath: binaryPath,
            arguments: args,
            trustMode: trustMode
        )

        warmWorkers[notebookID] = WarmWorker(
            notebookID: notebookID,
            modelID: modelID ?? capabilities.defaultFastModelID,
            effort: .low,
            boundSystemPromptHash: nil,
            process: process,
            sessionID: nil,
            turnsCompleted: 0,
            lastUsedAt: Date(),
            isBusy: false
        )
    }

    public func activeWarmWorkerCount() async -> Int {
        var count = 0
        for (_, worker) in warmWorkers where worker.process.isRunning {
            count += 1
        }
        return count
    }

    public func totalWarmWorkerRSSBytes() async -> UInt64 {
        var total: UInt64 = 0
        for (_, worker) in warmWorkers where worker.process.isRunning {
            total += worker.process.residentMemoryBytes()
        }
        return total
    }

    public func reapWarmWorkers() async {
        let workers = Array(warmWorkers.values)
        warmWorkers.removeAll()
        for worker in workers {
            _ = await runner.terminate(worker.process)
        }
    }

    public func recycleStaleWarmWorkers(
        maxTurns: Int,
        maxIdleSeconds: TimeInterval,
        maxRSSBytes: UInt64
    ) async -> Int {
        let now = Date()
        var evicted = 0
        let keys = Array(warmWorkers.keys)
        for key in keys {
            guard let worker = warmWorkers[key], !worker.isBusy else { continue }
            let dead = !worker.process.isRunning
            let overTurns = worker.turnsCompleted >= maxTurns
            let overIdle = now.timeIntervalSince(worker.lastUsedAt) >= maxIdleSeconds
            let overRSS = worker.process.residentMemoryBytes() > maxRSSBytes
            if dead || overTurns || overIdle || overRSS {
                await evictWorker(for: key)
                evicted += 1
            }
        }
        return evicted
    }

    // MARK: - Streaming Interactive Turn

    public nonisolated func streamTurn(_ request: TurnRequest) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                await self.executeStreamTurn(request, continuation: continuation)
            }
            Task {
                await self.registerTurnTask(turnID: request.turnID, notebookID: request.notebookID, task: task)
            }
            continuation.onTermination = { _ in
                task.cancel()
                Task {
                    await self.cancel(turnID: request.turnID)
                }
            }
        }
    }

    private func registerTurnTask(turnID: UUID, notebookID: ULID, task: Task<Void, Never>) {
        activeTurnTasks[turnID] = task
        activeTurnWorkers[turnID] = notebookID
    }

    private func executeStreamTurn(
        _ request: TurnRequest,
        continuation: AsyncThrowingStream<LLMStreamEvent, Error>.Continuation
    ) async {
        defer {
            activeTurnTasks.removeValue(forKey: request.turnID)
            activeTurnWorkers.removeValue(forKey: request.turnID)
        }

        let start = ContinuousClock.now
        do {
            try enforceTrustMode(request.trustMode)

            let effectiveModel = request.modelID ?? capabilities.defaultFastModelID
            let systemHash = request.systemPrompt.isEmpty ? nil : Self.sha256Hex(request.systemPrompt)

            let worker = try await acquireWarmWorker(
                notebookID: request.notebookID,
                modelID: effectiveModel,
                effort: request.effort,
                systemPrompt: request.systemPrompt,
                systemPromptHash: systemHash,
                trustMode: request.trustMode
            )

            // If a pre-warmed worker was spawned without systemPrompt and this request supplies one,
            // inject the system instructions cleanly in-band so warm dispatch (<30 ms) is preserved.
            let contentToSend: String
            if !request.systemPrompt.isEmpty && worker.boundSystemPromptHash == nil {
                contentToSend = "[System Instructions]\n\(request.systemPrompt)\n\n\(request.userPrompt)"
            } else {
                contentToSend = request.userPrompt
            }

            // CRITICAL (#23): Exact verified stdin envelope `{"type":"user","message":{"role":"user","content":"..."}}`.
            let stdinEnvelope = ClaudeStdinUserMessage(content: contentToSend)
            try worker.process.writeJSONLine(stdinEnvelope)

            var emittedTextDelta = false
            var fallbackAssistantText = ""
            var capturedAssistantError: String?
            var capturedAssistantErrorMessage: String?
            var observedSessionID: String? = worker.sessionID
            var receivedTerminalResult = false

            let deadline = ContinuousClock.now + .milliseconds(Int(max(1.0, request.timeoutSeconds) * 1000.0))

            while true {
                if Task.isCancelled {
                    throw ProviderError.cancelled(turnID: request.turnID)
                }

                let remaining = Self.remainingSeconds(until: deadline)
                if remaining <= 0 {
                    await evictWorker(for: request.notebookID)
                    throw ProviderError.timeout(provider: .claudeCode, timeoutSeconds: request.timeoutSeconds)
                }

                guard let lineData = try await worker.process.nextNDJSONLine(timeoutSeconds: remaining) else {
                    // Process exited before emitting terminal `result` frame.
                    let status = await worker.process.waitForExit()
                    let stderrTail = worker.process.stderrTail()
                    await evictWorker(for: request.notebookID)
                    throw CLIErrorClassifier.classify(
                        provider: .claudeCode,
                        exitStatus: status,
                        stderrTail: stderrTail,
                        messageText: capturedAssistantErrorMessage,
                        apiErrorCode: capturedAssistantError
                    )
                }

                guard let jsonObj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                      let frameType = jsonObj["type"] as? String
                else {
                    continue
                }

                switch frameType {
                case "system":
                    let subtype = jsonObj["subtype"] as? String
                    if subtype == "init" {
                        let sid = jsonObj["session_id"] as? String ?? UUID().uuidString
                        let model = jsonObj["model"] as? String
                        observedSessionID = sid
                        if var current = warmWorkers[request.notebookID] {
                            current.sessionID = sid
                            warmWorkers[request.notebookID] = current
                        }
                        continuation.yield(.sessionInitialized(sessionID: sid, model: model))

                        // Defense-in-depth Mode A check: verify tools == [] in system/init.
                        if case .closedWorldNoTools = request.trustMode,
                           let tools = jsonObj["tools"] as? [Any],
                           !tools.isEmpty
                        {
                            continuation.yield(
                                .warning(
                                    code: "unexpected_tools_exposed",
                                    message: "Claude system/init reported \(tools.count) tool(s) in Mode A."
                                )
                            )
                        }
                    }

                case "stream_event":
                    if let event = jsonObj["event"] as? [String: Any],
                       let eventType = event["type"] as? String,
                       eventType == "content_block_delta",
                       let delta = event["delta"] as? [String: Any],
                       let deltaType = delta["type"] as? String
                    {
                        if deltaType == "text_delta", let text = delta["text"] as? String, !text.isEmpty {
                            emittedTextDelta = true
                            continuation.yield(.textDelta(text))
                        } else if deltaType == "thinking_delta", let thinking = delta["thinking"] as? String, !thinking.isEmpty {
                            continuation.yield(.thinkingDelta(thinking))
                        }
                    }

                case "assistant":
                    // CRITICAL (#23): Inspect `error` and `is_api_error_message` on assistant frames.
                    if let errCode = jsonObj["error"] as? String, !errCode.isEmpty {
                        capturedAssistantError = errCode
                    }
                    let isAPIError = (jsonObj["is_api_error_message"] as? Bool) == true
                    if let msg = jsonObj["message"] as? [String: Any],
                       let blocks = msg["content"] as? [[String: Any]]
                    {
                        let text = blocks.compactMap { block -> String? in
                            guard (block["type"] as? String) == "text" else { return nil }
                            return block["text"] as? String
                        }.joined()
                        if isAPIError || capturedAssistantError != nil {
                            if !text.isEmpty {
                                capturedAssistantErrorMessage = text
                            }
                        } else if !text.isEmpty {
                            fallbackAssistantText = text
                        }
                    }

                case "result":
                    receivedTerminalResult = true
                    let subtype = jsonObj["subtype"] as? String ?? ""
                    let isError = (jsonObj["is_error"] as? Bool) == true
                    let terminalReason = jsonObj["terminal_reason"] as? String
                    let apiErrorStatus = jsonObj["api_error_status"] as? Int
                    let resultText = jsonObj["result"] as? String
                    let sid = (jsonObj["session_id"] as? String) ?? observedSessionID
                    let durationMs = (jsonObj["duration_ms"] as? Int) ?? Self.elapsedMs(since: start)

                    // CRITICAL (#23 Bug #2): ALWAYS inspect `is_error == true` and `assistant.error`
                    // rather than trusting `subtype == "success"` alone!
                    if isError
                        || capturedAssistantError != nil
                        || terminalReason == "api_error"
                        || (subtype != "success" && !subtype.isEmpty)
                    {
                        let stderrTail = worker.process.stderrTail()
                        let combinedMsg = [resultText, capturedAssistantErrorMessage]
                            .compactMap { $0 }
                            .filter { !$0.isEmpty }
                            .joined(separator: " | ")

                        // Evict errored worker if auth/fatal so next turn starts fresh.
                        if capturedAssistantError == "authentication_failed" || isError {
                            await evictWorker(for: request.notebookID)
                        } else {
                            markWorkerIdle(notebookID: request.notebookID, sessionID: sid)
                        }

                        throw CLIErrorClassifier.classify(
                            provider: .claudeCode,
                            exitStatus: nil,
                            stderrTail: stderrTail,
                            messageText: combinedMsg,
                            apiErrorCode: capturedAssistantError,
                            httpStatusCode: apiErrorStatus
                        )
                    }

                    // Clean turn completion.
                    if !emittedTextDelta {
                        let fallback = (resultText?.isEmpty == false ? resultText! : fallbackAssistantText)
                        if !fallback.isEmpty {
                            continuation.yield(.textDelta(fallback))
                        }
                    }

                    let usage = Self.parseUsage(from: jsonObj)
                    continuation.yield(.completed(sessionID: sid, usage: usage, durationMs: durationMs))
                    await finishWorkerTurn(notebookID: request.notebookID, sessionID: sid)
                    break

                default:
                    continue
                }

                if receivedTerminalResult {
                    break
                }
            }

            continuation.finish()
        } catch is CancellationError {
            await evictWorker(for: request.notebookID)
            continuation.finish(throwing: ProviderError.cancelled(turnID: request.turnID))
        } catch {
            if var w = warmWorkers[request.notebookID], w.isBusy {
                w.isBusy = false
                warmWorkers[request.notebookID] = w
            }
            continuation.finish(throwing: error)
        }
    }

    // MARK: - Structured Output (`--output-format json --json-schema` + Max 1 Repair Retry)

    public func generateStructured<T: Decodable & Sendable>(
        _ request: TurnRequest,
        as type: T.Type
    ) async throws -> (value: T, usage: TokenUsage?) {
        try enforceTrustMode(request.trustMode)

        let schemaName = String(describing: type)
        let compactSchema = try StructuredOutputHelper.validateAndCompactSchema(
            request.strictJSONSchema,
            provider: .claudeCode,
            schemaName: schemaName
        )

        let binaryPath = try await runner.resolveBinary(for: .claudeCode, defaultName: configuration.binaryName)
        let effectiveModel = request.modelID ?? capabilities.defaultFastModelID

        // Attempt 1
        let attempt1 = try await runStructuredAttempt(
            binaryPath: binaryPath,
            schemaString: compactSchema,
            modelID: effectiveModel,
            effort: request.effort,
            systemPrompt: request.systemPrompt,
            userPrompt: request.userPrompt,
            trustMode: request.trustMode,
            timeoutSeconds: request.timeoutSeconds
        )

        do {
            let decoded = try StructuredOutputHelper.decodeStructured(from: attempt1.payloadData, as: type)
            return (decoded, attempt1.usage)
        } catch let firstDecodeError {
            // Max 1 automatic repair retry feeding exact Swift DecodingError back to the model.
            let repairPrompt = StructuredOutputHelper.buildRepairPrompt(
                originalUserPrompt: request.userPrompt,
                schemaString: compactSchema,
                invalidOutputSnippet: attempt1.rawSnippet,
                decodingError: firstDecodeError
            )
            let attempt2 = try await runStructuredAttempt(
                binaryPath: binaryPath,
                schemaString: compactSchema,
                modelID: effectiveModel,
                effort: request.effort,
                systemPrompt: request.systemPrompt,
                userPrompt: repairPrompt,
                trustMode: request.trustMode,
                timeoutSeconds: request.timeoutSeconds
            )

            do {
                let decoded = try StructuredOutputHelper.decodeStructured(from: attempt2.payloadData, as: type)
                let combinedUsage = StructuredOutputHelper.combineUsage(attempt1.usage, attempt2.usage)
                return (decoded, combinedUsage)
            } catch let secondDecodeError {
                throw ProviderError.schemaValidationFailed(
                    provider: .claudeCode,
                    schemaName: schemaName,
                    underlyingError: StructuredOutputHelper.describeDecodingError(secondDecodeError),
                    rawOutputSnippet: String(attempt2.rawSnippet.prefix(600))
                )
            }
        }
    }

    private func runStructuredAttempt(
        binaryPath: String,
        schemaString: String,
        modelID: String?,
        effort: ReasoningEffort,
        systemPrompt: String,
        userPrompt: String,
        trustMode: ExecutionTrustMode,
        timeoutSeconds: TimeInterval
    ) async throws -> (payloadData: Data, usage: TokenUsage?, rawSnippet: String) {
        let args = Self.buildStructuredArguments(
            schemaString: schemaString,
            modelID: modelID,
            effort: effort,
            systemPrompt: systemPrompt.isEmpty ? nil : systemPrompt,
            userPrompt: userPrompt
        )

        let result = try await runner.runOneShot(
            provider: .claudeCode,
            executablePath: binaryPath,
            arguments: args,
            trustMode: trustMode,
            timeoutSeconds: timeoutSeconds
        )

        let rawStdout = result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)

        // Parse JSON envelope returned by `--output-format json`.
        if let envelope = try? JSONSerialization.jsonObject(with: result.stdout) as? [String: Any] {
            let isError = (envelope["is_error"] as? Bool) == true
            let terminalReason = envelope["terminal_reason"] as? String
            let apiErrorStatus = envelope["api_error_status"] as? Int
            let resultText = envelope["result"] as? String

            // CRITICAL (#23 Bug #2): Check `is_error == true` before trusting `subtype == "success"`!
            if isError || terminalReason == "api_error" {
                throw CLIErrorClassifier.classify(
                    provider: .claudeCode,
                    exitStatus: result.exitStatus.isSuccess ? nil : result.exitStatus,
                    stderrTail: result.stderrTail,
                    messageText: resultText ?? rawStdout,
                    httpStatusCode: apiErrorStatus
                )
            }

            let usage = Self.parseUsage(from: envelope)

            // Prefer `structured_output` field when present and non-null.
            if let structuredObj = envelope["structured_output"], !(structuredObj is NSNull) {
                if let structuredString = structuredObj as? String {
                    let data = StructuredOutputHelper.extractJSONData(from: structuredString)
                    return (data, usage, structuredString)
                } else if JSONSerialization.isValidJSONObject(structuredObj),
                          let data = try? JSONSerialization.data(withJSONObject: structuredObj)
                {
                    let snippet = String(decoding: data, as: UTF8.self)
                    return (data, usage, snippet)
                }
            }

            // Fall back to parsing JSON from `result` string if `structured_output` was omitted.
            if let resultText, !resultText.isEmpty {
                let data = StructuredOutputHelper.extractJSONData(from: resultText)
                return (data, usage, resultText)
            }
        }

        if !result.exitStatus.isSuccess {
            throw CLIErrorClassifier.classify(
                provider: .claudeCode,
                exitStatus: result.exitStatus,
                stderrTail: result.stderrTail,
                messageText: rawStdout
            )
        }

        let extracted = StructuredOutputHelper.extractJSONData(from: rawStdout)
        return (extracted, nil, rawStdout)
    }

    // MARK: - Cancel & Shutdown

    public func cancel(turnID: UUID) async {
        if let task = activeTurnTasks.removeValue(forKey: turnID) {
            task.cancel()
        }
        if let notebookID = activeTurnWorkers.removeValue(forKey: turnID) {
            await evictWorker(for: notebookID)
        }
    }

    public func shutdown() async {
        let tasks = Array(activeTurnTasks.values)
        activeTurnTasks.removeAll()
        activeTurnWorkers.removeAll()
        for task in tasks {
            task.cancel()
        }
        await reapWarmWorkers()
    }

    // MARK: - Internal Helpers

    private func enforceTrustMode(_ trustMode: ExecutionTrustMode) throws {
        switch trustMode {
        case .closedWorldNoTools:
            return
        case .readOnlyWorkspace:
            throw ProviderError.unsupportedCapability(
                provider: .claudeCode,
                capability: "Mode B readOnlyWorkspace is disabled in v0.1 (Mode A closedWorldNoTools required)"
            )
        }
    }

    private func acquireWarmWorker(
        notebookID: ULID,
        modelID: String?,
        effort: ReasoningEffort,
        systemPrompt: String,
        systemPromptHash: String?,
        trustMode: ExecutionTrustMode
    ) async throws -> WarmWorker {
        if var existing = warmWorkers[notebookID] {
            let compatibleConfig = existing.modelID == modelID
                && existing.effort == effort
                && (existing.boundSystemPromptHash == nil || existing.boundSystemPromptHash == systemPromptHash)

            if existing.process.isRunning && !existing.isBusy && !shouldRecycle(existing) && compatibleConfig {
                existing.isBusy = true
                existing.lastUsedAt = Date()
                warmWorkers[notebookID] = existing
                return existing
            }
            if !existing.isBusy {
                await evictWorker(for: notebookID)
            }
        }

        let binaryPath = try await runner.resolveBinary(for: .claudeCode, defaultName: configuration.binaryName)
        let args = Self.buildWarmWorkerArguments(
            modelID: modelID,
            effort: effort,
            systemPrompt: systemPrompt.isEmpty ? nil : systemPrompt
        )
        let process = try await runner.spawn(
            provider: .claudeCode,
            executablePath: binaryPath,
            arguments: args,
            trustMode: trustMode
        )

        let worker = WarmWorker(
            notebookID: notebookID,
            modelID: modelID,
            effort: effort,
            boundSystemPromptHash: systemPromptHash,
            process: process,
            sessionID: nil,
            turnsCompleted: 0,
            lastUsedAt: Date(),
            isBusy: true
        )
        warmWorkers[notebookID] = worker
        return worker
    }

    private func markWorkerIdle(notebookID: ULID, sessionID: String?) {
        guard var worker = warmWorkers[notebookID] else { return }
        worker.isBusy = false
        worker.lastUsedAt = Date()
        if let sessionID {
            worker.sessionID = sessionID
        }
        warmWorkers[notebookID] = worker
    }

    private func finishWorkerTurn(notebookID: ULID, sessionID: String?) async {
        guard var worker = warmWorkers[notebookID] else { return }
        worker.isBusy = false
        worker.turnsCompleted += 1
        worker.lastUsedAt = Date()
        if let sessionID {
            worker.sessionID = sessionID
        }
        warmWorkers[notebookID] = worker

        if shouldRecycle(worker) {
            await evictWorker(for: notebookID)
        }
    }

    private func shouldRecycle(_ worker: WarmWorker) -> Bool {
        if !worker.process.isRunning { return true }
        if worker.turnsCompleted >= configuration.maxTurnsPerWorker { return true }
        if Date().timeIntervalSince(worker.lastUsedAt) >= configuration.maxIdleSeconds { return true }
        if worker.process.residentMemoryBytes() > configuration.maxResidentMemoryBytes { return true }
        return false
    }

    private func evictWorker(for notebookID: ULID) async {
        guard let worker = warmWorkers.removeValue(forKey: notebookID) else { return }
        _ = await runner.terminate(worker.process)
    }

    private static func parseUsage(from jsonObj: [String: Any]) -> TokenUsage? {
        let totalCost = jsonObj["total_cost_usd"] as? Double
        guard let usageDict = jsonObj["usage"] as? [String: Any] else {
            if let totalCost {
                return TokenUsage(estimatedCostUSD: totalCost)
            }
            return nil
        }
        return TokenUsage(
            inputTokens: usageDict["input_tokens"] as? Int ?? 0,
            outputTokens: usageDict["output_tokens"] as? Int ?? 0,
            cacheReadTokens: usageDict["cache_read_input_tokens"] as? Int ?? 0,
            cacheCreationTokens: usageDict["cache_creation_input_tokens"] as? Int ?? 0,
            estimatedCostUSD: totalCost
        )
    }

    private static func sha256Hex(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func elapsedMs(since start: ContinuousClock.Instant) -> Int {
        let d = ContinuousClock.now - start
        let ms = Double(d.components.seconds) * 1000.0 + Double(d.components.attoseconds) / 1e15
        return max(0, Int(ms.rounded()))
    }

    private static func remainingSeconds(until deadline: ContinuousClock.Instant) -> TimeInterval {
        let now = ContinuousClock.now
        guard deadline > now else { return 0 }
        let d = deadline - now
        return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }
}

private struct ClaudeAuthStatusPayload: Decodable {
    let loggedIn: Bool
    let authMethod: String?
    let apiProvider: String?
    let email: String?
    let subscriptionType: String?
}
