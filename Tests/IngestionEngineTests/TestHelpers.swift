import CoreGraphics
import CoreModels
import CoreText
import Foundation
import IngestionEngine
import os

// MARK: - Mock HTTP Transport

/// Deterministic, Swift 6 strict-concurrency mock `HTTPTransport` recording every request.
final class MockHTTPTransport: HTTPTransport, Sendable {
    typealias Handler = @Sendable (HTTPRequest) async throws -> HTTPResponse

    private struct State: Sendable {
        var recordedRequests: [HTTPRequest] = []
        var activeRequests: Int = 0
        var maxObservedConcurrency: Int = 0
    }

    private let handler: Handler
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    init(routes: [String: HTTPResponse]) {
        self.handler = { request in
            if let exact = routes[request.url.absoluteString] {
                return exact
            }
            return HTTPResponse(
                url: request.url,
                statusCode: 404,
                headers: ["content-type": "text/plain"],
                body: Data("Not Found".utf8)
            )
        }
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        state.withLock { s in
            s.recordedRequests.append(request)
            s.activeRequests += 1
            if s.activeRequests > s.maxObservedConcurrency {
                s.maxObservedConcurrency = s.activeRequests
            }
        }
        defer {
            state.withLock { s in
                s.activeRequests -= 1
            }
        }
        return try await handler(request)
    }

    var recordedRequests: [HTTPRequest] {
        state.withLock { $0.recordedRequests }
    }

    var maxObservedConcurrency: Int {
        state.withLock { $0.maxObservedConcurrency }
    }

    func requestCount(for urlString: String, method: HTTPMethod? = nil) -> Int {
        state.withLock { s in
            s.recordedRequests.filter { req in
                req.url.absoluteString == urlString && (method == nil || req.method == method)
            }.count
        }
    }
}

// MARK: - Mock Local Embedder (Zero-CLI Topic Vectors)

/// Deterministic keyword-axis local embedder implementing `LocalEmbedderProtocol` for relevance tests.
/// Dimension 4 axes: [0] Swift/Concurrency/Actors, [1] SQLite/Database/Indexing, [2] Cooking/Baking/Recipes, [3] Networking/HTTP/Crawl.
final class MockLocalEmbedder: LocalEmbedderProtocol, Sendable {
    let modelID: String = "mock-bge-small-4d"
    let dimension: Int = 4
    let maxTokenCount: Int = 400

    private let callCounter = OSAllocatedUnfairLock(initialState: 0)

    var embedCallCount: Int {
        callCounter.withLock { $0 }
    }

    func embed(text: String) async throws -> [Float] {
        callCounter.withLock { $0 += 1 }
        return Self.vector(for: text)
    }

    func embedBatch(_ texts: [String]) async throws -> [[Float]] {
        callCounter.withLock { $0 += texts.count }
        return texts.map(Self.vector(for:))
    }

    func unloadResources() async {}

    static func vector(for text: String) -> [Float] {
        let lower = text.lowercased()

        let swiftTerms = ["swift", "actor", "reentrancy", "concurrency", "sendable", "async", "await", "isolation", "taskgroup"]
        let dbTerms = ["sqlite", "fts5", "wal", "bm25", "database", "index", "vector", "sql"]
        let cookTerms = ["sourdough", "recipe", "flour", "oven", "baking", "pasta", "garlic", "sauce"]
        let netTerms = ["http", "etag", "robots", "crawl", "sitemap", "conditional", "websocket"]

        func score(_ terms: [String]) -> Float {
            var count: Float = 0
            for term in terms {
                if lower.contains(term) {
                    count += 1.0
                }
            }
            return count
        }

        let raw: [Float] = [
            score(swiftTerms),
            score(dbTerms),
            score(cookTerms),
            score(netTerms)
        ]

        let norm = raw.reduce(Float(0)) { $0 + $1 * $1 }.squareRoot()
        guard norm > 0 else { return [0, 0, 0, 0] }
        return raw.map { $0 / norm }
    }
}

// MARK: - CoreGraphics Local PDF Test Fixtures (Vector Text & Scanned Raster)

enum PDFTestFixtureFactory {
    /// Generates a real multi-page vector-text PDF locally using `CoreGraphics` + `CoreText`.
    static func makeVectorTextPDF(title: String, pages: [String]) throws -> Data {
        let mutableData = NSMutableData()
        guard let consumer = CGDataConsumer(data: mutableData as CFMutableData) else {
            throw NSError(domain: "PDFTestFixtureFactory", code: 1)
        }

        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        let auxInfo: [CFString: Any] = [
            kCGPDFContextTitle: title
        ]
        guard let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, auxInfo as CFDictionary) else {
            throw NSError(domain: "PDFTestFixtureFactory", code: 2)
        }

        let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
        let attributes: [CFString: Any] = [
            kCTFontAttributeName: font
        ]

        for pageText in pages {
            ctx.beginPDFPage(nil)
            let attrString = CFAttributedStringCreate(nil, pageText as CFString, attributes as CFDictionary)!
            let framesetter = CTFramesetterCreateWithAttributedString(attrString)
            let path = CGPath(rect: CGRect(x: 48, y: 48, width: 516, height: 696), transform: nil)
            let frame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, 0), path, nil)
            CTFrameDraw(frame, ctx)
            ctx.endPDFPage()
        }

        ctx.closePDF()
        return mutableData as Data
    }

    /// Generates a real image-only (scanned) PDF containing ZERO vector text glyphs so `PDFKit`'s
    /// direct `page.string` is empty and Apple Vision `VNRecognizeTextRequest` OCR fallback must run.
    static func makeScannedImageOnlyPDF(lines: [String]) throws -> Data {
        let width = 1200
        let height = 900
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let bitmapCtx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw NSError(domain: "PDFTestFixtureFactory", code: 3)
        }

        // Crisp white page background with large high-contrast black text
        bitmapCtx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        bitmapCtx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 42, nil)
        let black = CGColor(red: 0, green: 0, blue: 0, alpha: 1)
        let attributes: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: black
        ]

        var y: CGFloat = CGFloat(height) - 140
        for line in lines {
            let attrString = CFAttributedStringCreate(nil, line as CFString, attributes as CFDictionary)!
            let ctLine = CTLineCreateWithAttributedString(attrString)
            bitmapCtx.textPosition = CGPoint(x: 80, y: y)
            CTLineDraw(ctLine, bitmapCtx)
            y -= 84
        }

        guard let rasterImage = bitmapCtx.makeImage() else {
            throw NSError(domain: "PDFTestFixtureFactory", code: 4)
        }

        let pdfData = NSMutableData()
        guard let consumer = CGDataConsumer(data: pdfData as CFMutableData) else {
            throw NSError(domain: "PDFTestFixtureFactory", code: 5)
        }
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 460)
        guard let pdfCtx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw NSError(domain: "PDFTestFixtureFactory", code: 6)
        }

        pdfCtx.beginPDFPage(nil)
        pdfCtx.draw(rasterImage, in: mediaBox)
        pdfCtx.endPDFPage()
        pdfCtx.closePDF()

        return pdfData as Data
    }
}

// MARK: - Rich HTML Fixture Generator

enum RichHTMLFixtureFactory {
    /// Generates a valid >=220-word technical HTML article with clean semantic structure and optional outbound links.
    static func makeArticleHTML(
        title: String,
        topicParagraphs: [String],
        outboundLinks: [(label: String, href: String)] = [],
        footerTimestamp: String = "2026-11-27T12:00:00Z",
        buildHash: String = "abc1234"
    ) -> String {
        let paragraphsHTML = topicParagraphs.map { "<p>\($0)</p>" }.joined(separator: "\n")
        let linksHTML: String
        if outboundLinks.isEmpty {
            linksHTML = ""
        } else {
            let items = outboundLinks.map { "<li><a href=\"\($0.href)\">\($0.label)</a></li>" }.joined(separator: "\n")
            linksHTML = "<section><h2>Related Readings</h2><ul>\(items)</ul></section>"
        }

        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
          <meta charset="utf-8">
          <title>\(title) | Docs</title>
          <style>.hidden { display: none; }</style>
          <script>console.log("analytics noise");</script>
        </head>
        <body>
          <header>
            <nav><a href="/home">Home</a> <a href="/login">Sign In</a> <a href="/search">Search</a></nav>
          </header>
          <aside class="sidebar">Navigation Sidebar Links</aside>
          <main>
            <article>
              <h1>\(title)</h1>
              \(paragraphsHTML)
              \(linksHTML)
            </article>
          </main>
          <footer>
            <p>Last updated: \(footerTimestamp)</p>
            <p>Build ID: \(buildHash)</p>
            <p>Copyright © 2026 Example Docs</p>
          </footer>
        </body>
        </html>
        """
    }

    static func longSwiftConcurrencyParagraphs(variant: String = "standard") -> [String] {
        [
            "Swift Concurrency provides structured concurrency primitives including async functions, TaskGroup, and actors to guarantee data-race safety at compile time under Swift 6 strict concurrency checking. Variant \(variant) details isolation domains and actor execution semantics in depth.",
            "Actors protect mutable state by serializing access through an internal mailbox, ensuring that only one task executes isolated code on a given actor instance at a time. However, Swift actors are reentrant across suspension points marked with the await keyword, meaning invariants must always be re-verified after an asynchronous call resumes.",
            "Types that safely cross isolation boundaries conform to the Sendable protocol. Value types composed exclusively of Sendable stored properties automatically synthesize conformance, while reference types must either be immutable final classes or guard internal state using OSAllocatedUnfairLock or actor isolation.",
            "Structured concurrency links child task lifetimes to their parent scope via async let bindings and throwing task groups. Cancellation propagates cooperatively down the task tree, allowing network transports and file indexers to halt cleanly without leaking file descriptors or orphaned background workers.",
            "Choosing between actor isolation and synchronous locks depends on whether critical sections perform asynchronous suspension. Synchronous locks avoid executor hops for microsecond state mutations, whereas actors shine when coordinating multi-step async workflows across streaming pipelines and local SQLite repositories."
        ]
    }

    static func longCookingParagraphs() -> [String] {
        [
            "Baking rustic sourdough bread at home starts with maintaining an active wild yeast starter fed daily with equal weights of unbleached bread flour and filtered lukewarm water. Ambient kitchen temperature strongly influences fermentation velocity and lactic acid balance.",
            "Autolyse hydrates the flour for forty-five minutes before adding starter and fine sea salt, allowing natural enzymes to relax gluten networks and simplify stretch-and-fold handling. Gentle coil folds spaced thirty minutes apart build dough strength without tearing delicate gas bubbles.",
            "Bulk fermentation continues until the dough rises roughly seventy percent and shows a domed surface with fine translucent bubbles along the bowl walls. Shaping creates surface tension across the boule before cold proofing overnight in a lined banneton basket inside the refrigerator.",
            "Preheating a heavy cast-iron Dutch oven to five hundred degrees Fahrenheit traps initial oven steam, encouraging dramatic oven spring and a blistered mahogany crust. Score the chilled dough swiftly with a sharp lame at a shallow angle right before loading.",
            "After twenty minutes covered, remove the lid to caramelize the crust for another twenty minutes until deeply golden. Cool the finished loaf completely on a wire rack for at least two hours before slicing so the open crumb sets properly without turning gummy."
        ]
    }
}
