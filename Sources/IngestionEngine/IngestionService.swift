import CoreModels
import Foundation

/// Production implementation of `IngestionServiceProtocol` coordinating the 5-tier extraction
/// waterfall (`ContentExtractor`), canonical Markdown chunking (`MarkdownSectionProcessor`),
/// "Ping Documentation" live watcher (`DocWatcherService`), and bounded `AutoCrawlEngine`.
public struct IngestionService: IngestionServiceProtocol, Sendable {
    public let transport: any HTTPTransport
    public let sectionProcessor: MarkdownSectionProcessor
    public let extractor: ContentExtractor
    public let watcher: DocWatcherService
    public let crawlEngine: AutoCrawlEngine

    public init(
        transport: any HTTPTransport = URLSessionHTTPTransport(),
        sectionProcessor: MarkdownSectionProcessor = MarkdownSectionProcessor(),
        pdfExtractor: PDFExtractor = PDFExtractor(),
        probeStrategy: ConditionalProbeStrategy = .headThenConditionalGet,
        crawlMaxConcurrency: Int = AutoCrawlEngine.hardMaxConcurrency,
        minimumCrawlHostIntervalSeconds: TimeInterval = AutoCrawlEngine.defaultMinHostIntervalSeconds,
        crawlSleepHandler: CrawlSleepHandler? = nil
    ) {
        self.transport = transport
        self.sectionProcessor = sectionProcessor
        let extractor = ContentExtractor(
            transport: transport,
            sectionProcessor: sectionProcessor,
            pdfExtractor: pdfExtractor
        )
        self.extractor = extractor
        self.watcher = DocWatcherService(
            transport: transport,
            extractor: extractor,
            sectionProcessor: sectionProcessor,
            probeStrategy: probeStrategy
        )
        self.crawlEngine = AutoCrawlEngine(
            transport: transport,
            extractor: extractor,
            sectionProcessor: sectionProcessor,
            maxConcurrency: crawlMaxConcurrency,
            minimumHostIntervalSeconds: minimumCrawlHostIntervalSeconds,
            sleepHandler: crawlSleepHandler
        )
    }

    public func ingestURL(
        _ url: URL,
        notebookID: ULID,
        trustTier: CorpusTrustTier,
        versionMode: VersionMode
    ) async throws -> FetchedSourceResult {
        _ = (notebookID, trustTier, versionMode)
        let extracted = try await extractor.extractURL(url)
        return extracted.fetched
    }

    public func ingestLocalFile(
        _ fileURL: URL,
        notebookID: ULID,
        trustTier: CorpusTrustTier
    ) async throws -> FetchedSourceResult {
        _ = (notebookID, trustTier)
        let extracted = try extractor.extractLocalFile(fileURL)
        return extracted.fetched
    }

    public func pingSource(
        _ source: Source,
        currentSnapshot: SourceSnapshot?,
        currentMarkdown: String?
    ) async throws -> PingCheckResult {
        try await watcher.pingSource(
            source,
            currentSnapshot: currentSnapshot,
            currentMarkdown: currentMarkdown
        )
    }

    public func crawl(
        job: CrawlJob,
        notebookCentroid: [Float]?,
        conceptEmbeddings: [ULID: [Float]],
        embedder: any LocalEmbedderProtocol
    ) -> AsyncThrowingStream<CrawlEvent, Error> {
        crawlEngine.crawl(
            job: job,
            notebookCentroid: notebookCentroid,
            conceptEmbeddings: conceptEmbeddings,
            embedder: embedder
        )
    }

    public func chunkMarkdown(
        _ markdown: String,
        snapshotID: ULID,
        sourceID: ULID,
        notebookID: ULID,
        trustTier: CorpusTrustTier,
        maxTokens: Int = MarkdownSectionProcessor.defaultMaxTokens,
        headingFilter: Set<String>? = nil
    ) -> [SourceChunk] {
        sectionProcessor.chunkMarkdown(
            markdown,
            snapshotID: snapshotID,
            sourceID: sourceID,
            notebookID: notebookID,
            trustTier: trustTier,
            maxTokens: maxTokens,
            headingFilter: headingFilter
        )
    }

    public func computeSectionHashes(markdown: String) -> [String: String] {
        sectionProcessor.computeSectionHashes(markdown)
    }

    public func computeSimHash64(text: String) -> UInt64 {
        SimHash.compute64(text: text)
    }
}
