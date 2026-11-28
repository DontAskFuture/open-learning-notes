import CoreEngine
import CoreModels
import Foundation
import IngestionEngine
import LLMBackends
import StorageEngine
import StudyGraphEngine

// MARK: - Deterministic Offline Mock HTTP Transport

actor MockCoreHTTPTransport: HTTPTransport {
    struct RouteResponse: Sendable {
        let statusCode: Int
        let headers: [String: String]
        let body: Data
        let etag: String?

        init(
            statusCode: Int = 200,
            contentType: String = "text/markdown; charset=utf-8",
            etag: String? = nil,
            bodyString: String
        ) {
            var h: [String: String] = ["content-type": contentType]
            if let etag {
                h["etag"] = etag
            }
            self.statusCode = statusCode
            self.headers = h
            self.body = Data(bodyString.utf8)
            self.etag = etag
        }
    }

    private var routes: [String: RouteResponse] = [:]
    private(set) var recordedRequests: [HTTPRequest] = []

    func register(url: String, response: RouteResponse) {
        routes[url] = response
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        recordedRequests.append(request)

        let key = request.url.absoluteString
        if let route = routes[key] {
            if let expectedETag = route.etag,
               let clientETag = request.header("If-None-Match"),
               clientETag == expectedETag {
                return HTTPResponse(
                    url: request.url,
                    statusCode: 304,
                    headers: route.headers,
                    body: Data()
                )
            }
            return HTTPResponse(
                url: request.url,
                statusCode: route.statusCode,
                headers: route.headers,
                body: request.method == .head ? Data() : route.body
            )
        }

        // Default permissive robots.txt when not explicitly overridden
        if request.url.path == "/robots.txt" {
            return HTTPResponse(
                url: request.url,
                statusCode: 200,
                headers: ["content-type": "text/plain"],
                body: Data("User-agent: *\nAllow: /\n".utf8)
            )
        }

        return HTTPResponse(
            url: request.url,
            statusCode: 404,
            headers: ["content-type": "text/plain"],
            body: Data("Not Found".utf8)
        )
    }
}

// MARK: - Deterministic Offline Mock LLM Provider Adapter

actor MockCoreLLMAdapter: WarmWorkerInspectable {
    nonisolated let kind: ProviderKind
    nonisolated let capabilities: ProviderCapabilities

    var streamScript: [LLMStreamEvent] = []
    var streamError: Error?
    var structuredJSONBySchemaHint: [String: Data] = [:]
    var defaultStructuredJSON: Data?
    var structuredError: Error?

    private(set) var streamCallCount: Int = 0
    private(set) var structuredCallCount: Int = 0
    private(set) var lastStreamRequest: TurnRequest?
    private(set) var lastStructuredRequest: TurnRequest?
    private var warmWorkerCount: Int = 0
    private(set) var reapCount: Int = 0

    init(kind: ProviderKind = .claudeCode) {
        self.kind = kind
        self.capabilities = ProviderCapabilities(
            supportsStreaming: true,
            supportsSessionResume: true,
            supportsNativeJSONSchema: true,
            supportsEffortControl: true,
            supportsModeBReadOnlyWorkspace: false,
            availableModels: [
                ProviderModelDescriptor(id: "mock-sonnet", displayName: "Mock Sonnet", tier: .fast)
            ],
            defaultFastModelID: "mock-sonnet",
            defaultDeepModelID: "mock-opus"
        )
    }

    func setStreamScript(_ events: [LLMStreamEvent], error: Error? = nil) {
        self.streamScript = events
        self.streamError = error
    }

    func setStructuredResponse<T: Encodable>(_ value: T, schemaHint: String? = nil) throws {
        let data = try JSONEncoder().encode(value)
        if let schemaHint {
            structuredJSONBySchemaHint[schemaHint] = data
        } else {
            defaultStructuredJSON = data
        }
        structuredError = nil
    }

    func setStructuredError(_ error: Error?) {
        self.structuredError = error
    }

    func healthCheck() async -> ProviderHealth {
        ProviderHealth(
            provider: kind,
            status: .healthy,
            binaryPath: "/mock/bin/\(kind.rawValue)",
            cliVersion: "mock-1.0.0",
            loggedInAccount: "test-user@example.com",
            availableModels: ["mock-sonnet"],
            latencyMs: 1
        )
    }

    func warmUp(notebookID: ULID, trustMode: ExecutionTrustMode, modelID: String?) async throws {
        _ = (notebookID, trustMode, modelID)
        warmWorkerCount = 1
    }

    nonisolated func streamTurn(_ request: TurnRequest) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            Task {
                await self.executeMockStream(request: request, continuation: continuation)
            }
        }
    }

    private func executeMockStream(
        request: TurnRequest,
        continuation: AsyncThrowingStream<LLMStreamEvent, Error>.Continuation
    ) {
        streamCallCount += 1
        lastStreamRequest = request
        warmWorkerCount = max(warmWorkerCount, 1)

        if let streamError {
            continuation.finish(throwing: streamError)
            return
        }

        for event in streamScript {
            continuation.yield(event)
        }
        continuation.finish()
    }

    func generateStructured<T: Decodable & Sendable>(
        _ request: TurnRequest,
        as type: T.Type
    ) async throws -> (value: T, usage: TokenUsage?) {
        structuredCallCount += 1
        lastStructuredRequest = request
        warmWorkerCount = max(warmWorkerCount, 1)

        if let structuredError {
            throw structuredError
        }

        let matchedData: Data?
        if let schemaData = request.strictJSONSchema,
           let schemaStr = String(data: schemaData, encoding: .utf8),
           let pair = structuredJSONBySchemaHint.first(where: { schemaStr.contains($0.key) }) {
            matchedData = pair.value
        } else {
            matchedData = defaultStructuredJSON
        }

        guard let data = matchedData else {
            throw ProviderError.protocolError(
                provider: kind,
                message: "No mock structured response registered",
                stderrTail: nil
            )
        }

        let decoded = try JSONDecoder().decode(T.self, from: data)
        let usage = TokenUsage(inputTokens: 120, outputTokens: 85, cacheReadTokens: 0, cacheCreationTokens: 0)
        return (decoded, usage)
    }

    func cancel(turnID: UUID) async {
        _ = turnID
    }

    func shutdown() async {
        warmWorkerCount = 0
    }

    func activeWarmWorkerCount() async -> Int {
        warmWorkerCount
    }

    func totalWarmWorkerRSSBytes() async -> UInt64 {
        warmWorkerCount > 0 ? 64 * 1024 * 1024 : 0
    }

    func reapWarmWorkers() async {
        warmWorkerCount = 0
        reapCount += 1
    }

    func recycleStaleWarmWorkers(
        maxTurns: Int,
        maxIdleSeconds: TimeInterval,
        maxRSSBytes: UInt64
    ) async -> Int {
        _ = (maxTurns, maxIdleSeconds, maxRSSBytes)
        return 0
    }
}

// MARK: - Isolated Temp Vault Harness

struct TestEngineHarness {
    let vaultURL: URL
    let engine: OpenLearningCoreEngine
    let httpTransport: MockCoreHTTPTransport
    let llmAdapter: MockCoreLLMAdapter
    let apiKeyStore: InMemoryAPIKeyStore

    static func make(deviceID: String = "mac-test") throws -> TestEngineHarness {
        let vaultURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("oln-core-engine-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: vaultURL, withIntermediateDirectories: true)

        let vaultManager = MarkdownVaultManager(vaultRootURL: vaultURL, debounceMilliseconds: 50)
        try vaultManager.ensureVaultStructure()

        let knowledgeStore = try SQLiteKnowledgeStore(vaultRootURL: vaultURL)
        let embedder = LocalAppleEmbedder()
        let searchIndex = try SQLiteSearchIndex(
            vaultRootURL: vaultURL,
            embeddingModelID: LocalAppleEmbedder.defaultModelID,
            embeddingDimension: LocalAppleEmbedder.defaultDimension
        )

        let httpTransport = MockCoreHTTPTransport()
        let ingestionService = IngestionService(
            transport: httpTransport,
            minimumCrawlHostIntervalSeconds: 0.0,
            crawlSleepHandler: { _ in }
        )

        let llmAdapter = MockCoreLLMAdapter(kind: .claudeCode)
        let apiKeyStore = InMemoryAPIKeyStore()
        let promptCache = PromptCacheService(backingStore: knowledgeStore)
        let orchestrator = ProviderOrchestrator(
            adapters: [.claudeCode: llmAdapter],
            poolPolicy: WarmWorkerPoolPolicy(),
            promptCache: promptCache,
            enableMemoryPressureMonitor: false
        )

        let engine = OpenLearningCoreEngine(
            vaultURL: vaultURL,
            vaultManager: vaultManager,
            knowledgeStore: knowledgeStore,
            searchIndex: searchIndex,
            embedder: embedder,
            orchestrator: orchestrator,
            ingestionService: ingestionService,
            studyEngine: StudyEngine(),
            graphLayout: PedagogicalGraphLayout(),
            apiKeyStore: apiKeyStore,
            providerSelection: ProviderSelection(providerKind: .claudeCode, modelID: "mock-sonnet", effort: .low),
            deviceID: deviceID
        )

        return TestEngineHarness(
            vaultURL: vaultURL,
            engine: engine,
            httpTransport: httpTransport,
            llmAdapter: llmAdapter,
            apiKeyStore: apiKeyStore
        )
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: vaultURL)
    }
}
