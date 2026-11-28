import CoreModels
import Foundation
import IngestionEngine
import os
import Testing

// MARK: - URLProtocol Stub for Testing Real URLSessionHTTPTransport

private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Responder = @Sendable (URLRequest) -> (statusCode: Int, headers: [String: String], body: Data)

    private static let lock = OSAllocatedUnfairLock<Responder?>(initialState: nil)

    static func setResponder(_ responder: Responder?) {
        lock.withLock { $0 = responder }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let responder = Self.lock.withLock { $0 }
        guard let responder, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let result = responder(request)
        let response = HTTPURLResponse(
            url: url,
            statusCode: result.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: result.headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !result.body.isEmpty {
            client?.urlProtocol(self, didLoad: result.body)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("HTTPTransport & 5-Tier Deterministic Extraction Waterfall", .serialized)
struct HTTPTransportAndExtractionTests {
    // MARK: - 1. HTTPTransport & URLSessionHTTPTransport

    @Test("HTTPRequest enforces 5 MB hard cap, 15 s default timeout, and conditional/Accept headers")
    func httpRequestDefaultsAndClamping() throws {
        let url = try #require(URL(string: "https://docs.swift.org/concurrency"))
        let req = HTTPRequest(
            url: url,
            method: .get,
            ifNoneMatch: "\"v6.1\"",
            ifModifiedSince: "Wed, 21 Oct 2025 07:28:00 GMT",
            accept: "text/markdown",
            maxResponseBytes: 50 * 1024 * 1024 // Try requesting 50 MB -> must clamp to 5 MB hard cap
        )

        #expect(req.timeoutSeconds == 15.0)
        #expect(req.maxResponseBytes == 5 * 1024 * 1024)
        #expect(req.header("If-None-Match") == "\"v6.1\"")
        #expect(req.header("If-Modified-Since") == "Wed, 21 Oct 2025 07:28:00 GMT")
        #expect(req.header("Accept") == "text/markdown")
    }

    @Test("URLSessionHTTPTransport streams responses, forwards headers, handles 304/HEAD, and enforces byte cap")
    func urlSessionTransportEnforcesByteCapAndHeaders() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let transport = URLSessionHTTPTransport(configuration: config)

        let capturedHeaders = OSAllocatedUnfairLock<[String: String]>(initialState: [:])

        // 1. Conditional GET + Accept: text/markdown -> 200 OK
        StubURLProtocol.setResponder { urlReq in
            capturedHeaders.withLock { $0 = urlReq.allHTTPHeaderFields ?? [:] }
            return (
                200,
                ["Content-Type": "text/markdown; charset=utf-8", "ETag": "\"abc-1\""],
                Data("# Hello Markdown\n\nBody text.".utf8)
            )
        }

        let targetURL = try #require(URL(string: "https://example.test/doc"))
        let okResponse = try await transport.send(HTTPRequest(
            url: targetURL,
            method: .get,
            ifNoneMatch: "\"prev\"",
            accept: "text/markdown"
        ))
        #expect(okResponse.statusCode == 200)
        #expect(okResponse.etag == "\"abc-1\"")
        #expect(okResponse.utf8String?.contains("Hello Markdown") == true)

        let sentHeaders = capturedHeaders.withLock { $0 }
        #expect(sentHeaders["If-None-Match"] == "\"prev\"")
        #expect(sentHeaders["Accept"] == "text/markdown")

        // 2. Bounded body cap rejection (streaming exceeds request cap)
        let oversizedPayload = Data(repeating: 0x41, count: 4096)
        StubURLProtocol.setResponder { _ in
            (200, ["Content-Type": "text/plain"], oversizedPayload)
        }

        await #expect(throws: IngestionError.responseTooLarge(bytes: 1025, limitBytes: 1024)) {
            _ = try await transport.send(HTTPRequest(
                url: targetURL,
                method: .get,
                maxResponseBytes: 1024
            ))
        }

        // 3. HEAD request returns headers with empty body
        StubURLProtocol.setResponder { _ in
            (304, ["ETag": "\"abc-1\""], Data())
        }
        let headResp = try await transport.send(HTTPRequest(url: targetURL, method: .head, ifNoneMatch: "\"abc-1\""))
        #expect(headResp.statusCode == 304)
        #expect(headResp.body.isEmpty)

        StubURLProtocol.setResponder(nil)
    }

    // MARK: - 2. Tier 0: `/llms.txt`, `/llms-full.txt`, `Accept: text/markdown`, `.md` probe

    @Test("Tier 0 parses /llms.txt sections, titles, descriptions, optional flag, and resolved URLs")
    func tier0LLMsTxtParser() async throws {
        let llmsTxt = """
        # Swift Concurrency Docs

        > Authoritative guide to Swift 6 structured concurrency and actor isolation.

        ## Core Guides
        - [Actors & Reentrancy](https://docs.swift.org/concurrency/actors.md): Deep dive into actor mailboxes and suspension points
        - [Sendable Checking](/concurrency/sendable.md) - Compile-time data-race safety rules

        ## Optional
        - [Legacy Migration Notes](https://docs.swift.org/concurrency/migration.md): Upgrading from Swift 5.9
        """

        let baseURL = try #require(URL(string: "https://docs.swift.org/llms.txt"))
        let parsed = try #require(LLMsTxtParser.parse(llmsTxt, baseURL: baseURL))

        #expect(parsed.title == "Swift Concurrency Docs")
        #expect(parsed.summary?.contains("structured concurrency") == true)
        #expect(parsed.sections.count == 2)
        #expect(parsed.sections[0].title == "Core Guides")
        #expect(parsed.sections[0].isOptional == false)
        #expect(parsed.sections[0].entries.count == 2)
        #expect(parsed.sections[0].entries[0].title == "Actors & Reentrancy")
        #expect(parsed.sections[0].entries[0].description == "Deep dive into actor mailboxes and suspension points")
        #expect(parsed.sections[0].entries[1].url == "https://docs.swift.org/concurrency/sendable.md")
        #expect(parsed.sections[1].title == "Optional")
        #expect(parsed.sections[1].isOptional == true)
        #expect(parsed.allURLs.count == 3)

        // End-to-end Tier 0 extraction through ContentExtractor
        let transport = MockHTTPTransport(routes: [
            "https://docs.swift.org/llms.txt": HTTPResponse(
                url: baseURL,
                statusCode: 200,
                headers: ["content-type": "text/markdown", "etag": "\"llms-v1\""],
                body: Data(llmsTxt.utf8)
            )
        ])
        let extractor = ContentExtractor(transport: transport)
        // Speculative root probe: requesting "/" automatically finds "/llms.txt" at Tier 0!
        let extracted = try await extractor.extractURL(try #require(URL(string: "https://docs.swift.org/")))
        #expect(extracted.fetched.sourceType == .llmsTxt)
        #expect(extracted.fetched.extractionTier == .tier0MarkdownNative)
        #expect(extracted.fetched.title == "Swift Concurrency Docs")
        #expect(extracted.fetched.discoveredChildURLs.count == 3)

        // Direct /llms-full.txt extraction
        let fullURL = try #require(URL(string: "https://docs.swift.org/llms-full.txt"))
        let fullBody = """
        # Swift Concurrency Full Reference

        > Complete inline reference for Swift 6 concurrency.

        ## Actors
        Actors serialize access to mutable state.

        ## Sendable
        Sendable types cross isolation boundaries safely.
        """
        let fullTransport = MockHTTPTransport(routes: [
            fullURL.absoluteString: HTTPResponse(
                url: fullURL,
                statusCode: 200,
                headers: ["content-type": "text/plain"],
                body: Data(fullBody.utf8)
            )
        ])
        let fullExtracted = try await ContentExtractor(transport: fullTransport).extractURL(fullURL)
        #expect(fullExtracted.fetched.sourceType == .llmsTxt)
        #expect(fullExtracted.fetched.extractionTier == .tier0MarkdownNative)
        #expect(fullExtracted.isIndexFeed == false)
        #expect(fullExtracted.fetched.sectionHashes.keys.contains("Swift Concurrency Full Reference > Actors"))
    }

    @Test("Tier 0 supports Accept: text/markdown negotiation and <url>.md sibling probe")
    func tier0AcceptMarkdownAndSuffixProbe() async throws {
        let mdDoc = """
        # Actor Isolation

        ## Rules

        Actors isolate mutable stored properties across tasks.
        """

        // Case A: Server responds directly to `Accept: text/markdown`
        let directURL = try #require(URL(string: "https://spec.example.dev/guide/isolation"))
        let transportA = MockHTTPTransport { request in
            #expect(request.header("Accept")?.contains("text/markdown") == true)
            return HTTPResponse(
                url: request.url,
                statusCode: 200,
                headers: ["content-type": "text/markdown; charset=utf-8"],
                body: Data(mdDoc.utf8)
            )
        }
        let resultA = try await ContentExtractor(transport: transportA).extractURL(directURL)
        #expect(resultA.fetched.extractionTier == .tier0MarkdownNative)
        #expect(resultA.fetched.title == "Actor Isolation")
        #expect(transportA.recordedRequests.count == 1)

        // Case B: Primary URL returns HTML, but sibling `<url>.md` serves clean Markdown
        let siblingMDURL = try #require(URL(string: "https://spec.example.dev/guide/isolation.md"))
        let transportB = MockHTTPTransport(routes: [
            directURL.absoluteString: HTTPResponse(
                url: directURL,
                statusCode: 200,
                headers: ["content-type": "text/html"],
                body: Data("<html><body><h1>HTML Fallback</h1><p>Raw HTML</p></body></html>".utf8)
            ),
            siblingMDURL.absoluteString: HTTPResponse(
                url: siblingMDURL,
                statusCode: 200,
                headers: ["content-type": "text/markdown"],
                body: Data(mdDoc.utf8)
            )
        ])
        let resultB = try await ContentExtractor(transport: transportB).extractURL(directURL)
        #expect(resultB.fetched.extractionTier == .tier0MarkdownNative)
        #expect(resultB.fetched.markdown.contains("Actors isolate mutable stored properties"))
    }

    // MARK: - 3. Tier 1: `sitemap.xml`, RSS 2.0, Atom 1.0, and GitHub `/docs` Resolver

    @Test("Tier 1 parses sitemap.xml, RSS 2.0, and Atom 1.0 feeds via XMLParser")
    func tier1SitemapRSSAndAtomParsers() throws {
        let sitemapXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
          <url>
            <loc>https://docs.example.com/guide/intro?utm_source=xml#top</loc>
            <lastmod>2026-11-01</lastmod>
          </url>
          <url>
            <loc>https://docs.example.com/guide/actors</loc>
            <lastmod>2026-11-15</lastmod>
          </url>
        </urlset>
        """
        let sitemap = try #require(XMLFeedParser.parse(xmlString: sitemapXML))
        #expect(sitemap.kind == .sitemap)
        #expect(sitemap.urls == [
            "https://docs.example.com/guide/intro",
            "https://docs.example.com/guide/actors"
        ])

        let rssXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0">
          <channel>
            <title>Systems Engineering Blog</title>
            <description>Deep dives on SQLite and Swift</description>
            <item>
              <title>SQLite WAL Internals</title>
              <link>https://blog.example.com/sqlite-wal</link>
              <description>&lt;p&gt;Understanding &lt;b&gt;WAL frames&lt;/b&gt; and checkpoints.&lt;/p&gt;</description>
            </item>
          </channel>
        </rss>
        """
        let rss = try #require(XMLFeedParser.parse(xmlString: rssXML))
        #expect(rss.kind == .rss)
        #expect(rss.title == "Systems Engineering Blog")
        #expect(rss.entries.count == 1)
        #expect(rss.entries[0].title == "SQLite WAL Internals")
        #expect(rss.entries[0].summary == "Understanding WAL frames and checkpoints.")

        let atomXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
          <title>Swift Evolution Feed</title>
          <entry>
            <title>SE-0420: Inheritance of Actor Isolation</title>
            <link rel="self" href="https://forums.swift.org/feed/se-0420" />
            <link rel="alternate" href="https://github.com/swiftlang/swift-evolution/blob/main/proposals/0420-inheritance-of-actor-isolation.md" />
            <summary>Isolated parameter inheritance rules.</summary>
          </entry>
        </feed>
        """
        let atom = try #require(XMLFeedParser.parse(xmlString: atomXML))
        #expect(atom.kind == .atom)
        #expect(atom.title == "Swift Evolution Feed")
        #expect(atom.entries.count == 1)
        #expect(atom.entries[0].url.contains("0420-inheritance-of-actor-isolation.md"))
    }

    @Test("Tier 1 converts GitHub /docs tree URLs to Trees API and raw.githubusercontent.com .md/.mdx list")
    func tier1GitHubDocsConverter() async throws {
        let ghURL = try #require(URL(string: "https://github.com/swiftlang/swift-book/tree/main/docs"))
        let target = try #require(GitHubDocsResolver.parseGitHubURL(ghURL))
        #expect(target.owner == "swiftlang")
        #expect(target.repo == "swift-book")
        #expect(target.branch == "main")
        #expect(target.subpath == "docs")
        #expect(target.treesAPIURL.absoluteString == "https://api.github.com/repos/swiftlang/swift-book/git/trees/main?recursive=1")

        let treeJSON = """
        {
          "sha": "deadbeef123456",
          "tree": [
            { "path": "README.md", "type": "blob", "sha": "111" },
            { "path": "docs/concurrency.md", "type": "blob", "sha": "222" },
            { "path": "docs/actors/reentrancy.mdx", "type": "blob", "sha": "333" },
            { "path": "docs/diagram.png", "type": "blob", "sha": "444" },
            { "path": "docs/actors", "type": "tree", "sha": "555" }
          ]
        }
        """

        let transport = MockHTTPTransport(routes: [
            target.treesAPIURL.absoluteString: HTTPResponse(
                url: target.treesAPIURL,
                statusCode: 200,
                headers: ["content-type": "application/json"],
                body: Data(treeJSON.utf8)
            )
        ])

        let extracted = try await ContentExtractor(transport: transport).extractURL(ghURL)
        #expect(extracted.fetched.sourceType == .gitRepo)
        #expect(extracted.fetched.extractionTier == .tier1StructuredFeed)
        #expect(extracted.fetched.etag == "deadbeef123456")
        #expect(extracted.fetched.discoveredChildURLs == [
            "https://raw.githubusercontent.com/swiftlang/swift-book/main/docs/actors/reentrancy.mdx",
            "https://raw.githubusercontent.com/swiftlang/swift-book/main/docs/concurrency.md"
        ])
    }

    // MARK: - 4. Tier 2: HTML Readability & Markdown Cleaner

    @Test("Tier 2 HTML->Markdown strips chrome/timestamps and preserves H1-H6, GFM tables, inline code, links, and language-fenced code blocks")
    func tier2HTMLReadabilityPreservesCodeFencesAndTables() throws {
        let html = """
        <!DOCTYPE html>
        <html>
        <head>
          <title>Actor Reentrancy Guide</title>
          <style>body { color: #111; }</style>
          <script>window.__BUILD_HASH__ = "9f8e7d6";</script>
        </head>
        <body>
          <header>
            <nav><a href="/docs">Docs</a><a href="/pricing">Pricing</a></nav>
          </header>
          <aside class="toc-sidebar">Sidebar Noise Should Disappear</aside>
          <main>
            <article>
              <h1>Swift Concurrency<a class="headerlink" href="#top">¶</a></h1>
              <h2>Actor Reentrancy</h2>
              <p>Always call <code>await</code> carefully and inspect <a href="/guides/sendable">Sendable rules</a>.</p>
              <h3>Code Example</h3>
              <pre><code class="hljs language-swift"><span class="kw">actor</span> <span class="type">Cache</span> {
            <span class="kw">var</span> items: [<span class="type">String</span>: <span class="type">Int</span>] = [:]
            <span class="kw">func</span> fetch(_ key: <span class="type">String</span>) <span class="kw">async</span> -&gt; <span class="type">Int</span> {
                <span class="kw">return</span> items[key] ?? 0
            }
        }</code></pre>
              <h4>Comparison Table</h4>
              <table>
                <thead>
                  <tr><th align="left">Primitive</th><th align="center">Reentrant</th><th align="right">Use Case</th></tr>
                </thead>
                <tbody>
                  <tr><td><code>actor</code></td><td>Yes</td><td>Async state | coordination</td></tr>
                  <tr><td><code>OSAllocatedUnfairLock</code></td><td>No</td><td>Sync hot path</td></tr>
                </tbody>
              </table>
              <p>Last updated: 2026-11-27T15:30:00Z</p>
            </article>
          </main>
          <footer>
            <p>Copyright © 2026 Volatile Footer Noise</p>
            <p>Build ID: 99887766</p>
          </footer>
        </body>
        </html>
        """

        let baseURL = try #require(URL(string: "https://docs.swift.org/concurrency/actors"))
        let result = HTMLReadabilityConverter.convert(html: html, baseURL: baseURL)

        #expect(result.title == "Swift Concurrency")
        // Chrome & volatile lines stripped
        #expect(!result.markdown.contains("Sidebar Noise"))
        #expect(!result.markdown.contains("Pricing"))
        #expect(!result.markdown.contains("Volatile Footer Noise"))
        #expect(!result.markdown.contains("Last updated:"))
        #expect(!result.markdown.contains("Build ID:"))
        #expect(!result.markdown.contains("__BUILD_HASH__"))

        // Headings preserved cleanly without permalink glyph
        #expect(result.markdown.contains("# Swift Concurrency"))
        #expect(!result.markdown.contains("¶"))
        #expect(result.markdown.contains("## Actor Reentrancy"))
        #expect(result.markdown.contains("### Code Example"))
        #expect(result.markdown.contains("#### Comparison Table"))

        // Inline code and resolved links preserved
        #expect(result.markdown.contains("`await`"))
        #expect(result.markdown.contains("[Sendable rules](https://docs.swift.org/guides/sendable)"))

        // Fenced code block preserves `swift` language tag and inner indentation
        #expect(result.markdown.contains("```swift\nactor Cache {"))
        #expect(result.markdown.contains("    var items: [String: Int] = [:]"))
        #expect(result.markdown.contains("func fetch(_ key: String) async -> Int"))

        // GFM table with alignment and escaped literal pipe preserved
        #expect(result.markdown.contains("| Primitive | Reentrant | Use Case |"))
        #expect(result.markdown.contains("| :--- | :---: | ---: |"))
        #expect(result.markdown.contains("| `actor` | Yes | Async state \\| coordination |"))
    }

    // MARK: - 5. Tier 4: Native PDFKit + Apple Vision OCR Fallback

    @Test("Tier 4 extracts local multi-page vector PDF via PDFKit with <!-- page:N --> markers")
    func tier4LocalVectorPDFExtraction() throws {
        let pdfData = try PDFTestFixtureFactory.makeVectorTextPDF(
            title: "SQLite Storage Internals",
            pages: [
                "Write-Ahead Logging allows concurrent readers alongside a single writer without blocking queries on macOS Apple Silicon.",
                "Reciprocal Rank Fusion merges FTS5 BM25 lexical scores with dense SIMD cosine similarity rankings in under fifteen milliseconds."
            ]
        )

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("oln-test-vector-\(UUID().uuidString).pdf")
        try pdfData.write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let extractor = PDFExtractor()
        let result = try extractor.extract(fromFileURL: tempURL)

        #expect(result.pageCount == 2)
        #expect(result.title == "SQLite Storage Internals")
        #expect(result.ocrPageNumbers.isEmpty)
        #expect(result.markdown.contains("<!-- page:1 -->"))
        #expect(result.markdown.contains("<!-- page:2 -->"))
        #expect(result.markdown.contains("Write-Ahead Logging"))
        #expect(result.markdown.contains("Reciprocal Rank Fusion"))
    }

    @Test("Tier 4 triggers Apple Vision VNRecognizeTextRequest OCR fallback on image-only scanned PDF")
    func tier4ScannedPDFVisionOCRFallback() throws {
        let scannedPDFData = try PDFTestFixtureFactory.makeScannedImageOnlyPDF(lines: [
            "SWIFT CONCURRENCY GUIDE",
            "ACTORS PROTECT MUTABLE STATE",
            "ZERO DATA RACES IN SWIFT SIX"
        ])

        let extractor = PDFExtractor(minDirectTextCharsPerPage: 40, ocrRenderDPI: 200.0)
        let result = try extractor.extract(
            fromData: scannedPDFData,
            sourceIdentifier: "scanned-test.pdf",
            fallbackTitle: "Scanned Concurrency Notes"
        )

        #expect(result.pageCount == 1)
        #expect(result.ocrPageNumbers == [1])
        #expect(result.markdown.contains("<!-- page:1 -->"))

        let upper = result.markdown.uppercased()
        #expect(upper.contains("SWIFT") && upper.contains("CONCURRENCY"))
        #expect(upper.contains("ACTORS") || upper.contains("MUTABLE"))
    }

    // MARK: - 6. Anti-Bot / CAPTCHA Hard Stop (Zero Retries, Zero Bypasses)

    @Test("Anti-Bot / CAPTCHA hard stop halts on attempt 1 with zero retries for 403, 429, Turnstile, reCAPTCHA, hCaptcha, and login walls")
    func antiBotHardStopZeroRetries() async throws {
        let cases: [(name: String, statusCode: Int, html: String)] = [
            ("HTTP 403", 403, "<html><body>Forbidden</body></html>"),
            ("HTTP 429", 429, "<html><body>Rate limit exceeded</body></html>"),
            (
                "Cloudflare Turnstile",
                200,
                "<html><head><title>Just a moment...</title></head><body><div class=\"cf-turnstile\"></div><script src=\"https://challenges.cloudflare.com/turnstile/v0/api.js\"></script></body></html>"
            ),
            (
                "reCAPTCHA",
                200,
                "<html><body><form><div class=\"g-recaptcha\" data-sitekey=\"abc\"></div><script src=\"https://www.google.com/recaptcha/api.js\"></script></form></body></html>"
            ),
            (
                "hCaptcha",
                200,
                "<html><body><div class=\"h-captcha\"></div><script src=\"https://js.hcaptcha.com/1/api.js\"></script></body></html>"
            ),
            (
                "Login Wall",
                200,
                "<html><head><title>Sign in</title></head><body><h1>Sign in to your account</h1><form action=\"/login\"><input type=\"password\" name=\"pw\"></form></body></html>"
            )
        ]

        for testCase in cases {
            let url = try #require(URL(string: "https://protected.example.com/docs/spec"))
            let transport = MockHTTPTransport(routes: [
                url.absoluteString: HTTPResponse(
                    url: url,
                    statusCode: testCase.statusCode,
                    headers: ["content-type": "text/html"],
                    body: Data(testCase.html.utf8)
                )
            ])
            let extractor = ContentExtractor(transport: transport)

            do {
                _ = try await extractor.extractURL(url)
                Issue.record("Expected antiBotDetected for case '\(testCase.name)'")
            } catch let IngestionError.antiBotDetected(blockedURL, _, reason) {
                #expect(blockedURL == url.absoluteString)
                #expect(!reason.isEmpty)
            } catch {
                Issue.record("Unexpected error for '\(testCase.name)': \(error)")
            }

            // Hard invariant: strictly 1 HTTP attempt, ZERO retries, ZERO speculative follow-up probes!
            #expect(transport.recordedRequests.count == 1, "Expected exactly 1 attempt for \(testCase.name)")
        }
    }
}
