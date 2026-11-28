import Foundation

/// Output of Tier 2 HTML readability extraction and Markdown conversion (PRD FR-3.1 / FR-3.2).
public struct HTMLConversionResult: Sendable, Hashable {
    public let title: String
    public let markdown: String
    public let wordCount: Int
    /// Ratio of anchor link text length to total readable text length inside main content (`0.0...1.0`).
    public let linkTextRatio: Double
    /// Canonicalized outbound document links discovered on the page.
    public let discoveredLinks: [String]

    public init(
        title: String,
        markdown: String,
        wordCount: Int,
        linkTextRatio: Double,
        discoveredLinks: [String]
    ) {
        self.title = title
        self.markdown = markdown
        self.wordCount = wordCount
        self.linkTextRatio = linkTextRatio
        self.discoveredLinks = discoveredLinks
    }
}

/// Fast pure-Swift HTML readability extractor and Markdown cleaner (Tier 2).
/// Strips navigation chrome (`<nav>`, `<header>`, `<footer>`, `<aside>`, `<script>`, `<style>`,
/// volatile timestamps/hashes) while faithfully preserving `H1`–`H6` hierarchy, GFM tables,
/// inline code, links, lists, blockquotes, and fenced code blocks with language tags.
public enum HTMLReadabilityConverter {
    private static let voidTags: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input",
        "link", "meta", "param", "source", "track", "wbr"
    ]

    private static let rawTextTags: Set<String> = [
        "script", "style", "noscript", "template", "textarea", "title"
    ]

    private static let alwaysStrippedTags: Set<String> = [
        "script", "style", "noscript", "template", "svg", "canvas",
        "iframe", "nav", "footer", "aside", "form", "button",
        "select", "option", "dialog", "menu", "menuitem"
    ]

    private static let strippedAriaRoles: Set<String> = [
        "navigation", "banner", "contentinfo", "complementary",
        "search", "dialog", "alertdialog", "menubar", "toolbar"
    ]

    private static let boilerplateClassTokens: [String] = [
        "navbar", "nav-bar", "site-nav", "top-nav", "main-nav", "subnav",
        "sidebar", "side-bar", "toc-sidebar", "right-rail", "left-rail",
        "breadcrumb", "breadcrumbs",
        "site-header", "page-header-nav", "site-footer", "page-footer", "doc-footer",
        "cookie-banner", "cookie-consent", "gdpr-banner",
        "newsletter", "subscribe-box", "social-share", "share-buttons",
        "advertisement", "ad-banner", "promo-banner",
        "last-updated", "build-timestamp", "build-meta", "page-timestamp", "volatile-meta"
    ]

    private static let positiveContentTokens: [String] = [
        "article", "content", "doc-content", "docs", "documentation",
        "markdown", "prose", "post-body", "entry-content", "main-content", "guide"
    ]

    /// Converts raw HTML into clean canonical Markdown along with readability metrics and outbound links.
    public static func convert(
        html: String,
        baseURL: URL? = nil,
        sectionProcessor: MarkdownSectionProcessor = MarkdownSectionProcessor()
    ) -> HTMLConversionResult {
        let root = HTMLParser.parse(html)

        // 1. Discover title metadata before stripping
        let metaTitle = extractTitleMetadata(from: root)

        // 2. Collect outbound links from document body (prioritizing main content, falling back to full body)
        let selectedRoot = selectMainContentNode(from: root) ?? findFirstTag("body", in: root) ?? root
        let discoveredLinks = collectLinks(from: selectedRoot, fallbackRoot: root, baseURL: baseURL)

        // 3. Measure link-text ratio on the selected main content (excluding stripped chrome)
        let linkStats = measureTextAndLinkChars(in: selectedRoot, insideArticleOrMain: isArticleOrMain(selectedRoot))
        let linkTextRatio: Double = linkStats.totalChars > 0
            ? min(1.0, Double(linkStats.linkChars) / Double(linkStats.totalChars))
            : 0.0

        // 4. Serialize clean Markdown
        var serializer = MarkdownSerializer(baseURL: baseURL)
        serializer.serializeChildren(of: selectedRoot, insideArticleOrMain: isArticleOrMain(selectedRoot))
        let rawMarkdown = serializer.output

        var normalizedMarkdown = sectionProcessor.normalize(rawMarkdown, stripVolatileLines: true)

        // 5. Resolve final title (prefer first H1 in serialized Markdown, else <meta og:title> / <title>)
        let h1Title = extractFirstH1(from: normalizedMarkdown)
        let finalTitle = h1Title
            ?? metaTitle
            ?? baseURL?.lastPathComponent.nilIfEmpty
            ?? baseURL?.host
            ?? "Untitled Document"

        // Prepend H1 title if content had no H1 heading and title is meaningful
        if h1Title == nil && !normalizedMarkdown.isEmpty && !finalTitle.isEmpty {
            normalizedMarkdown = "# \(finalTitle)\n\n\(normalizedMarkdown)"
            normalizedMarkdown = sectionProcessor.normalize(normalizedMarkdown, stripVolatileLines: true)
        }

        let wordCount = countReadableWords(in: normalizedMarkdown)

        return HTMLConversionResult(
            title: finalTitle,
            markdown: normalizedMarkdown,
            wordCount: wordCount,
            linkTextRatio: linkTextRatio,
            discoveredLinks: discoveredLinks
        )
    }

    /// Decodes standard named, decimal (`&#123;`), and hex (`&#x1F4A1;`) HTML entities.
    public static func decodeHTMLEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }

        var output = ""
        output.reserveCapacity(text.count)
        var idx = text.startIndex

        while idx < text.endIndex {
            if text[idx] == "&" {
                let searchLimit = text.index(idx, offsetBy: min(12, text.distance(from: idx, to: text.endIndex)))
                if let semi = text[idx..<searchLimit].firstIndex(of: ";") {
                    let entity = String(text[text.index(after: idx)..<semi])
                    if let decoded = decodeSingleEntity(entity) {
                        output.append(decoded)
                        idx = text.index(after: semi)
                        continue
                    }
                }
            }
            output.append(text[idx])
            idx = text.index(after: idx)
        }
        return output
    }

    /// Counts readable words in Markdown (ignoring code fence markers and link URL targets).
    public static func countReadableWords(in markdown: String) -> Int {
        // Replace markdown links `[label](url)` with `label` so long URLs don't inflate word counts
        var cleaned = markdown
        if let linkRegex = try? NSRegularExpression(pattern: #"\[([^\]]+)\]\([^\)]+\)"#) {
            let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
            cleaned = linkRegex.stringByReplacingMatches(in: cleaned, options: [], range: range, withTemplate: "$1")
        }

        var count = 0
        var inWord = false
        for scalar in cleaned.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                if !inWord {
                    count += 1
                    inWord = true
                }
            } else {
                inWord = false
            }
        }
        return count
    }

    // MARK: - Lightweight DOM Node & Parser

    private final class HTMLNode {
        enum Kind {
            case document
            case element(tag: String, attributes: [String: String])
            case text(String)
        }

        let kind: Kind
        weak var parent: HTMLNode?
        var children: [HTMLNode] = []

        init(kind: Kind, parent: HTMLNode? = nil) {
            self.kind = kind
            self.parent = parent
        }

        var tagName: String? {
            if case .element(let tag, _) = kind { return tag }
            return nil
        }

        var attributes: [String: String] {
            if case .element(_, let attrs) = kind { return attrs }
            return [:]
        }

        func attr(_ name: String) -> String? {
            attributes[name.lowercased()]
        }

        var plainText: String {
            switch kind {
            case .text(let value):
                return value
            case .document, .element:
                return children.map(\.plainText).joined()
            }
        }
    }

    private enum HTMLParser {
        static func parse(_ html: String) -> HTMLNode {
            let root = HTMLNode(kind: .document)
            var stack: [HTMLNode] = [root]

            let scalars = Array(html.unicodeScalars)
            let count = scalars.count
            var i = 0

            func currentParent() -> HTMLNode {
                stack.last ?? root
            }

            func appendText(_ raw: String, decode: Bool = true) {
                guard !raw.isEmpty else { return }
                let value = decode ? HTMLReadabilityConverter.decodeHTMLEntities(raw) : raw
                let node = HTMLNode(kind: .text(value), parent: currentParent())
                currentParent().children.append(node)
            }

            while i < count {
                if scalars[i] == "<" {
                    // Comment `<!-- ... -->`
                    if i + 3 < count && scalars[i + 1] == "!" && scalars[i + 2] == "-" && scalars[i + 3] == "-" {
                        i += 4
                        while i + 2 < count && !(scalars[i] == "-" && scalars[i + 1] == "-" && scalars[i + 2] == ">") {
                            i += 1
                        }
                        i = min(count, i + 3)
                        continue
                    }

                    // DOCTYPE / declaration `<!...>` or processing instruction `<?...>`
                    if i + 1 < count && (scalars[i + 1] == "!" || scalars[i + 1] == "?") {
                        while i < count && scalars[i] != ">" {
                            i += 1
                        }
                        if i < count { i += 1 }
                        continue
                    }

                    // Closing tag `</tag>`
                    if i + 1 < count && scalars[i + 1] == "/" {
                        i += 2
                        let nameStart = i
                        while i < count && scalars[i] != ">" && !isASCIIWhitespace(scalars[i]) {
                            i += 1
                        }
                        let closingTag = String(String.UnicodeScalarView(scalars[nameStart..<i])).lowercased()
                        while i < count && scalars[i] != ">" {
                            i += 1
                        }
                        if i < count { i += 1 }

                        // Pop up to matching open tag if present on stack
                        if let matchIdx = stack.lastIndex(where: { $0.tagName == closingTag }), matchIdx > 0 {
                            stack.removeSubrange(matchIdx..<stack.count)
                        }
                        continue
                    }

                    // Opening tag `<tag attr="val" ...>`
                    if i + 1 < count && isASCIILetter(scalars[i + 1]) {
                        i += 1
                        let nameStart = i
                        while i < count && !isASCIIWhitespace(scalars[i]) && scalars[i] != ">" && scalars[i] != "/" {
                            i += 1
                        }
                        let tagName = String(String.UnicodeScalarView(scalars[nameStart..<i])).lowercased()

                        var attributes: [String: String] = [:]
                        var selfClosing = false

                        while i < count {
                            while i < count && isASCIIWhitespace(scalars[i]) { i += 1 }
                            if i >= count { break }
                            if scalars[i] == ">" {
                                i += 1
                                break
                            }
                            if scalars[i] == "/" {
                                selfClosing = true
                                i += 1
                                if i < count && scalars[i] == ">" {
                                    i += 1
                                    break
                                }
                                continue
                            }

                            let attrStart = i
                            while i < count && !isASCIIWhitespace(scalars[i]) && scalars[i] != "=" && scalars[i] != ">" && scalars[i] != "/" {
                                i += 1
                            }
                            let attrName = String(String.UnicodeScalarView(scalars[attrStart..<i])).lowercased()
                            while i < count && isASCIIWhitespace(scalars[i]) { i += 1 }

                            var attrValue = ""
                            if i < count && scalars[i] == "=" {
                                i += 1
                                while i < count && isASCIIWhitespace(scalars[i]) { i += 1 }
                                if i < count && (scalars[i] == "\"" || scalars[i] == "'") {
                                    let quote = scalars[i]
                                    i += 1
                                    let valStart = i
                                    while i < count && scalars[i] != quote {
                                        i += 1
                                    }
                                    attrValue = HTMLReadabilityConverter.decodeHTMLEntities(
                                        String(String.UnicodeScalarView(scalars[valStart..<i]))
                                    )
                                    if i < count { i += 1 }
                                } else {
                                    let valStart = i
                                    while i < count && !isASCIIWhitespace(scalars[i]) && scalars[i] != ">" {
                                        i += 1
                                    }
                                    attrValue = HTMLReadabilityConverter.decodeHTMLEntities(
                                        String(String.UnicodeScalarView(scalars[valStart..<i]))
                                    )
                                }
                            }
                            if !attrName.isEmpty {
                                attributes[attrName] = attrValue
                            }
                        }

                        // Auto-close implicitly closed sibling elements (`<p>`, `<li>`, `<td>`, `<th>`, `<tr>`)
                        autoCloseImplicitElements(forOpening: tagName, stack: &stack)

                        let element = HTMLNode(
                            kind: .element(tag: tagName, attributes: attributes),
                            parent: currentParent()
                        )
                        currentParent().children.append(element)

                        if !selfClosing && !HTMLReadabilityConverter.voidTags.contains(tagName) {
                            if HTMLReadabilityConverter.rawTextTags.contains(tagName) {
                                // Consume raw text until matching `</tagName>`
                                let rawStart = i
                                let closingNeedle = "</\(tagName)"
                                let needleScalars = Array(closingNeedle.unicodeScalars)
                                while i < count {
                                    if matchesCaseInsensitive(scalars: scalars, at: i, needle: needleScalars) {
                                        break
                                    }
                                    i += 1
                                }
                                let rawContent = String(String.UnicodeScalarView(scalars[rawStart..<i]))
                                if tagName == "title" || tagName == "textarea" {
                                    let textNode = HTMLNode(
                                        kind: .text(HTMLReadabilityConverter.decodeHTMLEntities(rawContent)),
                                        parent: element
                                    )
                                    element.children.append(textNode)
                                }
                                // Skip past closing tag `</tagName>`
                                while i < count && scalars[i] != ">" { i += 1 }
                                if i < count { i += 1 }
                            } else {
                                stack.append(element)
                            }
                        }
                        continue
                    }

                    // Stray `<` character: treat as literal text
                    appendText("<", decode: false)
                    i += 1
                } else {
                    let textStart = i
                    while i < count && scalars[i] != "<" {
                        i += 1
                    }
                    let rawText = String(String.UnicodeScalarView(scalars[textStart..<i]))
                    appendText(rawText, decode: true)
                }
            }

            return root
        }

        private static func autoCloseImplicitElements(forOpening tag: String, stack: inout [HTMLNode]) {
            guard let topTag = stack.last?.tagName else { return }
            if topTag == "p" && ["p", "div", "section", "article", "h1", "h2", "h3", "h4", "h5", "h6", "ul", "ol", "pre", "table", "blockquote", "hr"].contains(tag) {
                stack.removeLast()
            } else if topTag == "li" && tag == "li" {
                stack.removeLast()
            } else if (topTag == "td" || topTag == "th") && (tag == "td" || tag == "th" || tag == "tr") {
                stack.removeLast()
            } else if topTag == "tr" && tag == "tr" {
                stack.removeLast()
            }
        }

        private static func isASCIIWhitespace(_ scalar: UnicodeScalar) -> Bool {
            scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\r" || scalar == "\u{0C}"
        }

        private static func isASCIILetter(_ scalar: UnicodeScalar) -> Bool {
            (scalar.value >= 65 && scalar.value <= 90) || (scalar.value >= 97 && scalar.value <= 122)
        }

        private static func matchesCaseInsensitive(
            scalars: [UnicodeScalar],
            at index: Int,
            needle: [UnicodeScalar]
        ) -> Bool {
            guard index + needle.count <= scalars.count else { return false }
            for offset in 0..<needle.count {
                let a = scalars[index + offset].value
                let b = needle[offset].value
                let lowerA = (a >= 65 && a <= 90) ? (a + 32) : a
                if lowerA != b { return false }
            }
            return true
        }
    }

    // MARK: - Readability Content Selection & Chrome Filtering

    private static func isArticleOrMain(_ node: HTMLNode) -> Bool {
        guard let tag = node.tagName else { return false }
        return tag == "article" || tag == "main" || node.attr("role")?.lowercased() == "main"
    }

    private static func shouldStripElement(_ node: HTMLNode, insideArticleOrMain: Bool) -> Bool {
        guard let tag = node.tagName else { return false }

        if alwaysStrippedTags.contains(tag) {
            return true
        }

        if tag == "header" {
            // Strip all site/page headers; preserve an article-internal `<header>` ONLY if it has an `<h1>` and no `<nav>`.
            if !insideArticleOrMain {
                return true
            }
            let hasH1 = findFirstTag("h1", in: node) != nil
            let hasNav = findFirstTag("nav", in: node) != nil
            if !hasH1 || hasNav {
                return true
            }
        }

        if node.attributes["hidden"] != nil {
            return true
        }
        if node.attr("aria-hidden")?.lowercased() == "true" {
            return true
        }
        if let role = node.attr("role")?.lowercased(), strippedAriaRoles.contains(role) {
            return true
        }
        if let style = node.attr("style")?.lowercased().replacingOccurrences(of: " ", with: ""),
           style.contains("display:none") || style.contains("visibility:hidden") {
            return true
        }

        // Check boilerplate class/id markers (never strip `<main>` or `<article>` itself)
        if tag != "main" && tag != "article" && tag != "body" && tag != "html" {
            let classAndID = ((node.attr("class") ?? "") + " " + (node.attr("id") ?? "")).lowercased()
            if !classAndID.trimmingCharacters(in: .whitespaces).isEmpty {
                for token in boilerplateClassTokens where classAndID.contains(token) {
                    // Guard against stripping large primary content containers accidentally named e.g. `with-sidebar`
                    if classAndID.contains("with-sidebar") || classAndID.contains("has-sidebar") {
                        continue
                    }
                    return true
                }
            }
        }

        return false
    }

    private static func selectMainContentNode(from root: HTMLNode) -> HTMLNode? {
        // 1. Prefer explicit semantic `<article>`, `<main>`, or `[role="main"]` with meaningful content
        var semanticCandidates: [HTMLNode] = []
        collectMatchingNodes(in: root, into: &semanticCandidates) { node in
            guard let tag = node.tagName else { return false }
            return tag == "article" || tag == "main" || node.attr("role")?.lowercased() == "main"
        }

        if let bestSemantic = semanticCandidates
            .map({ ($0, scoreContainer($0)) })
            .sorted(by: { $0.1 > $1.1 })
            .first, bestSemantic.1 > 20 {
            return bestSemantic.0
        }

        // 2. Score `<div>` / `<section>` readability containers
        var genericCandidates: [HTMLNode] = []
        collectMatchingNodes(in: root, into: &genericCandidates) { node in
            guard let tag = node.tagName else { return false }
            return (tag == "div" || tag == "section") && !shouldStripElement(node, insideArticleOrMain: false)
        }

        if let bestGeneric = genericCandidates
            .map({ ($0, scoreContainer($0)) })
            .sorted(by: { $0.1 > $1.1 })
            .first, bestGeneric.1 > 40 {
            return bestGeneric.0
        }

        return findFirstTag("body", in: root)
    }

    private static func scoreContainer(_ node: HTMLNode) -> Double {
        let stats = measureTextAndLinkChars(in: node, insideArticleOrMain: isArticleOrMain(node))
        guard stats.totalChars >= 25 else { return 0 }

        var score = Double(stats.totalChars) * 0.1 + Double(stats.paragraphCount) * 25.0 + Double(stats.codeBlockCount) * 35.0
        let classAndID = ((node.attr("class") ?? "") + " " + (node.attr("id") ?? "")).lowercased()
        for positive in positiveContentTokens where classAndID.contains(positive) {
            score += 40.0
        }
        if node.tagName == "article" || node.tagName == "main" {
            score += 50.0
        }
        let linkRatio = Double(stats.linkChars) / Double(max(1, stats.totalChars))
        score *= (1.0 - min(0.85, linkRatio))
        return score
    }

    private struct TextLinkStats {
        var totalChars: Int = 0
        var linkChars: Int = 0
        var paragraphCount: Int = 0
        var codeBlockCount: Int = 0
    }

    private static func measureTextAndLinkChars(
        in node: HTMLNode,
        insideArticleOrMain: Bool,
        insideLink: Bool = false
    ) -> TextLinkStats {
        var stats = TextLinkStats()
        func walk(_ current: HTMLNode, inArticle: Bool, inAnchor: Bool) {
            switch current.kind {
            case .text(let value):
                let collapsed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !collapsed.isEmpty {
                    stats.totalChars += collapsed.count
                    if inAnchor {
                        stats.linkChars += collapsed.count
                    }
                }
            case .document:
                for child in current.children {
                    walk(child, inArticle: inArticle, inAnchor: inAnchor)
                }
            case .element(let tag, _):
                let nextInArticle = inArticle || tag == "article" || tag == "main"
                if shouldStripElement(current, insideArticleOrMain: nextInArticle) {
                    return
                }
                if tag == "p" { stats.paragraphCount += 1 }
                if tag == "pre" { stats.codeBlockCount += 1 }
                let nextAnchor = inAnchor || (tag == "a" && current.attr("href") != nil)
                for child in current.children {
                    walk(child, inArticle: nextInArticle, inAnchor: nextAnchor)
                }
            }
        }
        walk(node, inArticle: insideArticleOrMain, inAnchor: insideLink)
        return stats
    }

    private static func collectLinks(
        from primaryRoot: HTMLNode,
        fallbackRoot: HTMLNode,
        baseURL: URL?
    ) -> [String] {
        var seen: Set<String> = []
        var links: [String] = []

        func visit(_ node: HTMLNode) {
            if let tag = node.tagName {
                if tag == "script" || tag == "style" || tag == "noscript" || tag == "svg" {
                    return
                }
                if tag == "a", let href = node.attr("href") {
                    let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty && !trimmed.hasPrefix("#") && !trimmed.lowercased().hasPrefix("javascript:") && !trimmed.lowercased().hasPrefix("mailto:") {
                        if let canonical = URLCanonicalizer.canonicalize(trimmed, relativeTo: baseURL)?.absoluteString {
                            if seen.insert(canonical).inserted {
                                links.append(canonical)
                            }
                        }
                    }
                }
            }
            for child in node.children {
                visit(child)
            }
        }

        visit(primaryRoot)
        if links.isEmpty && primaryRoot !== fallbackRoot {
            visit(fallbackRoot)
        }
        return links
    }

    private static func extractTitleMetadata(from root: HTMLNode) -> String? {
        // Prefer <meta property="og:title"> or <meta name="title">
        var metaNodes: [HTMLNode] = []
        collectMatchingNodes(in: root, into: &metaNodes) { $0.tagName == "meta" }
        for meta in metaNodes {
            let prop = (meta.attr("property") ?? meta.attr("name") ?? "").lowercased()
            if (prop == "og:title" || prop == "twitter:title"),
               let content = meta.attr("content")?.trimmingCharacters(in: .whitespacesAndNewlines),
               !content.isEmpty {
                return content
            }
        }

        if let titleNode = findFirstTag("title", in: root) {
            let raw = titleNode.plainText
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            if !raw.isEmpty {
                return raw
            }
        }
        return nil
    }

    private static func extractFirstH1(from markdown: String) -> String? {
        for line in markdown.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("# ") {
                let title = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if !title.isEmpty { return title }
            }
        }
        return nil
    }

    private static func findFirstTag(_ targetTag: String, in node: HTMLNode) -> HTMLNode? {
        if node.tagName == targetTag { return node }
        for child in node.children {
            if let match = findFirstTag(targetTag, in: child) {
                return match
            }
        }
        return nil
    }

    private static func collectMatchingNodes(
        in node: HTMLNode,
        into results: inout [HTMLNode],
        predicate: (HTMLNode) -> Bool
    ) {
        if predicate(node) {
            results.append(node)
        }
        for child in node.children {
            collectMatchingNodes(in: child, into: &results, predicate: predicate)
        }
    }

    // MARK: - Markdown Serializer

    private struct MarkdownSerializer {
        let baseURL: URL?
        var output: String = ""

        init(baseURL: URL?) {
            self.baseURL = baseURL
        }

        mutating func serializeChildren(of node: HTMLNode, insideArticleOrMain: Bool, listDepth: Int = 0) {
            for child in node.children {
                serializeBlock(child, insideArticleOrMain: insideArticleOrMain, listDepth: listDepth)
            }
        }

        private mutating func serializeBlock(_ node: HTMLNode, insideArticleOrMain: Bool, listDepth: Int) {
            switch node.kind {
            case .text(let value):
                let collapsed = collapseInlineWhitespace(value).trimmingCharacters(in: .whitespacesAndNewlines)
                if !collapsed.isEmpty {
                    appendBlock(collapsed)
                }
            case .document:
                serializeChildren(of: node, insideArticleOrMain: insideArticleOrMain, listDepth: listDepth)
            case .element(let tag, _):
                let inArticle = insideArticleOrMain || tag == "article" || tag == "main"
                if HTMLReadabilityConverter.shouldStripElement(node, insideArticleOrMain: inArticle) {
                    return
                }

                switch tag {
                case "h1", "h2", "h3", "h4", "h5", "h6":
                    let level = Int(tag.dropFirst()) ?? 1
                    let headingText = serializeHeadingText(node)
                    if !headingText.isEmpty {
                        appendBlock("\(String(repeating: "#", count: level)) \(headingText)")
                    }
                case "p":
                    let text = serializeInlineChildren(of: node, insideArticleOrMain: inArticle)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty {
                        appendBlock(text)
                    }
                case "pre":
                    let block = serializeCodeBlock(node)
                    if !block.isEmpty {
                        appendBlock(block)
                    }
                case "blockquote":
                    var inner = MarkdownSerializer(baseURL: baseURL)
                    inner.serializeChildren(of: node, insideArticleOrMain: inArticle, listDepth: listDepth)
                    let trimmed = inner.output.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        let quoted = trimmed
                            .components(separatedBy: "\n")
                            .map { $0.isEmpty ? ">" : "> \($0)" }
                            .joined(separator: "\n")
                        appendBlock(quoted)
                    }
                case "ul":
                    let listText = serializeList(node, ordered: false, insideArticleOrMain: inArticle, depth: listDepth)
                    if !listText.isEmpty {
                        appendBlock(listText)
                    }
                case "ol":
                    let listText = serializeList(node, ordered: true, insideArticleOrMain: inArticle, depth: listDepth)
                    if !listText.isEmpty {
                        appendBlock(listText)
                    }
                case "table":
                    let tableMarkdown = serializeTable(node, insideArticleOrMain: inArticle)
                    if !tableMarkdown.isEmpty {
                        appendBlock(tableMarkdown)
                    }
                case "hr":
                    appendBlock("---")
                case "br":
                    output.append("\n")
                case "dl":
                    var lines: [String] = []
                    for child in node.children {
                        if child.tagName == "dt" {
                            let term = serializeInlineChildren(of: child, insideArticleOrMain: inArticle)
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                            if !term.isEmpty { lines.append("**\(term)**") }
                        } else if child.tagName == "dd" {
                            let def = serializeInlineChildren(of: child, insideArticleOrMain: inArticle)
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                            if !def.isEmpty { lines.append(": \(def)") }
                        }
                    }
                    if !lines.isEmpty {
                        appendBlock(lines.joined(separator: "\n"))
                    }
                case "a", "strong", "b", "em", "i", "code", "del", "s", "span", "small", "sub", "sup", "mark", "kbd", "samp", "time", "abbr":
                    // Inline element appearing directly at block level
                    let inline = serializeInline(node, insideArticleOrMain: inArticle)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !inline.isEmpty {
                        appendBlock(inline)
                    }
                default:
                    // Generic container (`div`, `section`, `main`, `article`, `figure`, `details`, `header` w/ h1)
                    if hasBlockChildren(node) {
                        serializeChildren(of: node, insideArticleOrMain: inArticle, listDepth: listDepth)
                    } else {
                        let inline = serializeInlineChildren(of: node, insideArticleOrMain: inArticle)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if !inline.isEmpty {
                            appendBlock(inline)
                        }
                    }
                }
            }
        }

        private func hasBlockChildren(_ node: HTMLNode) -> Bool {
            let blockTags: Set<String> = [
                "div", "section", "article", "main", "header", "p", "pre",
                "h1", "h2", "h3", "h4", "h5", "h6", "ul", "ol", "table",
                "blockquote", "hr", "dl", "figure", "details"
            ]
            return node.children.contains { child in
                guard let tag = child.tagName else { return false }
                return blockTags.contains(tag)
            }
        }

        private mutating func appendBlock(_ block: String) {
            if !output.isEmpty {
                if !output.hasSuffix("\n\n") {
                    output.append(output.hasSuffix("\n") ? "\n" : "\n\n")
                }
            }
            output.append(block)
        }

        private func serializeHeadingText(_ node: HTMLNode) -> String {
            var parts: [String] = []
            for child in node.children {
                if child.tagName == "a" {
                    let cls = (child.attr("class") ?? "").lowercased()
                    let text = child.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if cls.contains("anchor") || cls.contains("headerlink") || text == "#" || text == "¶" || text == "§" || text.isEmpty {
                        continue
                    }
                    parts.append(text)
                } else {
                    parts.append(serializeInline(child, insideArticleOrMain: true))
                }
            }
            let joined = collapseInlineWhitespace(parts.joined()).trimmingCharacters(in: .whitespacesAndNewlines)
            return joined
                .replacingOccurrences(of: " ¶", with: "")
                .replacingOccurrences(of: " #", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        private func serializeCodeBlock(_ preNode: HTMLNode) -> String {
            // Find nested `<code>` if present
            let codeNode = HTMLReadabilityConverter.findFirstTag("code", in: preNode)
            let language = detectCodeLanguage(codeNode: codeNode, preNode: preNode)

            let rawCode = extractPreformattedText(from: codeNode ?? preNode)
            var trimmedCode = rawCode
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            if trimmedCode.hasPrefix("\n") {
                trimmedCode.removeFirst()
            }
            while trimmedCode.hasSuffix("\n") {
                trimmedCode.removeLast()
            }
            guard !trimmedCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return ""
            }

            let fence = trimmedCode.contains("```") ? "````" : "```"
            return "\(fence)\(language)\n\(trimmedCode)\n\(fence)"
        }

        private func extractPreformattedText(from node: HTMLNode) -> String {
            switch node.kind {
            case .text(let value):
                return value
            case .document:
                return node.children.map(extractPreformattedText).joined()
            case .element(let tag, _):
                if tag == "br" { return "\n" }
                if tag == "button" { return "" } // Ignore "Copy" buttons inside code wrappers
                return node.children.map(extractPreformattedText).joined()
            }
        }

        private func detectCodeLanguage(codeNode: HTMLNode?, preNode: HTMLNode) -> String {
            let candidates: [HTMLNode?] = [codeNode, preNode, preNode.parent]
            for candidate in candidates {
                guard let node = candidate else { continue }
                for attrName in ["data-language", "data-lang", "lang"] {
                    if let val = node.attr(attrName)?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !val.isEmpty,
                       let normalized = sanitizeLanguageTag(val) {
                        return normalized
                    }
                }
                if let cls = node.attr("class"), !cls.isEmpty {
                    if let lang = parseLanguageFromClassList(cls) {
                        return lang
                    }
                }
            }
            return ""
        }

        private func parseLanguageFromClassList(_ classList: String) -> String? {
            let tokens = classList.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            for token in tokens {
                let lower = token.lowercased()
                let prefixes = ["language-", "lang-", "highlight-source-", "source-", "brush:"]
                for prefix in prefixes where lower.hasPrefix(prefix) {
                    let raw = String(lower.dropFirst(prefix.count))
                    if let sanitized = sanitizeLanguageTag(raw) {
                        return sanitized
                    }
                }
            }
            return nil
        }

        private func sanitizeLanguageTag(_ raw: String) -> String? {
            let lowered = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !lowered.isEmpty, lowered != "none", lowered != "plaintext", lowered != "text" else {
                return lowered == "plaintext" || lowered == "text" ? "text" : nil
            }
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "+#-_."))
            let filtered = String(lowered.unicodeScalars.filter { allowed.contains($0) })
            return filtered.isEmpty ? nil : filtered
        }

        private func serializeList(_ listNode: HTMLNode, ordered: Bool, insideArticleOrMain: Bool, depth: Int) -> String {
            var lines: [String] = []
            let indent = String(repeating: "  ", count: depth)
            var itemIndex = 1

            for child in listNode.children {
                guard child.tagName == "li" else { continue }
                let marker = ordered ? "\(itemIndex). " : "- "
                itemIndex += 1

                var inlineParts: [String] = []
                var nestedListBlocks: [String] = []

                for liChild in child.children {
                    if liChild.tagName == "ul" {
                        let nested = serializeList(liChild, ordered: false, insideArticleOrMain: insideArticleOrMain, depth: depth + 1)
                        if !nested.isEmpty { nestedListBlocks.append(nested) }
                    } else if liChild.tagName == "ol" {
                        let nested = serializeList(liChild, ordered: true, insideArticleOrMain: insideArticleOrMain, depth: depth + 1)
                        if !nested.isEmpty { nestedListBlocks.append(nested) }
                    } else if liChild.tagName == "p" {
                        let text = serializeInlineChildren(of: liChild, insideArticleOrMain: insideArticleOrMain)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if !text.isEmpty { inlineParts.append(text) }
                    } else {
                        inlineParts.append(serializeInline(liChild, insideArticleOrMain: insideArticleOrMain))
                    }
                }

                let itemText = collapseInlineWhitespace(inlineParts.joined())
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !itemText.isEmpty {
                    lines.append("\(indent)\(marker)\(itemText)")
                }
                for nested in nestedListBlocks {
                    lines.append(nested)
                }
            }

            return lines.joined(separator: "\n")
        }

        private func serializeTable(_ tableNode: HTMLNode, insideArticleOrMain: Bool) -> String {
            var rows: [(cells: [String], alignments: [String], isHeader: Bool)] = []

            func collectRows(from node: HTMLNode, inThead: Bool) {
                for child in node.children {
                    guard let tag = child.tagName else { continue }
                    if tag == "thead" {
                        collectRows(from: child, inThead: true)
                    } else if tag == "tbody" || tag == "tfoot" {
                        collectRows(from: child, inThead: false)
                    } else if tag == "tr" {
                        var cells: [String] = []
                        var alignments: [String] = []
                        var allTH = true
                        for cell in child.children {
                            guard let cellTag = cell.tagName, cellTag == "th" || cellTag == "td" else { continue }
                            if cellTag != "th" { allTH = false }
                            let rawCell = serializeInlineChildren(of: cell, insideArticleOrMain: insideArticleOrMain)
                                .replacingOccurrences(of: "\n", with: " ")
                                .replacingOccurrences(of: "|", with: "\\|")
                            let cleanedCell = collapseInlineWhitespace(rawCell).trimmingCharacters(in: .whitespaces)
                            cells.append(cleanedCell)

                            let align = (cell.attr("align") ?? "").lowercased()
                            switch align {
                            case "center": alignments.append(":---:")
                            case "right": alignments.append("---:")
                            case "left": alignments.append(":---")
                            default: alignments.append("---")
                            }
                        }
                        if !cells.isEmpty {
                            rows.append((cells, alignments, inThead || allTH))
                        }
                    }
                }
            }

            collectRows(from: tableNode, inThead: false)
            guard !rows.isEmpty else { return "" }

            let columnCount = rows.map { $0.cells.count }.max() ?? 0
            guard columnCount > 0 else { return "" }

            func padRow(_ cells: [String]) -> String {
                var padded = cells
                while padded.count < columnCount { padded.append("") }
                return "| " + padded.joined(separator: " | ") + " |"
            }

            let headerRow = rows[0]
            var alignments = headerRow.alignments
            while alignments.count < columnCount { alignments.append("---") }

            var lines: [String] = []
            lines.append(padRow(headerRow.cells))
            lines.append("| " + alignments.joined(separator: " | ") + " |")
            for row in rows.dropFirst() {
                lines.append(padRow(row.cells))
            }
            return lines.joined(separator: "\n")
        }

        private func serializeInlineChildren(of node: HTMLNode, insideArticleOrMain: Bool) -> String {
            node.children.map { serializeInline($0, insideArticleOrMain: insideArticleOrMain) }.joined()
        }

        private func serializeInline(_ node: HTMLNode, insideArticleOrMain: Bool) -> String {
            switch node.kind {
            case .text(let value):
                return collapseInlineWhitespace(value)
            case .document:
                return serializeInlineChildren(of: node, insideArticleOrMain: insideArticleOrMain)
            case .element(let tag, _):
                if HTMLReadabilityConverter.shouldStripElement(node, insideArticleOrMain: insideArticleOrMain) {
                    return ""
                }
                switch tag {
                case "br":
                    return "\n"
                case "code", "kbd", "samp":
                    let raw = node.plainText.trimmingCharacters(in: .newlines)
                    guard !raw.isEmpty else { return "" }
                    if raw.contains("`") {
                        return "`` \(raw) ``"
                    }
                    return "`\(raw)`"
                case "strong", "b":
                    let inner = serializeInlineChildren(of: node, insideArticleOrMain: insideArticleOrMain)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    return inner.isEmpty ? "" : "**\(inner)**"
                case "em", "i":
                    let inner = serializeInlineChildren(of: node, insideArticleOrMain: insideArticleOrMain)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    return inner.isEmpty ? "" : "*\(inner)*"
                case "del", "s":
                    let inner = serializeInlineChildren(of: node, insideArticleOrMain: insideArticleOrMain)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    return inner.isEmpty ? "" : "~~\(inner)~~"
                case "a":
                    let inner = serializeInlineChildren(of: node, insideArticleOrMain: insideArticleOrMain)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !inner.isEmpty else { return "" }
                    if let href = node.attr("href")?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !href.isEmpty,
                       !href.lowercased().hasPrefix("javascript:") {
                        let resolved: String
                        if href.hasPrefix("#") {
                            return inner
                        } else if let abs = URL(string: href, relativeTo: baseURL)?.absoluteString {
                            resolved = abs
                        } else {
                            resolved = href
                        }
                        return "[\(inner)](\(resolved))"
                    }
                    return inner
                case "img":
                    if let alt = node.attr("alt")?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !alt.isEmpty,
                       let src = node.attr("src")?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !src.isEmpty {
                        let resolved = URL(string: src, relativeTo: baseURL)?.absoluteString ?? src
                        return "![\(alt)](\(resolved))"
                    }
                    return ""
                case "pre":
                    return "\n" + serializeCodeBlock(node) + "\n"
                default:
                    return serializeInlineChildren(of: node, insideArticleOrMain: insideArticleOrMain)
                }
            }
        }

        private func collapseInlineWhitespace(_ value: String) -> String {
            var result = ""
            result.reserveCapacity(value.count)
            var lastWasSpace = false
            for ch in value {
                if ch.isWhitespace {
                    if !lastWasSpace {
                        result.append(" ")
                        lastWasSpace = true
                    }
                } else {
                    result.append(ch)
                    lastWasSpace = false
                }
            }
            return result
        }
    }

    // MARK: - Entity Decoding

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
        "nbsp": " ", "mdash": "—", "ndash": "–", "hellip": "…",
        "copy": "©", "reg": "®", "trade": "™",
        "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”",
        "laquo": "«", "raquo": "»", "bull": "•", "middot": "·",
        "times": "×", "divide": "÷", "rarr": "→", "larr": "←"
    ]

    private static func decodeSingleEntity(_ entity: String) -> String? {
        if let named = namedEntities[entity.lowercased()] {
            return named
        }
        if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
            let hex = String(entity.dropFirst(2))
            if let codePoint = UInt32(hex, radix: 16), let scalar = UnicodeScalar(codePoint) {
                return String(scalar)
            }
        } else if entity.hasPrefix("#") {
            let dec = String(entity.dropFirst(1))
            if let codePoint = UInt32(dec, radix: 10), let scalar = UnicodeScalar(codePoint) {
                return String(scalar)
            }
        }
        return nil
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
