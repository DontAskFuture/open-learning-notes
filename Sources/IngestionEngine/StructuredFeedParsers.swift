import CoreModels
import Foundation

// MARK: - Tier 0: `/llms.txt` & `/llms-full.txt` Parser

/// Single linked documentation entry parsed from an `/llms.txt` section.
public struct LLMsTxtEntry: Codable, Sendable, Hashable {
    public let title: String
    public let url: String
    public let description: String?

    public init(title: String, url: String, description: String? = nil) {
        self.title = title
        self.url = url
        self.description = description
    }
}

/// Named `## Section` parsed from `/llms.txt`.
public struct LLMsTxtSection: Codable, Sendable, Hashable {
    public let title: String
    public let isOptional: Bool
    public let entries: [LLMsTxtEntry]

    public init(title: String, isOptional: Bool = false, entries: [LLMsTxtEntry] = []) {
        self.title = title
        self.isOptional = isOptional
        self.entries = entries
    }
}

/// Structured representation of a parsed `/llms.txt` or `/llms-full.txt` document (PRD FR-2.1 / FR-3.1).
public struct LLMsTxtDocument: Codable, Sendable, Hashable {
    public let title: String
    public let summary: String?
    public let sections: [LLMsTxtSection]
    public let isFullText: Bool
    public let rawMarkdown: String

    public init(
        title: String,
        summary: String? = nil,
        sections: [LLMsTxtSection] = [],
        isFullText: Bool = false,
        rawMarkdown: String
    ) {
        self.title = title
        self.summary = summary
        self.sections = sections
        self.isFullText = isFullText
        self.rawMarkdown = rawMarkdown
    }

    /// All discovered documentation URLs in document order, deduplicated.
    public var allURLs: [String] {
        var seen: Set<String> = []
        var urls: [String] = []
        for section in sections {
            for entry in section.entries {
                if seen.insert(entry.url).inserted {
                    urls.append(entry.url)
                }
            }
        }
        return urls
    }
}

/// Deterministic parser for `/llms.txt` and `/llms-full.txt` (llmstxt.org specification).
public enum LLMsTxtParser {
    /// Parses `llms.txt` or `llms-full.txt` content. Returns `nil` if the content looks like HTML or invalid.
    public static func parse(_ rawText: String, baseURL: URL? = nil, isFullText: Bool = false) -> LLMsTxtDocument? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Reject HTML error/landing pages masquerading as 200 OK
        let loweredPrefix = trimmed.prefix(256).lowercased()
        if loweredPrefix.contains("<!doctype html") || loweredPrefix.contains("<html") {
            return nil
        }

        let unified = rawText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = unified.components(separatedBy: "\n")

        var docTitle: String?
        var summaryLines: [String] = []
        var sections: [LLMsTxtSection] = []
        var currentSectionTitle: String?
        var currentEntries: [LLMsTxtEntry] = []
        var inCodeFence = false

        func flushSection() {
            if let title = currentSectionTitle {
                sections.append(LLMsTxtSection(
                    title: title,
                    isOptional: title.lowercased() == "optional",
                    entries: currentEntries
                ))
                currentEntries = []
            } else if !currentEntries.isEmpty {
                sections.append(LLMsTxtSection(
                    title: "Documentation",
                    isOptional: false,
                    entries: currentEntries
                ))
                currentEntries = []
            }
        }

        for line in lines {
            let trimmedLine = line.trimmingCharacters(in: .whitespaces)
            if trimmedLine.hasPrefix("```") || trimmedLine.hasPrefix("~~~") {
                inCodeFence.toggle()
                continue
            }
            if inCodeFence { continue }

            if docTitle == nil && trimmedLine.hasPrefix("# ") {
                docTitle = String(trimmedLine.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                continue
            }

            if sections.isEmpty && currentSectionTitle == nil && trimmedLine.hasPrefix(">") {
                let quoteBody = trimmedLine.dropFirst().trimmingCharacters(in: .whitespaces)
                if !quoteBody.isEmpty {
                    summaryLines.append(quoteBody)
                }
                continue
            }

            if trimmedLine.hasPrefix("## ") {
                flushSection()
                currentSectionTitle = String(trimmedLine.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                continue
            }

            if let entry = parseMarkdownLinkBullet(trimmedLine, baseURL: baseURL) {
                currentEntries.append(entry)
            }
        }

        flushSection()

        // Valid llms.txt requires at least an H1 title or discovered entries (or full text with headings)
        guard docTitle != nil || !sections.isEmpty else { return nil }

        let resolvedTitle = docTitle
            ?? baseURL?.host
            ?? "Documentation Index"
        let summary = summaryLines.isEmpty ? nil : summaryLines.joined(separator: " ")

        return LLMsTxtDocument(
            title: resolvedTitle,
            summary: summary,
            sections: sections,
            isFullText: isFullText,
            rawMarkdown: unified
        )
    }

    private static func parseMarkdownLinkBullet(_ line: String, baseURL: URL?) -> LLMsTxtEntry? {
        guard line.hasPrefix("- ") || line.hasPrefix("* ") else { return nil }
        let body = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        guard body.hasPrefix("[") else { return nil }

        guard let closeBracket = body.firstIndex(of: "]") else { return nil }
        let title = String(body[body.index(after: body.startIndex)..<closeBracket])
            .trimmingCharacters(in: .whitespaces)

        let afterBracket = body[body.index(after: closeBracket)...]
        guard afterBracket.first == "(" else { return nil }
        guard let closeParen = afterBracket.firstIndex(of: ")") else { return nil }

        let rawURL = String(afterBracket[afterBracket.index(after: afterBracket.startIndex)..<closeParen])
            .trimmingCharacters(in: .whitespaces)
        guard !rawURL.isEmpty else { return nil }

        let resolvedURL: String
        if let canonical = URLCanonicalizer.canonicalize(rawURL, relativeTo: baseURL) {
            resolvedURL = canonical.absoluteString
        } else if let abs = URL(string: rawURL, relativeTo: baseURL)?.absoluteString {
            resolvedURL = abs
        } else {
            return nil
        }

        let remainder = afterBracket[afterBracket.index(after: closeParen)...]
            .trimmingCharacters(in: .whitespaces)
        var description: String?
        if remainder.hasPrefix(":") {
            let desc = remainder.dropFirst().trimmingCharacters(in: .whitespaces)
            description = desc.isEmpty ? nil : desc
        } else if remainder.hasPrefix("-") || remainder.hasPrefix("–") || remainder.hasPrefix("—") {
            let desc = remainder.dropFirst().trimmingCharacters(in: .whitespaces)
            description = desc.isEmpty ? nil : desc
        } else if !remainder.isEmpty {
            description = remainder
        }

        return LLMsTxtEntry(
            title: title.isEmpty ? resolvedURL : title,
            url: resolvedURL,
            description: description
        )
    }
}

// MARK: - Tier 1: `sitemap.xml` / RSS / Atom Parser (`XMLParser`)

/// Feed format detected by `XMLFeedParser`.
public enum XMLFeedKind: String, Codable, Sendable, Hashable {
    case sitemap
    case sitemapIndex
    case rss
    case atom
}

/// Single entry extracted from a Sitemap, RSS, or Atom XML document.
public struct ParsedFeedEntry: Codable, Sendable, Hashable {
    public let title: String?
    public let url: String
    public let summary: String?
    public let updatedAt: String?

    public init(
        title: String? = nil,
        url: String,
        summary: String? = nil,
        updatedAt: String? = nil
    ) {
        self.title = title
        self.url = url
        self.summary = summary
        self.updatedAt = updatedAt
    }
}

/// Structured output of `XMLFeedParser`.
public struct ParsedFeedDocument: Codable, Sendable, Hashable {
    public let kind: XMLFeedKind
    public let title: String?
    public let description: String?
    public let entries: [ParsedFeedEntry]

    public init(
        kind: XMLFeedKind,
        title: String? = nil,
        description: String? = nil,
        entries: [ParsedFeedEntry] = []
    ) {
        self.kind = kind
        self.title = title
        self.description = description
        self.entries = entries
    }

    /// All discovered entry URLs deduplicated in feed order.
    public var urls: [String] {
        var seen: Set<String> = []
        return entries.compactMap { entry in
            seen.insert(entry.url).inserted ? entry.url : nil
        }
    }

    /// Renders a clean canonical Markdown representation of the feed for indexing or inspection.
    public func toMarkdown(fallbackTitle: String) -> String {
        var lines: [String] = []
        lines.append("# \(title ?? fallbackTitle)")
        if let description, !description.isEmpty {
            lines.append("")
            lines.append("> \(description)")
        }
        lines.append("")
        lines.append("## Entries")
        lines.append("")
        for entry in entries {
            let label = entry.title ?? entry.url
            if let summary = entry.summary, !summary.isEmpty {
                lines.append("- [\(label)](\(entry.url)): \(summary)")
            } else {
                lines.append("- [\(label)](\(entry.url))")
            }
        }
        return lines.joined(separator: "\n")
    }
}

/// Native Foundation `XMLParser`-based streaming parser for `sitemap.xml`, `sitemapindex`, RSS 2.0/1.0, and Atom 1.0 (PRD FR-3.1).
public enum XMLFeedParser {
    public static func parse(data: Data, baseURL: URL? = nil) -> ParsedFeedDocument? {
        guard !data.isEmpty else { return nil }
        let delegate = FeedXMLDelegate(baseURL: baseURL)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = false
        guard parser.parse() else { return nil }
        return delegate.buildDocument()
    }

    public static func parse(xmlString: String, baseURL: URL? = nil) -> ParsedFeedDocument? {
        parse(data: Data(xmlString.utf8), baseURL: baseURL)
    }

    private final class FeedXMLDelegate: NSObject, XMLParserDelegate {
        let baseURL: URL?
        var rootKind: XMLFeedKind?
        var feedTitle: String?
        var feedDescription: String?

        var entries: [ParsedFeedEntry] = []

        // Active entry state
        var inEntry = false
        var entryTitle: String?
        var entryURL: String?
        var entryAlternateURL: String?
        var entrySummary: String?
        var entryContent: String?
        var entryUpdated: String?

        var elementStack: [String] = []
        var textBuffer: String = ""

        init(baseURL: URL?) {
            self.baseURL = baseURL
        }

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            let local = localName(elementName)
            elementStack.append(local)
            textBuffer = ""

            if rootKind == nil {
                switch local {
                case "urlset":
                    rootKind = .sitemap
                case "sitemapindex":
                    rootKind = .sitemapIndex
                case "rss", "rdf":
                    rootKind = .rss
                case "feed":
                    rootKind = .atom
                default:
                    break
                }
            }

            switch (rootKind, local) {
            case (.sitemap, "url"), (.sitemapIndex, "sitemap"), (.rss, "item"), (.atom, "entry"):
                inEntry = true
                entryTitle = nil
                entryURL = nil
                entryAlternateURL = nil
                entrySummary = nil
                entryContent = nil
                entryUpdated = nil
            case (.atom, "link") where inEntry:
                if let href = attributeDict["href"], !href.isEmpty {
                    let rel = (attributeDict["rel"] ?? "alternate").lowercased()
                    if rel == "alternate" || rel.isEmpty {
                        entryAlternateURL = href
                    } else if entryURL == nil && rel != "self" {
                        entryURL = href
                    }
                }
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            textBuffer.append(string)
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            if let text = String(data: CDATABlock, encoding: .utf8) {
                textBuffer.append(text)
            }
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            let local = localName(elementName)
            let text = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)

            if inEntry {
                switch (rootKind, local) {
                case (.sitemap, "loc"), (.sitemapIndex, "loc"):
                    entryURL = text
                case (.sitemap, "lastmod"), (.sitemapIndex, "lastmod"):
                    entryUpdated = text
                case (.rss, "title"), (.atom, "title"):
                    if !text.isEmpty { entryTitle = cleanInlineText(text) }
                case (.rss, "link"):
                    if !text.isEmpty { entryURL = text }
                case (.rss, "description"), (.atom, "summary"):
                    if !text.isEmpty { entrySummary = cleanInlineText(text) }
                case (.rss, "encoded"), (.atom, "content"):
                    if !text.isEmpty { entryContent = cleanInlineText(text) }
                case (.rss, "pubdate"), (.atom, "updated"), (.atom, "published"):
                    if entryUpdated == nil && !text.isEmpty { entryUpdated = text }
                case (.sitemap, "url"), (.sitemapIndex, "sitemap"), (.rss, "item"), (.atom, "entry"):
                    finalizeEntry()
                default:
                    break
                }
            } else {
                // Feed-level metadata
                switch (rootKind, local) {
                case (.rss, "title"), (.atom, "title"):
                    if feedTitle == nil && !text.isEmpty { feedTitle = cleanInlineText(text) }
                case (.rss, "description"), (.atom, "subtitle"):
                    if feedDescription == nil && !text.isEmpty { feedDescription = cleanInlineText(text) }
                default:
                    break
                }
            }

            if !elementStack.isEmpty {
                elementStack.removeLast()
            }
            textBuffer = ""
        }

        private func finalizeEntry() {
            defer { inEntry = false }
            guard let rawURL = entryAlternateURL ?? entryURL, !rawURL.isEmpty else { return }
            let resolvedURL = URLCanonicalizer.canonicalize(rawURL, relativeTo: baseURL)?.absoluteString
                ?? URL(string: rawURL, relativeTo: baseURL)?.absoluteString
                ?? rawURL
            let summary = entrySummary ?? entryContent
            entries.append(ParsedFeedEntry(
                title: entryTitle,
                url: resolvedURL,
                summary: summary,
                updatedAt: entryUpdated
            ))
        }

        func buildDocument() -> ParsedFeedDocument? {
            guard let kind = rootKind else { return nil }
            return ParsedFeedDocument(
                kind: kind,
                title: feedTitle,
                description: feedDescription,
                entries: entries
            )
        }

        private func localName(_ name: String) -> String {
            if let colon = name.lastIndex(of: ":") {
                return String(name[name.index(after: colon)...]).lowercased()
            }
            return name.lowercased()
        }

        private func cleanInlineText(_ raw: String) -> String {
            // Strip any embedded HTML tags from RSS/Atom summaries cleanly
            var result = ""
            result.reserveCapacity(raw.count)
            var inTag = false
            for ch in raw {
                if ch == "<" {
                    inTag = true
                    result.append(" ")
                } else if ch == ">" {
                    inTag = false
                } else if !inTag {
                    result.append(ch)
                }
            }
            let decoded = HTMLReadabilityConverter.decodeHTMLEntities(result)
            return decoded
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
        }
    }
}

// MARK: - Tier 1: GitHub `/docs` URL Converter & Trees API Resolver

/// Parsed GitHub repository target (`tree`, `blob`, or repository root).
public struct GitHubTarget: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable, Hashable {
        case tree
        case blob
        case repoRoot
    }

    public let owner: String
    public let repo: String
    public let branch: String
    public let subpath: String
    public let kind: Kind

    public init(owner: String, repo: String, branch: String, subpath: String, kind: Kind) {
        self.owner = owner
        self.repo = repo
        self.branch = branch
        self.subpath = subpath
        self.kind = kind
    }

    /// GitHub Git Trees API recursive endpoint for this repository & branch.
    public var treesAPIURL: URL {
        URL(string: "https://api.github.com/repos/\(owner)/\(repo)/git/trees/\(branch)?recursive=1")!
    }

    /// Converts a repository-relative file path into a `raw.githubusercontent.com` URL.
    public func rawContentURL(forPath relativePath: String) -> URL? {
        let cleaned = relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let encodedSegments = cleaned
            .split(separator: "/")
            .map { String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
            .joined(separator: "/")
        return URL(string: "https://raw.githubusercontent.com/\(owner)/\(repo)/\(branch)/\(encodedSegments)")
    }
}

/// Resolved Markdown files discovered under a GitHub `/docs` tree.
public struct GitHubDocsTreeResult: Codable, Sendable, Hashable {
    public let target: GitHubTarget
    public let treeSHA: String?
    public let relativeMarkdownPaths: [String]
    public let rawMarkdownURLs: [String]

    public init(
        target: GitHubTarget,
        treeSHA: String? = nil,
        relativeMarkdownPaths: [String],
        rawMarkdownURLs: [String]
    ) {
        self.target = target
        self.treeSHA = treeSHA
        self.relativeMarkdownPaths = relativeMarkdownPaths
        self.rawMarkdownURLs = rawMarkdownURLs
    }
}

/// Converts GitHub repository `/tree/...` and `/blob/...` documentation URLs to GitHub Trees API
/// and `raw.githubusercontent.com` `.md`/`.mdx` URLs (PRD FR-2.1 / FR-3.1).
public enum GitHubDocsResolver {
    private struct GitHubTreeResponse: Decodable {
        let sha: String?
        let tree: [TreeEntry]

        struct TreeEntry: Decodable {
            let path: String
            let type: String
            let sha: String?
        }
    }

    /// Parses `https://github.com/{org}/{repo}/tree/{branch}/{subpath}` or `/blob/{branch}/{file}`.
    public static func parseGitHubURL(_ url: URL) -> GitHubTarget? {
        guard let host = url.host?.lowercased(),
              host == "github.com" || host == "www.github.com" else {
            return nil
        }

        let segments = url.path
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        guard segments.count >= 2 else { return nil }

        let owner = segments[0]
        var repo = segments[1]
        if repo.hasSuffix(".git") {
            repo = String(repo.dropLast(4))
        }

        // Ignore non-repo GitHub sections
        let reservedOwners: Set<String> = ["orgs", "topics", "explore", "search", "settings", "login", "signup", "features", "pricing"]
        if reservedOwners.contains(owner.lowercased()) {
            return nil
        }

        if segments.count == 2 {
            return GitHubTarget(owner: owner, repo: repo, branch: "main", subpath: "", kind: .repoRoot)
        }

        let mode = segments[2].lowercased()
        if mode == "tree" && segments.count >= 4 {
            let branch = segments[3]
            let subpath = segments.dropFirst(4).joined(separator: "/")
            return GitHubTarget(owner: owner, repo: repo, branch: branch, subpath: subpath, kind: .tree)
        }

        if mode == "blob" && segments.count >= 5 {
            let branch = segments[3]
            let filepath = segments.dropFirst(4).joined(separator: "/")
            return GitHubTarget(owner: owner, repo: repo, branch: branch, subpath: filepath, kind: .blob)
        }

        return nil
    }

    /// Queries the GitHub Trees API for `target` and returns all `.md` / `.mdx` raw URLs under `target.subpath`.
    public static func resolveTree(
        _ target: GitHubTarget,
        transport: any HTTPTransport
    ) async throws -> GitHubDocsTreeResult {
        let request = HTTPRequest(
            url: target.treesAPIURL,
            method: .get,
            accept: "application/vnd.github+json"
        )
        let response = try await transport.send(request)
        try AntiBotDetector.verifyNoAntiBot(in: response)

        guard (200..<300).contains(response.statusCode) else {
            throw IngestionError.httpError(
                url: target.treesAPIURL.absoluteString,
                statusCode: response.statusCode
            )
        }

        let decoded: GitHubTreeResponse
        do {
            decoded = try JSONDecoder().decode(GitHubTreeResponse.self, from: response.body)
        } catch {
            throw IngestionError.extractionFailed(
                url: target.treesAPIURL.absoluteString,
                reason: "Invalid GitHub Trees API JSON: \(error.localizedDescription)"
            )
        }

        let normalizedPrefix = target.subpath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let matchedPaths = decoded.tree
            .filter { entry in
                guard entry.type == "blob" else { return false }
                let lowered = entry.path.lowercased()
                guard lowered.hasSuffix(".md") || lowered.hasSuffix(".mdx") else { return false }
                if normalizedPrefix.isEmpty {
                    return true
                }
                return entry.path == normalizedPrefix || entry.path.hasPrefix(normalizedPrefix + "/")
            }
            .map(\.path)
            .sorted()

        let rawURLs = matchedPaths.compactMap { target.rawContentURL(forPath: $0)?.absoluteString }
        return GitHubDocsTreeResult(
            target: target,
            treeSHA: decoded.sha,
            relativeMarkdownPaths: matchedPaths,
            rawMarkdownURLs: rawURLs
        )
    }
}
