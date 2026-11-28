import Accelerate
import CoreModels
import Foundation

// MARK: - Matuschak 5-Criteria Prompt Quality Linter (PRD FR-4.1)

/// Evaluates flashcard prompts against Andy Matuschak's 5 spaced-repetition criteria
/// (Focused, Atomic, Tractable, Effortful, Consistent/Non-Giveaway Clozes).
public struct MatuschakQualityLinter: Sendable, Hashable {
    public static let defaultMaxAnswerLength: Int = 300
    public static let defaultMaxListItems: Int = 3

    private static let trivialClozeTokens: Set<String> = [
        "a", "an", "the", "is", "are", "was", "were", "be", "to", "of", "in",
        "on", "at", "by", "for", "and", "or", "but", "it", "yes", "no", "true", "false"
    ]

    public let maxAnswerLength: Int
    public let maxListItems: Int

    public init(
        maxAnswerLength: Int = MatuschakQualityLinter.defaultMaxAnswerLength,
        maxListItems: Int = MatuschakQualityLinter.defaultMaxListItems
    ) {
        self.maxAnswerLength = max(50, maxAnswerLength)
        self.maxListItems = max(2, maxListItems)
    }

    /// Runs all 5 Matuschak prompt quality checks and returns `(score: 0.0...1.0, issues)`.
    public func lint(
        promptMarkdown: String,
        answerMarkdown: String,
        itemType: StudyItemType
    ) -> (score: Double, issues: [QualityLintIssue]) {
        let prompt = promptMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
        let answer = answerMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
        let promptLower = prompt.lowercased()
        let answerLower = answer.lowercased()

        var issues: [QualityLintIssue] = []

        // 1. Focused: Flag vague open-ended prompts ("describe/explain everything about X", etc.)
        if let vagueIssue = checkVaguePrompt(prompt: prompt, promptLower: promptLower) {
            issues.append(vagueIssue)
        }

        // 2. Atomic: Flag >3-item list dumps
        if let listIssue = checkListDump(promptLower: promptLower, answer: answer) {
            issues.append(listIssue)
        }

        // 3. Tractable: Flag overly long answers (>300 chars)
        if answer.count > maxAnswerLength {
            let severity = answer.count > 500 ? "error" : "warning"
            issues.append(
                QualityLintIssue(
                    code: "answer_too_long",
                    severity: severity,
                    message: "Answer is \(answer.count) characters (limit \(maxAnswerLength)). Distill to one concise atomic claim or split into multiple cards."
                )
            )
        }

        // 4. Effortful: Flag trivial yes/no binary prompts
        if itemType != .flashcardCloze,
           let yesNoIssue = checkYesNoTrivial(promptLower: promptLower, answerLower: answerLower, answerLength: answer.count) {
            issues.append(yesNoIssue)
        }

        // 5. Consistent & Non-Giveaway Clozes
        if itemType == .flashcardCloze || prompt.contains("{{c") {
            issues.append(contentsOf: checkClozeQuality(prompt: prompt, answer: answer))
        }

        // Compute deterministic score in 0.0...1.0
        var penalty = 0.0
        for issue in issues {
            penalty += (issue.severity == "error") ? 0.30 : 0.15
        }
        let score = max(0.0, min(1.0, 1.0 - penalty))
        return (score, issues)
    }

    // MARK: Private Linter Rules

    private func checkVaguePrompt(prompt: String, promptLower: String) -> QualityLintIssue? {
        if prompt.count < 12 {
            return QualityLintIssue(
                code: "vague_prompt",
                severity: "error",
                message: "Prompt is too brief (\(prompt.count) chars) to specify an unambiguous retrieval target."
            )
        }

        let strongVaguePhrases = [
            "everything about",
            "all about",
            "tell me about",
            "what do you know about",
            "give an overview of",
            "overview of",
            "discuss everything"
        ]
        for phrase in strongVaguePhrases where promptLower.contains(phrase) {
            return QualityLintIssue(
                code: "vague_prompt",
                severity: "error",
                message: "Vague open-ended prompt ('\(phrase)'). Narrow to one specific mechanism, invariant, or contrast."
            )
        }

        let openEndedPrefixes = [
            "describe ",
            "explain ",
            "summarize ",
            "discuss ",
            "talk about ",
            "write about "
        ]
        let specificAnchors = [
            "why ", "how does ", "what happens when ", "what is the difference",
            "compare ", "contrast ", "in what order", "when does ", "which ",
            "specifically", "guarantee", "invariant", "trade-off", "tradeoff",
            "prevent", "cause", "return"
        ]
        if openEndedPrefixes.contains(where: { promptLower.hasPrefix($0) }) {
            let hasSpecificConstraint = specificAnchors.contains(where: { promptLower.contains($0) })
            if !hasSpecificConstraint {
                return QualityLintIssue(
                    code: "vague_prompt",
                    severity: "warning",
                    message: "Prompt begins with a broad open-ended verb without a concrete constraint. Ask about a specific mechanism, precondition, or failure mode."
                )
            }
        }

        return nil
    }

    private func checkListDump(promptLower: String, answer: String) -> QualityLintIssue? {
        let lines = answer
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        // Count Markdown bullet lines (`- `, `* `, `+ `) or numbered list lines (`1. `, `2) `)
        var listLineCount = 0
        for line in lines {
            if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ") {
                listLineCount += 1
            } else if matchesNumberedListPrefix(line) {
                listLineCount += 1
            }
        }

        if listLineCount > maxListItems {
            return QualityLintIssue(
                code: "list_dump",
                severity: "error",
                message: "Answer contains a \(listLineCount)-item list (max \(maxListItems)). Split list dumps into atomic cards or individual cloze deletions."
            )
        }

        // Check comma/semicolon-separated enumeration dumps (e.g., "List all 6 states: A, B, C, D, E, F")
        let semicolonParts = answer
            .split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if semicolonParts.count > maxListItems {
            return QualityLintIssue(
                code: "list_dump",
                severity: "error",
                message: "Answer enumerates \(semicolonParts.count) semicolon-separated items (max \(maxListItems)). Decompose into separate atomic prompts."
            )
        }

        let commaParts = answer
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let asksForList =
            promptLower.contains("list ") ||
            promptLower.contains("enumerate") ||
            promptLower.contains("name all") ||
            promptLower.contains("what are the ")
        if commaParts.count > maxListItems && (asksForList || commaParts.allSatisfy { $0.count <= 45 }) {
            return QualityLintIssue(
                code: "list_dump",
                severity: "error",
                message: "Answer lists \(commaParts.count) items (max \(maxListItems)). Split into focused single-concept cards to avoid rote enumeration."
            )
        }

        return nil
    }

    private func checkYesNoTrivial(
        promptLower: String,
        answerLower: String,
        answerLength: Int
    ) -> QualityLintIssue? {
        let strippedAnswer = answerLower.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
        let exactBinaryAnswers: Set<String> = ["yes", "no", "true", "false"]
        if exactBinaryAnswers.contains(strippedAnswer) {
            return QualityLintIssue(
                code: "yes_no_trivial",
                severity: "error",
                message: "Trivial binary Yes/No answer ('\(strippedAnswer)'). Rephrase to test the underlying mechanism ('Why...' or 'What happens when...')."
            )
        }

        let yesNoStarters = [
            "is ", "are ", "does ", "do ", "can ", "will ", "should ",
            "did ", "was ", "were ", "has ", "have ", "true or false"
        ]
        let startsWithYesNo = yesNoStarters.contains(where: { promptLower.hasPrefix($0) })
        let answerStartsBinary =
            answerLower.hasPrefix("yes,") ||
            answerLower.hasPrefix("yes.") ||
            answerLower.hasPrefix("yes ") ||
            answerLower.hasPrefix("no,") ||
            answerLower.hasPrefix("no.") ||
            answerLower.hasPrefix("no ") ||
            answerLower.hasPrefix("true") ||
            answerLower.hasPrefix("false")

        if startsWithYesNo && answerStartsBinary {
            let hasCausalExplanation =
                answerLength >= 45 &&
                (answerLower.contains("because") || answerLower.contains("since ") || answerLower.contains("so that"))
            if !hasCausalExplanation {
                return QualityLintIssue(
                    code: "yes_no_trivial",
                    severity: "warning",
                    message: "Binary Yes/No prompt invites 50/50 guessing. Reframe as an effortful 'Why/How' or consequence prompt."
                )
            }
        }

        return nil
    }

    private func checkClozeQuality(prompt: String, answer: String) -> [QualityLintIssue] {
        var issues: [QualityLintIssue] = []

        let clozes = extractClozes(from: prompt)
        if clozes.isEmpty {
            // Check simple `[...]` blank fallback
            if !prompt.contains("[...]") && !prompt.contains("___") {
                issues.append(
                    QualityLintIssue(
                        code: "malformed_cloze",
                        severity: "error",
                        message: "Cloze card is missing a `{{c1::...}}` deletion marker."
                    )
                )
            }
            return issues
        }

        if clozes.count > maxListItems {
            issues.append(
                QualityLintIssue(
                    code: "list_dump",
                    severity: "warning",
                    message: "Cloze card hides \(clozes.count) separate deletions (max \(maxListItems)). Split into sibling cloze cards."
                )
            )
        }

        let outerTextLower = stripClozeMarkup(prompt).lowercased()
        let outerTokens = Set(outerTextLower.split { !($0.isLetter || $0.isNumber || $0 == "_") }.map(String.init))

        for cloze in clozes {
            let target = cloze.target.trimmingCharacters(in: .whitespacesAndNewlines)
            let targetLower = target.lowercased()

            // 1. Trivial / stopword / <= 2 char cloze
            if targetLower.count <= 2 || Self.trivialClozeTokens.contains(targetLower) {
                issues.append(
                    QualityLintIssue(
                        code: "giveaway_cloze",
                        severity: "error",
                        message: "Giveaway cloze hides a trivial/stopword token ('\(target)'). Cloze the core technical concept or mechanism instead."
                    )
                )
                continue
            }

            // 2. Hint leaks the answer verbatim
            if let hint = cloze.hint?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !hint.isEmpty,
               (hint == targetLower || hint.contains(targetLower)) {
                issues.append(
                    QualityLintIssue(
                        code: "giveaway_cloze",
                        severity: "error",
                        message: "Cloze hint '\(hint)' leaks the hidden answer '\(target)'."
                    )
                )
                continue
            }

            // 3. Target answer appears verbatim elsewhere in the prompt stem
            if targetLower.count >= 4 && (outerTokens.contains(targetLower) || outerTextLower.contains(targetLower)) {
                issues.append(
                    QualityLintIssue(
                        code: "giveaway_cloze",
                        severity: "error",
                        message: "Giveaway cloze: target '\(target)' is leaked verbatim elsewhere in the prompt stem."
                    )
                )
                continue
            }

            // 4. Negation-only giveaway (`is {{c1::not}} safe`)
            if targetLower == "not" || targetLower == "never" || targetLower == "always" {
                issues.append(
                    QualityLintIssue(
                        code: "giveaway_cloze",
                        severity: "warning",
                        message: "Cloze hides only a polarity modifier ('\(target)'), inviting a 50/50 guess. Cloze the substantive mechanism."
                    )
                )
            }
        }

        // Also catch answer leaked inside non-cloze `[...]` prompt if applicable
        if !answer.isEmpty && prompt.contains("[...]") {
            let trimmedAnswerLower = answer.lowercased()
            if trimmedAnswerLower.count >= 4 && prompt.lowercased().contains(trimmedAnswerLower) {
                issues.append(
                    QualityLintIssue(
                        code: "giveaway_cloze",
                        severity: "error",
                        message: "Giveaway cloze: answer '\(answer)' appears verbatim inside the prompt text."
                    )
                )
            }
        }

        return issues
    }

    private struct ClozeDeletion {
        let target: String
        let hint: String?
    }

    private func extractClozes(from prompt: String) -> [ClozeDeletion] {
        var results: [ClozeDeletion] = []
        var searchStart = prompt.startIndex

        while let openRange = prompt.range(of: "{{c", range: searchStart..<prompt.endIndex),
              let firstSep = prompt.range(of: "::", range: openRange.upperBound..<prompt.endIndex),
              let closeRange = prompt.range(of: "}}", range: firstSep.upperBound..<prompt.endIndex) {
            let inner = String(prompt[firstSep.upperBound..<closeRange.lowerBound])
            let parts = inner.components(separatedBy: "::")
            let target = parts.first ?? ""
            let hint = parts.count > 1 ? parts[1] : nil
            results.append(ClozeDeletion(target: target, hint: hint))
            searchStart = closeRange.upperBound
        }

        return results
    }

    private func stripClozeMarkup(_ prompt: String) -> String {
        var output = ""
        var cursor = prompt.startIndex
        while let openRange = prompt.range(of: "{{c", range: cursor..<prompt.endIndex),
              let closeRange = prompt.range(of: "}}", range: openRange.upperBound..<prompt.endIndex) {
            output.append(contentsOf: prompt[cursor..<openRange.lowerBound])
            output.append(" ")
            cursor = closeRange.upperBound
        }
        output.append(contentsOf: prompt[cursor..<prompt.endIndex])
        return output
    }

    private func matchesNumberedListPrefix(_ line: String) -> Bool {
        var idx = line.startIndex
        var digitCount = 0
        while idx < line.endIndex, line[idx].isNumber {
            digitCount += 1
            idx = line.index(after: idx)
        }
        guard digitCount > 0, idx < line.endIndex else { return false }
        let sep = line[idx]
        guard sep == "." || sep == ")" else { return false }
        let afterSep = line.index(after: idx)
        return afterSep < line.endIndex && line[afterSep] == " "
    }
}

// MARK: - Accelerate / vDSP Semantic Card Deduper (PRD FR-4.1)

/// Result describing a duplicate match against an existing active flashcard (`cosine >= 0.88`).
public struct SemanticDuplicateMatch: Codable, Sendable, Hashable {
    public let matchedStudyItemID: ULID
    public let similarity: Float

    public init(matchedStudyItemID: ULID, similarity: Float) {
        self.matchedStudyItemID = matchedStudyItemID
        self.similarity = similarity
    }
}

/// ARM64 NEON/AMX SIMD cosine similarity card deduplicator powered by `Accelerate` (`vDSP`).
public struct SemanticCardDeduper: Sendable, Hashable {
    public static let defaultDuplicateThreshold: Float = 0.88

    public let duplicateThreshold: Float

    public init(duplicateThreshold: Float = SemanticCardDeduper.defaultDuplicateThreshold) {
        self.duplicateThreshold = min(max(duplicateThreshold, 0.0), 1.0)
    }

    /// L2-normalizes a vector using `vDSP_svesq` and `vDSP_vsdiv`.
    public func normalize(_ vector: [Float]) -> [Float] {
        guard !vector.isEmpty else { return [] }
        var sumSq: Float = 0.0
        vDSP_svesq(vector, 1, &sumSq, vDSP_Length(vector.count))
        let norm = sqrt(sumSq)
        guard norm > Float.ulpOfOne, norm.isFinite else {
            return [Float](repeating: 0.0, count: vector.count)
        }
        var divisor = norm
        var normalized = [Float](repeating: 0.0, count: vector.count)
        vDSP_vsdiv(vector, 1, &divisor, &normalized, 1, vDSP_Length(vector.count))
        return normalized
    }

    /// Computes exact SIMD cosine similarity in `-1.0...1.0` via `vDSP_dotpr` and `vDSP_svesq`.
    public func cosineSimilarity(_ lhs: [Float], _ rhs: [Float]) -> Float {
        guard !lhs.isEmpty, lhs.count == rhs.count else { return 0.0 }
        let count = vDSP_Length(lhs.count)

        var dot: Float = 0.0
        var sumSqA: Float = 0.0
        var sumSqB: Float = 0.0

        vDSP_dotpr(lhs, 1, rhs, 1, &dot, count)
        vDSP_svesq(lhs, 1, &sumSqA, count)
        vDSP_svesq(rhs, 1, &sumSqB, count)

        let denom = sqrt(sumSqA) * sqrt(sumSqB)
        guard denom > Float.ulpOfOne, denom.isFinite else { return 0.0 }
        return max(-1.0, min(1.0, dot / denom))
    }

    /// Finds the highest-similarity active card whose cosine similarity meets or exceeds `threshold` (default `0.88`).
    public func findDuplicate(
        candidateEmbedding: [Float],
        against activeCards: [(id: ULID, embedding: [Float])],
        threshold: Float? = nil
    ) -> SemanticDuplicateMatch? {
        guard !candidateEmbedding.isEmpty, !activeCards.isEmpty else { return nil }
        let cutoff = threshold ?? duplicateThreshold
        let normalizedCandidate = normalize(candidateEmbedding)
        let dim = vDSP_Length(normalizedCandidate.count)

        var bestMatch: SemanticDuplicateMatch?

        for active in activeCards {
            guard active.embedding.count == normalizedCandidate.count else { continue }
            let normalizedActive = normalize(active.embedding)
            var sim: Float = 0.0
            vDSP_dotpr(normalizedCandidate, 1, normalizedActive, 1, &sim, dim)
            sim = max(-1.0, min(1.0, sim))
            if sim >= cutoff {
                if bestMatch == nil || sim > bestMatch!.similarity {
                    bestMatch = SemanticDuplicateMatch(matchedStudyItemID: active.id, similarity: sim)
                }
            }
        }

        return bestMatch
    }

    /// Batch-deduplicates candidate cards against both existing active cards and earlier non-duplicate candidates.
    public func findDuplicates(
        candidates: [(id: ULID, embedding: [Float])],
        against activeCards: [(id: ULID, embedding: [Float])],
        threshold: Float? = nil
    ) -> [ULID: SemanticDuplicateMatch] {
        let cutoff = threshold ?? duplicateThreshold
        var normalizedPool: [(id: ULID, vector: [Float])] = activeCards.compactMap { card in
            guard !card.embedding.isEmpty else { return nil }
            return (card.id, normalize(card.embedding))
        }

        var duplicates: [ULID: SemanticDuplicateMatch] = [:]

        for candidate in candidates {
            guard !candidate.embedding.isEmpty else { continue }
            let normCand = normalize(candidate.embedding)
            let dim = vDSP_Length(normCand.count)

            var bestMatch: SemanticDuplicateMatch?
            for existing in normalizedPool where existing.vector.count == normCand.count {
                var sim: Float = 0.0
                vDSP_dotpr(normCand, 1, existing.vector, 1, &sim, dim)
                sim = max(-1.0, min(1.0, sim))
                if sim >= cutoff {
                    if bestMatch == nil || sim > bestMatch!.similarity {
                        bestMatch = SemanticDuplicateMatch(matchedStudyItemID: existing.id, similarity: sim)
                    }
                }
            }

            if let match = bestMatch {
                duplicates[candidate.id] = match
            } else {
                normalizedPool.append((candidate.id, normCand))
            }
        }

        return duplicates
    }
}
