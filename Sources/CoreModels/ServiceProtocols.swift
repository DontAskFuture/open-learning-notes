import Foundation

// MARK: - Shared Retrieval, Ingestion, Study & Graph Value Types

/// Query specification for hybrid `FTS5` BM25 + SIMD vector Reciprocal Rank Fusion (`k = 60`).
public struct HybridSearchQuery: Codable, Sendable, Hashable {
    public let notebookID: ULID
    public let queryText: String
    /// When non-nil, strictly restricts results to chunks belonging to these source IDs.
    public let allowedSourceIDs: Set<ULID>?
    public let allowedTrustTiers: Set<CorpusTrustTier>
    public let includeUserNotes: Bool
    public let limit: Int
    public let rrfK: Double

    public init(
        notebookID: ULID,
        queryText: String,
        allowedSourceIDs: Set<ULID>? = nil,
        allowedTrustTiers: Set<CorpusTrustTier> = [.pinnedAuthoritative, .supplementalReading],
        includeUserNotes: Bool = false,
        limit: Int = 10,
        rrfK: Double = 60.0
    ) {
        self.notebookID = notebookID
        self.queryText = queryText
        self.allowedSourceIDs = allowedSourceIDs
        self.allowedTrustTiers = allowedTrustTiers
        self.includeUserNotes = includeUserNotes
        self.limit = limit
        self.rrfK = rrfK
    }
}

/// Ranked chunk hit returned by `SearchIndexProtocol.hybridSearch(...)`.
public struct HybridSearchHit: Codable, Sendable, Hashable {
    public let chunkID: ULID
    public let sourceID: ULID
    public let snapshotID: ULID
    public let notebookID: ULID
    public let trustTier: CorpusTrustTier
    public let sourceTitle: String
    public let headingPath: String
    public let charStart: Int
    public let charEnd: Int
    public let pageNumber: Int?
    public let snippet: String
    public let fullChunkText: String
    public let bm25Score: Double?
    public let vectorSimilarity: Double?
    public let rrfScore: Double

    public init(
        chunkID: ULID,
        sourceID: ULID,
        snapshotID: ULID,
        notebookID: ULID,
        trustTier: CorpusTrustTier,
        sourceTitle: String,
        headingPath: String,
        charStart: Int,
        charEnd: Int,
        pageNumber: Int? = nil,
        snippet: String,
        fullChunkText: String,
        bm25Score: Double? = nil,
        vectorSimilarity: Double? = nil,
        rrfScore: Double
    ) {
        self.chunkID = chunkID
        self.sourceID = sourceID
        self.snapshotID = snapshotID
        self.notebookID = notebookID
        self.trustTier = trustTier
        self.sourceTitle = sourceTitle
        self.headingPath = headingPath
        self.charStart = charStart
        self.charEnd = charEnd
        self.pageNumber = pageNumber
        self.snippet = snippet
        self.fullChunkText = fullChunkText
        self.bm25Score = bm25Score
        self.vectorSimilarity = vectorSimilarity
        self.rrfScore = rrfScore
    }
}

/// Pair of derived `SourceChunk` and its dense embedding written into `.cache/search-index.sqlite`.
public struct IndexedChunkRecord: Codable, Sendable, Hashable {
    public let chunk: SourceChunk
    public let sourceTitle: String
    public let embedding: [Float]

    public init(chunk: SourceChunk, sourceTitle: String, embedding: [Float]) {
        self.chunk = chunk
        self.sourceTitle = sourceTitle
        self.embedding = embedding
    }
}

/// Canonicalized ingestion output produced by the 5-tier extraction waterfall (PRD FR-3.1).
public struct FetchedSourceResult: Codable, Sendable, Hashable {
    public let canonicalURL: String
    public let title: String
    public let sourceType: SourceType
    public let extractionTier: ExtractionTier
    public let markdown: String
    public let sectionHashes: [String: String]
    public let contentSHA256: String
    public let etag: String?
    public let lastModified: String?
    public let rawArtifactData: Data?
    public let discoveredChildURLs: [String]

    public init(
        canonicalURL: String,
        title: String,
        sourceType: SourceType,
        extractionTier: ExtractionTier,
        markdown: String,
        sectionHashes: [String: String],
        contentSHA256: String,
        etag: String? = nil,
        lastModified: String? = nil,
        rawArtifactData: Data? = nil,
        discoveredChildURLs: [String] = []
    ) {
        self.canonicalURL = canonicalURL
        self.title = title
        self.sourceType = sourceType
        self.extractionTier = extractionTier
        self.markdown = markdown
        self.sectionHashes = sectionHashes
        self.contentSHA256 = contentSHA256
        self.etag = etag
        self.lastModified = lastModified
        self.rawArtifactData = rawArtifactData
        self.discoveredChildURLs = discoveredChildURLs
    }
}

/// Result of a cheap-first conditional HTTP Ping check (PRD FR-2.2).
public enum PingOutcome: Codable, Sendable, Hashable {
    case notModified304
    case unchangedContentHash(newETag: String?, newLastModified: String?)
    case updated(event: SourceSectionsChanged, fetched: FetchedSourceResult)
    case unreachable(reason: String)
    case needsManualCapture(reason: String)
}

public struct PingCheckResult: Codable, Sendable, Hashable {
    public let sourceID: ULID
    public let outcome: PingOutcome
    public let latencyMs: Int

    public init(sourceID: ULID, outcome: PingOutcome, latencyMs: Int) {
        self.sourceID = sourceID
        self.outcome = outcome
        self.latencyMs = latencyMs
    }
}

/// Enriched card presented in the FSRS-6 daily review queue.
public struct ScheduledReviewCard: Identifiable, Codable, Sendable, Hashable {
    public var id: ULID { studyItem.id }
    public let studyItem: StudyItem
    public let conceptNames: [String]
    public let anchors: [SourceAnchor]
    public let retrievabilityNow: Double
    public let isOverdue: Bool

    public init(
        studyItem: StudyItem,
        conceptNames: [String] = [],
        anchors: [SourceAnchor] = [],
        retrievabilityNow: Double = 0.0,
        isOverdue: Bool = false
    ) {
        self.studyItem = studyItem
        self.conceptNames = conceptNames
        self.anchors = anchors
        self.retrievabilityNow = retrievabilityNow
        self.isOverdue = isOverdue
    }
}

/// Next-interval preview shown on the 4 rating buttons (`Again / Hard / Good / Easy`).
public struct FSRSIntervalPreview: Codable, Sendable, Hashable {
    public let rating: ReviewRating
    public let nextDueAt: Date
    public let scheduledDays: Double
    public let projectedStability: Double

    public init(
        rating: ReviewRating,
        nextDueAt: Date,
        scheduledDays: Double,
        projectedStability: Double
    ) {
        self.rating = rating
        self.nextDueAt = nextDueAt
        self.scheduledDays = scheduledDays
        self.projectedStability = projectedStability
    }
}

/// Ranking rationale for a "What to Study Next" Frontier item (PRD FR-4.3).
public enum StudyFrontierReason: String, Codable, Sendable, Hashable, CaseIterable {
    case staleMasteredConcept = "stale_mastered_concept"
    case weakPrerequisite = "weak_prerequisite"
    case dueHighValueReview = "due_high_value_review"
}

public struct StudyFrontierItem: Identifiable, Codable, Sendable, Hashable {
    public let id: ULID
    public let priorityRank: Int
    public let reason: StudyFrontierReason
    public let conceptID: ULID
    public let conceptName: String
    public let masteryState: MasteryState
    public let hasStaleAnchors: Bool
    public let dueCardCount: Int
    public let recommendedCTA: String

    public init(
        id: ULID = .generate(),
        priorityRank: Int,
        reason: StudyFrontierReason,
        conceptID: ULID,
        conceptName: String,
        masteryState: MasteryState,
        hasStaleAnchors: Bool,
        dueCardCount: Int,
        recommendedCTA: String
    ) {
        self.id = id
        self.priorityRank = priorityRank
        self.reason = reason
        self.conceptID = conceptID
        self.conceptName = conceptName
        self.masteryState = masteryState
        self.hasStaleAnchors = hasStaleAnchors
        self.dueCardCount = dueCardCount
        self.recommendedCTA = recommendedCTA
    }
}

/// 100% local notebook mastery and retention forecast summary (PRD FR-4.3).
public struct NotebookMasterySummary: Codable, Sendable, Hashable {
    public let notebookID: ULID
    public let totalConcepts: Int
    public let masteredCount: Int
    public let consolidatingCount: Int
    public let fragileCount: Int
    public let unexploredCount: Int
    public let staleConceptCount: Int
    public let dueTodayCount: Int
    public let stagedCardCount: Int
    public let averageRetrievability: Double
    public let rollingBrierScore: Double?
    public let forecast7DayReviews: [Int]
    public let forecast30DayReviews: [Int]
    public let frontier: [StudyFrontierItem]

    public init(
        notebookID: ULID,
        totalConcepts: Int = 0,
        masteredCount: Int = 0,
        consolidatingCount: Int = 0,
        fragileCount: Int = 0,
        unexploredCount: Int = 0,
        staleConceptCount: Int = 0,
        dueTodayCount: Int = 0,
        stagedCardCount: Int = 0,
        averageRetrievability: Double = 0.0,
        rollingBrierScore: Double? = nil,
        forecast7DayReviews: [Int] = [],
        forecast30DayReviews: [Int] = [],
        frontier: [StudyFrontierItem] = []
    ) {
        self.notebookID = notebookID
        self.totalConcepts = totalConcepts
        self.masteredCount = masteredCount
        self.consolidatingCount = consolidatingCount
        self.fragileCount = fragileCount
        self.unexploredCount = unexploredCount
        self.staleConceptCount = staleConceptCount
        self.dueTodayCount = dueTodayCount
        self.stagedCardCount = stagedCardCount
        self.averageRetrievability = averageRetrievability
        self.rollingBrierScore = rollingBrierScore
        self.forecast7DayReviews = forecast7DayReviews
        self.forecast30DayReviews = forecast30DayReviews
        self.frontier = frontier
    }
}

/// 2D point for renderer-agnostic graph layout outputs (SwiftUI `Canvas` in v0.1, Metal in V2).
public struct GraphPoint: Codable, Sendable, Hashable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct GraphLayoutNode: Identifiable, Codable, Sendable, Hashable {
    public var id: ULID { ref.id }
    public let ref: GraphNodeRef
    public let title: String
    public let position: GraphPoint
    public let layer: Int
    public let masteryState: MasteryState?
    public let hasStaleRing: Bool
    public let activeItemCount: Int
    public let dueItemCount: Int
    public let isDimmed: Bool

    public init(
        ref: GraphNodeRef,
        title: String,
        position: GraphPoint,
        layer: Int = 0,
        masteryState: MasteryState? = nil,
        hasStaleRing: Bool = false,
        activeItemCount: Int = 0,
        dueItemCount: Int = 0,
        isDimmed: Bool = false
    ) {
        self.ref = ref
        self.title = title
        self.position = position
        self.layer = layer
        self.masteryState = masteryState
        self.hasStaleRing = hasStaleRing
        self.activeItemCount = activeItemCount
        self.dueItemCount = dueItemCount
        self.isDimmed = isDimmed
    }
}

public struct GraphLayoutEdge: Identifiable, Codable, Sendable, Hashable {
    public var id: ULID { edgeID }
    public let edgeID: ULID
    public let from: GraphNodeRef
    public let to: GraphNodeRef
    public let edgeType: GraphEdgeType
    public let status: SuggestionStatus
    public let isDashed: Bool
    public let controlPoints: [GraphPoint]

    public init(
        edgeID: ULID,
        from: GraphNodeRef,
        to: GraphNodeRef,
        edgeType: GraphEdgeType,
        status: SuggestionStatus = .verified,
        isDashed: Bool = false,
        controlPoints: [GraphPoint] = []
    ) {
        self.edgeID = edgeID
        self.from = from
        self.to = to
        self.edgeType = edgeType
        self.status = status
        self.isDashed = isDashed
        self.controlPoints = controlPoints
    }
}

public struct GraphLayoutResult: Codable, Sendable, Hashable {
    public let nodes: [GraphLayoutNode]
    public let edges: [GraphLayoutEdge]
    public let boundsWidth: Double
    public let boundsHeight: Double

    public init(
        nodes: [GraphLayoutNode] = [],
        edges: [GraphLayoutEdge] = [],
        boundsWidth: Double = 0,
        boundsHeight: Double = 0
    ) {
        self.nodes = nodes
        self.edges = edges
        self.boundsWidth = boundsWidth
        self.boundsHeight = boundsHeight
    }
}

// MARK: - 1. KnowledgeStoreProtocol (Canonical `state/knowledge.sqlite`)

/// Canonical durable relational persistence boundary implemented by `StorageEngine`.
/// Never deleted on re-index or embedding upgrades; supports append-only JSONL backups.
public protocol KnowledgeStoreProtocol: Sendable {
    // Projects
    func createProject(_ project: Project) async throws
    func fetchProject(id: ULID) async throws -> Project?
    func listProjects(includeArchived: Bool) async throws -> [Project]
    func updateProject(_ project: Project) async throws
    /// Deletes a project and cleanly detaches any referencing notebooks/conversations (`project_id = NULL`).
    func deleteProject(id: ULID) async throws

    // Notebooks
    func createNotebook(_ notebook: Notebook) async throws
    func fetchNotebook(id: ULID) async throws -> Notebook?
    func listNotebooks() async throws -> [Notebook]
    /// Lists notebooks filtered to `projectID` (or all notebooks when `projectID == nil`).
    func listNotebooks(projectID: ULID?) async throws -> [Notebook]
    func updateNotebook(_ notebook: Notebook) async throws
    func deleteNotebook(id: ULID) async throws

    // Persistent Conversations & Messages
    func createConversation(_ conversation: Conversation) async throws
    func fetchConversation(id: ULID) async throws -> Conversation?
    /// Lists conversations for a notebook ordered pinned-first, then newest `updatedAt`.
    func listConversations(notebookID: ULID) async throws -> [Conversation]
    /// Lists conversations scoped to a project ordered pinned-first, then newest `updatedAt`.
    func listConversations(projectID: ULID) async throws -> [Conversation]
    func updateConversation(_ conversation: Conversation) async throws
    /// Deletes a conversation and cascades deletion to all its `ConversationMessage` rows.
    func deleteConversation(id: ULID) async throws
    func appendConversationMessage(_ message: ConversationMessage) async throws
    func listConversationMessages(conversationID: ULID) async throws -> [ConversationMessage]

    // Sources & WatchPolicy
    func upsertSource(_ source: Source) async throws
    func fetchSource(id: ULID) async throws -> Source?
    func listSources(notebookID: ULID) async throws -> [Source]
    func setSourceSelected(sourceID: ULID, isSelected: Bool) async throws
    func upsertWatchPolicy(_ policy: WatchPolicy) async throws
    func fetchWatchPolicy(sourceID: ULID) async throws -> WatchPolicy?

    // Snapshots & SourceAnchors
    func saveSnapshot(_ snapshot: SourceSnapshot) async throws
    func fetchSnapshot(id: ULID) async throws -> SourceSnapshot?
    func listSnapshots(sourceID: ULID) async throws -> [SourceSnapshot]
    func upsertAnchor(_ anchor: SourceAnchor) async throws
    func fetchAnchor(id: ULID) async throws -> SourceAnchor?
    func listAnchors(sourceID: ULID) async throws -> [SourceAnchor]
    func listAnchors(snapshotID: ULID) async throws -> [SourceAnchor]
    func listStaleAnchors(notebookID: ULID) async throws -> [SourceAnchor]

    // CrawlJobs & Quarantined CrawlCandidates
    func upsertCrawlJob(_ job: CrawlJob) async throws
    func fetchCrawlJob(id: ULID) async throws -> CrawlJob?
    func upsertCrawlCandidate(_ candidate: CrawlCandidate) async throws
    func fetchCrawlCandidate(id: ULID) async throws -> CrawlCandidate?
    func listCrawlCandidates(notebookID: ULID, status: TriageStatus?) async throws -> [CrawlCandidate]
    func updateCandidateTriage(candidateID: ULID, status: TriageStatus, triagedAt: Date) async throws
    func isDomainMuted(notebookID: ULID, host: String) async throws -> Bool

    // Notes & NoteAnchors
    func upsertNote(_ note: Note) async throws
    func fetchNote(id: ULID) async throws -> Note?
    func listNotes(notebookID: ULID) async throws -> [Note]
    func replaceNoteAnchors(noteID: ULID, anchors: [NoteAnchor]) async throws
    func listNoteAnchors(noteID: ULID) async throws -> [NoteAnchor]

    // Concepts & GraphEdges
    func upsertConcept(_ concept: Concept) async throws
    func fetchConcept(id: ULID) async throws -> Concept?
    func listConcepts(notebookID: ULID) async throws -> [Concept]
    func upsertGraphEdge(_ edge: GraphEdge) async throws
    func listGraphEdges(
        notebookID: ULID,
        includeSuggested: Bool,
        includeRejected: Bool
    ) async throws -> [GraphEdge]
    func replaceWikilinkEdges(notebookID: ULID, fromNoteID: ULID, edges: [GraphEdge]) async throws

    // StudyItems & Append-Only ReviewEvents
    func upsertStudyItem(_ item: StudyItem) async throws
    func fetchStudyItem(id: ULID) async throws -> StudyItem?
    func listStudyItems(notebookID: ULID, status: EnrollmentStatus?) async throws -> [StudyItem]
    func appendReviewEvent(_ event: ReviewEvent) async throws -> Bool
    func listReviewEvents(studyItemID: ULID) async throws -> [ReviewEvent]
    func listReviewEvents(notebookID: ULID, since: Date?) async throws -> [ReviewEvent]
    func reviewEventExists(id: ULID) async throws -> Bool

    // ExamSessions & ExamAttempts
    func upsertExamSession(_ session: ExamSession) async throws
    func upsertExamAttempt(_ attempt: ExamAttempt) async throws
    func listExamSessions(notebookID: ULID) async throws -> [ExamSession]

    // LLMRuns & PromptCache
    func upsertLLMRun(_ run: LLMRun) async throws
    func fetchLLMRun(id: ULID) async throws -> LLMRun?
    func lookupPromptCache(
        contentSHA256: String,
        templateVersion: String,
        schemaVersion: String
    ) async throws -> PromptCacheEntry?
    func savePromptCache(_ entry: PromptCacheEntry) async throws

    // Durability & Memory Lifecycle
    func exportJSONLBackup(to directoryURL: URL) async throws
    func shrinkMemory() async
}

// MARK: - 2. SearchIndexProtocol (Disposable `.cache/search-index.sqlite`)

/// Truly disposable hybrid search index (`FTS5` BM25 + ARM64 `vDSP` SIMD cosine + RRF)
/// implemented by `StorageEngine`. Safe to delete and rebuild at any time.
public protocol SearchIndexProtocol: Sendable {
    var embeddingModelID: String { get async }
    var embeddingDimension: Int { get async }

    func indexChunks(_ records: [IndexedChunkRecord]) async throws
    func deleteChunks(snapshotID: ULID, headingPaths: [String]?) async throws
    func deleteChunks(sourceID: ULID) async throws
    func hybridSearch(
        _ query: HybridSearchQuery,
        queryEmbedding: [Float]?
    ) async throws -> [HybridSearchHit]

    func updateNotebookCentroid(notebookID: ULID, centroid: [Float], modelID: String) async throws
    func fetchNotebookCentroid(notebookID: ULID, modelID: String) async throws -> [Float]?
    func upsertConceptEmbedding(conceptID: ULID, notebookID: ULID, embedding: [Float], modelID: String) async throws
    func fetchConceptEmbeddings(notebookID: ULID, modelID: String) async throws -> [ULID: [Float]]

    func resetIndex(embeddingModelID: String, dimension: Int) async throws
    func shrinkMemory() async
}

// MARK: - 3. LocalEmbedderProtocol

/// On-device Apple Silicon embedding engine (`bge-small-en-v1.5` CoreML / NaturalLanguage / MLX).
public protocol LocalEmbedderProtocol: Sendable {
    var modelID: String { get }
    var dimension: Int { get }
    var maxTokenCount: Int { get }

    func embed(text: String) async throws -> [Float]
    func embedBatch(_ texts: [String]) async throws -> [[Float]]
    /// Releases model sessions/buffers when entering State 1 Deep Idle (`<= 80 MB` RAM).
    func unloadResources() async
}

// MARK: - 4. IngestionServiceProtocol

/// Deterministic 5-tier document extraction, Ping watcher, and bounded crawl service
/// implemented by `IngestionEngine`.
public protocol IngestionServiceProtocol: Sendable {
    func ingestURL(
        _ url: URL,
        notebookID: ULID,
        trustTier: CorpusTrustTier,
        versionMode: VersionMode
    ) async throws -> FetchedSourceResult

    func ingestLocalFile(
        _ fileURL: URL,
        notebookID: ULID,
        trustTier: CorpusTrustTier
    ) async throws -> FetchedSourceResult

    func pingSource(
        _ source: Source,
        currentSnapshot: SourceSnapshot?,
        currentMarkdown: String?
    ) async throws -> PingCheckResult

    func crawl(
        job: CrawlJob,
        notebookCentroid: [Float]?,
        conceptEmbeddings: [ULID: [Float]],
        embedder: any LocalEmbedderProtocol
    ) -> AsyncThrowingStream<CrawlEvent, Error>

    func chunkMarkdown(
        _ markdown: String,
        snapshotID: ULID,
        sourceID: ULID,
        notebookID: ULID,
        trustTier: CorpusTrustTier,
        maxTokens: Int,
        headingFilter: Set<String>?
    ) -> [SourceChunk]

    func computeSectionHashes(markdown: String) -> [String: String]
    func computeSimHash64(text: String) -> UInt64
}

// MARK: - 5. StudyEngineProtocol

/// Pure Swift 6 FSRS-6 DSR scheduler, W3C fuzzy re-anchorer, Matuschak card linter,
/// and Concept Mastery calculator implemented by `StudyGraphEngine`.
public protocol StudyEngineProtocol: Sendable {
    func previewIntervals(
        for item: StudyItem,
        now: Date,
        targetRetention: Double
    ) -> [FSRSIntervalPreview]

    func applyReview(
        item: StudyItem,
        rating: ReviewRating,
        preConfidence: Double?,
        durationMs: Int,
        deviceID: String,
        origin: ReviewOrigin,
        now: Date,
        targetRetention: Double
    ) -> (updatedItem: StudyItem, event: ReviewEvent)

    /// Replays unsorted/multi-device client-ULID events deterministically with `<4 h` same-session dedupe guard.
    func replayReviewEvents(
        initialItem: StudyItem,
        events: [ReviewEvent],
        targetRetention: Double
    ) -> (replayedItem: StudyItem, deduplicatedEventIDs: Set<ULID>)

    /// Applies PRD FR-2.4 soft stability reset (`S_new = min(S, maxStabilityDays)`).
    func applySoftReset(item: StudyItem, maxStabilityDays: Double, now: Date) -> StudyItem

    /// Enforces daily new-card cap, sibling burying, and `contrasts_with` interleaving.
    func buildDailyQueue(
        items: [StudyItem],
        dailyNewCardLimit: Int,
        contrastingConceptPairs: [(ULID, ULID)],
        now: Date
    ) -> [StudyItem]

    /// Matuschak prompt quality linter (PRD FR-4.1).
    func lintFlashcard(
        promptMarkdown: String,
        answerMarkdown: String,
        itemType: StudyItemType
    ) -> (score: Double, issues: [QualityLintIssue])

    /// Verifies verbatim quote inside chunk/snapshot and slices W3C `prefix/exact/suffix` (PRD FR-1.5).
    func verifyAndCreateAnchor(
        quote: String,
        in chunk: SourceChunk,
        snapshotMarkdown: String
    ) -> SourceAnchor

    /// 3-tier W3C fuzzy re-anchoring (`exact+prefix+suffix` -> `exact` -> `diff-match-patch`) (PRD FR-2.3).
    func reanchor(
        anchors: [SourceAnchor],
        oldSnapshotMarkdown: String,
        newSnapshotMarkdown: String,
        newSnapshotID: ULID,
        mutatedHeadings: Set<String>,
        removedHeadings: Set<String>
    ) -> [ReAnchorResult]

    func computeConceptMastery(
        concept: Concept,
        items: [StudyItem],
        anchors: [SourceAnchor],
        now: Date
    ) -> Concept

    func buildMasterySummary(
        notebook: Notebook,
        concepts: [Concept],
        items: [StudyItem],
        recentEvents: [ReviewEvent],
        prerequisiteEdges: [GraphEdge],
        now: Date
    ) -> NotebookMasterySummary

    func computeBrierScore(events: [ReviewEvent]) -> Double?
}

// MARK: - 6. GraphLayoutProtocol

/// Background-actor graph layout and bottleneck analyzer implemented by `StudyGraphEngine`.
public protocol GraphLayoutProtocol: Sendable {
    func layoutPrerequisiteDAG(
        concepts: [Concept],
        edges: [GraphEdge],
        highlightedGoalID: ULID?
    ) -> GraphLayoutResult

    func layoutEgoView(
        center: GraphNodeRef,
        concepts: [Concept],
        notes: [Note],
        sources: [Source],
        edges: [GraphEdge],
        maxHops: Int
    ) -> GraphLayoutResult

    /// Upstream `prerequisite_of` BFS returning fragile/unexplored prerequisite bottlenecks (PRD FR-5.4).
    func findPrerequisiteBottlenecks(
        goalConceptID: ULID,
        concepts: [Concept],
        edges: [GraphEdge]
    ) -> [ULID]
}

// MARK: - 7. CoreEngineAPIProtocol

/// High-level headless service boundary implemented by `CoreEngine` (zero SwiftUI/AppKit imports).
/// Consumed directly by `OpenLearningNotesApp` and wrapped over HTTP/WS by V1.5 Hummingbird 2.
public protocol CoreEngineAPIProtocol: Sendable {
    func listNotebooks() async throws -> [NotebookDTO]
    func createNotebook(_ request: CreateNotebookRequestDTO) async throws -> NotebookDTO
    func listSources(notebookID: ULID) async throws -> [SourceDTO]
    func pinSource(_ request: PinSourceRequestDTO) async throws -> SourceDTO
    func setSourceSelected(sourceID: ULID, isSelected: Bool) async throws
    func pingSource(sourceID: ULID) async throws -> PingResponseDTO

    func search(_ request: HybridSearchRequestDTO) async throws -> HybridSearchResponseDTO
    func startGroundedRun(_ request: StartRunRequestDTO) async throws -> StartRunResponseDTO
    func streamRunEvents(runID: ULID, afterSeq: Int) -> AsyncThrowingStream<RunStreamEventDTO, Error>
    func cancelRun(runID: ULID) async

    func listTriageCandidates(notebookID: ULID) async throws -> [CrawlCandidateDTO]
    func triageCandidate(candidateID: ULID, action: TriageActionDTO) async throws -> CrawlCandidateDTO
    func captureInboxURL(_ request: InboxCaptureRequestDTO) async throws -> CrawlCandidateDTO

    func fetchStudyQueue(notebookID: ULID, limit: Int) async throws -> StudyQueueResponseDTO
    func syncReviewEvents(_ request: ReviewSyncRequestDTO) async throws -> ReviewSyncResponseDTO
    func fetchMasterySummary(notebookID: ULID) async throws -> NotebookMasterySummary
    func fetchPrerequisiteGraph(notebookID: ULID, goalConceptID: ULID?) async throws -> GraphLayoutResult

    func healthCheckProviders() async -> [ProviderHealth]
    func enterDeepIdle() async
}
