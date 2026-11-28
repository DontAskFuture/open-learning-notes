import Foundation

/// General domain validation and business-rule errors.
public enum DomainError: Error, Codable, Sendable, Hashable, LocalizedError {
    case invalidULID(String)
    case invalidInput(field: String, reason: String)
    case entityNotFound(entity: String, id: String)
    case duplicateEntity(entity: String, key: String)
    case securityPolicyViolation(reason: String)
    case strictSchemaComplianceError(schemaName: String, issues: [String])
    case invalidStateTransition(entity: String, from: String, to: String)

    public var errorDescription: String? {
        switch self {
        case .invalidULID(let raw):
            return "Invalid ULID string: \(raw)"
        case .invalidInput(let field, let reason):
            return "Invalid input for '\(field)': \(reason)"
        case .entityNotFound(let entity, let id):
            return "\(entity) not found: \(id)"
        case .duplicateEntity(let entity, let key):
            return "Duplicate \(entity) for key: \(key)"
        case .securityPolicyViolation(let reason):
            return "Security policy violation: \(reason)"
        case .strictSchemaComplianceError(let schemaName, let issues):
            return "OpenAI-strict schema '\(schemaName)' validation failed: \(issues.joined(separator: "; "))"
        case .invalidStateTransition(let entity, let from, let to):
            return "Invalid state transition for \(entity): \(from) -> \(to)"
        }
    }
}

/// Typed error surface emitted by `LLMProviderAdapter` implementations and `CLIProcessRunner`.
public enum ProviderError: Error, Codable, Sendable, Hashable, LocalizedError {
    case binaryNotFound(provider: ProviderKind, searchedPaths: [String])
    case notAuthenticated(provider: ProviderKind, guidance: String)
    case rateLimited(provider: ProviderKind, retryAfterSeconds: Int?, message: String)
    case quotaExhausted(provider: ProviderKind, windowDescription: String?, message: String)
    case forbiddenOrPolicyRejected(provider: ProviderKind, statusCode: Int?, message: String)
    case processKilled(provider: ProviderKind, signal: Int32, stderrTail: String)
    case timeout(provider: ProviderKind, timeoutSeconds: TimeInterval)
    case cancelled(turnID: UUID)
    case toolCallBlocked(provider: ProviderKind, toolName: String, trustMode: String)
    case schemaValidationFailed(
        provider: ProviderKind,
        schemaName: String,
        underlyingError: String,
        rawOutputSnippet: String
    )
    case protocolError(provider: ProviderKind, message: String, stderrTail: String?)
    case networkError(provider: ProviderKind, statusCode: Int?, message: String)
    case unsupportedCapability(provider: ProviderKind, capability: String)

    public var errorDescription: String? {
        switch self {
        case .binaryNotFound(let provider, let paths):
            return "\(provider.rawValue) CLI binary not found (searched: \(paths.joined(separator: ", ")))"
        case .notAuthenticated(let provider, let guidance):
            return "\(provider.rawValue) is not authenticated: \(guidance)"
        case .rateLimited(let provider, let retry, let message):
            let suffix = retry.map { " (retry after \($0)s)" } ?? ""
            return "\(provider.rawValue) rate limited\(suffix): \(message)"
        case .quotaExhausted(let provider, let window, let message):
            let suffix = window.map { " [\($0)]" } ?? ""
            return "\(provider.rawValue) quota exhausted\(suffix): \(message)"
        case .forbiddenOrPolicyRejected(let provider, let status, let message):
            let code = status.map { " HTTP \($0)" } ?? ""
            return "\(provider.rawValue) rejected request\(code): \(message)"
        case .processKilled(let provider, let signal, let stderrTail):
            return "\(provider.rawValue) process terminated by signal \(signal): \(stderrTail)"
        case .timeout(let provider, let timeoutSeconds):
            return "\(provider.rawValue) timed out after \(Int(timeoutSeconds))s"
        case .cancelled(let turnID):
            return "LLM turn \(turnID.uuidString) was cancelled"
        case .toolCallBlocked(let provider, let toolName, let trustMode):
            return "Blocked unauthorized tool call '\(toolName)' from \(provider.rawValue) under trust mode '\(trustMode)'"
        case .schemaValidationFailed(let provider, let schemaName, let underlyingError, _):
            return "\(provider.rawValue) structured output failed '\(schemaName)' validation: \(underlyingError)"
        case .protocolError(let provider, let message, _):
            return "\(provider.rawValue) protocol error: \(message)"
        case .networkError(let provider, let status, let message):
            let code = status.map { " (HTTP \($0))" } ?? ""
            return "\(provider.rawValue) network error\(code): \(message)"
        case .unsupportedCapability(let provider, let capability):
            return "\(provider.rawValue) does not support capability: \(capability)"
        }
    }
}

/// Typed storage errors for canonical `state/knowledge.sqlite`, `.cache/search-index.sqlite`, and Markdown vault IO.
public enum StorageError: Error, Codable, Sendable, Hashable, LocalizedError {
    case databaseOpenFailed(path: String, code: Int32, message: String)
    case migrationFailed(version: Int, message: String)
    case queryFailed(operation: String, code: Int32, message: String)
    case notFound(entity: String, id: String)
    case constraintViolation(message: String)
    case corruptedData(message: String)
    case vaultIOError(path: String, message: String)
    case vectorDimensionMismatch(expected: Int, actual: Int)

    public var errorDescription: String? {
        switch self {
        case .databaseOpenFailed(let path, let code, let message):
            return "Failed to open SQLite database at \(path) (code \(code)): \(message)"
        case .migrationFailed(let version, let message):
            return "Database migration v\(version) failed: \(message)"
        case .queryFailed(let operation, let code, let message):
            return "SQLite query '\(operation)' failed (code \(code)): \(message)"
        case .notFound(let entity, let id):
            return "\(entity) not found in store: \(id)"
        case .constraintViolation(let message):
            return "Storage constraint violation: \(message)"
        case .corruptedData(let message):
            return "Corrupted stored payload: \(message)"
        case .vaultIOError(let path, let message):
            return "Vault file IO error at \(path): \(message)"
        case .vectorDimensionMismatch(let expected, let actual):
            return "Embedding vector dimension mismatch: expected \(expected), got \(actual)"
        }
    }
}

/// Typed errors for ingestion, conditional Ping checks, and bounded crawling.
public enum IngestionError: Error, Codable, Sendable, Hashable, LocalizedError {
    case invalidURL(String)
    case robotsDisallowed(url: String)
    case antiBotDetected(url: String, statusCode: Int?, reason: String)
    case budgetExceeded(reason: String)
    case responseTooLarge(bytes: Int, limitBytes: Int)
    case extractionFailed(url: String, reason: String)
    case pdfExtractionFailed(path: String, reason: String)
    case httpError(url: String, statusCode: Int)
    case networkError(url: String, message: String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let raw):
            return "Invalid URL: \(raw)"
        case .robotsDisallowed(let url):
            return "Crawling disallowed by robots.txt for \(url)"
        case .antiBotDetected(let url, let status, let reason):
            let code = status.map { " (HTTP \($0))" } ?? ""
            return "Anti-bot / CAPTCHA gate detected\(code) for \(url): \(reason)"
        case .budgetExceeded(let reason):
            return "Crawl budget exceeded: \(reason)"
        case .responseTooLarge(let bytes, let limit):
            return "Response size \(bytes) bytes exceeds cap of \(limit) bytes"
        case .extractionFailed(let url, let reason):
            return "Content extraction failed for \(url): \(reason)"
        case .pdfExtractionFailed(let path, let reason):
            return "PDF extraction failed for \(path): \(reason)"
        case .httpError(let url, let statusCode):
            return "HTTP \(statusCode) fetching \(url)"
        case .networkError(let url, let message):
            return "Network error fetching \(url): \(message)"
        }
    }
}
