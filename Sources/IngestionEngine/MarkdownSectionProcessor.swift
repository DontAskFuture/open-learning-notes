import CoreModels
import Foundation

/// A single canonical Markdown section bounded by `H1`/`H2`/`H3` headings.
public struct MarkdownSection: Codable, Sendable, Hashable {
    /// Hierarchical heading components, e.g. `["Swift Concurrency", "Actor Reentrancy"]`.
    public let headingComponents: [String]
    /// Canonical joined heading path, e.g. `"Swift Concurrency > Actor Reentrancy"`.
    public let headingPath: String
    /// Heading depth (`0` for preamble / document root, `1...3` for `H1`...`H3`).
    public let headingLevel: Int
    /// Exact slice of the input Markdown corresponding to this section.
    public let content: String
    /// Canonical SHA-256 hex digest of this section's normalized content.
    public let contentSHA256: String
    /// Inclusive UTF-16 code-unit start offset in the source Markdown string.
    public let charStart: Int
    /// Exclusive UTF-16 code-unit end offset in the source Markdown string.
    public let charEnd: Int
    /// Inclusive UTF-8 byte start offset in the source Markdown string.
    public let utf8Start: Int
    /// Exclusive UTF-8 byte end offset in the source Markdown string.
    public let utf8End: Int
    /// Optional 1-based PDF page number inferred from `<!-- page:N -->` markers.
    public let pageNumber: Int?

    public init(
        headingComponents: [String],
        headingPath: String,
        headingLevel: Int,
        content: String,
        contentSHA256: String,
        charStart: Int,
        charEnd: Int,
        utf8Start: Int,
        utf8End: Int,
        pageNumber: Int? = nil
    ) {
        self.headingComponents = headingComponents
        self.headingPath = headingPath
        self.headingLevel = headingLevel
        self.content = content
        self.contentSHA256 = contentSHA256
        self.charStart = charStart
        self.charEnd = charEnd
        self.utf8Start = utf8Start
        self.utf8End = utf8End
        self.pageNumber = pageNumber
    }
}

/// Canonical Markdown normalizer, `H1`/`H2`/`H3` section splitter, per-heading SHA-256 hasher,
/// and `<= 400`-token overlapping chunker with exact UTF-16 & UTF-8 offsets (PRD FR-2.2 / FR-2.3 / §3.4).
public struct MarkdownSectionProcessor: Sendable {
    /// Default token ceiling per chunk fitting CoreML `bge-small-en-v1.5` 512-token context safely.
    public static let defaultMaxTokens: Int = 400
    /// Default token overlap between consecutive chunks inside the same section.
    public static let defaultOverlapTokens: Int = 48
    /// Canonical fallback heading path for content appearing before the first `H1`/`H2`/`H3`.
    public static let rootHeadingPath: String = "Document Root"

    private static let volatileLinePatterns: [String] = [
        #"^\s*(?:last\s+updated|updated\s+(?:on|at)|last\s+modified|generated\s+(?:on|at)|rendered\s+(?:on|at)|published\s+build)\s*[:\-].*$"#,
        #"^\s*(?:build\s+(?:id|hash|sha|timestamp|version)|commit\s+(?:hash|sha)|request\s+id|ray\s+id|cf-ray)\s*[:\-]\s*[a-z0-9_\-:.TZ+\s]+$"#,
        #"^\s*page\s+generated\s+in\s+[0-9.]+\s*(?:ms|s|seconds?).*$"#,
        #"^\s*(?:copyright\s*)?©\s*\d{4}(?:\s*[-–]\s*\d{4})?.*$"#
    ]

    public init() {}

    /// Normalizes line endings, trims volatile chrome lines (outside fenced code blocks),
    /// trims trailing spaces per line, and collapses excessive blank lines (`>= 3` -> `2`).
    public func normalize(_ markdown: String, stripVolatileLines: Bool = true) -> String {
        let unified = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let rawLines = unified.components(separatedBy: "\n")
        var outputLines: [String] = []
        outputLines.reserveCapacity(rawLines.count)

        var activeFenceChar: Character?
        var activeFenceCount: Int = 0
        var consecutiveBlankCount: Int = 0

        for line in rawLines {
            if let fence = detectFenceDelimiter(line) {
                if let currentChar = activeFenceChar {
                    if fence.char == currentChar && fence.count >= activeFenceCount && fence.info.isEmpty {
                        activeFenceChar = nil
                        activeFenceCount = 0
                    }
                } else {
                    activeFenceChar = fence.char
                    activeFenceCount = fence.count
                }
                consecutiveBlankCount = 0
                outputLines.append(trimTrailingWhitespace(line))
                continue
            }

            if activeFenceChar != nil {
                // Inside a fenced code block: preserve indentation and blank lines verbatim.
                outputLines.append(line)
                continue
            }

            let trimmedTrailing = trimTrailingWhitespace(line)
            if trimmedTrailing.trimmingCharacters(in: .whitespaces).isEmpty {
                consecutiveBlankCount += 1
                if consecutiveBlankCount <= 1 {
                    outputLines.append("")
                }
                continue
            }

            if stripVolatileLines && isVolatileLine(trimmedTrailing) {
                continue
            }

            consecutiveBlankCount = 0
            outputLines.append(trimmedTrailing)
        }

        // Trim leading and trailing blank lines
        while let first = outputLines.first, first.isEmpty {
            outputLines.removeFirst()
        }
        while let last = outputLines.last, last.isEmpty {
            outputLines.removeLast()
        }

        return outputLines.joined(separator: "\n")
    }

    /// Computes canonical SHA-256 hex digest of normalized Markdown.
    public func computeContentSHA256(_ markdown: String, alreadyNormalized: Bool = false) -> String {
        let text = alreadyNormalized ? markdown : normalize(markdown)
        return SHA256Hasher.hex(text)
    }

    /// Splits Markdown by `H1`/`H2`/`H3` headings (fence-aware), preserving exact UTF-16 & UTF-8 offsets
    /// relative to the input `markdown` string and tracking `<!-- page:N -->` PDF page markers.
    public func parseSections(_ markdown: String) -> [MarkdownSection] {
        guard !markdown.isEmpty else { return [] }

        struct LineSpan {
            let text: String
            let startIndex: String.Index
            let endIndex: String.Index
            let lineEndIncludingNewline: String.Index
        }

        // Scan exact String.Index ranges for every line so slicing is O(1) and 100% exact.
        var lines: [LineSpan] = []
        var cursor = markdown.startIndex
        while cursor < markdown.endIndex {
            let lineStart = cursor
            var lineEnd = cursor
            while lineEnd < markdown.endIndex && markdown[lineEnd] != "\n" {
                lineEnd = markdown.index(after: lineEnd)
            }
            let afterNewline = lineEnd < markdown.endIndex ? markdown.index(after: lineEnd) : lineEnd
            lines.append(LineSpan(
                text: String(markdown[lineStart..<lineEnd]),
                startIndex: lineStart,
                endIndex: lineEnd,
                lineEndIncludingNewline: afterNewline
            ))
            cursor = afterNewline
        }

        struct RawSection {
            var components: [String]
            var level: Int
            var startIndex: String.Index
            var endIndex: String.Index
            var pageNumber: Int?
        }

        var rawSections: [RawSection] = []
        var headingStack: [(level: Int, title: String)] = []
        var activeFenceChar: Character?
        var activeFenceCount: Int = 0
        var currentPageNumber: Int?
        var currentSection: RawSection?

        for line in lines {
            if let page = parsePageMarker(line.text) {
                currentPageNumber = page
                if var active = currentSection, active.pageNumber == nil {
                    active.pageNumber = page
                    currentSection = active
                }
            }

            if let fence = detectFenceDelimiter(line.text) {
                if let currentChar = activeFenceChar {
                    if fence.char == currentChar && fence.count >= activeFenceCount && fence.info.isEmpty {
                        activeFenceChar = nil
                        activeFenceCount = 0
                    }
                } else {
                    activeFenceChar = fence.char
                    activeFenceCount = fence.count
                }
            }

            if activeFenceChar == nil, let heading = parseHeading(line.text), heading.level <= 3 {
                // Close prior section
                if let finished = currentSection {
                    rawSections.append(finished)
                }

                // Pop stack to parent level
                while let top = headingStack.last, top.level >= heading.level {
                    headingStack.removeLast()
                }
                headingStack.append((heading.level, heading.title))

                currentSection = RawSection(
                    components: headingStack.map(\.title),
                    level: heading.level,
                    startIndex: line.startIndex,
                    endIndex: line.lineEndIncludingNewline,
                    pageNumber: currentPageNumber
                )
            } else {
                if var active = currentSection {
                    active.endIndex = line.lineEndIncludingNewline
                    currentSection = active
                } else {
                    // Content before first H1/H2/H3
                    let trimmed = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        currentSection = RawSection(
                            components: [Self.rootHeadingPath],
                            level: 0,
                            startIndex: line.startIndex,
                            endIndex: line.lineEndIncludingNewline,
                            pageNumber: currentPageNumber
                        )
                    }
                }
            }
        }

        if let finished = currentSection {
            rawSections.append(finished)
        }

        // Disambiguate duplicate heading paths deterministically
        var seenPathCounts: [String: Int] = [:]
        var result: [MarkdownSection] = []
        result.reserveCapacity(rawSections.count)

        for raw in rawSections {
            let trimmedEnd = trimTrailingNewlines(in: markdown, from: raw.startIndex, to: raw.endIndex)
            let slice = String(markdown[raw.startIndex..<trimmedEnd])
            guard !slice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }

            let basePath = raw.components.joined(separator: " > ")
            let count = (seenPathCounts[basePath] ?? 0) + 1
            seenPathCounts[basePath] = count
            let finalPath = count == 1 ? basePath : "\(basePath) (\(count))"
            var finalComponents = raw.components
            if count > 1, !finalComponents.isEmpty {
                finalComponents[finalComponents.count - 1] = "\(finalComponents[finalComponents.count - 1]) (\(count))"
            }

            let charStart = markdown.utf16.distance(from: markdown.startIndex, to: raw.startIndex)
            let charEnd = markdown.utf16.distance(from: markdown.startIndex, to: trimmedEnd)
            let utf8Start = markdown.utf8.distance(from: markdown.startIndex, to: raw.startIndex)
            let utf8End = markdown.utf8.distance(from: markdown.startIndex, to: trimmedEnd)

            let normalizedSectionBody = normalize(slice, stripVolatileLines: true)
            let sectionHash = SHA256Hasher.hex(normalizedSectionBody)

            result.append(MarkdownSection(
                headingComponents: finalComponents,
                headingPath: finalPath,
                headingLevel: raw.level,
                content: slice,
                contentSHA256: sectionHash,
                charStart: charStart,
                charEnd: charEnd,
                utf8Start: utf8Start,
                utf8End: utf8End,
                pageNumber: raw.pageNumber
            ))
        }

        return result
    }

    /// Computes canonical per-heading SHA-256 map (`headingPath -> sha256`).
    public func computeSectionHashes(_ markdown: String) -> [String: String] {
        let normalized = normalize(markdown)
        let sections = parseSections(normalized)
        var map: [String: String] = [:]
        map.reserveCapacity(sections.count)
        for section in sections {
            map[section.headingPath] = section.contentSHA256
        }
        return map
    }

    /// Computes exact added, mutated, removed, and unchanged heading diff summary between two section hash maps.
    public func computeDiff(
        oldSectionHashes: [String: String],
        newSectionHashes: [String: String]
    ) -> SnapshotDiffSummary {
        let oldKeys = Set(oldSectionHashes.keys)
        let newKeys = Set(newSectionHashes.keys)

        let added = newKeys.subtracting(oldKeys).sorted()
        let removed = oldKeys.subtracting(newKeys).sorted()

        var mutated: [String] = []
        var unchanged = 0
        for key in oldKeys.intersection(newKeys).sorted() {
            if oldSectionHashes[key] == newSectionHashes[key] {
                unchanged += 1
            } else {
                mutated.append(key)
            }
        }

        return SnapshotDiffSummary(
            addedHeadings: added,
            mutatedHeadings: mutated,
            removedHeadings: removed,
            unchangedHeadingCount: unchanged
        )
    }

    /// Conservative WordPiece-safe token count estimator ensuring chunks stay strictly within `<= 400` tokens
    /// (and safely under CoreML `bge-small-en-v1.5`'s 512-token context limit).
    public func estimateTokenCount(_ text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        let pieces = tokenizeWithRanges(in: text)
        return pieces.reduce(0) { $0 + $1.tokenWeight }
    }

    /// Produces `<= maxTokens` (default 400) overlapping `SourceChunk`s with exact UTF-16 `charStart`/`charEnd`
    /// offsets matching exact substrings of `markdown`.
    public func chunkMarkdown(
        _ markdown: String,
        snapshotID: ULID,
        sourceID: ULID,
        notebookID: ULID,
        trustTier: CorpusTrustTier,
        maxTokens: Int = MarkdownSectionProcessor.defaultMaxTokens,
        overlapTokens: Int = MarkdownSectionProcessor.defaultOverlapTokens,
        headingFilter: Set<String>? = nil
    ) -> [SourceChunk] {
        let effectiveMaxTokens = min(max(16, maxTokens), Self.defaultMaxTokens)
        let effectiveOverlap = min(max(0, overlapTokens), effectiveMaxTokens / 3)

        let sections = parseSections(markdown)
        var chunks: [SourceChunk] = []
        var globalChunkIndex = 0

        for section in sections {
            if let headingFilter, !headingFilter.contains(section.headingPath) {
                continue
            }

            let sectionStartIndex = utf16Index(in: markdown, offset: section.charStart)
            let sectionEndIndex = utf16Index(in: markdown, offset: section.charEnd)
            let sectionSlice = markdown[sectionStartIndex..<sectionEndIndex]

            let totalTokens = estimateTokenCount(String(sectionSlice))
            if totalTokens <= effectiveMaxTokens {
                let text = String(sectionSlice)
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                let pageNum = inferPageNumber(in: text) ?? section.pageNumber
                chunks.append(SourceChunk(
                    snapshotID: snapshotID,
                    sourceID: sourceID,
                    notebookID: notebookID,
                    trustTier: trustTier,
                    headingPath: section.headingPath,
                    chunkIndex: globalChunkIndex,
                    charStart: section.charStart,
                    charEnd: section.charEnd,
                    pageNumber: pageNum,
                    text: text,
                    textSHA256: SHA256Hasher.hex(text),
                    tokenCount: max(1, totalTokens)
                ))
                globalChunkIndex += 1
                continue
            }

            // Split large section into overlapping token-bounded windows preserving exact offsets
            let subChunks = splitSectionWithOverlap(
                fullMarkdown: markdown,
                sectionStartIndex: sectionStartIndex,
                sectionEndIndex: sectionEndIndex,
                headingPath: section.headingPath,
                fallbackPageNumber: section.pageNumber,
                snapshotID: snapshotID,
                sourceID: sourceID,
                notebookID: notebookID,
                trustTier: trustTier,
                maxTokens: effectiveMaxTokens,
                overlapTokens: effectiveOverlap,
                startingChunkIndex: &globalChunkIndex
            )
            chunks.append(contentsOf: subChunks)
        }

        return chunks
    }

    /// Slices `markdown` using UTF-16 `charStart..<charEnd` offsets (matches `SourceChunk.charStart`/`charEnd`).
    public static func substring(in markdown: String, charStart: Int, charEnd: Int) -> String? {
        let utf16Count = markdown.utf16.count
        guard charStart >= 0, charEnd >= charStart, charEnd <= utf16Count else { return nil }
        let start = markdown.utf16.index(markdown.utf16.startIndex, offsetBy: charStart)
        let end = markdown.utf16.index(markdown.utf16.startIndex, offsetBy: charEnd)
        guard let s = start.samePosition(in: markdown),
              let e = end.samePosition(in: markdown) else {
            return String(markdown.utf16[start..<end])
        }
        return String(markdown[s..<e])
    }

    // MARK: - Private Chunking & Tokenization Helpers

    private struct TokenSpan {
        let range: Range<String.Index>
        let tokenWeight: Int
        let endsSentenceOrParagraph: Bool
    }

    private func splitSectionWithOverlap(
        fullMarkdown: String,
        sectionStartIndex: String.Index,
        sectionEndIndex: String.Index,
        headingPath: String,
        fallbackPageNumber: Int?,
        snapshotID: ULID,
        sourceID: ULID,
        notebookID: ULID,
        trustTier: CorpusTrustTier,
        maxTokens: Int,
        overlapTokens: Int,
        startingChunkIndex: inout Int
    ) -> [SourceChunk] {
        let tokens = tokenizeWithRanges(in: fullMarkdown, range: sectionStartIndex..<sectionEndIndex)
        guard !tokens.isEmpty else { return [] }

        var results: [SourceChunk] = []
        var startTokenIdx = 0
        var activePageNumber = fallbackPageNumber

        while startTokenIdx < tokens.count {
            var endTokenIdx = startTokenIdx
            var accumulatedTokens = 0
            var preferredBoundaryIdx: Int?

            while endTokenIdx < tokens.count {
                let weight = tokens[endTokenIdx].tokenWeight
                if accumulatedTokens + weight > maxTokens && endTokenIdx > startTokenIdx {
                    break
                }
                accumulatedTokens += weight
                // Prefer ending at sentence/paragraph boundary once past 65% of budget
                if tokens[endTokenIdx].endsSentenceOrParagraph && accumulatedTokens >= (maxTokens * 65) / 100 {
                    preferredBoundaryIdx = endTokenIdx + 1
                }
                endTokenIdx += 1
                if accumulatedTokens >= maxTokens {
                    break
                }
            }

            if endTokenIdx < tokens.count, let boundary = preferredBoundaryIdx, boundary > startTokenIdx {
                endTokenIdx = boundary
            }

            let sliceStart = tokens[startTokenIdx].range.lowerBound
            let sliceEnd = tokens[endTokenIdx - 1].range.upperBound
            let chunkText = String(fullMarkdown[sliceStart..<sliceEnd])
            let exactTokenCount = estimateTokenCount(chunkText)

            if let markerPage = inferPageNumber(in: chunkText) {
                activePageNumber = markerPage
            }

            let charStart = fullMarkdown.utf16.distance(from: fullMarkdown.startIndex, to: sliceStart)
            let charEnd = fullMarkdown.utf16.distance(from: fullMarkdown.startIndex, to: sliceEnd)

            results.append(SourceChunk(
                snapshotID: snapshotID,
                sourceID: sourceID,
                notebookID: notebookID,
                trustTier: trustTier,
                headingPath: headingPath,
                chunkIndex: startingChunkIndex,
                charStart: charStart,
                charEnd: charEnd,
                pageNumber: activePageNumber,
                text: chunkText,
                textSHA256: SHA256Hasher.hex(chunkText),
                tokenCount: min(maxTokens, max(1, exactTokenCount))
            ))
            startingChunkIndex += 1

            if endTokenIdx >= tokens.count {
                break
            }

            // Step backward by `overlapTokens` for context continuity while guaranteeing strict forward progress
            if overlapTokens > 0 {
                var backIdx = endTokenIdx
                var overlapAcc = 0
                while backIdx > startTokenIdx + 1 {
                    let prevWeight = tokens[backIdx - 1].tokenWeight
                    if overlapAcc + prevWeight > overlapTokens {
                        break
                    }
                    overlapAcc += prevWeight
                    backIdx -= 1
                }
                startTokenIdx = max(startTokenIdx + 1, backIdx)
            } else {
                startTokenIdx = endTokenIdx
            }
        }

        return results
    }

    private func tokenizeWithRanges(
        in text: String,
        range: Range<String.Index>? = nil
    ) -> [TokenSpan] {
        let bounds = range ?? (text.startIndex..<text.endIndex)
        var spans: [TokenSpan] = []
        var idx = bounds.lowerBound

        while idx < bounds.upperBound {
            // Skip whitespace
            while idx < bounds.upperBound && text[idx].isWhitespace {
                idx = text.index(after: idx)
            }
            guard idx < bounds.upperBound else { break }

            let tokenStart = idx
            while idx < bounds.upperBound && !text[idx].isWhitespace {
                idx = text.index(after: idx)
            }
            let tokenEnd = idx
            let tokenSlice = text[tokenStart..<tokenEnd]

            // Estimate WordPiece subword weight conservatively
            let weight = wordPieceWeight(for: tokenSlice)

            // Check if this token ends a sentence or paragraph
            var endsBoundary = false
            if let lastChar = tokenSlice.last, lastChar == "." || lastChar == "!" || lastChar == "?" || lastChar == ":" {
                endsBoundary = true
            }
            if !endsBoundary && tokenEnd < bounds.upperBound {
                var peek = tokenEnd
                var newlineCount = 0
                while peek < bounds.upperBound && text[peek].isWhitespace {
                    if text[peek] == "\n" { newlineCount += 1 }
                    peek = text.index(after: peek)
                }
                if newlineCount >= 2 {
                    endsBoundary = true
                }
            }

            spans.append(TokenSpan(
                range: tokenStart..<tokenEnd,
                tokenWeight: weight,
                endsSentenceOrParagraph: endsBoundary
            ))
        }
        return spans
    }

    private func wordPieceWeight(for token: Substring) -> Int {
        // Count punctuation transitions and long subwords (mirrors WordPiece splitting of identifiers/URLs/punctuation)
        var subTokens = 0
        var alnumRun = 0
        for ch in token {
            if ch.isLetter || ch.isNumber {
                alnumRun += 1
            } else {
                if alnumRun > 0 {
                    subTokens += max(1, (alnumRun + 7) / 8)
                    alnumRun = 0
                }
                subTokens += 1
            }
        }
        if alnumRun > 0 {
            subTokens += max(1, (alnumRun + 7) / 8)
        }
        return max(1, subTokens)
    }

    // MARK: - Line Parsing Helpers

    private func detectFenceDelimiter(_ line: String) -> (char: Character, count: Int, info: String)? {
        let trimmed = line.drop(while: { $0 == " " })
        guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
        var count = 0
        var idx = trimmed.startIndex
        while idx < trimmed.endIndex && trimmed[idx] == first {
            count += 1
            idx = trimmed.index(after: idx)
        }
        guard count >= 3 else { return nil }
        let info = trimmed[idx...].trimmingCharacters(in: .whitespaces)
        return (first, count, info)
    }

    private func parseHeading(_ line: String) -> (level: Int, title: String)? {
        let trimmed = line.drop(while: { $0 == " " })
        guard trimmed.first == "#" else { return nil }
        var level = 0
        var idx = trimmed.startIndex
        while idx < trimmed.endIndex && trimmed[idx] == "#" {
            level += 1
            idx = trimmed.index(after: idx)
        }
        guard level >= 1 && level <= 6 else { return nil }
        guard idx < trimmed.endIndex && (trimmed[idx] == " " || trimmed[idx] == "\t") else { return nil }

        var title = trimmed[idx...].trimmingCharacters(in: .whitespaces)
        // Strip optional closing ATX hashes (`## Title ##`)
        while title.hasSuffix("#") {
            let withoutHash = title.dropLast()
            if withoutHash.isEmpty || withoutHash.last == " " || withoutHash.last == "\t" {
                title = withoutHash.trimmingCharacters(in: .whitespaces)
            } else {
                break
            }
        }
        guard !title.isEmpty else { return nil }
        return (level, title)
    }

    private func parsePageMarker(_ line: String) -> Int? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("<!--"), trimmed.hasSuffix("-->") else { return nil }
        let inner = trimmed.dropFirst(4).dropLast(3).trimmingCharacters(in: .whitespaces)
        guard inner.lowercased().hasPrefix("page:") else { return nil }
        let numberPart = inner.dropFirst(5).trimmingCharacters(in: .whitespaces)
        return Int(numberPart)
    }

    private func inferPageNumber(in text: String) -> Int? {
        for line in text.components(separatedBy: "\n") {
            if let page = parsePageMarker(line) {
                return page
            }
        }
        return nil
    }

    private func isVolatileLine(_ line: String) -> Bool {
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        for pattern in Self.volatileLinePatterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
               regex.firstMatch(in: line, options: [], range: range) != nil {
                return true
            }
        }
        return false
    }

    private func trimTrailingWhitespace(_ line: String) -> String {
        var end = line.endIndex
        while end > line.startIndex {
            let prev = line.index(before: end)
            if line[prev] == " " || line[prev] == "\t" {
                end = prev
            } else {
                break
            }
        }
        return String(line[..<end])
    }

    private func trimTrailingNewlines(in text: String, from start: String.Index, to end: String.Index) -> String.Index {
        var cursor = end
        while cursor > start {
            let prev = text.index(before: cursor)
            if text[prev] == "\n" || text[prev] == "\r" {
                cursor = prev
            } else {
                break
            }
        }
        return cursor
    }

    private func utf16Index(in text: String, offset: Int) -> String.Index {
        let utf16Idx = text.utf16.index(text.utf16.startIndex, offsetBy: offset)
        return utf16Idx.samePosition(in: text) ?? text.startIndex
    }
}
