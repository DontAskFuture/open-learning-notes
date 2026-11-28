import Foundation

// MARK: - Ping Documentation Upstream Change Event (PRD FR-2.3)

/// Domain event emitted whenever a Ping check detects substantive per-heading SHA-256 changes.
/// Drives targeted re-chunking/re-embedding of mutated sections and W3C 3-tier fuzzy re-anchoring.
public struct SourceSectionsChanged: Codable, Sendable, Hashable {
    public let eventID: ULID
    public let sourceID: ULID
    public let notebookID: ULID
    public let oldSnapshotID: ULID?
    public let newSnapshotID: ULID
    public let addedHeadingPaths: [String]
    public let mutatedHeadingPaths: [String]
    public let removedHeadingPaths: [String]
    public let occurredAt: Date

    public init(
        eventID: ULID = .generate(),
        sourceID: ULID,
        notebookID: ULID,
        oldSnapshotID: ULID?,
        newSnapshotID: ULID,
        addedHeadingPaths: [String] = [],
        mutatedHeadingPaths: [String] = [],
        removedHeadingPaths: [String] = [],
        occurredAt: Date = Date()
    ) {
        self.eventID = eventID
        self.sourceID = sourceID
        self.notebookID = notebookID
        self.oldSnapshotID = oldSnapshotID
        self.newSnapshotID = newSnapshotID
        self.addedHeadingPaths = addedHeadingPaths
        self.mutatedHeadingPaths = mutatedHeadingPaths
        self.removedHeadingPaths = removedHeadingPaths
        self.occurredAt = occurredAt
    }

    /// All heading paths whose chunks must be re-indexed in `.cache/search-index.sqlite`.
    public var headingsRequiringReindex: Set<String> {
        Set(addedHeadingPaths).union(mutatedHeadingPaths)
    }

    /// All heading paths whose existing `SourceAnchor`s must undergo fuzzy re-anchoring.
    public var headingsRequiringReanchor: Set<String> {
        Set(mutatedHeadingPaths).union(removedHeadingPaths)
    }
}

/// Outcome of 3-tier W3C fuzzy re-anchoring for a single `SourceAnchor` (PRD FR-2.3).
public struct ReAnchorResult: Codable, Sendable, Hashable {
    public let anchorID: ULID
    public let previousStatus: AnchorStatus
    public let newStatus: AnchorStatus
    public let similarity: Double
    public let updatedAnchor: SourceAnchor
    public let impactedNoteIDs: [ULID]
    public let impactedStudyItemIDs: [ULID]
    public let impactedConceptIDs: [ULID]

    public init(
        anchorID: ULID,
        previousStatus: AnchorStatus,
        newStatus: AnchorStatus,
        similarity: Double,
        updatedAnchor: SourceAnchor,
        impactedNoteIDs: [ULID] = [],
        impactedStudyItemIDs: [ULID] = [],
        impactedConceptIDs: [ULID] = []
    ) {
        self.anchorID = anchorID
        self.previousStatus = previousStatus
        self.newStatus = newStatus
        self.similarity = similarity
        self.updatedAnchor = updatedAnchor
        self.impactedNoteIDs = impactedNoteIDs
        self.impactedStudyItemIDs = impactedStudyItemIDs
        self.impactedConceptIDs = impactedConceptIDs
    }
}

// MARK: - Crawl & Grounded Q&A Stream Events

/// Progress and candidate events streamed by `IngestionServiceProtocol.crawl(...)`.
public enum CrawlEvent: Codable, Sendable, Hashable {
    case progress(
        jobID: ULID,
        pagesFetched: Int,
        pagesStaged: Int,
        pagesFiltered: Int,
        currentURL: String?
    )
    case candidateDiscovered(CrawlCandidate)
    case pageSkipped(url: String, reason: String)
    case manualCaptureRequired(url: String, reason: String)
    case completed(job: CrawlJob)
}

/// Verified inline citation pill rendered in Q&A responses and the Instant Grounding Rail (PRD FR-1.2 / FR-1.4).
public struct CitationChip: Codable, Sendable, Hashable {
    /// Deterministic prompt tag such as `"C1"`, `"C2"`.
    public let citationKey: String
    public let chunkID: ULID
    public let sourceID: ULID
    public let snapshotID: ULID
    public let sourceTitle: String
    public let headingPath: String
    public let trustTier: CorpusTrustTier
    public let charStart: Int
    public let charEnd: Int
    public let pageNumber: Int?
    public let verbatimExcerpt: String
    public let anchorStatus: AnchorStatus

    public init(
        citationKey: String,
        chunkID: ULID,
        sourceID: ULID,
        snapshotID: ULID,
        sourceTitle: String,
        headingPath: String,
        trustTier: CorpusTrustTier,
        charStart: Int,
        charEnd: Int,
        pageNumber: Int? = nil,
        verbatimExcerpt: String,
        anchorStatus: AnchorStatus = .intact
    ) {
        self.citationKey = citationKey
        self.chunkID = chunkID
        self.sourceID = sourceID
        self.snapshotID = snapshotID
        self.sourceTitle = sourceTitle
        self.headingPath = headingPath
        self.trustTier = trustTier
        self.charStart = charStart
        self.charEnd = charEnd
        self.pageNumber = pageNumber
        self.verbatimExcerpt = verbatimExcerpt
        self.anchorStatus = anchorStatus
    }
}

/// Monotonically sequenced event emitted during a grounded Q&A run (supports V1.5 `seq`-resumable WS).
public struct GroundedAnswerEvent: Codable, Sendable, Hashable {
    public let runID: ULID
    public let seq: Int
    public let payload: GroundedAnswerPayload
    public let timestamp: Date

    public init(
        runID: ULID,
        seq: Int,
        payload: GroundedAnswerPayload,
        timestamp: Date = Date()
    ) {
        self.runID = runID
        self.seq = seq
        self.payload = payload
        self.timestamp = timestamp
    }
}

/// Payload variants carried inside `GroundedAnswerEvent`.
public enum GroundedAnswerPayload: Codable, Sendable, Hashable {
    /// Instant local `<30 ms` Pre-Answer Grounding Rail before first LLM token.
    case groundingRail([CitationChip])
    case thinkingDelta(String)
    case textDelta(String)
    /// Post-stream Swift-verified citation chips (0 dead `[C#]` links).
    case citationsVerified([CitationChip])
    /// Amber "Beyond Sources" warning badge for `augmented` mode.
    case beyondSourcesWarning(isBeyondSources: Bool)
    case warning(code: String, message: String)
    case completed(usage: TokenUsage?, durationMs: Int)
    case failed(message: String)
}
