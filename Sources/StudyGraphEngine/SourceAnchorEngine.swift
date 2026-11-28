import CoreModels
import Foundation

// MARK: - Markdown Section Representation

/// Structural section parsed from canonical Markdown headings (`H1`..`H6`).
public struct MarkdownSection: Sendable, Hashable {
    public let headingPath: String
    public let headingTitle: String
    public let level: Int
    public let range: Range<String.Index>
    public let text: String

    public init(
        headingPath: String,
        headingTitle: String,
        level: Int,
        range: Range<String.Index>,
        text: String
    ) {
        self.headingPath = headingPath
        self.headingTitle = headingTitle
        self.level = level
        self.range = range
        self.text = text
    }
}

// MARK: - W3C TextQuoteSelector Anchor Materializer & 3-Tier Fuzzy Re-Anchorer

/// Deterministic W3C `TextQuoteSelector` anchor materializer, 3-tier fuzzy re-anchorer,
/// and soft FSRS reset engine (PRD FR-1.5, FR-2.3, FR-2.4, Binding #4).
public struct SourceAnchorEngine: Sendable, Hashable {
    public static let defaultContextWindowChars: Int = 64
    public static let defaultMinorEditThreshold: Double = 0.85
    public static let defaultSoftResetMaxStabilityDays: Double = 3.0

    public let contextWindowChars: Int
    public let minorEditSimilarityThreshold: Double

    public init(
        contextWindowChars: Int = SourceAnchorEngine.defaultContextWindowChars,
        minorEditSimilarityThreshold: Double = SourceAnchorEngine.defaultMinorEditThreshold
    ) {
        self.contextWindowChars = max(16, contextWindowChars)
        self.minorEditSimilarityThreshold = min(max(minorEditSimilarityThreshold, 0.5), 0.999)
    }

    // MARK: 1. Anchor Materializer (Never Trusts LLM Offsets)

    /// Deterministically verifies a candidate `verbatimQuote` inside `chunk.text` and `snapshotMarkdown`,
    /// falling back to the best verbatim sentence or chunk bounds if slightly paraphrased, and computes
    /// W3C `quoteExact`, `quotePrefix` (~64 chars), `quoteSuffix` (~64 chars), `charStart`, `charEnd`, and `headingPath`.
    public func verifyAndCreateAnchor(
        quote: String,
        in chunk: SourceChunk,
        snapshotMarkdown: String,
        now: Date = Date()
    ) -> SourceAnchor {
        let chunkRangeInDoc = resolveChunkRange(chunk: chunk, in: snapshotMarkdown)
        let chunkSlice = chunkRangeInDoc.map { String(snapshotMarkdown[$0]) } ?? chunk.text
        let chunkBaseIndex = chunkRangeInDoc?.lowerBound ?? snapshotMarkdown.startIndex

        let trimmedQuote = quote.trimmingCharacters(in: .whitespacesAndNewlines)

        // Locate best verbatim range inside `chunkSlice`
        let localRange: Range<String.Index>
        if !trimmedQuote.isEmpty, let exact = chunkSlice.range(of: trimmedQuote) {
            localRange = exact
        } else if !trimmedQuote.isEmpty, let normalized = normalizedSubstringRange(of: trimmedQuote, in: chunkSlice) {
            localRange = normalized
        } else if !trimmedQuote.isEmpty, let bestSentence = bestVerbatimSentenceRange(for: trimmedQuote, in: chunkSlice) {
            localRange = bestSentence
        } else {
            localRange = trimmedBounds(of: chunkSlice)
        }

        // Project `localRange` into `snapshotMarkdown`
        let docRange: Range<String.Index>
        if let chunkRangeInDoc {
            let localStartOffset = chunkSlice.distance(from: chunkSlice.startIndex, to: localRange.lowerBound)
            let localLength = chunkSlice.distance(from: localRange.lowerBound, to: localRange.upperBound)
            let clampedStart = snapshotMarkdown.index(
                chunkBaseIndex,
                offsetBy: localStartOffset,
                limitedBy: chunkRangeInDoc.upperBound
            ) ?? chunkRangeInDoc.lowerBound
            let clampedEnd = snapshotMarkdown.index(
                clampedStart,
                offsetBy: localLength,
                limitedBy: chunkRangeInDoc.upperBound
            ) ?? chunkRangeInDoc.upperBound
            docRange = clampedStart..<clampedEnd
        } else if let direct = snapshotMarkdown.range(of: String(chunkSlice[localRange])) {
            docRange = direct
        } else {
            docRange = trimmedBounds(of: snapshotMarkdown)
        }

        return buildAnchor(
            id: .generate(at: now),
            sourceID: chunk.sourceID,
            snapshotID: chunk.snapshotID,
            headingPath: chunk.headingPath,
            pageNumber: chunk.pageNumber,
            in: snapshotMarkdown,
            matchRange: docRange,
            status: .intact,
            similarity: 1.0,
            previousQuoteExact: nil,
            now: now
        )
    }

    // MARK: 2. 3-Tier W3C Fuzzy Re-Anchorer (PRD FR-2.3)

    /// Re-anchors existing `SourceAnchor`s when upstream sections change.
    /// Strictly inspects ONLY anchors whose `headingPath` is in `mutatedHeadings` or `removedHeadings`.
    ///
    /// - Tier 1: Exact `prefix + exact + suffix` match -> similarity `1.0`, `.intact` (silent offset update).
    /// - Tier 2: Exact `quoteExact` match in updated doc -> similarity `1.0`, `.intact`.
    /// - Tier 3: Fuzzy sliding-window similarity over section text ->
    ///   `0.85..<1.0` `.minorEdit`, `<0.85` `.stalePendingReview` (preserving `previousQuoteExact`),
    ///   missing heading/text -> `.sourceRemoved`.
    public func reanchor(
        anchors: [SourceAnchor],
        oldSnapshotMarkdown: String,
        newSnapshotMarkdown: String,
        newSnapshotID: ULID,
        mutatedHeadings: Set<String>,
        removedHeadings: Set<String>,
        now: Date = Date()
    ) -> [ReAnchorResult] {
        reanchor(
            anchors: anchors,
            mutatedHeadings: mutatedHeadings,
            removedHeadings: removedHeadings,
            newSnapshotMarkdown: newSnapshotMarkdown,
            newSnapshotID: newSnapshotID,
            noteIDsByAnchorID: [:],
            studyItemIDsByAnchorID: [:],
            conceptIDsByAnchorID: [:],
            now: now
        )
    }

    /// Overload accepting a `SourceSectionsChanged` domain event and optional downstream impact maps.
    public func reanchor(
        anchors: [SourceAnchor],
        event: SourceSectionsChanged,
        oldSnapshotMarkdown: String,
        newSnapshotMarkdown: String,
        noteIDsByAnchorID: [ULID: [ULID]] = [:],
        studyItemIDsByAnchorID: [ULID: [ULID]] = [:],
        conceptIDsByAnchorID: [ULID: [ULID]] = [:],
        now: Date = Date()
    ) -> [ReAnchorResult] {
        reanchor(
            anchors: anchors,
            mutatedHeadings: Set(event.mutatedHeadingPaths),
            removedHeadings: Set(event.removedHeadingPaths),
            newSnapshotMarkdown: newSnapshotMarkdown,
            newSnapshotID: event.newSnapshotID,
            noteIDsByAnchorID: noteIDsByAnchorID,
            studyItemIDsByAnchorID: studyItemIDsByAnchorID,
            conceptIDsByAnchorID: conceptIDsByAnchorID,
            now: now
        )
    }

    private func reanchor(
        anchors: [SourceAnchor],
        mutatedHeadings: Set<String>,
        removedHeadings: Set<String>,
        newSnapshotMarkdown: String,
        newSnapshotID: ULID,
        noteIDsByAnchorID: [ULID: [ULID]],
        studyItemIDsByAnchorID: [ULID: [ULID]],
        conceptIDsByAnchorID: [ULID: [ULID]],
        now: Date
    ) -> [ReAnchorResult] {
        let inspectedHeadings = mutatedHeadings.union(removedHeadings)
        guard !inspectedHeadings.isEmpty else { return [] }

        let newSections = parseSections(from: newSnapshotMarkdown)
        let sectionByPath: [String: MarkdownSection] = Dictionary(
            newSections.map { ($0.headingPath, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let newDocTrimmedEmpty = newSnapshotMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        var results: [ReAnchorResult] = []

        for anchor in anchors {
            guard inspectedHeadings.contains(anchor.headingPath) else {
                continue
            }

            let previousStatus = anchor.anchorStatus
            let noteIDs = noteIDsByAnchorID[anchor.id] ?? []
            let studyItemIDs = studyItemIDsByAnchorID[anchor.id] ?? []
            let conceptIDs = conceptIDsByAnchorID[anchor.id] ?? []

            // Empty new document (e.g., 404 or deleted page) -> immediately .sourceRemoved
            if newDocTrimmedEmpty {
                let removed = makeRemovedAnchor(from: anchor, now: now)
                results.append(
                    ReAnchorResult(
                        anchorID: anchor.id,
                        previousStatus: previousStatus,
                        newStatus: .sourceRemoved,
                        similarity: 0.0,
                        updatedAnchor: removed,
                        impactedNoteIDs: noteIDs,
                        impactedStudyItemIDs: studyItemIDs,
                        impactedConceptIDs: conceptIDs
                    )
                )
                continue
            }

            let targetSection = resolveSection(for: anchor.headingPath, sections: newSections, byPath: sectionByPath)

            // Tier 1: Exact `prefix + exact + suffix` match
            if let tier1Range = findTier1ExactContextMatch(
                anchor: anchor,
                preferredSection: targetSection,
                in: newSnapshotMarkdown
            ) {
                let updatedHeading = headingPath(at: tier1Range.lowerBound, in: newSections) ?? anchor.headingPath
                let updated = buildAnchor(
                    id: anchor.id,
                    sourceID: anchor.sourceID,
                    snapshotID: newSnapshotID,
                    headingPath: updatedHeading,
                    pageNumber: anchor.pageNumber,
                    in: newSnapshotMarkdown,
                    matchRange: tier1Range,
                    status: .intact,
                    similarity: 1.0,
                    previousQuoteExact: nil,
                    now: now
                )
                results.append(
                    ReAnchorResult(
                        anchorID: anchor.id,
                        previousStatus: previousStatus,
                        newStatus: .intact,
                        similarity: 1.0,
                        updatedAnchor: updated,
                        impactedNoteIDs: noteIDs,
                        impactedStudyItemIDs: studyItemIDs,
                        impactedConceptIDs: conceptIDs
                    )
                )
                continue
            }

            // Tier 2: Exact `quoteExact` match in updated doc (disambiguated by prefix/suffix)
            if let tier2Range = findTier2ExactQuoteMatch(
                anchor: anchor,
                preferredSection: targetSection,
                in: newSnapshotMarkdown
            ) {
                let updatedHeading = headingPath(at: tier2Range.lowerBound, in: newSections) ?? anchor.headingPath
                let updated = buildAnchor(
                    id: anchor.id,
                    sourceID: anchor.sourceID,
                    snapshotID: newSnapshotID,
                    headingPath: updatedHeading,
                    pageNumber: anchor.pageNumber,
                    in: newSnapshotMarkdown,
                    matchRange: tier2Range,
                    status: .intact,
                    similarity: 1.0,
                    previousQuoteExact: nil,
                    now: now
                )
                results.append(
                    ReAnchorResult(
                        anchorID: anchor.id,
                        previousStatus: previousStatus,
                        newStatus: .intact,
                        similarity: 1.0,
                        updatedAnchor: updated,
                        impactedNoteIDs: noteIDs,
                        impactedStudyItemIDs: studyItemIDs,
                        impactedConceptIDs: conceptIDs
                    )
                )
                continue
            }

            // If the heading was removed (or no section text remains) and exact match failed -> .sourceRemoved
            if removedHeadings.contains(anchor.headingPath) {
                let removed = makeRemovedAnchor(from: anchor, now: now)
                results.append(
                    ReAnchorResult(
                        anchorID: anchor.id,
                        previousStatus: previousStatus,
                        newStatus: .sourceRemoved,
                        similarity: 0.0,
                        updatedAnchor: removed,
                        impactedNoteIDs: noteIDs,
                        impactedStudyItemIDs: studyItemIDs,
                        impactedConceptIDs: conceptIDs
                    )
                )
                continue
            }

            // Locate section text for Tier 3 fuzzy sliding-window matching
            let searchScopeRange: Range<String.Index>?
            if let section = targetSection {
                let bodyRange = sectionBodyRange(for: section, in: newSnapshotMarkdown)
                let bodyText = newSnapshotMarkdown[bodyRange].trimmingCharacters(in: .whitespacesAndNewlines)
                searchScopeRange = bodyText.isEmpty ? nil : bodyRange
            } else if newSections.isEmpty {
                searchScopeRange = newSnapshotMarkdown.startIndex..<newSnapshotMarkdown.endIndex
            } else {
                searchScopeRange = nil
            }

            guard let scopeRange = searchScopeRange else {
                let removed = makeRemovedAnchor(from: anchor, now: now)
                results.append(
                    ReAnchorResult(
                        anchorID: anchor.id,
                        previousStatus: previousStatus,
                        newStatus: .sourceRemoved,
                        similarity: 0.0,
                        updatedAnchor: removed,
                        impactedNoteIDs: noteIDs,
                        impactedStudyItemIDs: studyItemIDs,
                        impactedConceptIDs: conceptIDs
                    )
                )
                continue
            }

            // Tier 3: Fuzzy sliding-window similarity over section text
            let scopeText = String(newSnapshotMarkdown[scopeRange])
            let fuzzy = bestFuzzyMatch(query: anchor.quoteExact, in: scopeText)

            if let fuzzy {
                let localStartOffset = scopeText.distance(from: scopeText.startIndex, to: fuzzy.range.lowerBound)
                let localLength = scopeText.distance(from: fuzzy.range.lowerBound, to: fuzzy.range.upperBound)
                let docStart = newSnapshotMarkdown.index(
                    scopeRange.lowerBound,
                    offsetBy: localStartOffset,
                    limitedBy: scopeRange.upperBound
                ) ?? scopeRange.lowerBound
                let docEnd = newSnapshotMarkdown.index(
                    docStart,
                    offsetBy: localLength,
                    limitedBy: scopeRange.upperBound
                ) ?? scopeRange.upperBound
                let docRange = docStart..<docEnd

                if fuzzy.similarity >= 1.0 {
                    let updated = buildAnchor(
                        id: anchor.id,
                        sourceID: anchor.sourceID,
                        snapshotID: newSnapshotID,
                        headingPath: anchor.headingPath,
                        pageNumber: anchor.pageNumber,
                        in: newSnapshotMarkdown,
                        matchRange: docRange,
                        status: .intact,
                        similarity: 1.0,
                        previousQuoteExact: nil,
                        now: now
                    )
                    results.append(
                        ReAnchorResult(
                            anchorID: anchor.id,
                            previousStatus: previousStatus,
                            newStatus: .intact,
                            similarity: 1.0,
                            updatedAnchor: updated,
                            impactedNoteIDs: noteIDs,
                            impactedStudyItemIDs: studyItemIDs,
                            impactedConceptIDs: conceptIDs
                        )
                    )
                } else if fuzzy.similarity >= minorEditSimilarityThreshold {
                    let updated = buildAnchor(
                        id: anchor.id,
                        sourceID: anchor.sourceID,
                        snapshotID: newSnapshotID,
                        headingPath: anchor.headingPath,
                        pageNumber: anchor.pageNumber,
                        in: newSnapshotMarkdown,
                        matchRange: docRange,
                        status: .minorEdit,
                        similarity: fuzzy.similarity,
                        previousQuoteExact: nil,
                        now: now
                    )
                    results.append(
                        ReAnchorResult(
                            anchorID: anchor.id,
                            previousStatus: previousStatus,
                            newStatus: .minorEdit,
                            similarity: fuzzy.similarity,
                            updatedAnchor: updated,
                            impactedNoteIDs: noteIDs,
                            impactedStudyItemIDs: studyItemIDs,
                            impactedConceptIDs: conceptIDs
                        )
                    )
                } else {
                    let preservedQuote = anchor.previousQuoteExact ?? anchor.quoteExact
                    let updated = buildAnchor(
                        id: anchor.id,
                        sourceID: anchor.sourceID,
                        snapshotID: newSnapshotID,
                        headingPath: anchor.headingPath,
                        pageNumber: anchor.pageNumber,
                        in: newSnapshotMarkdown,
                        matchRange: docRange,
                        status: .stalePendingReview,
                        similarity: fuzzy.similarity,
                        previousQuoteExact: preservedQuote,
                        now: now
                    )
                    results.append(
                        ReAnchorResult(
                            anchorID: anchor.id,
                            previousStatus: previousStatus,
                            newStatus: .stalePendingReview,
                            similarity: fuzzy.similarity,
                            updatedAnchor: updated,
                            impactedNoteIDs: noteIDs,
                            impactedStudyItemIDs: studyItemIDs,
                            impactedConceptIDs: conceptIDs
                        )
                    )
                }
            } else {
                let preservedQuote = anchor.previousQuoteExact ?? anchor.quoteExact
                var stale = anchor
                stale.snapshotID = newSnapshotID
                stale.anchorStatus = .stalePendingReview
                stale.lastSimilarity = 0.0
                stale.previousQuoteExact = preservedQuote
                stale.updatedAt = now
                results.append(
                    ReAnchorResult(
                        anchorID: anchor.id,
                        previousStatus: previousStatus,
                        newStatus: .stalePendingReview,
                        similarity: 0.0,
                        updatedAnchor: stale,
                        impactedNoteIDs: noteIDs,
                        impactedStudyItemIDs: studyItemIDs,
                        impactedConceptIDs: conceptIDs
                    )
                )
            }
        }

        return results
    }

    // MARK: 3. Soft FSRS Reset & Stale Card Patch Application (PRD FR-2.4)

    /// Clamps `fsrs.stability = min(fsrs.stability, maxStabilityDays)` (default `3.0` days) and schedules
    /// immediate re-learning without mutating or deleting historical `ReviewEvent` logs.
    public func applySoftReset(
        item: StudyItem,
        maxStabilityDays: Double = SourceAnchorEngine.defaultSoftResetMaxStabilityDays,
        now: Date = Date()
    ) -> StudyItem {
        var updated = item
        let clampedCap = max(0.01, maxStabilityDays)
        if updated.fsrs.state != .new && updated.fsrs.stability > 0.0 {
            updated.fsrs.stability = min(updated.fsrs.stability, clampedCap)
            updated.fsrs.state = .relearning
        } else {
            updated.fsrs.stability = min(updated.fsrs.stability, clampedCap)
        }
        updated.fsrs.dueAt = now
        updated.fsrs.scheduledDays = 0.0
        updated.stalenessStatus = .fresh
        updated.updatedAt = now
        return updated
    }

    /// Applies an approved `StaleCardPatchSchema` to a stale `StudyItem` per PRD FR-2.4:
    /// - `.minorWording`: updates text, clears staleness, preserves existing FSRS stability & due date.
    /// - `.substantiveChange`: updates text, clears staleness, applies soft FSRS reset `min(S, 3.0)`.
    /// - `.obsoleteArchive`: archives the obsolete card and clears staleness.
    public func applyStaleCardPatch(
        item: StudyItem,
        patch: StaleCardPatchSchema,
        updatedAnchorID: ULID? = nil,
        maxSoftResetStabilityDays: Double = SourceAnchorEngine.defaultSoftResetMaxStabilityDays,
        now: Date = Date()
    ) -> StudyItem {
        var updated = item
        updated.promptMarkdown = patch.updatedPromptMarkdown
        updated.answerMarkdown = patch.updatedAnswerMarkdown
        if let updatedAnchorID, !updated.anchorIDs.contains(updatedAnchorID) {
            updated.anchorIDs.append(updatedAnchorID)
        }

        switch patch.changeSeverity {
        case .minorWording:
            updated.stalenessStatus = .fresh
            updated.updatedAt = now
            return updated
        case .substantiveChange:
            return applySoftReset(item: updated, maxStabilityDays: maxSoftResetStabilityDays, now: now)
        case .obsoleteArchive:
            updated.enrollmentStatus = .archived
            updated.stalenessStatus = .fresh
            updated.updatedAt = now
            return updated
        }
    }

    // MARK: 4. Markdown Section Parser

    /// Parses ATX headings (`#`..`######`) into hierarchical `"H1 > H2 > H3"` sections while ignoring fenced code blocks.
    public func parseSections(from markdown: String) -> [MarkdownSection] {
        guard !markdown.isEmpty else { return [] }

        struct HeadingMarker {
            let level: Int
            let title: String
            let startIndex: String.Index
        }

        var markers: [HeadingMarker] = []
        var inCodeFence = false
        var fenceChar: Character = "`"
        var index = markdown.startIndex

        while index < markdown.endIndex {
            let lineStart = index
            let lineEnd = markdown[lineStart...].firstIndex(of: "\n") ?? markdown.endIndex
            let line = markdown[lineStart..<lineEnd]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let ch = trimmed.first ?? "`"
                if !inCodeFence {
                    inCodeFence = true
                    fenceChar = ch
                } else if ch == fenceChar {
                    inCodeFence = false
                }
            } else if !inCodeFence, let (level, title) = parseATXHeading(line) {
                markers.append(HeadingMarker(level: level, title: title, startIndex: lineStart))
            }

            if lineEnd < markdown.endIndex {
                index = markdown.index(after: lineEnd)
            } else {
                break
            }
        }

        guard !markers.isEmpty else { return [] }

        var stack: [(level: Int, title: String)] = []
        var sections: [MarkdownSection] = []
        sections.reserveCapacity(markers.count)

        for (i, marker) in markers.enumerated() {
            while let last = stack.last, last.level >= marker.level {
                stack.removeLast()
            }
            stack.append((marker.level, marker.title))
            let path = stack.map(\.title).joined(separator: " > ")
            let endIdx = (i + 1 < markers.count) ? markers[i + 1].startIndex : markdown.endIndex
            let range = marker.startIndex..<endIdx
            sections.append(
                MarkdownSection(
                    headingPath: path,
                    headingTitle: marker.title,
                    level: marker.level,
                    range: range,
                    text: String(markdown[range])
                )
            )
        }

        return sections
    }

    // MARK: 5. Fuzzy Sliding-Window & Levenshtein Similarity

    /// Normalized Levenshtein similarity in `0.0...1.0` (`1.0` for identical strings).
    public func levenshteinSimilarity(_ lhs: String, _ rhs: String) -> Double {
        let a = Array(lhs)
        let b = Array(rhs)
        let maxLen = max(a.count, b.count)
        if maxLen == 0 { return 1.0 }
        if a == b { return 1.0 }

        // For very large strings, evaluate at word-token granularity to remain strictly sub-5 ms.
        if a.count * b.count > 250_000 {
            let tokensA = tokenizeWords(lhs)
            let tokensB = tokenizeWords(rhs)
            let tokenMax = max(tokensA.count, tokensB.count)
            guard tokenMax > 0 else { return 0.0 }
            let dist = editDistance(tokensA, tokensB)
            return max(0.0, 1.0 - Double(dist) / Double(tokenMax))
        }

        let dist = editDistance(a, b)
        return max(0.0, 1.0 - Double(dist) / Double(maxLen))
    }

    /// Finds the highest-similarity sliding-window span matching `query` inside `text`.
    public func bestFuzzyMatch(query: String, in text: String) -> (range: Range<String.Index>, similarity: Double)? {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty, !text.isEmpty else { return nil }

        if let exact = text.range(of: trimmedQuery) {
            return (exact, 1.0)
        }

        // Collect candidate ranges: sentences, adjacent sentence pairs, and word sliding windows.
        var sentenceAlignedRanges: [Range<String.Index>] = []
        let sentences = sentenceRanges(in: text)
        sentenceAlignedRanges.append(contentsOf: sentences)
        if sentences.count >= 2 {
            for i in 0..<(sentences.count - 1) {
                sentenceAlignedRanges.append(sentences[i].lowerBound..<sentences[i + 1].upperBound)
            }
        }

        let queryEndsSentence = trimmedQuery.last.map { $0 == "." || $0 == "!" || $0 == "?" } ?? false

        // When the original quote is sentence-terminated, score complete sentence spans first
        // so minor end-of-sentence wording edits do not get truncated mid-sentence.
        if queryEndsSentence && !sentenceAlignedRanges.isEmpty {
            let queryTrigrams = characterTrigrams(trimmedQuery.lowercased())
            let topSentences = sentenceAlignedRanges
                .map { range -> (range: Range<String.Index>, quick: Double) in
                    let slice = String(text[range])
                    return (range, trigramDice(queryTrigrams, characterTrigrams(slice.lowercased())))
                }
                .sorted { lhs, rhs in
                    if lhs.quick != rhs.quick { return lhs.quick > rhs.quick }
                    return lhs.range.lowerBound < rhs.range.lowerBound
                }
                .prefix(12)

            var bestSentenceRange: Range<String.Index>?
            var bestSentenceSim = -1.0
            for candidate in topSentences {
                let sim = levenshteinSimilarity(trimmedQuery, String(text[candidate.range]))
                if sim > bestSentenceSim {
                    bestSentenceSim = sim
                    bestSentenceRange = candidate.range
                }
            }
            if let bestSentenceRange, bestSentenceSim >= minorEditSimilarityThreshold {
                return (bestSentenceRange, max(0.0, min(1.0, bestSentenceSim)))
            }
        }

        var candidateRanges: [Range<String.Index>] = sentenceAlignedRanges

        let words = wordSpanRanges(in: text)
        let queryWords = tokenizeWords(trimmedQuery)
        let targetWordCount = max(1, queryWords.count)

        if !words.isEmpty {
            let minWin = max(1, Int(Double(targetWordCount) * 0.65))
            let maxWin = min(words.count, max(minWin, Int(ceil(Double(targetWordCount) * 1.4))))
            let windowSizes = Array(Set([minWin, targetWordCount, maxWin, max(1, targetWordCount - 1), min(words.count, targetWordCount + 1)])).sorted()

            for winSize in windowSizes where winSize <= words.count {
                let maxStart = words.count - winSize
                let strideStep = maxStart > 200 ? max(1, maxStart / 200) : 1
                var start = 0
                while start <= maxStart {
                    candidateRanges.append(words[start].lowerBound..<words[start + winSize - 1].upperBound)
                    start += strideStep
                }
            }
        } else {
            // Character-level fallback for whitespace-free text
            let qLen = trimmedQuery.count
            let tChars = text.count
            let winLen = min(tChars, qLen)
            if winLen > 0 {
                let step = max(1, winLen / 6)
                var offset = 0
                while offset + winLen <= tChars {
                    let sIdx = text.index(text.startIndex, offsetBy: offset)
                    let eIdx = text.index(sIdx, offsetBy: winLen)
                    candidateRanges.append(sIdx..<eIdx)
                    offset += step
                }
            }
        }

        if candidateRanges.isEmpty {
            candidateRanges.append(trimmedBounds(of: text))
        }

        // Fast character-trigram Dice pre-filter to narrow candidates before exact Levenshtein scoring.
        let queryTrigrams = characterTrigrams(trimmedQuery.lowercased())
        var scoredCandidates: [(range: Range<String.Index>, quickScore: Double)] = []
        scoredCandidates.reserveCapacity(candidateRanges.count)

        for range in candidateRanges {
            let slice = String(text[range])
            let quick = trigramDice(queryTrigrams, characterTrigrams(slice.lowercased()))
            scoredCandidates.append((range, quick))
        }

        scoredCandidates.sort { lhs, rhs in
            if lhs.quickScore != rhs.quickScore {
                return lhs.quickScore > rhs.quickScore
            }
            return lhs.range.lowerBound < rhs.range.lowerBound
        }

        let topK = scoredCandidates.prefix(18)
        var bestRange: Range<String.Index>?
        var bestSim = -1.0

        for candidate in topK {
            let slice = String(text[candidate.range])
            let sim = levenshteinSimilarity(trimmedQuery, slice)
            if sim > bestSim {
                bestSim = sim
                bestRange = candidate.range
            }
        }

        guard let finalRange = bestRange else { return nil }
        return (finalRange, max(0.0, min(1.0, bestSim)))
    }

    // MARK: Private Helpers

    private func buildAnchor(
        id: ULID,
        sourceID: ULID,
        snapshotID: ULID,
        headingPath: String,
        pageNumber: Int?,
        in markdown: String,
        matchRange: Range<String.Index>,
        status: AnchorStatus,
        similarity: Double,
        previousQuoteExact: String?,
        now: Date
    ) -> SourceAnchor {
        let charStart = markdown.distance(from: markdown.startIndex, to: matchRange.lowerBound)
        let charEnd = markdown.distance(from: markdown.startIndex, to: matchRange.upperBound)
        let quoteExact = String(markdown[matchRange])

        let prefixStart = markdown.index(
            matchRange.lowerBound,
            offsetBy: -contextWindowChars,
            limitedBy: markdown.startIndex
        ) ?? markdown.startIndex
        let quotePrefix = String(markdown[prefixStart..<matchRange.lowerBound])

        let suffixEnd = markdown.index(
            matchRange.upperBound,
            offsetBy: contextWindowChars,
            limitedBy: markdown.endIndex
        ) ?? markdown.endIndex
        let quoteSuffix = String(markdown[matchRange.upperBound..<suffixEnd])

        return SourceAnchor(
            id: id,
            sourceID: sourceID,
            snapshotID: snapshotID,
            headingPath: headingPath,
            quoteExact: quoteExact,
            quotePrefix: quotePrefix,
            quoteSuffix: quoteSuffix,
            charStart: charStart,
            charEnd: charEnd,
            pageNumber: pageNumber,
            anchorStatus: status,
            lastSimilarity: similarity,
            previousQuoteExact: previousQuoteExact,
            updatedAt: now
        )
    }

    private func makeRemovedAnchor(from anchor: SourceAnchor, now: Date) -> SourceAnchor {
        var removed = anchor
        // Retain prior snapshotID intact so UI can still display archived previous snapshot (PRD FR-2.3).
        removed.anchorStatus = .sourceRemoved
        removed.lastSimilarity = 0.0
        removed.previousQuoteExact = anchor.previousQuoteExact ?? anchor.quoteExact
        removed.updatedAt = now
        return removed
    }

    private func resolveChunkRange(chunk: SourceChunk, in snapshotMarkdown: String) -> Range<String.Index>? {
        let totalCount = snapshotMarkdown.count
        if chunk.charStart >= 0,
           chunk.charEnd >= chunk.charStart,
           chunk.charEnd <= totalCount {
            let sIdx = snapshotMarkdown.index(snapshotMarkdown.startIndex, offsetBy: chunk.charStart)
            let eIdx = snapshotMarkdown.index(snapshotMarkdown.startIndex, offsetBy: chunk.charEnd)
            if String(snapshotMarkdown[sIdx..<eIdx]) == chunk.text {
                return sIdx..<eIdx
            }
        }
        if !chunk.text.isEmpty, let found = snapshotMarkdown.range(of: chunk.text) {
            return found
        }
        let trimmedChunk = chunk.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedChunk.isEmpty, let found = snapshotMarkdown.range(of: trimmedChunk) {
            return found
        }
        return nil
    }

    private func normalizedSubstringRange(of query: String, in text: String) -> Range<String.Index>? {
        let (normQuery, _) = normalizeWhitespaceWithMapping(query)
        guard !normQuery.isEmpty else { return nil }
        let (normText, mapping) = normalizeWhitespaceWithMapping(text)
        guard let normRange = normText.range(of: normQuery, options: [.caseInsensitive, .diacriticInsensitive]) else {
            return nil
        }

        let startOffset = normText.distance(from: normText.startIndex, to: normRange.lowerBound)
        let endOffset = normText.distance(from: normText.startIndex, to: normRange.upperBound)
        guard startOffset < mapping.count, endOffset > 0, endOffset <= mapping.count else {
            return nil
        }

        let origStart = mapping[startOffset].lowerBound
        let origEnd = mapping[endOffset - 1].upperBound
        return origStart..<origEnd
    }

    private func normalizeWhitespaceWithMapping(_ input: String) -> (String, [Range<String.Index>]) {
        var normalized = ""
        var mapping: [Range<String.Index>] = []
        var idx = input.startIndex
        var lastWasSpace = true

        while idx < input.endIndex {
            let nextIdx = input.index(after: idx)
            let ch = input[idx]
            if ch.isWhitespace {
                if !lastWasSpace {
                    normalized.append(" ")
                    mapping.append(idx..<nextIdx)
                    lastWasSpace = true
                }
            } else {
                normalized.append(ch)
                mapping.append(idx..<nextIdx)
                lastWasSpace = false
            }
            idx = nextIdx
        }

        if normalized.last == " " {
            normalized.removeLast()
            mapping.removeLast()
        }

        return (normalized, mapping)
    }

    private func bestVerbatimSentenceRange(for query: String, in text: String) -> Range<String.Index>? {
        let sentences = sentenceRanges(in: text)
        guard !sentences.isEmpty else { return nil }

        let queryTokens = Set(tokenizeWords(query))
        let queryTrigrams = characterTrigrams(query.lowercased())

        var bestRange: Range<String.Index>?
        var bestScore = 0.0

        var candidates = sentences
        if sentences.count >= 2 {
            for i in 0..<(sentences.count - 1) {
                candidates.append(sentences[i].lowerBound..<sentences[i + 1].upperBound)
            }
        }

        for range in candidates {
            let candidateText = String(text[range])
            let candTokens = Set(tokenizeWords(candidateText))
            let unionCount = queryTokens.union(candTokens).count
            let jaccard = unionCount > 0 ? Double(queryTokens.intersection(candTokens).count) / Double(unionCount) : 0.0
            let dice = trigramDice(queryTrigrams, characterTrigrams(candidateText.lowercased()))
            let score = 0.6 * jaccard + 0.4 * dice
            if score > bestScore {
                bestScore = score
                bestRange = range
            }
        }

        return bestScore >= 0.25 ? bestRange : nil
    }

    private func findTier1ExactContextMatch(
        anchor: SourceAnchor,
        preferredSection: MarkdownSection?,
        in markdown: String
    ) -> Range<String.Index>? {
        guard !anchor.quoteExact.isEmpty else { return nil }
        // Require at least one non-empty context side so Tier 1 truly verifies surrounding context.
        guard !anchor.quotePrefix.isEmpty || !anchor.quoteSuffix.isEmpty else { return nil }

        let composite = anchor.quotePrefix + anchor.quoteExact + anchor.quoteSuffix
        let prefixLen = anchor.quotePrefix.count
        let exactLen = anchor.quoteExact.count

        let searchSpaces: [Range<String.Index>] = if let preferredSection {
            [preferredSection.range, markdown.startIndex..<markdown.endIndex]
        } else {
            [markdown.startIndex..<markdown.endIndex]
        }

        for space in searchSpaces {
            if let match = markdown.range(of: composite, range: space) {
                let exactStart = markdown.index(match.lowerBound, offsetBy: prefixLen)
                let exactEnd = markdown.index(exactStart, offsetBy: exactLen)
                return exactStart..<exactEnd
            }
        }
        return nil
    }

    private func findTier2ExactQuoteMatch(
        anchor: SourceAnchor,
        preferredSection: MarkdownSection?,
        in markdown: String
    ) -> Range<String.Index>? {
        guard !anchor.quoteExact.isEmpty else { return nil }

        var matches: [Range<String.Index>] = []
        if let preferredSection {
            matches = allRanges(of: anchor.quoteExact, in: markdown, within: preferredSection.range)
        }
        if matches.isEmpty {
            matches = allRanges(of: anchor.quoteExact, in: markdown, within: markdown.startIndex..<markdown.endIndex)
        }
        guard !matches.isEmpty else { return nil }
        if matches.count == 1 { return matches[0] }

        // Disambiguate multiple exact hits by highest surrounding prefix + suffix context similarity.
        var bestMatch = matches[0]
        var bestContextScore = -1.0
        for candidate in matches {
            let pStart = markdown.index(candidate.lowerBound, offsetBy: -contextWindowChars, limitedBy: markdown.startIndex) ?? markdown.startIndex
            let sEnd = markdown.index(candidate.upperBound, offsetBy: contextWindowChars, limitedBy: markdown.endIndex) ?? markdown.endIndex
            let candPrefix = String(markdown[pStart..<candidate.lowerBound])
            let candSuffix = String(markdown[candidate.upperBound..<sEnd])
            let pSim = anchor.quotePrefix.isEmpty ? 0.5 : levenshteinSimilarity(anchor.quotePrefix, candPrefix)
            let sSim = anchor.quoteSuffix.isEmpty ? 0.5 : levenshteinSimilarity(anchor.quoteSuffix, candSuffix)
            let score = (pSim + sSim) / 2.0
            if score > bestContextScore {
                bestContextScore = score
                bestMatch = candidate
            }
        }
        return bestMatch
    }

    private func allRanges(
        of needle: String,
        in haystack: String,
        within bounds: Range<String.Index>
    ) -> [Range<String.Index>] {
        var results: [Range<String.Index>] = []
        var searchStart = bounds.lowerBound
        while searchStart < bounds.upperBound,
              let found = haystack.range(of: needle, range: searchStart..<bounds.upperBound) {
            results.append(found)
            searchStart = found.upperBound
        }
        return results
    }

    private func resolveSection(
        for headingPath: String,
        sections: [MarkdownSection],
        byPath: [String: MarkdownSection]
    ) -> MarkdownSection? {
        if let exact = byPath[headingPath] {
            return exact
        }
        // Fallback: leaf heading title match when anchor stores short heading title
        let leaf = headingPath.components(separatedBy: " > ").last?.trimmingCharacters(in: .whitespaces) ?? headingPath
        return sections.first { $0.headingTitle == leaf }
    }

    private func headingPath(at index: String.Index, in sections: [MarkdownSection]) -> String? {
        sections.first(where: { $0.range.contains(index) })?.headingPath
    }

    private func sectionBodyRange(for section: MarkdownSection, in markdown: String) -> Range<String.Index> {
        guard let firstNewline = markdown[section.range].firstIndex(of: "\n") else {
            return section.range.upperBound..<section.range.upperBound
        }
        let bodyStart = markdown.index(after: firstNewline)
        return bodyStart..<section.range.upperBound
    }

    private func parseATXHeading(_ line: Substring) -> (level: Int, title: String)? {
        let trimmedLeading = line.drop(while: { $0 == " " })
        guard trimmedLeading.first == "#" else { return nil }
        let hashes = trimmedLeading.prefix(while: { $0 == "#" })
        let level = hashes.count
        guard level >= 1 && level <= 6 else { return nil }
        let remainder = trimmedLeading.dropFirst(level)
        guard remainder.first == " " || remainder.first == "\t" else { return nil }
        var title = remainder.trimmingCharacters(in: .whitespaces)
        while title.hasSuffix("#") {
            title.removeLast()
        }
        title = title.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return nil }
        return (level, title)
    }

    private func trimmedBounds(of text: String) -> Range<String.Index> {
        var start = text.startIndex
        var end = text.endIndex
        while start < end, text[start].isWhitespace {
            start = text.index(after: start)
        }
        while end > start {
            let prev = text.index(before: end)
            if text[prev].isWhitespace {
                end = prev
            } else {
                break
            }
        }
        return start..<end
    }

    private func sentenceRanges(in text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var sentenceStart = text.startIndex
        var idx = text.startIndex

        while idx < text.endIndex {
            let ch = text[idx]
            let nextIdx = text.index(after: idx)
            let isBoundary =
                ch == "\n" ||
                ((ch == "." || ch == "!" || ch == "?") && (nextIdx == text.endIndex || text[nextIdx].isWhitespace))

            if isBoundary {
                let endBoundary = (ch == "\n") ? idx : nextIdx
                if let trimmed = trimRange(sentenceStart..<endBoundary, in: text) {
                    ranges.append(trimmed)
                }
                sentenceStart = nextIdx
            }
            idx = nextIdx
        }

        if sentenceStart < text.endIndex, let trimmed = trimRange(sentenceStart..<text.endIndex, in: text) {
            ranges.append(trimmed)
        }
        return ranges
    }

    private func wordSpanRanges(in text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var idx = text.startIndex
        while idx < text.endIndex {
            while idx < text.endIndex && text[idx].isWhitespace {
                idx = text.index(after: idx)
            }
            guard idx < text.endIndex else { break }
            let start = idx
            while idx < text.endIndex && !text[idx].isWhitespace {
                idx = text.index(after: idx)
            }
            ranges.append(start..<idx)
        }
        return ranges
    }

    private func trimRange(_ range: Range<String.Index>, in text: String) -> Range<String.Index>? {
        var s = range.lowerBound
        var e = range.upperBound
        while s < e && text[s].isWhitespace {
            s = text.index(after: s)
        }
        while e > s {
            let prev = text.index(before: e)
            if text[prev].isWhitespace {
                e = prev
            } else {
                break
            }
        }
        return s < e ? (s..<e) : nil
    }

    private func tokenizeWords(_ text: String) -> [String] {
        text.lowercased()
            .split { !($0.isLetter || $0.isNumber || $0 == "_") }
            .map(String.init)
    }

    private func characterTrigrams(_ text: String) -> [String: Int] {
        let chars = Array(text)
        guard chars.count >= 3 else {
            return chars.isEmpty ? [:] : [text: 1]
        }
        var bag: [String: Int] = [:]
        bag.reserveCapacity(chars.count)
        for i in 0...(chars.count - 3) {
            let gram = String(chars[i..<(i + 3)])
            bag[gram, default: 0] += 1
        }
        return bag
    }

    private func trigramDice(_ a: [String: Int], _ b: [String: Int]) -> Double {
        let totalA = a.values.reduce(0, +)
        let totalB = b.values.reduce(0, +)
        guard totalA + totalB > 0 else { return 0.0 }
        var intersection = 0
        for (gram, countA) in a {
            if let countB = b[gram] {
                intersection += min(countA, countB)
            }
        }
        return (2.0 * Double(intersection)) / Double(totalA + totalB)
    }

    private func editDistance<Element: Equatable>(_ a: [Element], _ b: [Element]) -> Int {
        let m = a.count
        let n = b.count
        if m == 0 { return n }
        if n == 0 { return m }

        var previous = Array(0...n)
        var current = [Int](repeating: 0, count: n + 1)

        for i in 1...m {
            current[0] = i
            let ai = a[i - 1]
            for j in 1...n {
                let cost = (ai == b[j - 1]) ? 0 : 1
                current[j] = min(
                    previous[j] + 1,      // deletion
                    current[j - 1] + 1,   // insertion
                    previous[j - 1] + cost // substitution
                )
            }
            swap(&previous, &current)
        }
        return previous[n]
    }
}
