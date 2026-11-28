import CoreModels
import Foundation

/// Sleep callback used by `HostPolitenessLimiter` so production enforces real wall-clock delays
/// (`<= 1 req/sec/host` and `robots.txt` `Crawl-Delay`) while unit tests can observe delays without waiting.
public typealias CrawlSleepHandler = @Sendable (TimeInterval) async throws -> Void

/// Per-host politeness rate limiter enforcing `<= 1 req/sec/host` and `robots.txt` `Crawl-Delay` (PRD FR-3.2).
public actor HostPolitenessLimiter {
    private let minimumHostIntervalSeconds: TimeInterval
    private let sleepHandler: CrawlSleepHandler
    private let clock = ContinuousClock()
    private var nextAllowedByHost: [String: ContinuousClock.Instant] = [:]

    public init(
        minimumHostIntervalSeconds: TimeInterval = 1.0,
        sleepHandler: CrawlSleepHandler? = nil
    ) {
        self.minimumHostIntervalSeconds = max(0.0, minimumHostIntervalSeconds)
        self.sleepHandler = sleepHandler ?? { seconds in
            guard seconds > 0 else { return }
            let nanos = UInt64((seconds * 1_000_000_000.0).rounded(.up))
            try await Task.sleep(nanoseconds: nanos)
        }
    }

    /// Reserves the next polite slot for `host` and sleeps until allowed. Returns the waited duration in seconds.
    @discardableResult
    public func waitForSlot(host: String, crawlDelaySeconds: TimeInterval?) async throws -> TimeInterval {
        let key = host.lowercased()
        let requiredInterval = max(minimumHostIntervalSeconds, max(0.0, crawlDelaySeconds ?? 0.0))
        let now = clock.now

        let waitSeconds: TimeInterval
        let slotInstant: ContinuousClock.Instant

        if let nextAllowed = nextAllowedByHost[key], nextAllowed > now {
            slotInstant = nextAllowed
            let diff = nextAllowed - now
            waitSeconds = Double(diff.components.seconds) + Double(diff.components.attoseconds) / 1e18
        } else {
            slotInstant = now
            waitSeconds = 0.0
        }

        nextAllowedByHost[key] = slotInstant + .milliseconds(Int((requiredInterval * 1000.0).rounded()))

        if waitSeconds > 0 {
            try await sleepHandler(waitSeconds)
        }
        return waitSeconds
    }
}

/// Bounded auto-crawl engine enforcing strict hard caps, `robots.txt` politeness, URL canonicalization,
/// trap-path filtering, stub rejection, 64-bit SimHash near-duplicate detection, and zero-CLI local
/// semantic relevance gating routing 100% of surviving pages to `CrawlCandidate(triageStatus: .pendingTriage)`
/// (PRD FR-3.2, FR-3.3, FR-3.4).
public struct AutoCrawlEngine: Sendable {
    public static let hardMaxConcurrency: Int = 3
    public static let defaultMinimumWordCount: Int = 180
    public static let defaultMaxLinkTextRatio: Double = 0.65
    public static let defaultSimHashThreshold: Int = SimHash.defaultNearDuplicateThreshold
    public static let defaultMinHostIntervalSeconds: TimeInterval = 1.0
    public static let defaultConceptMatchFloor: Double = 0.35

    public let transport: any HTTPTransport
    public let extractor: ContentExtractor
    public let sectionProcessor: MarkdownSectionProcessor
    public let maxConcurrency: Int
    public let minimumWordCount: Int
    public let maxLinkTextRatio: Double
    public let simHashThreshold: Int
    public let minimumHostIntervalSeconds: TimeInterval
    public let sleepHandler: CrawlSleepHandler?

    public init(
        transport: any HTTPTransport,
        extractor: ContentExtractor? = nil,
        sectionProcessor: MarkdownSectionProcessor = MarkdownSectionProcessor(),
        maxConcurrency: Int = AutoCrawlEngine.hardMaxConcurrency,
        minimumWordCount: Int = AutoCrawlEngine.defaultMinimumWordCount,
        maxLinkTextRatio: Double = AutoCrawlEngine.defaultMaxLinkTextRatio,
        simHashThreshold: Int = AutoCrawlEngine.defaultSimHashThreshold,
        minimumHostIntervalSeconds: TimeInterval = AutoCrawlEngine.defaultMinHostIntervalSeconds,
        sleepHandler: CrawlSleepHandler? = nil
    ) {
        self.transport = transport
        self.sectionProcessor = sectionProcessor
        self.extractor = extractor ?? ContentExtractor(transport: transport, sectionProcessor: sectionProcessor)
        self.maxConcurrency = min(max(1, maxConcurrency), Self.hardMaxConcurrency)
        self.minimumWordCount = max(0, minimumWordCount)
        self.maxLinkTextRatio = min(max(0.0, maxLinkTextRatio), 1.0)
        self.simHashThreshold = max(0, simHashThreshold)
        self.minimumHostIntervalSeconds = max(0.0, minimumHostIntervalSeconds)
        self.sleepHandler = sleepHandler
    }

    /// Streams `CrawlEvent` updates for `job`, guaranteeing 0 LLM/CLI calls and routing 100% of
    /// surviving pages to `CrawlCandidate(triageStatus: .pendingTriage)`.
    public func crawl(
        job: CrawlJob,
        notebookCentroid: [Float]?,
        conceptEmbeddings: [ULID: [Float]],
        embedder: any LocalEmbedderProtocol
    ) -> AsyncThrowingStream<CrawlEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await runCrawl(
                        job: job,
                        notebookCentroid: notebookCentroid,
                        conceptEmbeddings: conceptEmbeddings,
                        embedder: embedder,
                        continuation: continuation
                    )
                    continuation.finish()
                } catch is CancellationError {
                    var cancelledJob = job
                    cancelledJob.status = .cancelled
                    cancelledJob.completedAt = Date()
                    continuation.yield(.completed(job: cancelledJob))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    /// Computes exact cosine similarity between two equal-dimension embedding vectors.
    public static func cosineSimilarity(_ lhs: [Float], _ rhs: [Float]) -> Double {
        guard !lhs.isEmpty, lhs.count == rhs.count else { return 0.0 }
        var dot: Double = 0
        var normL: Double = 0
        var normR: Double = 0
        for index in 0..<lhs.count {
            let a = Double(lhs[index])
            let b = Double(rhs[index])
            dot += a * b
            normL += a * a
            normR += b * b
        }
        let denom = (normL * normR).squareRoot()
        guard denom > 0 else { return 0.0 }
        return dot / denom
    }

    // MARK: - Crawl Execution Loop

    private struct FrontierItem: Sendable {
        let url: URL
        let depth: Int
    }

    private enum FetchOutcome: Sendable {
        case extracted(url: URL, depth: Int, document: ExtractedDocument)
        case skipped(url: String, reason: String)
        case manualCapture(url: String, reason: String)
    }

    private func runCrawl(
        job initialJob: CrawlJob,
        notebookCentroid: [Float]?,
        conceptEmbeddings: [ULID: [Float]],
        embedder: any LocalEmbedderProtocol,
        continuation: AsyncThrowingStream<CrawlEvent, Error>.Continuation
    ) async throws {
        // Re-clamp hard caps defensively in case a caller mutated `CrawlJob` fields after `init`.
        let effectiveMaxDepth: Int = initialJob.mode == .singleURL
            ? 0
            : min(max(0, initialJob.maxDepth), CrawlJob.hardCapMaxDepth)
        let effectiveMaxPages = min(max(1, initialJob.maxPages), CrawlJob.hardCapMaxPages)
        let effectiveMaxResponseBytes = min(max(1, initialJob.maxResponseBytes), CrawlJob.defaultMaxResponseBytes)
        let effectiveMaxTotalBytes = min(max(1, initialJob.maxTotalBytes), CrawlJob.defaultMaxTotalBytes)

        var job = initialJob
        job.maxDepth = effectiveMaxDepth
        job.maxPages = effectiveMaxPages
        job.maxResponseBytes = effectiveMaxResponseBytes
        job.maxTotalBytes = effectiveMaxTotalBytes
        job.status = .running
        job.pagesFetched = 0
        job.pagesStaged = 0
        job.pagesFiltered = 0

        let robotsCache = RobotsPolicyCache(transport: transport)
        let politeness = HostPolitenessLimiter(
            minimumHostIntervalSeconds: minimumHostIntervalSeconds,
            sleepHandler: sleepHandler
        )

        var frontier: [FrontierItem] = []
        var queuedOrVisited: Set<String> = []
        var seedHosts: Set<String> = []

        for rawSeed in job.seedURLs {
            guard let canonical = URLCanonicalizer.canonicalize(rawSeed) else {
                job.pagesFiltered += 1
                continuation.yield(.pageSkipped(url: rawSeed, reason: "Invalid or non-HTTP(S) seed URL"))
                continue
            }
            if let host = canonical.host?.lowercased() {
                seedHosts.insert(host)
            }
            if queuedOrVisited.insert(canonical.absoluteString).inserted {
                frontier.append(FrontierItem(url: canonical, depth: 0))
            }
        }

        // For exploratory crawls, allow outbound hosts unless explicitly restricted; for docTree/sitemap, scope to seed hosts by default.
        let defaultAllowedHosts: Set<String> = (job.mode == .exploratoryRelated || job.mode == .rssFeed)
            ? []
            : seedHosts

        var seenContentHashes: Set<String> = []
        var seenSimHashes: [UInt64] = []
        var totalBytesDownloaded = 0
        var pagesAttempted = 0

        var frontierIndex = 0

        while frontierIndex < frontier.count && pagesAttempted < effectiveMaxPages && totalBytesDownloaded < effectiveMaxTotalBytes {
            try Task.checkCancellation()

            // Collect next batch of up to `maxConcurrency` permitted URLs without exceeding `effectiveMaxPages`.
            var batch: [FrontierItem] = []
            while batch.count < maxConcurrency
                    && frontierIndex < frontier.count
                    && (pagesAttempted + batch.count) < effectiveMaxPages {
                let candidateItem = frontier[frontierIndex]
                frontierIndex += 1

                // 1. Domain rules + trap-path deny filter (`/login`, `/search`, `/tag/`, `/page/\d+`)
                if let scopeSkip = URLCanonicalizer.skipReason(
                    for: candidateItem.url,
                    rules: job.domainRules,
                    defaultAllowedHosts: defaultAllowedHosts
                ) {
                    job.pagesFiltered += 1
                    continuation.yield(.pageSkipped(url: candidateItem.url.absoluteString, reason: scopeSkip))
                    continue
                }

                // 2. Real `robots.txt` check before launching HTTP request
                let robotsPolicy = await robotsCache.policy(for: candidateItem.url)
                if !robotsPolicy.isAllowed(url: candidateItem.url) {
                    job.pagesFiltered += 1
                    continuation.yield(.pageSkipped(
                        url: candidateItem.url.absoluteString,
                        reason: "Disallowed by robots.txt"
                    ))
                    continue
                }

                batch.append(candidateItem)
            }

            if batch.isEmpty {
                continue
            }

            pagesAttempted += batch.count

            // Fetch batch concurrently with global concurrency <= 3 and per-host politeness <= 1 req/sec/host.
            let batchOutcomes: [FetchOutcome] = try await withThrowingTaskGroup(of: (Int, FetchOutcome).self) { group in
                for (offset, item) in batch.enumerated() {
                    group.addTask { [extractor] in
                        try Task.checkCancellation()
                        let policy = await robotsCache.policy(for: item.url)
                        if let host = item.url.host {
                            try await politeness.waitForSlot(
                                host: host,
                                crawlDelaySeconds: policy.crawlDelaySeconds
                            )
                        }
                        do {
                            let extracted = try await extractor.extractURL(
                                item.url,
                                maxResponseBytes: effectiveMaxResponseBytes,
                                timeoutSeconds: HTTPTransportDefaults.defaultTimeoutSeconds,
                                allowSpeculativeTier0Probes: item.depth == 0 && (item.url.path.isEmpty || item.url.path == "/")
                            )
                            return (offset, .extracted(url: item.url, depth: item.depth, document: extracted))
                        } catch let IngestionError.antiBotDetected(blockedURL, _, reason) {
                            return (offset, .manualCapture(url: blockedURL, reason: reason))
                        } catch let IngestionError.responseTooLarge(bytes, limit) {
                            return (offset, .skipped(
                                url: item.url.absoluteString,
                                reason: "Response size \(bytes) bytes exceeds cap of \(limit) bytes"
                            ))
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            return (offset, .skipped(
                                url: item.url.absoluteString,
                                reason: error.localizedDescription
                            ))
                        }
                    }
                }

                var ordered: [(Int, FetchOutcome)] = []
                ordered.reserveCapacity(batch.count)
                for try await pair in group {
                    ordered.append(pair)
                }
                return ordered.sorted(by: { $0.0 < $1.0 }).map(\.1)
            }

            // Process results deterministically in BFS order
            for outcome in batchOutcomes {
                switch outcome {
                case .manualCapture(let blockedURL, let reason):
                    job.pagesFetched += 1
                    job.pagesFiltered += 1
                    continuation.yield(.manualCaptureRequired(url: blockedURL, reason: reason))
                    continuation.yield(.progress(
                        jobID: job.id,
                        pagesFetched: job.pagesFetched,
                        pagesStaged: job.pagesStaged,
                        pagesFiltered: job.pagesFiltered,
                        currentURL: blockedURL
                    ))

                case .skipped(let skippedURL, let reason):
                    job.pagesFetched += 1
                    job.pagesFiltered += 1
                    continuation.yield(.pageSkipped(url: skippedURL, reason: reason))
                    continuation.yield(.progress(
                        jobID: job.id,
                        pagesFetched: job.pagesFetched,
                        pagesStaged: job.pagesStaged,
                        pagesFiltered: job.pagesFiltered,
                        currentURL: skippedURL
                    ))

                case .extracted(let url, let depth, let doc):
                    job.pagesFetched += 1
                    totalBytesDownloaded += doc.responseByteCount

                    // Enqueue child URLs if within `maxDepth`
                    if depth < effectiveMaxDepth {
                        for rawChild in doc.fetched.discoveredChildURLs {
                            guard let canonicalChild = URLCanonicalizer.canonicalize(rawChild, relativeTo: url) else {
                                continue
                            }
                            if queuedOrVisited.insert(canonicalChild.absoluteString).inserted {
                                frontier.append(FrontierItem(url: canonicalChild, depth: depth + 1))
                            }
                        }
                    }

                    // Expand index feeds (`sitemap.xml`, `llms.txt`, RSS/Atom, GitHub tree) into child URLs without staging raw index XML
                    if doc.isIndexFeed && depth < effectiveMaxDepth && !doc.fetched.discoveredChildURLs.isEmpty {
                        continuation.yield(.pageSkipped(
                            url: doc.fetched.canonicalURL,
                            reason: "Expanded structured index into \(doc.fetched.discoveredChildURLs.count) child URLs"
                        ))
                        continuation.yield(.progress(
                            jobID: job.id,
                            pagesFetched: job.pagesFetched,
                            pagesStaged: job.pagesStaged,
                            pagesFiltered: job.pagesFiltered,
                            currentURL: doc.fetched.canonicalURL
                        ))
                        continue
                    }

                    // Stub filter 1: `< 180` readable words
                    if doc.wordCount < minimumWordCount {
                        job.pagesFiltered += 1
                        continuation.yield(.pageSkipped(
                            url: doc.fetched.canonicalURL,
                            reason: "Stub page rejected (\(doc.wordCount) words < \(minimumWordCount))"
                        ))
                        continuation.yield(.progress(
                            jobID: job.id,
                            pagesFetched: job.pagesFetched,
                            pagesStaged: job.pagesStaged,
                            pagesFiltered: job.pagesFiltered,
                            currentURL: doc.fetched.canonicalURL
                        ))
                        continue
                    }

                    // Stub filter 2: `> 65%` link-text ratio
                    if doc.linkTextRatio > maxLinkTextRatio {
                        let pct = Int((doc.linkTextRatio * 100.0).rounded())
                        job.pagesFiltered += 1
                        continuation.yield(.pageSkipped(
                            url: doc.fetched.canonicalURL,
                            reason: "Link-heavy stub rejected (\(pct)% link-text ratio > \(Int((maxLinkTextRatio * 100).rounded()))%)"
                        ))
                        continuation.yield(.progress(
                            jobID: job.id,
                            pagesFetched: job.pagesFetched,
                            pagesStaged: job.pagesStaged,
                            pagesFiltered: job.pagesFiltered,
                            currentURL: doc.fetched.canonicalURL
                        ))
                        continue
                    }

                    // Exact SHA-256 duplicate check
                    if !seenContentHashes.insert(doc.fetched.contentSHA256).inserted {
                        job.pagesFiltered += 1
                        continuation.yield(.pageSkipped(
                            url: doc.fetched.canonicalURL,
                            reason: "Exact duplicate content SHA-256"
                        ))
                        continue
                    }

                    // 64-bit SimHash near-duplicate detector (Hamming distance `<= 3`)
                    let simhash = SimHash.compute64(text: doc.fetched.markdown)
                    if seenSimHashes.contains(where: { SimHash.isNearDuplicate(simhash, $0, threshold: simHashThreshold) }) {
                        job.pagesFiltered += 1
                        continuation.yield(.pageSkipped(
                            url: doc.fetched.canonicalURL,
                            reason: "Near-duplicate rejected (SimHash Hamming distance <= \(simHashThreshold))"
                        ))
                        continue
                    }
                    seenSimHashes.append(simhash)

                    // Zero-CLI Local Semantic Relevance Gate (`LocalEmbedderProtocol`)
                    let relevanceInput = buildRelevanceText(
                        title: doc.fetched.title,
                        markdown: doc.fetched.markdown,
                        maxTokens: min(350, embedder.maxTokenCount)
                    )
                    let pageEmbedding = try await embedder.embed(text: relevanceInput)

                    let relevanceScore: Double
                    if let centroid = notebookCentroid, !centroid.isEmpty {
                        let rawCosine = Self.cosineSimilarity(pageEmbedding, centroid)
                        relevanceScore = max(0.0, min(1.0, rawCosine))
                        if relevanceScore < job.relevanceThreshold {
                            job.pagesFiltered += 1
                            continuation.yield(.pageSkipped(
                                url: doc.fetched.canonicalURL,
                                reason: String(
                                    format: "Below semantic relevance threshold (%.3f < %.2f)",
                                    relevanceScore,
                                    job.relevanceThreshold
                                )
                            ))
                            continue
                        }
                    } else {
                        relevanceScore = 1.0
                    }

                    // Tag top-3 matched concepts locally via cosine similarity
                    let matchedConceptIDs = matchTopConcepts(
                        pageEmbedding: pageEmbedding,
                        conceptEmbeddings: conceptEmbeddings,
                        floor: min(Self.defaultConceptMatchFloor, job.relevanceThreshold * 0.75)
                    )

                    let snippet = buildPreviewSnippet(from: doc.fetched.markdown)

                    // MANDATORY QUARANTINE: 100% of surviving pages enter `.pendingTriage` (never active RAG!)
                    let candidate = CrawlCandidate(
                        crawlJobID: job.id,
                        notebookID: job.notebookID,
                        canonicalURL: doc.fetched.canonicalURL,
                        title: doc.fetched.title,
                        snippet: snippet,
                        previewMarkdownRelPath: nil,
                        wordCount: doc.wordCount,
                        simhash64: simhash,
                        contentSHA256: doc.fetched.contentSHA256,
                        relevanceScore: relevanceScore,
                        matchedConceptIDs: matchedConceptIDs,
                        triageStatus: .pendingTriage,
                        extractionTier: doc.fetched.extractionTier,
                        needsManualCaptureReason: nil
                    )

                    job.pagesStaged += 1
                    continuation.yield(.candidateDiscovered(candidate))
                    continuation.yield(.progress(
                        jobID: job.id,
                        pagesFetched: job.pagesFetched,
                        pagesStaged: job.pagesStaged,
                        pagesFiltered: job.pagesFiltered,
                        currentURL: doc.fetched.canonicalURL
                    ))
                }
            }
        }

        job.status = .completed
        job.completedAt = Date()
        continuation.yield(.completed(job: job))
    }

    /// Extracts `title + headings + opening (~350 tokens)` for local semantic embedding (PRD FR-3.3).
    private func buildRelevanceText(title: String, markdown: String, maxTokens: Int) -> String {
        let sections = sectionProcessor.parseSections(markdown)
        let headings = sections
            .map(\.headingPath)
            .filter { $0 != MarkdownSectionProcessor.rootHeadingPath }
            .prefix(12)
            .joined(separator: " | ")

        var headerBlock = title
        if !headings.isEmpty {
            headerBlock += "\n" + headings
        }

        let words = markdown.split(whereSeparator: { $0.isWhitespace })
        let openingWordLimit = max(50, maxTokens - sectionProcessor.estimateTokenCount(headerBlock))
        let opening = words.prefix(openingWordLimit).joined(separator: " ")

        return "\(headerBlock)\n\n\(opening)"
    }

    private func matchTopConcepts(
        pageEmbedding: [Float],
        conceptEmbeddings: [ULID: [Float]],
        floor: Double
    ) -> [ULID] {
        guard !conceptEmbeddings.isEmpty else { return [] }
        let scored: [(ULID, Double)] = conceptEmbeddings.compactMap { conceptID, vector in
            let sim = Self.cosineSimilarity(pageEmbedding, vector)
            return sim >= floor ? (conceptID, sim) : nil
        }
        return scored
            .sorted { lhs, rhs in
                if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
                return lhs.0 < rhs.0
            }
            .prefix(3)
            .map(\.0)
    }

    private func buildPreviewSnippet(from markdown: String) -> String {
        let nonHeadingLines = markdown
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix("```") && !$0.hasPrefix("<!--") }
        let joined = nonHeadingLines.joined(separator: " ")
        let source = joined.isEmpty ? markdown : joined
        if source.count <= 240 {
            return source
        }
        return String(source.prefix(237)) + "..."
    }
}
