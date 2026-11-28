import CoreModels
import Foundation
import IngestionEngine
import Testing

@Suite("MarkdownSectionProcessor & DocWatcherService (Ping Documentation)")
struct MarkdownAndDocWatcherTests {
    // MARK: - MarkdownSectionProcessor

    @Test("Splits Markdown by H1/H2/H3 heading paths, ignores fenced comments, and computes per-heading SHA-256")
    func headingHierarchyAndFenceSafety() {
        let processor = MarkdownSectionProcessor()
        let rawMarkdown = """
        # Swift Concurrency

        Overview of concurrency concepts.

        ## Actor Reentrancy

        Actors can interleave at suspension points.

        ```python
        # This Python comment must NOT split sections!
        ## Nor should this double-hash comment!
        def example():
            return 42
        ```

        ### Re-checking Invariants

        Verify cached balances after `await`.

        ## Sendable

        Value types are implicitly Sendable when all properties are Sendable.
        """

        let normalized = processor.normalize(rawMarkdown)
        let sections = processor.parseSections(normalized)

        #expect(sections.count == 4)
        #expect(sections[0].headingComponents == ["Swift Concurrency"])
        #expect(sections[0].headingPath == "Swift Concurrency")

        #expect(sections[1].headingComponents == ["Swift Concurrency", "Actor Reentrancy"])
        #expect(sections[1].headingPath == "Swift Concurrency > Actor Reentrancy")
        #expect(sections[1].content.contains("# This Python comment must NOT split sections!"))

        #expect(sections[2].headingComponents == ["Swift Concurrency", "Actor Reentrancy", "Re-checking Invariants"])
        #expect(sections[2].headingPath == "Swift Concurrency > Actor Reentrancy > Re-checking Invariants")

        #expect(sections[3].headingComponents == ["Swift Concurrency", "Sendable"])
        #expect(sections[3].headingPath == "Swift Concurrency > Sendable")

        let hashes = processor.computeSectionHashes(normalized)
        #expect(hashes.count == 4)
        #expect(hashes["Swift Concurrency > Actor Reentrancy"]?.count == 64)
    }

    @Test("Produces <= 400-token overlapping chunks with exact UTF-16 charStart/charEnd offsets and headingFilter")
    func chunkingBoundsExactOffsetsAndOverlap() throws {
        let processor = MarkdownSectionProcessor()

        // Include multi-byte Unicode (em-dash, emoji, accented chars) to verify exact UTF-16 offset fidelity!
        let repeatedParagraph = (1...35).map { i in
            "Paragraph \(i) — Swift’s actor model ensures isolation 🚀 while reentrancy at await points requires re-checking domain invariants across tasks and concurrent closures."
        }.joined(separator: "\n\n")

        let doc = """
        # Swift Concurrency

        <!-- page:1 -->
        Short introduction covering task trees and structured cancellation.

        ## Deep Dive — Reentrancy

        <!-- page:2 -->
        \(repeatedParagraph)
        """

        let normalized = processor.normalize(doc)
        let snapshotID = ULID.generate()
        let sourceID = ULID.generate()
        let notebookID = ULID.generate()

        let chunks = processor.chunkMarkdown(
            normalized,
            snapshotID: snapshotID,
            sourceID: sourceID,
            notebookID: notebookID,
            trustTier: .pinnedAuthoritative,
            maxTokens: 400
        )

        #expect(chunks.count >= 3)

        for chunk in chunks {
            #expect(chunk.tokenCount <= 400)
            #expect(chunk.tokenCount > 0)
            #expect(chunk.charStart >= 0)
            #expect(chunk.charEnd > chunk.charStart)

            // Exact substring match using UTF-16 offsets!
            let sliced = try #require(MarkdownSectionProcessor.substring(
                in: normalized,
                charStart: chunk.charStart,
                charEnd: chunk.charEnd
            ))
            #expect(sliced == chunk.text)
            #expect(chunk.textSHA256 == SHA256Hasher.hex(chunk.text))
        }

        // Verify consecutive chunks within the large section actually overlap in charStart/charEnd
        let deepChunks = chunks.filter { $0.headingPath == "Swift Concurrency > Deep Dive — Reentrancy" }
        #expect(deepChunks.count >= 2)
        for index in 0..<(deepChunks.count - 1) {
            #expect(deepChunks[index + 1].charStart < deepChunks[index].charEnd)
            #expect(deepChunks[index + 1].charStart > deepChunks[index].charStart)
            #expect(deepChunks[index].pageNumber == 2)
        }

        // Verify targeted incremental re-chunking via `headingFilter`
        let filtered = processor.chunkMarkdown(
            normalized,
            snapshotID: snapshotID,
            sourceID: sourceID,
            notebookID: notebookID,
            trustTier: .pinnedAuthoritative,
            maxTokens: 400,
            headingFilter: ["Swift Concurrency"]
        )
        #expect(filtered.count == 1)
        #expect(filtered[0].headingPath == "Swift Concurrency")
        #expect(filtered[0].pageNumber == 1)
        #expect(MarkdownSectionProcessor.substring(
            in: normalized,
            charStart: filtered[0].charStart,
            charEnd: filtered[0].charEnd
        ) == filtered[0].text)
    }

    // MARK: - DocWatcherService ("Ping Documentation")

    @Test("Ping short-circuits immediately on 304 Not Modified with zero body downloads and zero parsing")
    func ping304ShortCircuit() async throws {
        let notebookID = ULID.generate()
        let urlString = "https://docs.swift.org/concurrency/actors"
        let source = Source(
            notebookID: notebookID,
            canonicalURL: urlString,
            title: "Actors",
            sourceType: .webArticle,
            etag: "\"v6.1-abc\"",
            lastModified: "Tue, 01 Nov 2026 00:00:00 GMT"
        )

        let transport = MockHTTPTransport { request in
            #expect(request.header("If-None-Match") == "\"v6.1-abc\"")
            #expect(request.header("If-Modified-Since") == "Tue, 01 Nov 2026 00:00:00 GMT")
            return HTTPResponse(
                url: request.url,
                statusCode: 304,
                headers: ["etag": "\"v6.1-abc\""],
                body: Data()
            )
        }

        let watcher = DocWatcherService(transport: transport, probeStrategy: .headThenConditionalGet)
        let result = try await watcher.pingSource(source, currentSnapshot: nil, currentMarkdown: nil)

        #expect(result.sourceID == source.id)
        #expect(result.outcome == .notModified304)
        // Cheap-first HEAD received 304 -> stopped in 1 single HEAD request without issuing GET!
        #expect(transport.recordedRequests.count == 1)
        #expect(transport.recordedRequests[0].method == .head)
    }

    @Test("Ping suppresses false-positive alerts on 200 OK when only volatile chrome/timestamps change")
    func pingVolatileTimestampSuppression() async throws {
        let processor = MarkdownSectionProcessor()
        let notebookID = ULID.generate()
        let url = try #require(URL(string: "https://docs.example.dev/guide/wal"))

        let v1HTML = RichHTMLFixtureFactory.makeArticleHTML(
            title: "SQLite WAL Mode",
            topicParagraphs: ["Write-Ahead Logging appends modified pages sequentially to the WAL file."],
            footerTimestamp: "2026-11-26T09:00:00Z",
            buildHash: "1111aaaa"
        )
        let v2HTMLWithNewTimestamp = RichHTMLFixtureFactory.makeArticleHTML(
            title: "SQLite WAL Mode",
            topicParagraphs: ["Write-Ahead Logging appends modified pages sequentially to the WAL file."],
            footerTimestamp: "2026-11-27T23:59:59Z",
            buildHash: "9999ffff"
        )

        // Initial ingest snapshot
        let initialExtracted = HTMLReadabilityConverter.convert(html: v1HTML, baseURL: url, sectionProcessor: processor)
        let oldSnapshot = SourceSnapshot(
            sourceID: ULID.generate(),
            versionSeq: 1,
            contentSHA256: processor.computeContentSHA256(initialExtracted.markdown, alreadyNormalized: true),
            sectionHashes: processor.computeSectionHashes(initialExtracted.markdown),
            markdownRelPath: "sources/wal-v1.md"
        )
        let source = Source(
            id: oldSnapshot.sourceID,
            notebookID: notebookID,
            canonicalURL: url.absoluteString,
            title: "SQLite WAL Mode",
            sourceType: .webArticle,
            currentSnapshotID: oldSnapshot.id,
            etag: "\"v1\""
        )

        let transport = MockHTTPTransport { request in
            HTTPResponse(
                url: request.url,
                statusCode: 200,
                headers: ["content-type": "text/html", "etag": "\"v2\"", "last-modified": "Fri, 27 Nov 2026 23:59:59 GMT"],
                body: request.method == .head ? Data() : Data(v2HTMLWithNewTimestamp.utf8)
            )
        }

        let watcher = DocWatcherService(transport: transport)
        let detailed = try await watcher.pingSourceDetailed(
            source,
            currentSnapshot: oldSnapshot,
            currentMarkdown: initialExtracted.markdown
        )

        switch detailed.checkResult.outcome {
        case .unchangedContentHash(let newETag, let newLastModified):
            #expect(newETag == "\"v2\"")
            #expect(newLastModified == "Fri, 27 Nov 2026 23:59:59 GMT")
        default:
            Issue.record("Expected .unchangedContentHash, got \(detailed.checkResult.outcome)")
        }
        #expect(detailed.diffSummary == nil)
    }

    @Test("Single-section edit + removal + addition emits exact SourceSectionsChanged and SnapshotDiffSummary")
    func pingSingleSectionDiffEmitsExactEvent() async throws {
        let processor = MarkdownSectionProcessor()
        let notebookID = ULID.generate()
        let sourceID = ULID.generate()
        let url = try #require(URL(string: "https://docs.swift.org/concurrency/spec.md"))

        let oldMarkdown = processor.normalize("""
        # Swift Concurrency

        Overview section that remains completely unchanged.

        ## Tasks

        Tasks form structured trees with cooperative cancellation.

        ## Actor Reentrancy

        Original wording: actors execute one method at a time and may suspend at await.

        ## Legacy Workarounds

        Deprecated dispatch queue bridge instructions slated for removal.
        """)

        let newMarkdown = processor.normalize("""
        # Swift Concurrency

        Overview section that remains completely unchanged.

        ## Tasks

        Tasks form structured trees with cooperative cancellation.

        ## Actor Reentrancy

        Updated Swift 6.1 semantics: nonisolated(nonsending) and explicit isolation inheritance clarify suspension behavior.

        ## Isolated Parameters

        New section explaining isolated parameter propagation across async calls.
        """)

        let oldSnapshot = SourceSnapshot(
            sourceID: sourceID,
            versionSeq: 1,
            contentSHA256: processor.computeContentSHA256(oldMarkdown, alreadyNormalized: true),
            sectionHashes: processor.computeSectionHashes(oldMarkdown),
            markdownRelPath: "sources/concurrency-v1.md"
        )
        let source = Source(
            id: sourceID,
            notebookID: notebookID,
            canonicalURL: url.absoluteString,
            title: "Swift Concurrency",
            sourceType: .webArticle,
            currentSnapshotID: oldSnapshot.id,
            etag: "\"v1\""
        )

        let transport = MockHTTPTransport { request in
            HTTPResponse(
                url: request.url,
                statusCode: 200,
                headers: ["content-type": "text/markdown", "etag": "\"v2\""],
                body: request.method == .head ? Data() : Data(newMarkdown.utf8)
            )
        }

        let watcher = DocWatcherService(transport: transport)
        let detailed = try await watcher.pingSourceDetailed(
            source,
            currentSnapshot: oldSnapshot,
            currentMarkdown: oldMarkdown
        )

        guard case .updated(let event, let fetched) = detailed.checkResult.outcome else {
            Issue.record("Expected .updated outcome, got \(detailed.checkResult.outcome)")
            return
        }

        #expect(event.sourceID == sourceID)
        #expect(event.notebookID == notebookID)
        #expect(event.oldSnapshotID == oldSnapshot.id)
        #expect(event.mutatedHeadingPaths == ["Swift Concurrency > Actor Reentrancy"])
        #expect(event.removedHeadingPaths == ["Swift Concurrency > Legacy Workarounds"])
        #expect(event.addedHeadingPaths == ["Swift Concurrency > Isolated Parameters"])
        #expect(event.headingsRequiringReindex == [
            "Swift Concurrency > Actor Reentrancy",
            "Swift Concurrency > Isolated Parameters"
        ])
        #expect(event.headingsRequiringReanchor == [
            "Swift Concurrency > Actor Reentrancy",
            "Swift Concurrency > Legacy Workarounds"
        ])

        let summary = try #require(detailed.diffSummary)
        #expect(summary.hasSubstantiveChanges == true)
        #expect(summary.mutatedHeadings == ["Swift Concurrency > Actor Reentrancy"])
        #expect(summary.removedHeadings == ["Swift Concurrency > Legacy Workarounds"])
        #expect(summary.addedHeadings == ["Swift Concurrency > Isolated Parameters"])
        #expect(summary.unchangedHeadingCount == 2) // "Swift Concurrency" and "Swift Concurrency > Tasks"
        #expect(fetched.etag == "\"v2\"")
    }

    @Test("Ping maps HTTP 403/CAPTCHA to needsManualCapture and versionPinned sources skip network polling")
    func pingAntiBotAndVersionPinned() async throws {
        let notebookID = ULID.generate()
        let url = try #require(URL(string: "https://gated.example.com/docs"))
        let activeSource = Source(
            notebookID: notebookID,
            canonicalURL: url.absoluteString,
            title: "Gated Doc",
            sourceType: .webArticle
        )

        let transport = MockHTTPTransport(routes: [
            url.absoluteString: HTTPResponse(
                url: url,
                statusCode: 403,
                headers: ["content-type": "text/html"],
                body: Data("<html><body>403 Forbidden</body></html>".utf8)
            )
        ])

        let watcher = DocWatcherService(transport: transport)
        let blocked = try await watcher.pingSource(activeSource, currentSnapshot: nil, currentMarkdown: nil)
        if case .needsManualCapture(let reason) = blocked.outcome {
            #expect(reason.contains("403"))
        } else {
            Issue.record("Expected .needsManualCapture, got \(blocked.outcome)")
        }
        #expect(transport.recordedRequests.count == 1)

        // Version-pinned source with snapshot makes 0 HTTP requests
        let pinnedSnapshot = SourceSnapshot(
            sourceID: activeSource.id,
            versionSeq: 1,
            contentSHA256: "fixed-hash",
            sectionHashes: ["Root": "h1"],
            markdownRelPath: "sources/pinned.md"
        )
        var pinnedSource = activeSource
        pinnedSource.versionMode = .versionPinned
        pinnedSource.currentSnapshotID = pinnedSnapshot.id

        let pinnedTransport = MockHTTPTransport(routes: [:])
        let pinnedResult = try await DocWatcherService(transport: pinnedTransport)
            .pingSource(pinnedSource, currentSnapshot: pinnedSnapshot, currentMarkdown: "# Fixed")
        if case .unchangedContentHash = pinnedResult.outcome {
            #expect(pinnedTransport.recordedRequests.isEmpty)
        } else {
            Issue.record("Expected versionPinned source to return .unchangedContentHash with 0 requests")
        }
    }
}
