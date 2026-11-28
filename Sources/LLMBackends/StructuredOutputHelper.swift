import CoreModels
import Foundation

/// Shared structured JSON extraction, OpenAI-strict schema validation, and 1-shot repair helpers
/// used across `ClaudeCodeAdapter`, `AntigravityAdapter`, and `DirectAPIAdapter`.
public enum StructuredOutputHelper: Sendable {
    /// Validates and compacts a `TurnRequest.strictJSONSchema` payload into a single-line JSON string.
    public static func validateAndCompactSchema(
        _ schemaData: Data?,
        provider: ProviderKind,
        schemaName: String
    ) throws -> String {
        guard let schemaData, !schemaData.isEmpty else {
            throw ProviderError.schemaValidationFailed(
                provider: provider,
                schemaName: schemaName,
                underlyingError: "TurnRequest.strictJSONSchema is missing or empty",
                rawOutputSnippet: ""
            )
        }
        guard let jsonObj = try? JSONSerialization.jsonObject(with: schemaData, options: []),
              JSONSerialization.isValidJSONObject(jsonObj)
        else {
            throw ProviderError.schemaValidationFailed(
                provider: provider,
                schemaName: schemaName,
                underlyingError: "Provided strictJSONSchema is not valid JSON",
                rawOutputSnippet: String(decoding: schemaData.prefix(300), as: UTF8.self)
            )
        }

        let compactData = try JSONSerialization.data(withJSONObject: jsonObj, options: [.sortedKeys])
        return String(decoding: compactData, as: UTF8.self)
    }

    /// Extracts the JSON payload from raw model text (stripping optional Markdown ```json fences
    /// and leading/trailing prose around the outermost JSON object or array).
    public static func extractJSONData(from rawText: String) -> Data {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Direct valid JSON fast-path.
        if let direct = trimmed.data(using: .utf8),
           (try? JSONSerialization.jsonObject(with: direct, options: [])) != nil
        {
            return direct
        }

        // 2. Strip fenced ```json ... ``` blocks if present.
        if let fenced = extractFromCodeFence(trimmed),
           let fencedData = fenced.data(using: .utf8),
           (try? JSONSerialization.jsonObject(with: fencedData, options: [])) != nil
        {
            return fencedData
        }

        // 3. Extract outermost balanced `{ ... }` or `[ ... ]` slice.
        if let sliced = extractBalancedJSON(trimmed),
           let slicedData = sliced.data(using: .utf8)
        {
            return slicedData
        }

        return Data(trimmed.utf8)
    }

    /// Decodes `T` from either a structured JSON `Data` payload or raw text.
    public static func decodeStructured<T: Decodable>(
        from rawData: Data,
        as type: T.Type
    ) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode(T.self, from: rawData) {
            return decoded
        }
        let text = String(decoding: rawData, as: UTF8.self)
        let extracted = extractJSONData(from: text)
        return try decoder.decode(T.self, from: extracted)
    }

    /// Builds a deterministic 1-shot repair prompt feeding back the exact Swift `DecodingError`
    /// and the offending output snippet so the model emits valid strict JSON (PRD Section 4.3).
    public static func buildRepairPrompt(
        originalUserPrompt: String,
        schemaString: String,
        invalidOutputSnippet: String,
        decodingError: Error
    ) -> String {
        let clippedSnippet = String(invalidOutputSnippet.prefix(1500))
        return """
        Your previous response failed strict JSON validation.
        Validation error: \(describeDecodingError(decodingError))

        Previous invalid output:
        \(clippedSnippet)

        Return ONLY a single raw valid JSON object (no markdown fences, no commentary) that strictly conforms to this JSON Schema:
        \(schemaString)

        Original task:
        \(originalUserPrompt)
        """
    }

    /// Builds a prompt requesting strict JSON conforming to `schemaString` (used by ACP & Anthropic).
    public static func buildStrictJSONInstructionPrompt(
        userPrompt: String,
        schemaString: String
    ) -> String {
        """
        \(userPrompt)

        OUTPUT FORMAT REQUIREMENT:
        Output ONLY a single raw valid JSON object with no markdown code fences and no extra text.
        The JSON object MUST conform strictly to the following JSON Schema (all properties required, additionalProperties forbidden):
        \(schemaString)
        """
    }

    /// Combines token telemetry across initial + 1-shot repair turns.
    public static func combineUsage(_ first: TokenUsage?, _ second: TokenUsage?) -> TokenUsage? {
        switch (first, second) {
        case (nil, nil):
            return nil
        case (let a?, nil):
            return a
        case (nil, let b?):
            return b
        case (let a?, let b?):
            let combinedCost: Double?
            if let ca = a.estimatedCostUSD, let cb = b.estimatedCostUSD {
                combinedCost = ca + cb
            } else {
                combinedCost = a.estimatedCostUSD ?? b.estimatedCostUSD
            }
            return TokenUsage(
                inputTokens: a.inputTokens + b.inputTokens,
                outputTokens: a.outputTokens + b.outputTokens,
                cacheReadTokens: a.cacheReadTokens + b.cacheReadTokens,
                cacheCreationTokens: a.cacheCreationTokens + b.cacheCreationTokens,
                estimatedCostUSD: combinedCost
            )
        }
    }

    public static func describeDecodingError(_ error: Error) -> String {
        if let decoding = error as? DecodingError {
            switch decoding {
            case .keyNotFound(let key, let ctx):
                return "Missing required key '\(key.stringValue)' at \(formatPath(ctx.codingPath))"
            case .typeMismatch(let expected, let ctx):
                return "Type mismatch (expected \(expected)) at \(formatPath(ctx.codingPath)): \(ctx.debugDescription)"
            case .valueNotFound(let expected, let ctx):
                return "Null/missing value (expected \(expected)) at \(formatPath(ctx.codingPath))"
            case .dataCorrupted(let ctx):
                return "Malformed JSON at \(formatPath(ctx.codingPath)): \(ctx.debugDescription)"
            @unknown default:
                return decoding.localizedDescription
            }
        }
        return error.localizedDescription
    }

    private static func formatPath(_ path: [CodingKey]) -> String {
        guard !path.isEmpty else { return "$" }
        return "$." + path.map(\.stringValue).joined(separator: ".")
    }

    private static func extractFromCodeFence(_ text: String) -> String? {
        guard let fenceStart = text.range(of: "```") else { return nil }
        let afterOpening = text[fenceStart.upperBound...]
        guard let newline = afterOpening.firstIndex(of: "\n") else { return nil }
        let bodyStart = afterOpening.index(after: newline)
        let rest = afterOpening[bodyStart...]
        if let fenceEnd = rest.range(of: "```") {
            return String(rest[..<fenceEnd.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return String(rest).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractBalancedJSON(_ text: String) -> String? {
        guard let startIdx = text.firstIndex(where: { $0 == "{" || $0 == "[" }) else { return nil }
        let openChar = text[startIdx]
        let closeChar: Character = (openChar == "{") ? "}" : "]"

        var depth = 0
        var inString = false
        var escaped = false
        var idx = startIdx

        while idx < text.endIndex {
            let ch = text[idx]
            if inString {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
            } else {
                if ch == "\"" {
                    inString = true
                } else if ch == openChar {
                    depth += 1
                } else if ch == closeChar {
                    depth -= 1
                    if depth == 0 {
                        return String(text[startIdx...idx])
                    }
                }
            }
            idx = text.index(after: idx)
        }
        return nil
    }
}
