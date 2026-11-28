import CoreModels
import Foundation
import Security

// MARK: - Direct API Endpoint Taxonomy

/// Supported BYOK HTTPS inference providers for `DirectAPIAdapter`.
public enum DirectAPIProvider: String, Codable, Sendable, Hashable, CaseIterable {
    case anthropic = "anthropic"
    case openAI = "openai"
    case gemini = "gemini"

    public var defaultBaseURL: URL {
        switch self {
        case .anthropic:
            return URL(string: "https://api.anthropic.com")!
        case .openAI:
            return URL(string: "https://api.openai.com")!
        case .gemini:
            return URL(string: "https://generativelanguage.googleapis.com")!
        }
    }

    public var defaultFastModelID: String {
        switch self {
        case .anthropic: return "claude-sonnet-4-5"
        case .openAI: return "gpt-4.1-mini"
        case .gemini: return "gemini-2.5-flash"
        }
    }

    public var defaultDeepModelID: String {
        switch self {
        case .anthropic: return "claude-opus-4-5"
        case .openAI: return "gpt-4.1"
        case .gemini: return "gemini-2.5-pro"
        }
    }
}

// MARK: - API Key Store (BYOK Only — NEVER Touches Vendor CLI OAuth Credentials)

/// Credential storage boundary for user-supplied BYOK metered API keys.
/// Strictly isolated to user API keys; MUST NEVER read `~/.claude`, `~/.codex`, or Antigravity OAuth tokens.
public protocol APIKeyStore: Sendable {
    func apiKey(for provider: DirectAPIProvider) async throws -> String?
    func setAPIKey(_ key: String, for provider: DirectAPIProvider) async throws
    func deleteAPIKey(for provider: DirectAPIProvider) async throws
}

/// Thread-safe in-memory API key store (ideal for deterministic offline unit tests).
public actor InMemoryAPIKeyStore: APIKeyStore {
    private var keys: [DirectAPIProvider: String]

    public init(initialKeys: [DirectAPIProvider: String] = [:]) {
        self.keys = initialKeys
    }

    public func apiKey(for provider: DirectAPIProvider) async throws -> String? {
        keys[provider]
    }

    public func setAPIKey(_ key: String, for provider: DirectAPIProvider) async throws {
        keys[provider] = key
    }

    public func deleteAPIKey(for provider: DirectAPIProvider) async throws {
        keys.removeValue(forKey: provider)
    }
}

/// macOS Keychain-backed BYOK API key store scoped exclusively to `open-learning-notes`.
public struct KeychainAPIKeyStore: APIKeyStore, Sendable {
    public let serviceName: String

    public init(serviceName: String = "com.open-learning-notes.byok-api-keys") {
        self.serviceName = serviceName
    }

    public func apiKey(for provider: DirectAPIProvider) async throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: provider.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess, let data = item as? Data else {
            throw ProviderError.notAuthenticated(
                provider: .directAPI,
                guidance: "Keychain lookup failed for \(provider.rawValue) (OSStatus \(status))."
            )
        }
        return String(decoding: data, as: UTF8.self)
    }

    public func setAPIKey(_ key: String, for provider: DirectAPIProvider) async throws {
        let encoded = Data(key.utf8)
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: provider.rawValue
        ]
        let updateStatus = SecItemUpdate(
            baseQuery as CFDictionary,
            [kSecValueData as String: encoded] as CFDictionary
        )
        if updateStatus == errSecItemNotFound {
            var addQuery = baseQuery
            addQuery[kSecValueData as String] = encoded
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw ProviderError.protocolError(
                    provider: .directAPI,
                    message: "Failed to save BYOK API key to Keychain (OSStatus \(addStatus))",
                    stderrTail: nil
                )
            }
        } else if updateStatus != errSecSuccess {
            throw ProviderError.protocolError(
                provider: .directAPI,
                message: "Failed to update BYOK API key in Keychain (OSStatus \(updateStatus))",
                stderrTail: nil
            )
        }
    }

    public func deleteAPIKey(for provider: DirectAPIProvider) async throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: provider.rawValue
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ProviderError.protocolError(
                provider: .directAPI,
                message: "Failed to delete BYOK API key from Keychain (OSStatus \(status))",
                stderrTail: nil
            )
        }
    }
}

// MARK: - Injectable HTTP Client (URLSession + Test Mock Transport)

public struct HTTPDataResponse: Sendable {
    public let statusCode: Int
    public let headers: [String: String]
    public let body: Data

    public init(statusCode: Int, headers: [String: String] = [:], body: Data) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
    }
}

public struct HTTPStreamResponse: Sendable {
    public let statusCode: Int
    public let headers: [String: String]
    public let lines: AsyncThrowingStream<String, Error>

    public init(
        statusCode: Int,
        headers: [String: String] = [:],
        lines: AsyncThrowingStream<String, Error>
    ) {
        self.statusCode = statusCode
        self.headers = headers
        self.lines = lines
    }
}

/// Injectable HTTP transport enabling 100% offline unit testing with custom mocks or `URLProtocol`.
public protocol DirectAPIHTTPClient: Sendable {
    func data(for request: URLRequest) async throws -> HTTPDataResponse
    func streamLines(for request: URLRequest) async throws -> HTTPStreamResponse
}

/// Native macOS 15 `URLSession` transport using `data(for:)` and `bytes(for:)` for SSE streaming.
public struct URLSessionHTTPClient: DirectAPIHTTPClient, Sendable {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func data(for request: URLRequest) async throws -> HTTPDataResponse {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderError.networkError(
                provider: .directAPI,
                statusCode: nil,
                message: "Non-HTTP response received"
            )
        }
        return HTTPDataResponse(
            statusCode: http.statusCode,
            headers: Self.normalizeHeaders(http),
            body: data
        )
    }

    public func streamLines(for request: URLRequest) async throws -> HTTPStreamResponse {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderError.networkError(
                provider: .directAPI,
                statusCode: nil,
                message: "Non-HTTP response received"
            )
        }
        let lineStream = AsyncThrowingStream<String, Error> { continuation in
            let task = Task {
                do {
                    for try await line in bytes.lines {
                        continuation.yield(line)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
        return HTTPStreamResponse(
            statusCode: http.statusCode,
            headers: Self.normalizeHeaders(http),
            lines: lineStream
        )
    }

    private static func normalizeHeaders(_ response: HTTPURLResponse) -> [String: String] {
        var normalized: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            normalized[String(describing: key).lowercased()] = String(describing: value)
        }
        return normalized
    }
}

// MARK: - DirectAPIAdapter

/// Co-equal BYOK HTTPS SSE adapter supporting Anthropic, OpenAI, and Gemini APIs.
/// Guarantees zero `tools` declared in every API payload, isolated Keychain/injected BYOK API keys,
/// native SSE streaming, and strict JSON structured generation with max 1 automatic repair retry.
public actor DirectAPIAdapter: LLMProviderAdapter {
    public struct Configuration: Sendable {
        public let apiProvider: DirectAPIProvider
        public let baseURL: URL
        public let defaultMaxOutputTokens: Int
        public let healthCheckTimeoutSeconds: TimeInterval

        public init(
            apiProvider: DirectAPIProvider = .anthropic,
            baseURL: URL? = nil,
            defaultMaxOutputTokens: Int = 4096,
            healthCheckTimeoutSeconds: TimeInterval = 5.0
        ) {
            self.apiProvider = apiProvider
            self.baseURL = baseURL ?? apiProvider.defaultBaseURL
            self.defaultMaxOutputTokens = defaultMaxOutputTokens
            self.healthCheckTimeoutSeconds = healthCheckTimeoutSeconds
        }
    }

    public nonisolated let kind: ProviderKind = .directAPI
    public nonisolated let capabilities: ProviderCapabilities

    private let configuration: Configuration
    private let httpClient: any DirectAPIHTTPClient
    private let apiKeyStore: any APIKeyStore
    private var activeTasks: [UUID: Task<Void, Never>] = [:]

    public init(
        configuration: Configuration = Configuration(),
        httpClient: any DirectAPIHTTPClient = URLSessionHTTPClient(),
        apiKeyStore: any APIKeyStore = KeychainAPIKeyStore()
    ) {
        self.configuration = configuration
        self.httpClient = httpClient
        self.apiKeyStore = apiKeyStore

        let models: [ProviderModelDescriptor]
        switch configuration.apiProvider {
        case .anthropic:
            models = [
                ProviderModelDescriptor(id: "claude-sonnet-4-5", displayName: "Claude Sonnet 4.5", tier: .fast, contextWindowTokens: 200_000),
                ProviderModelDescriptor(id: "claude-opus-4-5", displayName: "Claude Opus 4.5", tier: .deep, contextWindowTokens: 200_000)
            ]
        case .openAI:
            models = [
                ProviderModelDescriptor(id: "gpt-4.1-mini", displayName: "GPT-4.1 Mini", tier: .fast, contextWindowTokens: 1_047_576),
                ProviderModelDescriptor(id: "gpt-4.1", displayName: "GPT-4.1", tier: .deep, contextWindowTokens: 1_047_576)
            ]
        case .gemini:
            models = [
                ProviderModelDescriptor(id: "gemini-2.5-flash", displayName: "Gemini 2.5 Flash", tier: .fast, contextWindowTokens: 1_048_576),
                ProviderModelDescriptor(id: "gemini-2.5-pro", displayName: "Gemini 2.5 Pro", tier: .deep, contextWindowTokens: 1_048_576)
            ]
        }

        self.capabilities = ProviderCapabilities(
            supportsStreaming: true,
            supportsSessionResume: false,
            supportsNativeJSONSchema: configuration.apiProvider == .openAI || configuration.apiProvider == .gemini,
            supportsEffortControl: false,
            supportsModeBReadOnlyWorkspace: false,
            availableModels: models,
            defaultFastModelID: configuration.apiProvider.defaultFastModelID,
            defaultDeepModelID: configuration.apiProvider.defaultDeepModelID
        )
    }

    // MARK: - Health Check

    public func healthCheck() async -> ProviderHealth {
        let start = ContinuousClock.now
        let apiKey: String
        do {
            guard let stored = try await apiKeyStore.apiKey(for: configuration.apiProvider),
                  !stored.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else {
                return ProviderHealth(
                    provider: .directAPI,
                    status: .unauthenticated,
                    latencyMs: Self.elapsedMs(since: start),
                    diagnosticMessage: "No BYOK API key configured for \(configuration.apiProvider.rawValue)."
                )
            }
            apiKey = stored
        } catch {
            return ProviderHealth(
                provider: .directAPI,
                status: .unauthenticated,
                latencyMs: Self.elapsedMs(since: start),
                diagnosticMessage: error.localizedDescription
            )
        }

        do {
            let probeReq = buildHealthProbeRequest(apiKey: apiKey)
            let resp = try await httpClient.data(for: probeReq)
            let latency = Self.elapsedMs(since: start)

            if (200..<300).contains(resp.statusCode) {
                let parsedModels = parseModelsList(from: resp.body)
                return ProviderHealth(
                    provider: .directAPI,
                    status: .healthy,
                    loggedInAccount: "BYOK (\(configuration.apiProvider.rawValue))",
                    availableModels: parsedModels.isEmpty ? capabilities.availableModels.map(\.id) : parsedModels,
                    latencyMs: latency
                )
            }

            let err = classifyHTTPError(statusCode: resp.statusCode, headers: resp.headers, bodyData: resp.body)
            let status: ProviderHealthStatus = (resp.statusCode == 401) ? .unauthenticated : .degraded
            return ProviderHealth(
                provider: .directAPI,
                status: status,
                latencyMs: latency,
                diagnosticMessage: err.localizedDescription
            )
        } catch {
            return ProviderHealth(
                provider: .directAPI,
                status: .unavailable,
                latencyMs: Self.elapsedMs(since: start),
                diagnosticMessage: error.localizedDescription
            )
        }
    }

    public func warmUp(notebookID: ULID, trustMode: ExecutionTrustMode, modelID: String?) async throws {
        // Stateless HTTPS API requires no persistent subprocess warm worker.
        if case .readOnlyWorkspace = trustMode {
            throw ProviderError.unsupportedCapability(
                provider: .directAPI,
                capability: "DirectAPIAdapter operates exclusively in Mode A (zero tools)"
            )
        }
    }

    // MARK: - SSE Streaming Turn

    public nonisolated func streamTurn(_ request: TurnRequest) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                await self.executeStreamTurn(request, continuation: continuation)
            }
            Task {
                await self.registerTask(turnID: request.turnID, task: task)
            }
            continuation.onTermination = { _ in
                task.cancel()
                Task {
                    await self.cancel(turnID: request.turnID)
                }
            }
        }
    }

    private func registerTask(turnID: UUID, task: Task<Void, Never>) {
        activeTasks[turnID] = task
    }

    private func executeStreamTurn(
        _ request: TurnRequest,
        continuation: AsyncThrowingStream<LLMStreamEvent, Error>.Continuation
    ) async {
        defer { activeTasks.removeValue(forKey: request.turnID) }
        let start = ContinuousClock.now

        do {
            if case .readOnlyWorkspace = request.trustMode {
                throw ProviderError.unsupportedCapability(
                    provider: .directAPI,
                    capability: "DirectAPIAdapter operates exclusively in Mode A (zero tools)"
                )
            }

            let apiKey = try await requireAPIKey()
            let modelID = request.modelID ?? capabilities.defaultFastModelID ?? configuration.apiProvider.defaultFastModelID
            let urlRequest = try buildStreamingURLRequest(request: request, modelID: modelID, apiKey: apiKey)

            let streamResp = try await httpClient.streamLines(for: urlRequest)
            guard (200..<300).contains(streamResp.statusCode) else {
                var errorBody = ""
                for try await line in streamResp.lines {
                    if errorBody.count < 4096 {
                        errorBody += line + "\n"
                    }
                }
                throw classifyHTTPError(
                    statusCode: streamResp.statusCode,
                    headers: streamResp.headers,
                    bodyData: Data(errorBody.utf8)
                )
            }

            let sessionID = request.sessionID ?? "direct-\(request.turnID.uuidString)"
            continuation.yield(.sessionInitialized(sessionID: sessionID, model: modelID))

            var inputTokens = 0
            var outputTokens = 0
            var cacheReadTokens = 0
            var cacheWriteTokens = 0
            var sawUsage = false

            for try await rawLine in streamResp.lines {
                if Task.isCancelled {
                    throw ProviderError.cancelled(turnID: request.turnID)
                }
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                guard line.hasPrefix("data:") else { continue }
                let payloadStr = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if payloadStr.isEmpty || payloadStr == "[DONE]" {
                    continue
                }
                guard let payloadData = payloadStr.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any]
                else {
                    continue
                }

                switch configuration.apiProvider {
                case .anthropic:
                    handleAnthropicSSE(
                        json: json,
                        continuation: continuation,
                        inputTokens: &inputTokens,
                        outputTokens: &outputTokens,
                        cacheReadTokens: &cacheReadTokens,
                        cacheWriteTokens: &cacheWriteTokens,
                        sawUsage: &sawUsage
                    )

                case .openAI:
                    handleOpenAISSE(
                        json: json,
                        continuation: continuation,
                        inputTokens: &inputTokens,
                        outputTokens: &outputTokens,
                        cacheReadTokens: &cacheReadTokens,
                        sawUsage: &sawUsage
                    )

                case .gemini:
                    handleGeminiSSE(
                        json: json,
                        continuation: continuation,
                        inputTokens: &inputTokens,
                        outputTokens: &outputTokens,
                        cacheReadTokens: &cacheReadTokens,
                        sawUsage: &sawUsage
                    )
                }
            }

            let usage: TokenUsage? = sawUsage
                ? TokenUsage(
                    inputTokens: inputTokens,
                    outputTokens: outputTokens,
                    cacheReadTokens: cacheReadTokens,
                    cacheCreationTokens: cacheWriteTokens
                )
                : nil

            continuation.yield(.completed(sessionID: sessionID, usage: usage, durationMs: Self.elapsedMs(since: start)))
            continuation.finish()
        } catch is CancellationError {
            continuation.finish(throwing: ProviderError.cancelled(turnID: request.turnID))
        } catch {
            continuation.finish(throwing: error)
        }
    }

    // MARK: - Structured Generation (+ Max 1 Repair Retry, Zero Tools)

    public func generateStructured<T: Decodable & Sendable>(
        _ request: TurnRequest,
        as type: T.Type
    ) async throws -> (value: T, usage: TokenUsage?) {
        if case .readOnlyWorkspace = request.trustMode {
            throw ProviderError.unsupportedCapability(
                provider: .directAPI,
                capability: "DirectAPIAdapter operates exclusively in Mode A (zero tools)"
            )
        }

        let schemaName = String(describing: type)
        let compactSchema = try StructuredOutputHelper.validateAndCompactSchema(
            request.strictJSONSchema,
            provider: .directAPI,
            schemaName: schemaName
        )

        let apiKey = try await requireAPIKey()
        let modelID = request.modelID ?? capabilities.defaultFastModelID ?? configuration.apiProvider.defaultFastModelID

        // Attempt 1
        let attempt1 = try await executeStructuredCall(
            request: request,
            userPrompt: request.userPrompt,
            schemaName: schemaName,
            compactSchema: compactSchema,
            modelID: modelID,
            apiKey: apiKey
        )

        do {
            let decoded = try StructuredOutputHelper.decodeStructured(from: Data(attempt1.text.utf8), as: type)
            return (decoded, attempt1.usage)
        } catch let firstDecodeError {
            // Max 1 automatic repair retry.
            let repairPrompt = StructuredOutputHelper.buildRepairPrompt(
                originalUserPrompt: request.userPrompt,
                schemaString: compactSchema,
                invalidOutputSnippet: attempt1.text,
                decodingError: firstDecodeError
            )
            let attempt2 = try await executeStructuredCall(
                request: request,
                userPrompt: repairPrompt,
                schemaName: schemaName,
                compactSchema: compactSchema,
                modelID: modelID,
                apiKey: apiKey
            )

            do {
                let decoded = try StructuredOutputHelper.decodeStructured(from: Data(attempt2.text.utf8), as: type)
                let combinedUsage = StructuredOutputHelper.combineUsage(attempt1.usage, attempt2.usage)
                return (decoded, combinedUsage)
            } catch let secondDecodeError {
                throw ProviderError.schemaValidationFailed(
                    provider: .directAPI,
                    schemaName: schemaName,
                    underlyingError: StructuredOutputHelper.describeDecodingError(secondDecodeError),
                    rawOutputSnippet: String(attempt2.text.prefix(600))
                )
            }
        }
    }

    public func cancel(turnID: UUID) async {
        if let task = activeTasks.removeValue(forKey: turnID) {
            task.cancel()
        }
    }

    public func shutdown() async {
        let tasks = Array(activeTasks.values)
        activeTasks.removeAll()
        for task in tasks {
            task.cancel()
        }
    }

    // MARK: - Request Builders (Guaranteed Zero `tools` Payload)

    public func buildStreamingURLRequest(
        request: TurnRequest,
        modelID: String,
        apiKey: String
    ) throws -> URLRequest {
        switch configuration.apiProvider {
        case .anthropic:
            var urlReq = URLRequest(url: configuration.baseURL.appendingPathComponent("v1/messages"))
            urlReq.httpMethod = "POST"
            urlReq.timeoutInterval = request.timeoutSeconds
            urlReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            urlReq.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            urlReq.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            urlReq.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")

            var body: [String: Any] = [
                "model": modelID,
                "max_tokens": configuration.defaultMaxOutputTokens,
                "stream": true,
                "messages": [
                    ["role": "user", "content": request.userPrompt]
                ]
            ]
            if !request.systemPrompt.isEmpty {
                body["system"] = request.systemPrompt
            }
            urlReq.httpBody = try JSONSerialization.data(withJSONObject: body)
            return urlReq

        case .openAI:
            var urlReq = URLRequest(url: configuration.baseURL.appendingPathComponent("v1/chat/completions"))
            urlReq.httpMethod = "POST"
            urlReq.timeoutInterval = request.timeoutSeconds
            urlReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            urlReq.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            urlReq.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

            var messages: [[String: String]] = []
            if !request.systemPrompt.isEmpty {
                messages.append(["role": "system", "content": request.systemPrompt])
            }
            messages.append(["role": "user", "content": request.userPrompt])

            let body: [String: Any] = [
                "model": modelID,
                "stream": true,
                "stream_options": ["include_usage": true],
                "messages": messages
            ]
            urlReq.httpBody = try JSONSerialization.data(withJSONObject: body)
            return urlReq

        case .gemini:
            var components = URLComponents(
                url: configuration.baseURL.appendingPathComponent("v1beta/models/\(modelID):streamGenerateContent"),
                resolvingAgainstBaseURL: false
            )!
            components.queryItems = [URLQueryItem(name: "alt", value: "sse")]
            var urlReq = URLRequest(url: components.url!)
            urlReq.httpMethod = "POST"
            urlReq.timeoutInterval = request.timeoutSeconds
            urlReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            urlReq.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            urlReq.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")

            var body: [String: Any] = [
                "contents": [
                    [
                        "role": "user",
                        "parts": [["text": request.userPrompt]]
                    ]
                ],
                "generationConfig": [
                    "maxOutputTokens": configuration.defaultMaxOutputTokens
                ]
            ]
            if !request.systemPrompt.isEmpty {
                body["systemInstruction"] = [
                    "parts": [["text": request.systemPrompt]]
                ]
            }
            urlReq.httpBody = try JSONSerialization.data(withJSONObject: body)
            return urlReq
        }
    }

    private func executeStructuredCall(
        request: TurnRequest,
        userPrompt: String,
        schemaName: String,
        compactSchema: String,
        modelID: String,
        apiKey: String
    ) async throws -> (text: String, usage: TokenUsage?) {
        let urlReq = try buildStructuredURLRequest(
            request: request,
            userPrompt: userPrompt,
            schemaName: schemaName,
            compactSchema: compactSchema,
            modelID: modelID,
            apiKey: apiKey
        )

        let resp = try await httpClient.data(for: urlReq)
        guard (200..<300).contains(resp.statusCode) else {
            throw classifyHTTPError(statusCode: resp.statusCode, headers: resp.headers, bodyData: resp.body)
        }

        guard let json = try? JSONSerialization.jsonObject(with: resp.body) as? [String: Any] else {
            throw ProviderError.protocolError(
                provider: .directAPI,
                message: "Direct API structured response was not valid JSON",
                stderrTail: String(decoding: resp.body.prefix(400), as: UTF8.self)
            )
        }

        switch configuration.apiProvider {
        case .anthropic:
            let blocks = json["content"] as? [[String: Any]] ?? []
            let text = blocks.compactMap { b -> String? in
                guard (b["type"] as? String) == "text" else { return nil }
                return b["text"] as? String
            }.joined()
            let usageDict = json["usage"] as? [String: Any]
            let usage = usageDict.map {
                TokenUsage(
                    inputTokens: $0["input_tokens"] as? Int ?? 0,
                    outputTokens: $0["output_tokens"] as? Int ?? 0,
                    cacheReadTokens: $0["cache_read_input_tokens"] as? Int ?? 0,
                    cacheCreationTokens: $0["cache_creation_input_tokens"] as? Int ?? 0
                )
            }
            return (text, usage)

        case .openAI:
            let choices = json["choices"] as? [[String: Any]] ?? []
            let message = choices.first?["message"] as? [String: Any]
            let text = message?["content"] as? String ?? ""
            let usageDict = json["usage"] as? [String: Any]
            let usage = usageDict.map {
                TokenUsage(
                    inputTokens: $0["prompt_tokens"] as? Int ?? 0,
                    outputTokens: $0["completion_tokens"] as? Int ?? 0,
                    cacheReadTokens: (($0["prompt_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int) ?? 0
                )
            }
            return (text, usage)

        case .gemini:
            let candidates = json["candidates"] as? [[String: Any]] ?? []
            let parts = (candidates.first?["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
            let text = parts.compactMap { $0["text"] as? String }.joined()
            let usageDict = json["usageMetadata"] as? [String: Any]
            let usage = usageDict.map {
                TokenUsage(
                    inputTokens: $0["promptTokenCount"] as? Int ?? 0,
                    outputTokens: $0["candidatesTokenCount"] as? Int ?? 0,
                    cacheReadTokens: $0["cachedContentTokenCount"] as? Int ?? 0
                )
            }
            return (text, usage)
        }
    }

    private func buildStructuredURLRequest(
        request: TurnRequest,
        userPrompt: String,
        schemaName: String,
        compactSchema: String,
        modelID: String,
        apiKey: String
    ) throws -> URLRequest {
        switch configuration.apiProvider {
        case .anthropic:
            var urlReq = URLRequest(url: configuration.baseURL.appendingPathComponent("v1/messages"))
            urlReq.httpMethod = "POST"
            urlReq.timeoutInterval = request.timeoutSeconds
            urlReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            urlReq.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            urlReq.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")

            let framedPrompt = StructuredOutputHelper.buildStrictJSONInstructionPrompt(
                userPrompt: userPrompt,
                schemaString: compactSchema
            )
            var body: [String: Any] = [
                "model": modelID,
                "max_tokens": configuration.defaultMaxOutputTokens,
                "stream": false,
                "messages": [
                    ["role": "user", "content": framedPrompt]
                ]
            ]
            if !request.systemPrompt.isEmpty {
                body["system"] = request.systemPrompt
            }
            urlReq.httpBody = try JSONSerialization.data(withJSONObject: body)
            return urlReq

        case .openAI:
            var urlReq = URLRequest(url: configuration.baseURL.appendingPathComponent("v1/chat/completions"))
            urlReq.httpMethod = "POST"
            urlReq.timeoutInterval = request.timeoutSeconds
            urlReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            urlReq.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

            let schemaObj = try JSONSerialization.jsonObject(with: Data(compactSchema.utf8))
            var messages: [[String: String]] = []
            if !request.systemPrompt.isEmpty {
                messages.append(["role": "system", "content": request.systemPrompt])
            }
            messages.append(["role": "user", "content": userPrompt])

            let body: [String: Any] = [
                "model": modelID,
                "stream": false,
                "messages": messages,
                "response_format": [
                    "type": "json_schema",
                    "json_schema": [
                        "name": schemaName,
                        "strict": true,
                        "schema": schemaObj
                    ]
                ]
            ]
            urlReq.httpBody = try JSONSerialization.data(withJSONObject: body)
            return urlReq

        case .gemini:
            var urlReq = URLRequest(
                url: configuration.baseURL.appendingPathComponent("v1beta/models/\(modelID):generateContent")
            )
            urlReq.httpMethod = "POST"
            urlReq.timeoutInterval = request.timeoutSeconds
            urlReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            urlReq.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")

            let framedPrompt = StructuredOutputHelper.buildStrictJSONInstructionPrompt(
                userPrompt: userPrompt,
                schemaString: compactSchema
            )
            var body: [String: Any] = [
                "contents": [
                    [
                        "role": "user",
                        "parts": [["text": framedPrompt]]
                    ]
                ],
                "generationConfig": [
                    "maxOutputTokens": configuration.defaultMaxOutputTokens,
                    "responseMimeType": "application/json"
                ]
            ]
            if !request.systemPrompt.isEmpty {
                body["systemInstruction"] = [
                    "parts": [["text": request.systemPrompt]]
                ]
            }
            urlReq.httpBody = try JSONSerialization.data(withJSONObject: body)
            return urlReq
        }
    }

    private func buildHealthProbeRequest(apiKey: String) -> URLRequest {
        switch configuration.apiProvider {
        case .anthropic:
            var req = URLRequest(url: configuration.baseURL.appendingPathComponent("v1/models"))
            req.httpMethod = "GET"
            req.timeoutInterval = configuration.healthCheckTimeoutSeconds
            req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            return req

        case .openAI:
            var req = URLRequest(url: configuration.baseURL.appendingPathComponent("v1/models"))
            req.httpMethod = "GET"
            req.timeoutInterval = configuration.healthCheckTimeoutSeconds
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            return req

        case .gemini:
            var req = URLRequest(url: configuration.baseURL.appendingPathComponent("v1beta/models"))
            req.httpMethod = "GET"
            req.timeoutInterval = configuration.healthCheckTimeoutSeconds
            req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
            return req
        }
    }

    // MARK: - Provider SSE Parsers

    private func handleAnthropicSSE(
        json: [String: Any],
        continuation: AsyncThrowingStream<LLMStreamEvent, Error>.Continuation,
        inputTokens: inout Int,
        outputTokens: inout Int,
        cacheReadTokens: inout Int,
        cacheWriteTokens: inout Int,
        sawUsage: inout Bool
    ) {
        guard let eventType = json["type"] as? String else { return }
        switch eventType {
        case "message_start":
            if let message = json["message"] as? [String: Any],
               let usage = message["usage"] as? [String: Any]
            {
                sawUsage = true
                inputTokens = usage["input_tokens"] as? Int ?? inputTokens
                cacheReadTokens = usage["cache_read_input_tokens"] as? Int ?? cacheReadTokens
                cacheWriteTokens = usage["cache_creation_input_tokens"] as? Int ?? cacheWriteTokens
            }

        case "content_block_delta":
            if let delta = json["delta"] as? [String: Any],
               let deltaType = delta["type"] as? String
            {
                if deltaType == "text_delta", let text = delta["text"] as? String, !text.isEmpty {
                    continuation.yield(.textDelta(text))
                } else if deltaType == "thinking_delta", let thinking = delta["thinking"] as? String, !thinking.isEmpty {
                    continuation.yield(.thinkingDelta(thinking))
                }
            }

        case "message_delta":
            if let usage = json["usage"] as? [String: Any] {
                sawUsage = true
                outputTokens = usage["output_tokens"] as? Int ?? outputTokens
            }

        default:
            break
        }
    }

    private func handleOpenAISSE(
        json: [String: Any],
        continuation: AsyncThrowingStream<LLMStreamEvent, Error>.Continuation,
        inputTokens: inout Int,
        outputTokens: inout Int,
        cacheReadTokens: inout Int,
        sawUsage: inout Bool
    ) {
        if let choices = json["choices"] as? [[String: Any]],
           let delta = choices.first?["delta"] as? [String: Any]
        {
            if let content = delta["content"] as? String, !content.isEmpty {
                continuation.yield(.textDelta(content))
            }
            if let reasoning = delta["reasoning_content"] as? String, !reasoning.isEmpty {
                continuation.yield(.thinkingDelta(reasoning))
            }
        }
        if let usage = json["usage"] as? [String: Any] {
            sawUsage = true
            inputTokens = usage["prompt_tokens"] as? Int ?? inputTokens
            outputTokens = usage["completion_tokens"] as? Int ?? outputTokens
            if let details = usage["prompt_tokens_details"] as? [String: Any],
               let cached = details["cached_tokens"] as? Int
            {
                cacheReadTokens = cached
            }
        }
    }

    private func handleGeminiSSE(
        json: [String: Any],
        continuation: AsyncThrowingStream<LLMStreamEvent, Error>.Continuation,
        inputTokens: inout Int,
        outputTokens: inout Int,
        cacheReadTokens: inout Int,
        sawUsage: inout Bool
    ) {
        if let candidates = json["candidates"] as? [[String: Any]],
           let content = candidates.first?["content"] as? [String: Any],
           let parts = content["parts"] as? [[String: Any]]
        {
            for part in parts {
                if (part["thought"] as? Bool) == true, let text = part["text"] as? String, !text.isEmpty {
                    continuation.yield(.thinkingDelta(text))
                } else if let text = part["text"] as? String, !text.isEmpty {
                    continuation.yield(.textDelta(text))
                }
            }
        }
        if let usage = json["usageMetadata"] as? [String: Any] {
            sawUsage = true
            inputTokens = usage["promptTokenCount"] as? Int ?? inputTokens
            outputTokens = usage["candidatesTokenCount"] as? Int ?? outputTokens
            cacheReadTokens = usage["cachedContentTokenCount"] as? Int ?? cacheReadTokens
        }
    }

    // MARK: - Helpers

    private func requireAPIKey() async throws -> String {
        guard let key = try await apiKeyStore.apiKey(for: configuration.apiProvider)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty
        else {
            throw ProviderError.notAuthenticated(
                provider: .directAPI,
                guidance: "Add your \(configuration.apiProvider.rawValue) API key in Settings -> Direct API."
            )
        }
        return key
    }

    private func classifyHTTPError(
        statusCode: Int,
        headers: [String: String],
        bodyData: Data
    ) -> ProviderError {
        let bodySnippet = String(decoding: bodyData.prefix(800), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        switch statusCode {
        case 401:
            return .notAuthenticated(
                provider: .directAPI,
                guidance: "HTTP 401 from \(configuration.apiProvider.rawValue): \(bodySnippet)"
            )
        case 403:
            return .forbiddenOrPolicyRejected(
                provider: .directAPI,
                statusCode: 403,
                message: bodySnippet.isEmpty ? "Forbidden (HTTP 403)" : bodySnippet
            )
        case 429:
            let retryAfter = headers["retry-after"].flatMap(Int.init)
            return .rateLimited(
                provider: .directAPI,
                retryAfterSeconds: retryAfter,
                message: bodySnippet.isEmpty ? "Rate limited (HTTP 429)" : bodySnippet
            )
        default:
            return .networkError(
                provider: .directAPI,
                statusCode: statusCode,
                message: bodySnippet.isEmpty ? "HTTP \(statusCode) error" : bodySnippet
            )
        }
    }

    private func parseModelsList(from data: Data) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        if let list = json["data"] as? [[String: Any]] {
            return list.compactMap { $0["id"] as? String }
        }
        if let list = json["models"] as? [[String: Any]] {
            return list.compactMap { entry in
                guard let name = entry["name"] as? String else { return nil }
                return name.replacingOccurrences(of: "models/", with: "")
            }
        }
        return []
    }

    private static func elapsedMs(since start: ContinuousClock.Instant) -> Int {
        let d = ContinuousClock.now - start
        let ms = Double(d.components.seconds) * 1000.0 + Double(d.components.attoseconds) / 1e15
        return max(0, Int(ms.rounded()))
    }
}
