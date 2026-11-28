import Foundation

// MARK: - Provider Taxonomy & Trust Modes (PRD Section 4.2)

/// Supported BYO coding CLI, BYOK Direct API, and local inference adapters.
public enum ProviderKind: String, Codable, Sendable, Hashable, CaseIterable {
    case claudeCode = "claude_code"
    case antigravity = "antigravity"
    case directAPI = "direct_api"
    case codex = "codex"
    case acpGeneric = "acp_generic"
    case localMLX = "local_mlx"
}

/// Runtime prompt-injection isolation tier enforced at the CLI/ACP host layer (Binding #2).
public enum ExecutionTrustMode: Codable, Sendable, Hashable {
    /// Mandatory v0.1 default: zero tools, empty `0555` cwd, deterministic `[C#]` chunk injection.
    case closedWorldNoTools
    /// V1.5 opt-in Deep Research: read-only file tools strictly confined to `readOnlyRoot`.
    case readOnlyWorkspace(readOnlyRoot: URL)
}

/// Reasoning effort tier passed to providers supporting effort controls.
public enum ReasoningEffort: String, Codable, Sendable, Hashable, CaseIterable {
    case low
    case medium
    case high
    case max
}

/// Fast vs. Deep model tiering category (PRD Section 4.4).
public enum ModelTier: String, Codable, Sendable, Hashable, CaseIterable {
    case fast
    case balanced
    case deep
}

// MARK: - Turn Request, Token Usage & Streaming Events

/// Unified request payload dispatched across `LLMProviderAdapter` implementations.
public struct TurnRequest: Codable, Sendable, Hashable {
    public let turnID: UUID
    public let notebookID: ULID
    public let sessionID: String?
    public let modelID: String?
    public let fallbackModelIDs: [String]
    public let effort: ReasoningEffort
    public let trustMode: ExecutionTrustMode
    public let systemPrompt: String
    /// Carries `<source_chunks>` `[C1]..[Cn]` delimiters alongside the user query.
    public let userPrompt: String
    /// Optional OpenAI-strict JSON Schema payload for structured generation.
    public let strictJSONSchema: Data?
    public let timeoutSeconds: TimeInterval

    public init(
        turnID: UUID = UUID(),
        notebookID: ULID,
        sessionID: String? = nil,
        modelID: String? = nil,
        fallbackModelIDs: [String] = [],
        effort: ReasoningEffort = .low,
        trustMode: ExecutionTrustMode = .closedWorldNoTools,
        systemPrompt: String,
        userPrompt: String,
        strictJSONSchema: Data? = nil,
        timeoutSeconds: TimeInterval = 120.0
    ) {
        self.turnID = turnID
        self.notebookID = notebookID
        self.sessionID = sessionID
        self.modelID = modelID
        self.fallbackModelIDs = fallbackModelIDs
        self.effort = effort
        self.trustMode = trustMode
        self.systemPrompt = systemPrompt
        self.userPrompt = userPrompt
        self.strictJSONSchema = strictJSONSchema
        self.timeoutSeconds = timeoutSeconds
    }
}

/// Token and cache telemetry reported by providers at turn completion.
public struct TokenUsage: Codable, Sendable, Hashable {
    public let inputTokens: Int
    public let outputTokens: Int
    public let cacheReadTokens: Int
    public let cacheCreationTokens: Int
    public let estimatedCostUSD: Double?

    public init(
        inputTokens: Int = 0,
        outputTokens: Int = 0,
        cacheReadTokens: Int = 0,
        cacheCreationTokens: Int = 0,
        estimatedCostUSD: Double? = nil
    ) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheReadTokens = cacheReadTokens
        self.cacheCreationTokens = cacheCreationTokens
        self.estimatedCostUSD = estimatedCostUSD
    }
}

/// Normalized streaming event emitted by every `LLMProviderAdapter`.
public enum LLMStreamEvent: Codable, Sendable, Hashable {
    case sessionInitialized(sessionID: String, model: String?)
    case thinkingDelta(String)
    case textDelta(String)
    case toolActivity(name: String, summary: String, allowed: Bool)
    case structuredOutput(Data)
    case warning(code: String, message: String)
    case completed(sessionID: String?, usage: TokenUsage?, durationMs: Int)
}

// MARK: - Provider Capabilities & Health

/// Model metadata surfaced by a provider adapter for Fast vs. Deep tiering.
public struct ProviderModelDescriptor: Identifiable, Codable, Sendable, Hashable {
    public let id: String
    public let displayName: String
    public let tier: ModelTier
    public let contextWindowTokens: Int?

    public init(
        id: String,
        displayName: String,
        tier: ModelTier = .fast,
        contextWindowTokens: Int? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.tier = tier
        self.contextWindowTokens = contextWindowTokens
    }
}

/// Static and runtime capabilities advertised by an `LLMProviderAdapter`.
public struct ProviderCapabilities: Codable, Sendable, Hashable {
    public let supportsStreaming: Bool
    public let supportsSessionResume: Bool
    public let supportsNativeJSONSchema: Bool
    public let supportsEffortControl: Bool
    public let supportsModeBReadOnlyWorkspace: Bool
    public let availableModels: [ProviderModelDescriptor]
    public let defaultFastModelID: String?
    public let defaultDeepModelID: String?

    public init(
        supportsStreaming: Bool = true,
        supportsSessionResume: Bool = false,
        supportsNativeJSONSchema: Bool = false,
        supportsEffortControl: Bool = false,
        supportsModeBReadOnlyWorkspace: Bool = false,
        availableModels: [ProviderModelDescriptor] = [],
        defaultFastModelID: String? = nil,
        defaultDeepModelID: String? = nil
    ) {
        self.supportsStreaming = supportsStreaming
        self.supportsSessionResume = supportsSessionResume
        self.supportsNativeJSONSchema = supportsNativeJSONSchema
        self.supportsEffortControl = supportsEffortControl
        self.supportsModeBReadOnlyWorkspace = supportsModeBReadOnlyWorkspace
        self.availableModels = availableModels
        self.defaultFastModelID = defaultFastModelID
        self.defaultDeepModelID = defaultDeepModelID
    }
}

/// Result status of a bounded `<= 5s` provider health check.
public enum ProviderHealthStatus: String, Codable, Sendable, Hashable, CaseIterable {
    case healthy
    case degraded
    case unauthenticated
    case unavailable
}

/// Snapshot returned by `LLMProviderAdapter.healthCheck()`.
public struct ProviderHealth: Codable, Sendable, Hashable {
    public let provider: ProviderKind
    public let status: ProviderHealthStatus
    public let binaryPath: String?
    public let cliVersion: String?
    public let loggedInAccount: String?
    public let availableModels: [String]
    public let latencyMs: Int
    public let diagnosticMessage: String?
    public let checkedAt: Date

    public init(
        provider: ProviderKind,
        status: ProviderHealthStatus,
        binaryPath: String? = nil,
        cliVersion: String? = nil,
        loggedInAccount: String? = nil,
        availableModels: [String] = [],
        latencyMs: Int = 0,
        diagnosticMessage: String? = nil,
        checkedAt: Date = Date()
    ) {
        self.provider = provider
        self.status = status
        self.binaryPath = binaryPath
        self.cliVersion = cliVersion
        self.loggedInAccount = loggedInAccount
        self.availableModels = availableModels
        self.latencyMs = latencyMs
        self.diagnosticMessage = diagnosticMessage
        self.checkedAt = checkedAt
    }
}

// MARK: - LLMRun & PromptCacheEntry (PRD Section 6.2)

/// Persisted LLM execution telemetry supporting V1.5 `seq`-resumable WebSocket replay.
public struct LLMRun: Identifiable, Codable, Sendable, Hashable {
    public let id: ULID
    public let notebookID: ULID
    public let providerKind: ProviderKind
    public var modelID: String
    public var status: LLMRunStatus
    public var lastSeq: Int
    public var usage: TokenUsage?
    public var promptSummary: String?
    public var errorMessage: String?
    public let startedAt: Date
    public var completedAt: Date?

    public init(
        id: ULID = .generate(),
        notebookID: ULID,
        providerKind: ProviderKind,
        modelID: String,
        status: LLMRunStatus = .queued,
        lastSeq: Int = 0,
        usage: TokenUsage? = nil,
        promptSummary: String? = nil,
        errorMessage: String? = nil,
        startedAt: Date = Date(),
        completedAt: Date? = nil
    ) {
        self.id = id
        self.notebookID = notebookID
        self.providerKind = providerKind
        self.modelID = modelID
        self.status = status
        self.lastSeq = lastSeq
        self.usage = usage
        self.promptSummary = promptSummary
        self.errorMessage = errorMessage
        self.startedAt = startedAt
        self.completedAt = completedAt
    }
}

/// Content-hash memoization entry preventing redundant billing/turns on unchanged sections (PRD Section 4.4).
public struct PromptCacheEntry: Codable, Sendable, Hashable {
    public let contentSHA256: String
    public let templateVersion: String
    public let schemaVersion: String
    public let providerKind: ProviderKind
    public let modelID: String
    public let resultJSON: Data
    public let createdAt: Date
    public var lastHitAt: Date

    public init(
        contentSHA256: String,
        templateVersion: String,
        schemaVersion: String,
        providerKind: ProviderKind,
        modelID: String,
        resultJSON: Data,
        createdAt: Date = Date(),
        lastHitAt: Date = Date()
    ) {
        self.contentSHA256 = contentSHA256
        self.templateVersion = templateVersion
        self.schemaVersion = schemaVersion
        self.providerKind = providerKind
        self.modelID = modelID
        self.resultJSON = resultJSON
        self.createdAt = createdAt
        self.lastHitAt = lastHitAt
    }
}

// MARK: - Unified LLM Provider Adapter Protocol (PRD Section 4.2)

/// Actor-isolated contract implemented by `ClaudeCodeAdapter`, `AntigravityAdapter`,
/// `DirectAPIAdapter`, and V1.5 `CodexAdapter` / `ACPGenericAdapter` / `LocalMLXAdapter`.
public protocol LLMProviderAdapter: Actor {
    var kind: ProviderKind { get }
    var capabilities: ProviderCapabilities { get }
    func healthCheck() async -> ProviderHealth
    func warmUp(notebookID: ULID, trustMode: ExecutionTrustMode, modelID: String?) async throws
    func streamTurn(_ request: TurnRequest) -> AsyncThrowingStream<LLMStreamEvent, Error>
    func generateStructured<T: Decodable & Sendable>(
        _ request: TurnRequest,
        as type: T.Type
    ) async throws -> (value: T, usage: TokenUsage?)
    func cancel(turnID: UUID) async
    func shutdown() async
}
