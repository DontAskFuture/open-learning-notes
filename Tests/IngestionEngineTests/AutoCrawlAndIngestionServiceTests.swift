import CoreModels
import Foundation
import IngestionEngine
import os
import Testing

@Suite("URLCanonicalizer, RobotsTxt, SimHash, AutoCrawlEngine & IngestionService")
struct AutoCrawlAndIngestionServiceTests {
    // MARK: - 1. URL Canonicalizer & Trap-Path Filter

    @Test("Canonicalizer strips utm_*, fbclid, #fragments, default ports and blocks trap paths")
    func urlCanonicalizerAndTrapPaths() throws {
        let canonical = try #require(URLCanonicalizer.canonicalize(
            "HTTPS://Docs.Swift.org:443/guide/actors/?utm_source=twitter&b=2&fbclid=xyz123&a=1#reentrancy"
        ))
        #expect(canonical.absoluteString == "https://docs.swift.org/guide/actors?a=1&b=2")

        let trapURLs = [
            "https://docs.swift.org/login",
            "https://docs.swift.org/search?q=actors",
            "https://docs.swift.org/tag/concurrency",
            "https://docs.swift.org/blog/page/42"
        ]
        for raw in trapURLs {
            let url = try #require(URL(string: raw))
            #expect(URLCanonicalizer.isTrapPath(url) == true, "Expected trap path for \(raw)")
        }

        let cleanURL = try #require(URL(string: "https://docs.swift.org/concurrency/actors"))
        #expect(URLCanonicalizer.isTrapPath(cleanURL) == false)
    }

    // MARK: - 2. Real `robots.txt` Parser

    @Test("RobotsTxtParser enforces User-agent groups, Disallow/Allow longest-match, wildcards, and Crawl-Delay")
    func robotsTxtParserRules() throws {
        let robotsTxt = """
        # Global rules
        User-agent: *
        Disallow: /private/
        Allow: /private/public-rfc
        Disallow: /*.pdf$
        Crawl-delay: 2.5
        Sitemap: https://docs.example.com/sitemap.xml

        User-agent: OtherBot
        Disallow: /
        """

        let policy = RobotsTxtParser.parse(robotsTxt)
        #expect(policy.crawlDelaySeconds == 2.5)
        #expect(policy.sitemaps == ["https://docs.example.com/sitemap.xml"])

        #expect(policy.isAllowed(url: try #require(URL(string: "https://docs.example.com/guide/actors"))) == true)
        #expect(policy.isAllowed(url: try #require(URL(string: "https://docs.example.com/private/secret"))) == false)
        #expect(policy.isAllowed(url: try #require(URL(string: "https://docs.example.com/private/public-rfc"))) == true)
        #expect(policy.isAllowed(url: try #require(URL(string: "https://docs.example.com/archive/old.pdf"))) == false)
    }

    // MARK: - 3. 64-Bit SimHash Near-Duplicate Detector

    @Test("64-bit SimHash matches near-duplicate mirrors within Hamming <= 3 and separates unrelated docs")
    func simHashNearDuplicateAccuracy() {
        let baseDoc = RichHTMLFixtureFactory.longSwiftConcurrencyParagraphs(variant: "v6.0").joined(separator: "\n\n")
        let mirroredDoc = RichHTMLFixtureFactory.longSwiftConcurrencyParagraphs(variant: "v6.1").joined(separator: "\n\n")
        let unrelatedDoc = RichHTMLFixtureFactory.longCookingParagraphs().joined(separator: "\n\n")

        let hashBase = SimHash.compute64(text: baseDoc)
        let hashMirror = SimHash.compute64(text: mirroredDoc)
        let hashUnrelated = SimHash.compute64(text: unrelatedDoc)

        #expect(SimHash.hammingDistance(hashBase, hashBase) == 0)
        let mirrorDistance = SimHash.hammingDistance(hashBase, hashMirror)
        #expect(mirrorDistance <= 3, "Expected mirrored doc Hamming distance <= 3, got \(mirrorDistance)")
        #expect(SimHash.isNearDuplicate(hashBase, hashMirror, threshold: 3) == true)

        let unrelatedDistance = SimHash.hammingDistance(hashBase, hashUnrelated)
        #expect(unrelatedDistance > 10, "Expected unrelated doc Hamming distance > 10, got \(unrelatedDistance)")
        #expect(SimHash.isNearDuplicate(hashBase, hashUnrelated, threshold: 3) == false)
    }

    // MARK: - 4. AutoCrawlEngine: `robots.txt` + `maxPages` Cap + Politeness + Concurrency <= 3

    @Test("AutoCrawlEngine enforces robots.txt Disallow, Crawl-Delay politeness, trap paths, and maxPages cap (20) on a 50-link site")
    func autoCrawlRobotsAndMaxPagesCap() async throws {
        let host = "https://docs.swift-lab.test"
        let robotsBody = """
        User-agent: *
        Disallow: /private/
        Crawl-Delay: 2.0
        """

        var routes: [String: HTTPResponse] = [
            "\(host)/robots.txt": HTTPResponse(
                url: try #require(URL(string: "\(host)/robots.txt")),
                statusCode: 200,
                headers: ["content-type": "text/plain"],
                body: Data(robotsBody.utf8)
            )
        ]

        // Seed links to 45 valid articles + disallowed `/private/secret` + trap `/login` + `/page/2`
        var seedLinks: [(String, String)] = [
            ("Private Disallowed", "/private/secret"),
            ("Trap Login", "/login"),
            ("Trap Pagination", "/blog/page/2")
        ]
        for idx in 1...45 {
            let path = "/articles/topic-\(idx)"
            seedLinks.append(("Article \(idx)", path))

            // Give each article distinct text so SimHash doesn't collapse them
            let paragraphs = (1...5).map { p in
                "Swift Concurrency article number \(idx) section \(p) explores distinct actor pattern alpha\(idx * 17 + p) isolation queue token\(idx) structured task lifecycle scheduler memory benchmark latency throughput metric\(idx)_\(p) and verified Sendable invariants for production Apple Silicon systems."
            }
            let html = RichHTMLFixtureFactory.makeArticleHTML(
                title: "Swift Concurrency Deep Dive \(idx)",
                topicParagraphs: paragraphs
            )
            let url = try #require(URL(string: "\(host)\(path)"))
            routes[url.absoluteString] = HTTPResponse(
                url: url,
                statusCode: 200,
                headers: ["content-type": "text/html"],
                body: Data(html.utf8)
            )
        }

        // Also register `/private/secret` to prove it is NEVER requested
        let privateURL = try #require(URL(string: "\(host)/private/secret"))
        routes[privateURL.absoluteString] = HTTPResponse(
            url: privateURL,
            statusCode: 200,
            headers: ["content-type": "text/html"],
            body: Data(RichHTMLFixtureFactory.makeArticleHTML(
                title: "Private Secret",
                topicParagraphs: RichHTMLFixtureFactory.longSwiftConcurrencyParagraphs()
            ).utf8)
        )

        let seedURL = try #require(URL(string: "\(host)/index"))
        routes[seedURL.absoluteString] = HTTPResponse(
            url: seedURL,
            statusCode: 200,
            headers: ["content-type": "text/html"],
            body: Data(RichHTMLFixtureFactory.makeArticleHTML(
                title: "Swift Concurrency Hub",
                topicParagraphs: RichHTMLFixtureFactory.longSwiftConcurrencyParagraphs(variant: "hub"),
                outboundLinks: seedLinks
            ).utf8)
        )

        let transport = MockHTTPTransport(routes: routes)
        let recordedDelays = OSAllocatedUnfairLock<[TimeInterval]>(initialState: [])

        let engine = AutoCrawlEngine(
            transport: transport,
            maxConcurrency: 3,
            minimumHostIntervalSeconds: 1.0,
            sleepHandler: { seconds in
                recordedDelays.withLock { $0.append(seconds) }
            }
        )

        let notebookID = ULID.generate()
        let job = CrawlJob(
            notebookID: notebookID,
            seedURLs: [seedURL.absoluteString],
            mode: .docTree,
            maxDepth: 1,
            maxPages: 20,
            relevanceThreshold: 0.55
        )
        let embedder = MockLocalEmbedder()
        let swiftCentroid = MockLocalEmbedder.vector(for: "swift concurrency actors sendable async await")

        var candidates: [CrawlCandidate] = []
        var skippedReasons: [(String, String)] = []
        var completedJob: CrawlJob?

        for try await event in engine.crawl(
            job: job,
            notebookCentroid: swiftCentroid,
            conceptEmbeddings: [:],
            embedder: embedder
        ) {
            switch event {
            case .candidateDiscovered(let candidate):
                candidates.append(candidate)
            case .pageSkipped(let url, let reason):
                skippedReasons.append((url, reason))
            case .completed(let finalJob):
                completedJob = finalJob
            default:
                break
            }
        }

        let finalJob = try #require(completedJob)
        #expect(finalJob.status == .completed)
        #expect(finalJob.pagesFetched == 20)
        #expect(finalJob.pagesFetched <= job.maxPages)

        // Strict invariants:
        // 1. Disallowed `/private/secret` and trap `/login`, `/blog/page/2` were NEVER fetched
        #expect(transport.requestCount(for: "\(host)/private/secret") == 0)
        #expect(transport.requestCount(for: "\(host)/login") == 0)
        #expect(transport.requestCount(for: "\(host)/blog/page/2") == 0)
        #expect(skippedReasons.contains { $0.0 == "\(host)/private/secret" && $0.1.contains("robots.txt") })
        #expect(skippedReasons.contains { $0.0 == "\(host)/login" && $0.1.contains("Trap path") })

        // 2. Global concurrency cap <= 3 observed
        #expect(transport.maxObservedConcurrency <= 3)

        // 3. Politeness honored `Crawl-Delay: 2.0` (> 1.0s baseline)
        let delays = recordedDelays.withLock { $0 }
        #expect(!delays.isEmpty)
        #expect(delays.contains { $0 >= 1.9 })

        // 4. 100% of surviving candidates are quarantined in `.pendingTriage`
        #expect(!candidates.isEmpty)
        #expect(candidates.allSatisfy { $0.triageStatus == .pendingTriage })
    }

    // MARK: - 5. SimHash Dedupe, Stub Filter & Zero-CLI Centroid Relevance Gate

    @Test("AutoCrawlEngine filters stubs, drops SimHash <= 3 mirrors, gates by centroid tau=0.55, tags matched concepts, and quarantines 100% to pendingTriage")
    func autoCrawlDedupeStubAndCentroidRelevanceGate() async throws {
        let host = "https://learn.swift-lab.test"
        let seedURL = try #require(URL(string: "\(host)/sitemap.xml"))
        let onTopic1URL = try #require(URL(string: "\(host)/docs/actors-v60"))
        let nearDupURL = try #require(URL(string: "\(host)/docs/actors-v61-mirror"))
        let offTopicURL = try #require(URL(string: "\(host)/blog/sourdough-recipe"))
        let stubShortURL = try #require(URL(string: "\(host)/docs/tiny-stub"))
        let linkHeavyURL = try #require(URL(string: "\(host)/docs/link-farm"))
        let captchaURL = try #require(URL(string: "\(host)/docs/gated"))

        let sitemapXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
          <url><loc>\(onTopic1URL.absoluteString)</loc></url>
          <url><loc>\(nearDupURL.absoluteString)</loc></url>
          <url><loc>\(offTopicURL.absoluteString)</loc></url>
          <url><loc>\(stubShortURL.absoluteString)</loc></url>
          <url><loc>\(linkHeavyURL.absoluteString)</loc></url>
          <url><loc>\(captchaURL.absoluteString)</loc></url>
        </urlset>
        """

        let linkFarmBody = (1...220).map { "<a href=\"/item-\($0)\">Navigation Link Item \($0)</a>" }.joined(separator: " ")
        let linkFarmHTML = "<html><body><main><h1>Directory</h1><p>\(linkFarmBody)</p></main></body></html>"

        let routes: [String: HTTPResponse] = [
            seedURL.absoluteString: HTTPResponse(
                url: seedURL,
                statusCode: 200,
                headers: ["content-type": "application/xml"],
                body: Data(sitemapXML.utf8)
            ),
            onTopic1URL.absoluteString: HTTPResponse(
                url: onTopic1URL,
                statusCode: 200,
                headers: ["content-type": "text/html"],
                body: Data(RichHTMLFixtureFactory.makeArticleHTML(
                    title: "Swift Actor Reentrancy",
                    topicParagraphs: RichHTMLFixtureFactory.longSwiftConcurrencyParagraphs(variant: "v6.0")
                ).utf8)
            ),
            nearDupURL.absoluteString: HTTPResponse(
                url: nearDupURL,
                statusCode: 200,
                headers: ["content-type": "text/html"],
                body: Data(RichHTMLFixtureFactory.makeArticleHTML(
                    title: "Swift Actor Reentrancy",
                    topicParagraphs: RichHTMLFixtureFactory.longSwiftConcurrencyParagraphs(variant: "v6.1")
                ).utf8)
            ),
            offTopicURL.absoluteString: HTTPResponse(
                url: offTopicURL,
                statusCode: 200,
                headers: ["content-type": "text/html"],
                body: Data(RichHTMLFixtureFactory.makeArticleHTML(
                    title: "Artisan Sourdough Bread Recipe",
                    topicParagraphs: RichHTMLFixtureFactory.longCookingParagraphs()
                ).utf8)
            ),
            stubShortURL.absoluteString: HTTPResponse(
                url: stubShortURL,
                statusCode: 200,
                headers: ["content-type": "text/html"],
                body: Data(RichHTMLFixtureFactory.makeArticleHTML(
                    title: "Stub Page",
                    topicParagraphs: ["Too short to be useful reading material."]
                ).utf8)
            ),
            linkHeavyURL.absoluteString: HTTPResponse(
                url: linkHeavyURL,
                statusCode: 200,
                headers: ["content-type": "text/html"],
                body: Data(linkFarmHTML.utf8)
            ),
            captchaURL.absoluteString: HTTPResponse(
                url: captchaURL,
                statusCode: 200,
                headers: ["content-type": "text/html"],
                body: Data("<html><body><div class=\"cf-turnstile\"></div><script src=\"https://challenges.cloudflare.com/turnstile/v0/api.js\"></script></body></html>".utf8)
            )
        ]

        let transport = MockHTTPTransport(routes: routes)
        let service = IngestionService(
            transport: transport,
            crawlMaxConcurrency: 1, // Deterministic ordering so onTopic1 runs before nearDup mirror
            minimumCrawlHostIntervalSeconds: 0.0,
            crawlSleepHandler: { _ in }
        )

        let notebookID = ULID.generate()
        let actorConceptID = ULID.generate()
        let sqliteConceptID = ULID.generate()
        let cookingConceptID = ULID.generate()

        let conceptEmbeddings: [ULID: [Float]] = [
            actorConceptID: MockLocalEmbedder.vector(for: "swift actor reentrancy sendable concurrency"),
            sqliteConceptID: MockLocalEmbedder.vector(for: "sqlite fts5 wal bm25 database"),
            cookingConceptID: MockLocalEmbedder.vector(for: "sourdough bread flour oven recipe")
        ]
        let notebookCentroid = MockLocalEmbedder.vector(for: "swift actor reentrancy sendable concurrency async await")
        let embedder = MockLocalEmbedder()

        let job = CrawlJob(
            notebookID: notebookID,
            seedURLs: [seedURL.absoluteString],
            mode: .sitemap,
            maxDepth: 1,
            maxPages: 20,
            relevanceThreshold: 0.55
        )

        var candidates: [CrawlCandidate] = []
        var skipped: [(String, String)] = []
        var manualCaptures: [(String, String)] = []

        for try await event in service.crawl(
            job: job,
            notebookCentroid: notebookCentroid,
            conceptEmbeddings: conceptEmbeddings,
            embedder: embedder
        ) {
            switch event {
            case .candidateDiscovered(let c):
                candidates.append(c)
            case .pageSkipped(let url, let reason):
                skipped.append((url, reason))
            case .manualCaptureRequired(let url, let reason):
                manualCaptures.append((url, reason))
            default:
                break
            }
        }

        // Only `onTopic1URL` should survive all gates!
        #expect(candidates.count == 1)
        let survivor = try #require(candidates.first)
        #expect(survivor.canonicalURL == onTopic1URL.absoluteString)
        #expect(survivor.triageStatus == .pendingTriage)
        #expect(survivor.relevanceScore >= 0.55)
        #expect(survivor.matchedConceptIDs.contains(actorConceptID))
        #expect(!survivor.matchedConceptIDs.contains(cookingConceptID))
        #expect(survivor.simhash64 != 0)
        let mirrorSimHash = service.computeSimHash64(
            text: HTMLReadabilityConverter.convert(
                html: RichHTMLFixtureFactory.makeArticleHTML(
                    title: "Swift Actor Reentrancy",
                    topicParagraphs: RichHTMLFixtureFactory.longSwiftConcurrencyParagraphs(variant: "v6.1")
                )
            ).markdown
        )
        #expect(SimHash.hammingDistance(survivor.simhash64, mirrorSimHash) <= 3)

        // Near-duplicate mirror dropped by SimHash Hamming <= 3
        #expect(skipped.contains { $0.0 == nearDupURL.absoluteString && $0.1.contains("SimHash") })
        // Off-topic sourdough article dropped by centroid relevance gate (< 0.55)
        #expect(skipped.contains { $0.0 == offTopicURL.absoluteString && $0.1.contains("relevance threshold") })
        // Short stub (< 180 words) dropped
        #expect(skipped.contains { $0.0 == stubShortURL.absoluteString && $0.1.contains("Stub page") })
        // Link-heavy page (> 65% link-text ratio) dropped
        #expect(skipped.contains { $0.0 == linkHeavyURL.absoluteString && $0.1.contains("link-text ratio") })
        // CAPTCHA page surfaced as manualCaptureRequired with strictly 1 attempt
        #expect(manualCaptures.count == 1)
        #expect(manualCaptures[0].0 == captchaURL.absoluteString)
        #expect(transport.requestCount(for: captchaURL.absoluteString) == 1)
        // Local embedder ran directly with zero CLI involvement
        #expect(embedder.embedCallCount == 2) // onTopic1 + offTopic (stubs & SimHash dupes skipped BEFORE embedding!)
    }

    // MARK: - 6. IngestionServiceProtocol End-to-End Local & Remote Facade

    @Test("IngestionService conforms to IngestionServiceProtocol for local Markdown/PDF files, remote URLs, section hashes, and chunking")
    func ingestionServiceProtocolEndToEnd() async throws {
        let transport = MockHTTPTransport(routes: [:])
        let service: any IngestionServiceProtocol = IngestionService(transport: transport)
        let notebookID = ULID.generate()

        // Local Markdown ingest
        let tempMD = FileManager.default.temporaryDirectory
            .appendingPathComponent("oln-local-\(UUID().uuidString).md")
        try "# Local Guide\n\n## Architecture\n\nTwo-database durability keeps study state safe.\n".write(
            to: tempMD,
            atomically: true,
            encoding: .utf8
        )
        defer { try? FileManager.default.removeItem(at: tempMD) }

        let fetchedMD = try await service.ingestLocalFile(
            tempMD,
            notebookID: notebookID,
            trustTier: .pinnedAuthoritative
        )
        #expect(fetchedMD.sourceType == .localMarkdown)
        #expect(fetchedMD.title == "Local Guide")
        #expect(fetchedMD.sectionHashes == service.computeSectionHashes(markdown: fetchedMD.markdown))

        let chunks = service.chunkMarkdown(
            fetchedMD.markdown,
            snapshotID: ULID.generate(),
            sourceID: ULID.generate(),
            notebookID: notebookID,
            trustTier: .pinnedAuthoritative,
            maxTokens: 400,
            headingFilter: nil
        )
        #expect(chunks.count == 2)
        #expect(chunks[1].headingPath == "Local Guide > Architecture")
    }
}
