import CoreModels
import Foundation

/// Detailed extraction output carrying both the public `FetchedSourceResult` and crawl hygiene metrics.
public struct ExtractedDocument: Sendable, Hashable {
    public let fetched: FetchedSourceResult
    public let wordCount: Int
    public let linkTextRatio: Double
    /// `true` for structured feed/index resources (`llms.txt`, `sitemap.xml`, RSS/Atom, GitHub tree index).
    public let isIndexFeed: Bool
    public let responseByteCount: Int

    public init(
        fetched: FetchedSourceResult,
        wordCount: Int,
        linkTextRatio: Double,
        isIndexFeed: Bool,
        responseByteCount: Int
    ) {
        self.fetched = fetched
        self.wordCount = wordCount
        self.linkTextRatio = linkTextRatio
        self.isIndexFeed = isIndexFeed
        self.responseByteCount = responseByteCount
    }
}

/// Deterministic 5-tier document extraction waterfall (Tiers 0, 1, 2 & 4 in v0.1 + Anti-Bot Hard Stop; PRD FR-3.1).
public struct ContentExtractor: Sendable {
    public let transport: any HTTPTransport
    public let sectionProcessor: MarkdownSectionProcessor
    public let pdfExtractor: PDFExtractor

    public init(
        transport: any HTTPTransport,
        sectionProcessor: MarkdownSectionProcessor = MarkdownSectionProcessor(),
        pdfExtractor: PDFExtractor = PDFExtractor()
    ) {
        self.transport = transport
        self.sectionProcessor = sectionProcessor
        self.pdfExtractor = pdfExtractor
    }

    /// Executes the cleanest-first extraction waterfall for a remote HTTP(S) URL.
    public func extractURL(
        _ rawURL: URL,
        maxResponseBytes: Int = HTTPTransportDefaults.hardMaxResponseBytes,
        timeoutSeconds: TimeInterval = HTTPTransportDefaults.defaultTimeoutSeconds,
        allowSpeculativeTier0Probes: Bool = true
    ) async throws -> ExtractedDocument {
        if rawURL.isFileURL {
            return try extractLocalFile(rawURL)
        }

        guard let canonicalURL = URLCanonicalizer.canonicalize(rawURL) else {
            throw IngestionError.invalidURL(rawURL.absoluteString)
        }

        let pathLower = canonicalURL.path.lowercased()

        // 1. Explicit Tier 1: GitHub `/tree/...` or `/blob/...` docs resolver
        if let ghTarget = GitHubDocsResolver.parseGitHubURL(canonicalURL) {
            return try await extractGitHubTarget(
                ghTarget,
                canonicalURL: canonicalURL,
                maxResponseBytes: maxResponseBytes,
                timeoutSeconds: timeoutSeconds
            )
        }

        // 2. Explicit Tier 0: direct `/llms.txt` or `/llms-full.txt`
        if pathLower.hasSuffix("/llms.txt") || pathLower.hasSuffix("/llms-full.txt") {
            let isFull = pathLower.hasSuffix("/llms-full.txt")
            let response = try await fetchAndGuard(
                url: canonicalURL,
                accept: HTTPTransportDefaults.markdownAcceptHeader,
                maxResponseBytes: maxResponseBytes,
                timeoutSeconds: timeoutSeconds
            )
            return try buildLLMsTxtResult(
                from: response,
                canonicalURL: canonicalURL,
                isFullText: isFull
            )
        }

        // 3. Speculative Tier 0 probe for site root (`/`): check `/llms.txt` first
        if allowSpeculativeTier0Probes && (canonicalURL.path.isEmpty || canonicalURL.path == "/") {
            if let llmsDoc = await tryProbeLLMsTxt(
                originURL: canonicalURL,
                maxResponseBytes: maxResponseBytes,
                timeoutSeconds: timeoutSeconds
            ) {
                return llmsDoc
            }
        }

        // 4. Primary fetch with `Accept: text/markdown` (enables single-RTT Tier 0 on Markdown-capable hosts)
        let response = try await fetchAndGuard(
            url: canonicalURL,
            accept: HTTPTransportDefaults.markdownAcceptHeader,
            maxResponseBytes: maxResponseBytes,
            timeoutSeconds: timeoutSeconds
        )

        return try await extractFromHTTPResponse(
            response,
            requestedURL: canonicalURL,
            maxResponseBytes: maxResponseBytes,
            timeoutSeconds: timeoutSeconds,
            allowMarkdownSuffixProbe: allowSpeculativeTier0Probes
        )
    }

    /// Extracts canonical Markdown and section hashes from a local file (`.pdf`, `.md`, `.mdx`, `.html`, `.xml`, `.txt`).
    public func extractLocalFile(_ fileURL: URL) throws -> ExtractedDocument {
        guard fileURL.isFileURL else {
            throw IngestionError.invalidURL(fileURL.absoluteString)
        }
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw IngestionError.extractionFailed(
                url: fileURL.absoluteString,
                reason: "Local file does not exist at \(fileURL.path)"
            )
        }

        let ext = fileURL.pathExtension.lowercased()
        let canonical = fileURL.standardizedFileURL.absoluteString

        if ext == "pdf" {
            let rawData = try Data(contentsOf: fileURL)
            let pdfResult = try pdfExtractor.extract(
                fromFileURL: fileURL,
                sectionProcessor: sectionProcessor
            )
            let contentHash = sectionProcessor.computeContentSHA256(pdfResult.markdown, alreadyNormalized: true)
            let sectionHashes = sectionProcessor.computeSectionHashes(pdfResult.markdown)
            let fetched = FetchedSourceResult(
                canonicalURL: canonical,
                title: pdfResult.title,
                sourceType: .pdf,
                extractionTier: .tier4PDFAndVisionOCR,
                markdown: pdfResult.markdown,
                sectionHashes: sectionHashes,
                contentSHA256: contentHash,
                rawArtifactData: rawData
            )
            return ExtractedDocument(
                fetched: fetched,
                wordCount: HTMLReadabilityConverter.countReadableWords(in: pdfResult.markdown),
                linkTextRatio: 0.0,
                isIndexFeed: false,
                responseByteCount: rawData.count
            )
        }

        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw IngestionError.extractionFailed(
                url: canonical,
                reason: "Failed to read local file: \(error.localizedDescription)"
            )
        }

        if ext == "xml" || ext == "rss" || ext == "atom" {
            if let feed = XMLFeedParser.parse(data: data, baseURL: fileURL) {
                let fallbackTitle = fileURL.deletingPathExtension().lastPathComponent
                let markdown = sectionProcessor.normalize(feed.toMarkdown(fallbackTitle: fallbackTitle))
                let fetched = FetchedSourceResult(
                    canonicalURL: canonical,
                    title: feed.title ?? fallbackTitle,
                    sourceType: .sitemapDoc,
                    extractionTier: .tier1StructuredFeed,
                    markdown: markdown,
                    sectionHashes: sectionProcessor.computeSectionHashes(markdown),
                    contentSHA256: sectionProcessor.computeContentSHA256(markdown, alreadyNormalized: true),
                    discoveredChildURLs: feed.urls
                )
                return ExtractedDocument(
                    fetched: fetched,
                    wordCount: HTMLReadabilityConverter.countReadableWords(in: markdown),
                    linkTextRatio: 0.0,
                    isIndexFeed: true,
                    responseByteCount: data.count
                )
            }
        }

        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw IngestionError.extractionFailed(
                url: canonical,
                reason: "Unable to decode local file as UTF-8 text"
            )
        }

        if ext == "html" || ext == "htm" {
            let converted = HTMLReadabilityConverter.convert(
                html: text,
                baseURL: fileURL,
                sectionProcessor: sectionProcessor
            )
            let fetched = FetchedSourceResult(
                canonicalURL: canonical,
                title: converted.title,
                sourceType: .webArticle,
                extractionTier: .tier2HTMLReadability,
                markdown: converted.markdown,
                sectionHashes: sectionProcessor.computeSectionHashes(converted.markdown),
                contentSHA256: sectionProcessor.computeContentSHA256(converted.markdown, alreadyNormalized: true),
                discoveredChildURLs: converted.discoveredLinks
            )
            return ExtractedDocument(
                fetched: fetched,
                wordCount: converted.wordCount,
                linkTextRatio: converted.linkTextRatio,
                isIndexFeed: false,
                responseByteCount: data.count
            )
        }

        // Local Markdown / plain text
        let normalized = sectionProcessor.normalize(text)
        let title = extractMarkdownTitle(from: normalized)
            ?? fileURL.deletingPathExtension().lastPathComponent
        let fetched = FetchedSourceResult(
            canonicalURL: canonical,
            title: title,
            sourceType: .localMarkdown,
            extractionTier: .tier0MarkdownNative,
            markdown: normalized,
            sectionHashes: sectionProcessor.computeSectionHashes(normalized),
            contentSHA256: sectionProcessor.computeContentSHA256(normalized, alreadyNormalized: true),
            discoveredChildURLs: extractMarkdownLinks(from: normalized, baseURL: nil)
        )
        return ExtractedDocument(
            fetched: fetched,
            wordCount: HTMLReadabilityConverter.countReadableWords(in: normalized),
            linkTextRatio: 0.0,
            isIndexFeed: false,
            responseByteCount: data.count
        )
    }

    /// Converts an already-fetched HTTP `200` response into an `ExtractedDocument`.
    /// Shared by `extractURL` and `DocWatcherService` so conditional GET avoids redundant round trips.
    public func extractFromHTTPResponse(
        _ response: HTTPResponse,
        requestedURL: URL,
        maxResponseBytes: Int = HTTPTransportDefaults.hardMaxResponseBytes,
        timeoutSeconds: TimeInterval = HTTPTransportDefaults.defaultTimeoutSeconds,
        allowMarkdownSuffixProbe: Bool = false
    ) async throws -> ExtractedDocument {
        try AntiBotDetector.verifyNoAntiBot(in: response)

        guard (200..<300).contains(response.statusCode) else {
            throw IngestionError.httpError(
                url: requestedURL.absoluteString,
                statusCode: response.statusCode
            )
        }

        let finalURL = URLCanonicalizer.canonicalize(response.url) ?? requestedURL
        let contentType = (response.contentType ?? "").lowercased()
        let pathLower = finalURL.path.lowercased()

        // Tier 4: PDF binary response
        if contentType.contains("application/pdf") || pathLower.hasSuffix(".pdf") || hasPDFMagicHeader(response.body) {
            let pdfResult = try pdfExtractor.extract(
                fromData: response.body,
                sourceIdentifier: finalURL.absoluteString,
                fallbackTitle: finalURL.deletingPathExtension().lastPathComponent,
                sectionProcessor: sectionProcessor
            )
            let fetched = FetchedSourceResult(
                canonicalURL: finalURL.absoluteString,
                title: pdfResult.title,
                sourceType: .pdf,
                extractionTier: .tier4PDFAndVisionOCR,
                markdown: pdfResult.markdown,
                sectionHashes: sectionProcessor.computeSectionHashes(pdfResult.markdown),
                contentSHA256: sectionProcessor.computeContentSHA256(pdfResult.markdown, alreadyNormalized: true),
                etag: response.etag,
                lastModified: response.lastModified,
                rawArtifactData: response.body
            )
            return ExtractedDocument(
                fetched: fetched,
                wordCount: HTMLReadabilityConverter.countReadableWords(in: pdfResult.markdown),
                linkTextRatio: 0.0,
                isIndexFeed: false,
                responseByteCount: response.body.count
            )
        }

        guard let text = String(data: response.body, encoding: .utf8)
                ?? String(data: response.body, encoding: .isoLatin1) else {
            throw IngestionError.extractionFailed(
                url: finalURL.absoluteString,
                reason: "Response body is not valid UTF-8/text or PDF"
            )
        }

        // Tier 0: Direct `/llms.txt` or `/llms-full.txt`
        if pathLower.hasSuffix("/llms.txt") || pathLower.hasSuffix("/llms-full.txt") {
            return try buildLLMsTxtResult(
                from: response,
                canonicalURL: finalURL,
                isFullText: pathLower.hasSuffix("/llms-full.txt")
            )
        }

        // Tier 0: Server honored `Accept: text/markdown` or URL is `.md`/`.mdx`
        if isMarkdownPayload(contentType: contentType, pathLower: pathLower, body: text) {
            let normalized = sectionProcessor.normalize(text)
            let title = extractMarkdownTitle(from: normalized)
                ?? finalURL.deletingPathExtension().lastPathComponent
            let sourceType: SourceType = (finalURL.host?.lowercased() == "raw.githubusercontent.com")
                ? .gitRepo
                : .webArticle
            let fetched = FetchedSourceResult(
                canonicalURL: finalURL.absoluteString,
                title: title,
                sourceType: sourceType,
                extractionTier: .tier0MarkdownNative,
                markdown: normalized,
                sectionHashes: sectionProcessor.computeSectionHashes(normalized),
                contentSHA256: sectionProcessor.computeContentSHA256(normalized, alreadyNormalized: true),
                etag: response.etag,
                lastModified: response.lastModified,
                discoveredChildURLs: extractMarkdownLinks(from: normalized, baseURL: finalURL)
            )
            return ExtractedDocument(
                fetched: fetched,
                wordCount: HTMLReadabilityConverter.countReadableWords(in: normalized),
                linkTextRatio: 0.0,
                isIndexFeed: false,
                responseByteCount: response.body.count
            )
        }

        // Tier 1: XML Sitemap, RSS, or Atom feed
        if isXMLFeedCandidate(contentType: contentType, pathLower: pathLower, body: text),
           let feed = XMLFeedParser.parse(data: response.body, baseURL: finalURL) {
            let fallbackTitle = finalURL.host ?? "Documentation Feed"
            let markdown = sectionProcessor.normalize(feed.toMarkdown(fallbackTitle: fallbackTitle))
            let fetched = FetchedSourceResult(
                canonicalURL: finalURL.absoluteString,
                title: feed.title ?? fallbackTitle,
                sourceType: .sitemapDoc,
                extractionTier: .tier1StructuredFeed,
                markdown: markdown,
                sectionHashes: sectionProcessor.computeSectionHashes(markdown),
                contentSHA256: sectionProcessor.computeContentSHA256(markdown, alreadyNormalized: true),
                etag: response.etag,
                lastModified: response.lastModified,
                discoveredChildURLs: feed.urls
            )
            return ExtractedDocument(
                fetched: fetched,
                wordCount: HTMLReadabilityConverter.countReadableWords(in: markdown),
                linkTextRatio: 0.0,
                isIndexFeed: true,
                responseByteCount: response.body.count
            )
        }

        // Optional Tier 0 `<url>.md` probe when server served HTML for a clean doc path
        if allowMarkdownSuffixProbe,
           let mdProbeURL = makeMarkdownProbeURL(for: finalURL),
           let probed = await tryProbeMarkdownSibling(
               mdURL: mdProbeURL,
               canonicalURL: finalURL,
               maxResponseBytes: maxResponseBytes,
               timeoutSeconds: timeoutSeconds
           ) {
            return probed
        }

        // Tier 2: Fast HTML Readability & Markdown Cleaner
        let converted = HTMLReadabilityConverter.convert(
            html: text,
            baseURL: finalURL,
            sectionProcessor: sectionProcessor
        )
        let fetched = FetchedSourceResult(
            canonicalURL: finalURL.absoluteString,
            title: converted.title,
            sourceType: .webArticle,
            extractionTier: .tier2HTMLReadability,
            markdown: converted.markdown,
            sectionHashes: sectionProcessor.computeSectionHashes(converted.markdown),
            contentSHA256: sectionProcessor.computeContentSHA256(converted.markdown, alreadyNormalized: true),
            etag: response.etag,
            lastModified: response.lastModified,
            discoveredChildURLs: converted.discoveredLinks
        )
        return ExtractedDocument(
            fetched: fetched,
            wordCount: converted.wordCount,
            linkTextRatio: converted.linkTextRatio,
            isIndexFeed: false,
            responseByteCount: response.body.count
        )
    }

    // MARK: - Private Waterfall Helpers

    private func fetchAndGuard(
        url: URL,
        accept: String,
        maxResponseBytes: Int,
        timeoutSeconds: TimeInterval
    ) async throws -> HTTPResponse {
        let request = HTTPRequest(
            url: url,
            method: .get,
            accept: accept,
            timeoutSeconds: timeoutSeconds,
            maxResponseBytes: maxResponseBytes
        )
        let response = try await transport.send(request)
        try AntiBotDetector.verifyNoAntiBot(in: response)
        guard (200..<300).contains(response.statusCode) else {
            throw IngestionError.httpError(url: url.absoluteString, statusCode: response.statusCode)
        }
        return response
    }

    private func extractGitHubTarget(
        _ target: GitHubTarget,
        canonicalURL: URL,
        maxResponseBytes: Int,
        timeoutSeconds: TimeInterval
    ) async throws -> ExtractedDocument {
        // Direct single Markdown file via raw.githubusercontent.com
        if target.kind == .blob,
           let rawURL = target.rawContentURL(forPath: target.subpath) {
            let response = try await fetchAndGuard(
                url: rawURL,
                accept: HTTPTransportDefaults.markdownAcceptHeader,
                maxResponseBytes: maxResponseBytes,
                timeoutSeconds: timeoutSeconds
            )
            guard let text = response.utf8String else {
                throw IngestionError.extractionFailed(
                    url: rawURL.absoluteString,
                    reason: "Unable to decode raw GitHub file as UTF-8"
                )
            }
            let normalized = sectionProcessor.normalize(text)
            let title = extractMarkdownTitle(from: normalized)
                ?? rawURL.deletingPathExtension().lastPathComponent
            let fetched = FetchedSourceResult(
                canonicalURL: canonicalURL.absoluteString,
                title: title,
                sourceType: .gitRepo,
                extractionTier: .tier1StructuredFeed,
                markdown: normalized,
                sectionHashes: sectionProcessor.computeSectionHashes(normalized),
                contentSHA256: sectionProcessor.computeContentSHA256(normalized, alreadyNormalized: true),
                etag: response.etag,
                lastModified: response.lastModified,
                discoveredChildURLs: extractMarkdownLinks(from: normalized, baseURL: rawURL)
            )
            return ExtractedDocument(
                fetched: fetched,
                wordCount: HTMLReadabilityConverter.countReadableWords(in: normalized),
                linkTextRatio: 0.0,
                isIndexFeed: false,
                responseByteCount: response.body.count
            )
        }

        // GitHub `/tree/.../docs` -> GitHub Trees API recursive `.md`/`.mdx` list
        let treeResult = try await GitHubDocsResolver.resolveTree(target, transport: transport)

        var lines: [String] = []
        let scopeSuffix = target.subpath.isEmpty ? "" : " (\(target.subpath))"
        let title = "\(target.owner)/\(target.repo)\(scopeSuffix)"
        lines.append("# \(title)")
        lines.append("")
        lines.append("Branch: `\(target.branch)`")
        lines.append("")
        lines.append("## Documentation Files")
        lines.append("")
        for (path, rawURL) in zip(treeResult.relativeMarkdownPaths, treeResult.rawMarkdownURLs) {
            lines.append("- [\(path)](\(rawURL))")
        }

        let indexMarkdown = sectionProcessor.normalize(lines.joined(separator: "\n"))
        let fetched = FetchedSourceResult(
            canonicalURL: canonicalURL.absoluteString,
            title: title,
            sourceType: .gitRepo,
            extractionTier: .tier1StructuredFeed,
            markdown: indexMarkdown,
            sectionHashes: sectionProcessor.computeSectionHashes(indexMarkdown),
            contentSHA256: sectionProcessor.computeContentSHA256(indexMarkdown, alreadyNormalized: true),
            etag: treeResult.treeSHA,
            discoveredChildURLs: treeResult.rawMarkdownURLs
        )
        return ExtractedDocument(
            fetched: fetched,
            wordCount: HTMLReadabilityConverter.countReadableWords(in: indexMarkdown),
            linkTextRatio: 0.0,
            isIndexFeed: true,
            responseByteCount: indexMarkdown.utf8.count
        )
    }

    private func buildLLMsTxtResult(
        from response: HTTPResponse,
        canonicalURL: URL,
        isFullText: Bool
    ) throws -> ExtractedDocument {
        guard let text = response.utf8String,
              let parsed = LLMsTxtParser.parse(text, baseURL: canonicalURL, isFullText: isFullText) else {
            throw IngestionError.extractionFailed(
                url: canonicalURL.absoluteString,
                reason: "Invalid or non-Markdown /llms.txt payload"
            )
        }
        let normalized = sectionProcessor.normalize(parsed.rawMarkdown)
        let fetched = FetchedSourceResult(
            canonicalURL: canonicalURL.absoluteString,
            title: parsed.title,
            sourceType: .llmsTxt,
            extractionTier: .tier0MarkdownNative,
            markdown: normalized,
            sectionHashes: sectionProcessor.computeSectionHashes(normalized),
            contentSHA256: sectionProcessor.computeContentSHA256(normalized, alreadyNormalized: true),
            etag: response.etag,
            lastModified: response.lastModified,
            discoveredChildURLs: parsed.allURLs
        )
        return ExtractedDocument(
            fetched: fetched,
            wordCount: HTMLReadabilityConverter.countReadableWords(in: normalized),
            linkTextRatio: 0.0,
            isIndexFeed: !isFullText,
            responseByteCount: response.body.count
        )
    }

    private func tryProbeLLMsTxt(
        originURL: URL,
        maxResponseBytes: Int,
        timeoutSeconds: TimeInterval
    ) async -> ExtractedDocument? {
        guard var components = URLComponents(url: originURL, resolvingAgainstBaseURL: true) else {
            return nil
        }
        components.query = nil
        components.fragment = nil
        components.path = "/llms.txt"
        guard let probeURL = components.url else { return nil }

        let request = HTTPRequest(
            url: probeURL,
            method: .get,
            accept: HTTPTransportDefaults.markdownAcceptHeader,
            timeoutSeconds: min(timeoutSeconds, 8.0),
            maxResponseBytes: maxResponseBytes
        )
        guard let response = try? await transport.send(request),
              (200..<300).contains(response.statusCode),
              AntiBotDetector.detect(in: response) == nil,
              let text = response.utf8String,
              LLMsTxtParser.parse(text, baseURL: probeURL, isFullText: false) != nil else {
            return nil
        }
        return try? buildLLMsTxtResult(from: response, canonicalURL: probeURL, isFullText: false)
    }

    private func makeMarkdownProbeURL(for url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true) else {
            return nil
        }
        let path = components.path
        guard !path.isEmpty, path != "/" else { return nil }
        let ext = url.pathExtension.lowercased()
        // Only probe `.md` sibling on clean extensionless paths
        guard ext.isEmpty else { return nil }
        components.path = path.hasSuffix("/") ? String(path.dropLast()) + ".md" : path + ".md"
        components.query = nil
        components.fragment = nil
        return components.url
    }

    private func tryProbeMarkdownSibling(
        mdURL: URL,
        canonicalURL: URL,
        maxResponseBytes: Int,
        timeoutSeconds: TimeInterval
    ) async -> ExtractedDocument? {
        let request = HTTPRequest(
            url: mdURL,
            method: .get,
            accept: "text/markdown, text/plain;q=0.9",
            timeoutSeconds: min(timeoutSeconds, 8.0),
            maxResponseBytes: maxResponseBytes
        )
        guard let response = try? await transport.send(request),
              (200..<300).contains(response.statusCode),
              AntiBotDetector.detect(in: response) == nil,
              let text = response.utf8String else {
            return nil
        }
        let ct = (response.contentType ?? "").lowercased()
        guard isMarkdownPayload(contentType: ct, pathLower: mdURL.path.lowercased(), body: text) else {
            return nil
        }
        let normalized = sectionProcessor.normalize(text)
        guard !normalized.isEmpty else { return nil }
        let title = extractMarkdownTitle(from: normalized)
            ?? canonicalURL.deletingPathExtension().lastPathComponent
        let fetched = FetchedSourceResult(
            canonicalURL: canonicalURL.absoluteString,
            title: title,
            sourceType: .webArticle,
            extractionTier: .tier0MarkdownNative,
            markdown: normalized,
            sectionHashes: sectionProcessor.computeSectionHashes(normalized),
            contentSHA256: sectionProcessor.computeContentSHA256(normalized, alreadyNormalized: true),
            etag: response.etag,
            lastModified: response.lastModified,
            discoveredChildURLs: extractMarkdownLinks(from: normalized, baseURL: canonicalURL)
        )
        return ExtractedDocument(
            fetched: fetched,
            wordCount: HTMLReadabilityConverter.countReadableWords(in: normalized),
            linkTextRatio: 0.0,
            isIndexFeed: false,
            responseByteCount: response.body.count
        )
    }

    private func isMarkdownPayload(contentType: String, pathLower: String, body: String) -> Bool {
        let prefix = body.trimmingCharacters(in: .whitespacesAndNewlines).prefix(256).lowercased()
        if prefix.contains("<!doctype html") || prefix.contains("<html") {
            return false
        }
        if contentType.contains("text/markdown") || contentType.contains("text/x-markdown") {
            return true
        }
        if pathLower.hasSuffix(".md") || pathLower.hasSuffix(".mdx") {
            return !contentType.contains("text/html")
        }
        return false
    }

    private func isXMLFeedCandidate(contentType: String, pathLower: String, body: String) -> Bool {
        if contentType.contains("xml") || contentType.contains("rss") || contentType.contains("atom") {
            return true
        }
        if pathLower.hasSuffix(".xml") || pathLower.hasSuffix(".rss") || pathLower.hasSuffix(".atom") {
            return true
        }
        let prefix = body.trimmingCharacters(in: .whitespacesAndNewlines).prefix(256).lowercased()
        return prefix.hasPrefix("<?xml")
            || prefix.contains("<urlset")
            || prefix.contains("<sitemapindex")
            || prefix.contains("<rss")
            || prefix.contains("<feed")
    }

    private func hasPDFMagicHeader(_ data: Data) -> Bool {
        guard data.count >= 5 else { return false }
        let magic = Data("%PDF-".utf8)
        return data.prefix(5) == magic
    }

    private func extractMarkdownTitle(from markdown: String) -> String? {
        for line in markdown.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("# ") {
                let title = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if !title.isEmpty { return title }
            }
        }
        return nil
    }

    private func extractMarkdownLinks(from markdown: String, baseURL: URL?) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"\[[^\]]+\]\(([^)\s]+)\)"#) else {
            return []
        }
        let range = NSRange(markdown.startIndex..<markdown.endIndex, in: markdown)
        let matches = regex.matches(in: markdown, options: [], range: range)
        var seen: Set<String> = []
        var urls: [String] = []
        for match in matches {
            guard match.numberOfRanges >= 2,
                  let swiftRange = Range(match.range(at: 1), in: markdown) else { continue }
            let raw = String(markdown[swiftRange])
            if let canonical = URLCanonicalizer.canonicalize(raw, relativeTo: baseURL)?.absoluteString {
                if seen.insert(canonical).inserted {
                    urls.append(canonical)
                }
            }
        }
        return urls
    }
}
