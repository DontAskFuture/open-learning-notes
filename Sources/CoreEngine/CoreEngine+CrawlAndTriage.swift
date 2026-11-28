import CoreModels
import Foundation
import IngestionEngine
import StorageEngine

extension OpenLearningCoreEngine {
    // MARK: - Bounded Auto-Crawl (PRD FR-3.2 / FR-3.3 / FR-3.4)

    /// Executes a bounded, robots-respecting, zero-CLI Auto-Crawl job, streaming `CrawlEvent`s
    /// and quarantining 100% of surviving pages in `CrawlCandidate(triageStatus: .pendingTriage)`.
    /// Guarantees 0% RAG leakage into `.cache/search-index.sqlite` until human triage promotion.
    public nonisolated func startAutoCrawl(
        notebookID: ULID,
        seedURL: URL,
        mode: CrawlMode = .docTree,
        maxDepth: Int = 1,
        maxPages: Int = 20,
        relevanceThreshold: Double = 0.55,
        domainRules: CrawlDomainRules = CrawlDomainRules()
    ) -> AsyncThrowingStream<CrawlEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await self.runPersistedAutoCrawl(
                        notebookID: notebookID,
                        seedURLs: [seedURL.absoluteString],
                        mode: mode,
                        maxDepth: maxDepth,
                        maxPages: maxPages,
                        relevanceThreshold: relevanceThreshold,
                        domainRules: domainRules,
                        continuation: continuation
                    )
                    continuation.finish()
                } catch is CancellationError {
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

    /// String-URL convenience overload for SwiftUI forms.
    public nonisolated func startAutoCrawl(
        notebookID: ULID,
        seedURL: String,
        mode: CrawlMode = .docTree,
        maxDepth: Int = 1,
        maxPages: Int = 20,
        relevanceThreshold: Double = 0.55,
        domainRules: CrawlDomainRules = CrawlDomainRules()
    ) -> AsyncThrowingStream<CrawlEvent, Error> {
        guard let url = URL(string: seedURL.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return AsyncThrowingStream { continuation in
                continuation.finish(throwing: IngestionError.invalidURL(seedURL))
            }
        }
        return startAutoCrawl(
            notebookID: notebookID,
            seedURL: url,
            mode: mode,
            maxDepth: maxDepth,
            maxPages: maxPages,
            relevanceThreshold: relevanceThreshold,
            domainRules: domainRules
        )
    }

    // MARK: - Reading Triage Inbox & Mobile Share Capture (PRD FR-3.4 / FR-6.6)

    public func listTriageCandidates(notebookID: ULID) async throws -> [CrawlCandidateDTO] {
        let candidates = try await knowledgeStore.listCrawlCandidates(
            notebookID: notebookID,
            status: .pendingTriage
        )
        return candidates.map(CrawlCandidateDTO.init(candidate:))
    }

    /// Desktop helper allowing inspection of any triage bucket (`nil` returns all statuses).
    public func listTriageCandidateEntities(
        notebookID: ULID,
        status: TriageStatus? = .pendingTriage
    ) async throws -> [CrawlCandidate] {
        try await knowledgeStore.listCrawlCandidates(notebookID: notebookID, status: status)
    }

    /// Applies human triage (`A` Promote Supplemental, `P` Promote Pinned, `S` Save Later, `X` Dismiss, `M` Mute Domain).
    /// Promoting immediately materializes a `Source`, indexes its chunks into `.cache/search-index.sqlite`,
    /// and refreshes the notebook's semantic centroid.
    @discardableResult
    public func triageCandidate(
        candidateID: ULID,
        action: TriageActionDTO
    ) async throws -> CrawlCandidateDTO {
        guard var candidate = try await knowledgeStore.fetchCrawlCandidate(id: candidateID) else {
            throw DomainError.entityNotFound(entity: "CrawlCandidate", id: candidateID.canonicalString)
        }

        let now = Date()
        let nextStatus: TriageStatus
        let promotedTrustTier: CorpusTrustTier?

        switch action {
        case .promoteSupplemental:
            nextStatus = .promotedSupplemental
            promotedTrustTier = .supplementalReading
        case .promotePinned:
            nextStatus = .promotedPinned
            promotedTrustTier = .pinnedAuthoritative
        case .saveLater:
            nextStatus = .savedLater
            promotedTrustTier = nil
        case .dismiss:
            nextStatus = .dismissed
            promotedTrustTier = nil
        case .muteDomain:
            nextStatus = .domainMuted
            promotedTrustTier = nil
        }

        try await knowledgeStore.updateCandidateTriage(
            candidateID: candidateID,
            status: nextStatus,
            triagedAt: now
        )
        candidate.triageStatus = nextStatus
        candidate.triagedAt = now

        if let trustTier = promotedTrustTier {
            try await promoteCandidateToActiveSource(candidate: candidate, trustTier: trustTier)
        }

        return CrawlCandidateDTO(candidate: candidate)
    }

    /// Scoped ingest endpoint for mobile 1-tap share capture (`/api/v1/inbox`, PRD FR-6.6).
    /// Always quarantines captured URLs into `.pendingTriage` (never pollutes active RAG).
    public func captureInboxURL(_ request: InboxCaptureRequestDTO) async throws -> CrawlCandidateDTO {
        _ = try await requireNotebook(id: request.targetNotebookID)
        guard let canonicalURL = URLCanonicalizer.canonicalize(request.url) else {
            throw IngestionError.invalidURL(request.url)
        }

        if let host = canonicalURL.host?.lowercased(),
           try await knowledgeStore.isDomainMuted(notebookID: request.targetNotebookID, host: host) {
            throw DomainError.securityPolicyViolation(
                reason: "Domain '\(host)' is muted for this notebook"
            )
        }

        var title = request.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        var snippet = request.note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var wordCount = 0
        var simhash64: UInt64 = 0
        var contentSHA256 = ""
        var extractionTier: ExtractionTier = .tier2HTMLReadability
        var manualCaptureReason: String?
        var extractedMarkdown: String?

        do {
            let fetched = try await ingestionService.ingestURL(
                canonicalURL,
                notebookID: request.targetNotebookID,
                trustTier: .supplementalReading,
                versionMode: .rollingLatest
            )
            if title == nil || title?.isEmpty == true {
                title = fetched.title
            }
            extractedMarkdown = fetched.markdown
            contentSHA256 = fetched.contentSHA256
            simhash64 = ingestionService.computeSimHash64(text: fetched.markdown)
            extractionTier = fetched.extractionTier
            wordCount = fetched.markdown.split(whereSeparator: { $0.isWhitespace }).count
            if snippet.isEmpty {
                snippet = Self.makeCandidateSnippet(from: fetched.markdown)
            }
        } catch let IngestionError.antiBotDetected(_, _, reason) {
            manualCaptureReason = reason
        } catch {
            // Preserve the captured URL cleanly even if offline or transiently unreachable
            manualCaptureReason = error.localizedDescription
        }

        let resolvedTitle = (title?.isEmpty == false)
            ? title!
            : (canonicalURL.host ?? canonicalURL.absoluteString)

        let modelID = embedder.modelID
        let relevanceInput = "\(resolvedTitle)\n\n\(extractedMarkdown.map { String($0.prefix(1_200)) } ?? snippet)"
        let pageEmbedding = try await embedder.embed(text: relevanceInput)
        let centroid = try await searchIndex.fetchNotebookCentroid(
            notebookID: request.targetNotebookID,
            modelID: modelID
        )
        let conceptEmbeddings = try await searchIndex.fetchConceptEmbeddings(
            notebookID: request.targetNotebookID,
            modelID: modelID
        )

        let relevanceScore: Double
        if let centroid, !centroid.isEmpty {
            let rawCosine = Double(VectorCodec.dotProduct(VectorCodec.l2Normalize(pageEmbedding), VectorCodec.l2Normalize(centroid)))
            relevanceScore = max(0.0, min(1.0, rawCosine))
        } else {
            relevanceScore = 1.0
        }

        let matchedConceptIDs = conceptEmbeddings
            .map { (id: $0.key, sim: Double(VectorCodec.dotProduct(pageEmbedding, $0.value))) }
            .filter { $0.sim >= 0.30 }
            .sorted { $0.sim > $1.sim }
            .prefix(3)
            .map(\.id)

        let candidate = CrawlCandidate(
            crawlJobID: nil,
            notebookID: request.targetNotebookID,
            canonicalURL: canonicalURL.absoluteString,
            title: resolvedTitle,
            snippet: snippet.isEmpty ? "Captured URL awaiting triage" : snippet,
            previewMarkdownRelPath: nil,
            wordCount: wordCount,
            simhash64: simhash64,
            contentSHA256: contentSHA256,
            relevanceScore: relevanceScore,
            matchedConceptIDs: matchedConceptIDs,
            triageStatus: .pendingTriage,
            extractionTier: extractionTier,
            needsManualCaptureReason: manualCaptureReason
        )

        try await knowledgeStore.upsertCrawlCandidate(candidate)
        if let extractedMarkdown {
            crawlCandidatePreviewCache[candidate.id] = extractedMarkdown
        }
        return CrawlCandidateDTO(candidate: candidate)
    }

    // MARK: - Private Crawl & Promotion Helpers

    private func runPersistedAutoCrawl(
        notebookID: ULID,
        seedURLs: [String],
        mode: CrawlMode,
        maxDepth: Int,
        maxPages: Int,
        relevanceThreshold: Double,
        domainRules: CrawlDomainRules,
        continuation: AsyncThrowingStream<CrawlEvent, Error>.Continuation
    ) async throws {
        _ = try await requireNotebook(id: notebookID)

        var job = CrawlJob(
            notebookID: notebookID,
            seedURLs: seedURLs,
            mode: mode,
            maxDepth: maxDepth,
            maxPages: maxPages,
            domainRules: domainRules,
            relevanceThreshold: relevanceThreshold,
            status: .running
        )
        try await knowledgeStore.upsertCrawlJob(job)

        let modelID = embedder.modelID
        let centroid = try await searchIndex.fetchNotebookCentroid(notebookID: notebookID, modelID: modelID)
        let conceptEmbeddings = try await searchIndex.fetchConceptEmbeddings(notebookID: notebookID, modelID: modelID)

        let stream = ingestionService.crawl(
            job: job,
            notebookCentroid: centroid,
            conceptEmbeddings: conceptEmbeddings,
            embedder: embedder
        )

        for try await event in stream {
            try Task.checkCancellation()
            switch event {
            case .candidateDiscovered(var candidate):
                if let host = URL(string: candidate.canonicalURL)?.host?.lowercased(),
                   try await knowledgeStore.isDomainMuted(notebookID: notebookID, host: host) {
                    continuation.yield(.pageSkipped(url: candidate.canonicalURL, reason: "Domain '\(host)' is muted"))
                    continue
                }
                // Enforce strict quarantine invariant: NEVER index into `.cache/search-index.sqlite` here.
                candidate.triageStatus = .pendingTriage
                try await knowledgeStore.upsertCrawlCandidate(candidate)
                continuation.yield(.candidateDiscovered(candidate))

            case .manualCaptureRequired(let url, let reason):
                let candidate = CrawlCandidate(
                    crawlJobID: job.id,
                    notebookID: notebookID,
                    canonicalURL: url,
                    title: URL(string: url)?.host ?? url,
                    snippet: "Manual capture required: \(reason)",
                    triageStatus: .pendingTriage,
                    needsManualCaptureReason: reason
                )
                try await knowledgeStore.upsertCrawlCandidate(candidate)
                continuation.yield(.manualCaptureRequired(url: url, reason: reason))

            case .completed(let completedJob):
                job = completedJob
                try await knowledgeStore.upsertCrawlJob(completedJob)
                continuation.yield(.completed(job: completedJob))

            case .progress, .pageSkipped:
                continuation.yield(event)
            }
        }
    }

    private func promoteCandidateToActiveSource(
        candidate: CrawlCandidate,
        trustTier: CorpusTrustTier
    ) async throws {
        // 1. Prefer live extraction through IngestionService when URL is reachable (or mock-transport backed)
        if let url = URL(string: candidate.canonicalURL),
           let scheme = url.scheme?.lowercased(),
           (scheme == "http" || scheme == "https" || scheme == "file") {
            do {
                _ = try await pinURLSource(
                    notebookID: candidate.notebookID,
                    url: url,
                    title: candidate.title,
                    trustTier: trustTier,
                    versionMode: .rollingLatest,
                    watchCadence: .manual
                )
                return
            } catch {
                // Fall back to cached preview or snippet markdown so offline/demo promotions still work seamlessly
            }
        }

        let fallbackMarkdown: String
        if let cached = crawlCandidatePreviewCache[candidate.id],
           !cached.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fallbackMarkdown = cached
        } else if let previewRelPath = candidate.previewMarkdownRelPath,
                  let diskMarkdown = try? String(contentsOf: absoluteVaultURL(forRelativePath: previewRelPath), encoding: .utf8),
                  !diskMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fallbackMarkdown = diskMarkdown
        } else {
            fallbackMarkdown = """
            # \(candidate.title)

            Source URL: \(candidate.canonicalURL)

            \(candidate.snippet)
            """
        }

        _ = try await pinMarkdownSource(
            notebookID: candidate.notebookID,
            title: candidate.title,
            markdown: fallbackMarkdown,
            canonicalURL: candidate.canonicalURL,
            sourceType: .webArticle,
            trustTier: trustTier,
            versionMode: .rollingLatest,
            watchCadence: .manual,
            extractionTier: candidate.extractionTier
        )
    }

    private static func makeCandidateSnippet(from markdown: String) -> String {
        let lines = markdown
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix("```") && !$0.hasPrefix("<!--") }
        let joined = lines.joined(separator: " ")
        let source = joined.isEmpty ? markdown : joined
        if source.count <= 240 {
            return source
        }
        return String(source.prefix(237)) + "..."
    }
}
