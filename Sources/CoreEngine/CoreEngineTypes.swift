import CoreModels
import Foundation
import LLMBackends
import StorageEngine

// MARK: - Provider Configuration & Selection

/// Active LLM provider selection managed by `OpenLearningCoreEngine` for the desktop UI.
public struct ProviderSelection: Codable, Sendable, Hashable {
    public var providerKind: ProviderKind
    public var modelID: String?
    public var effort: ReasoningEffort
    public var directAPIProvider: DirectAPIProvider

    public init(
        providerKind: ProviderKind = .claudeCode,
        modelID: String? = nil,
        effort: ReasoningEffort = .low,
        directAPIProvider: DirectAPIProvider = .anthropic
    ) {
        self.providerKind = providerKind
        self.modelID = modelID
        self.effort = effort
        self.directAPIProvider = directAPIProvider
    }
}

// MARK: - Grounded Citations & Notes Clipping

/// Fully resolved citation destination for instant split-pane Source Reader jumping (PRD FR-1.4 / FR-1.5).
public struct ResolvedCitation: Codable, Sendable, Hashable {
    public let chunkID: ULID
    public let sourceID: ULID
    public let snapshotID: ULID
    public let sourceTitle: String
    public let canonicalURL: String
    public let sourceType: SourceType
    public let trustTier: CorpusTrustTier
    public let headingPath: String
    public let charStart: Int
    public let charEnd: Int
    public let pageNumber: Int?
    public let excerpt: String
    public let snapshotMarkdown: String
    public let anchorStatus: AnchorStatus

    public init(
        chunkID: ULID,
        sourceID: ULID,
        snapshotID: ULID,
        sourceTitle: String,
        canonicalURL: String,
        sourceType: SourceType,
        trustTier: CorpusTrustTier,
        headingPath: String,
        charStart: Int,
        charEnd: Int,
        pageNumber: Int? = nil,
        excerpt: String,
        snapshotMarkdown: String,
        anchorStatus: AnchorStatus = .intact
    ) {
        self.chunkID = chunkID
        self.sourceID = sourceID
        self.snapshotID = snapshotID
        self.sourceTitle = sourceTitle
        self.canonicalURL = canonicalURL
        self.sourceType = sourceType
        self.trustTier = trustTier
        self.headingPath = headingPath
        self.charStart = charStart
        self.charEnd = charEnd
        self.pageNumber = pageNumber
        self.excerpt = excerpt
        self.snapshotMarkdown = snapshotMarkdown
        self.anchorStatus = anchorStatus
    }
}

/// Result of clipping a selected source passage into a Markdown note with a verified W3C `SourceAnchor`.
public struct ClipToNoteResult: Codable, Sendable, Hashable {
    public let note: Note
    public let anchor: SourceAnchor
    public let citationKey: String
    public let updatedMarkdown: String

    public init(
        note: Note,
        anchor: SourceAnchor,
        citationKey: String,
        updatedMarkdown: String
    ) {
        self.note = note
        self.anchor = anchor
        self.citationKey = citationKey
        self.updatedMarkdown = updatedMarkdown
    }
}

// MARK: - Pin + Ping Diff & Stale Artifact Inspection

/// Detailed desktop UI report produced by `pingSourceWithDiff` or `simulateDocUpdateForDemo`.
public struct PingDiffReport: Codable, Sendable, Hashable {
    public let response: PingResponseDTO
    public let source: Source
    public let previousSnapshot: SourceSnapshot?
    public let currentSnapshot: SourceSnapshot?
    public let diffSummary: SnapshotDiffSummary?
    public let reanchorResults: [ReAnchorResult]
    public let mutatedSectionMarkdownByHeading: [String: String]

    public init(
        response: PingResponseDTO,
        source: Source,
        previousSnapshot: SourceSnapshot? = nil,
        currentSnapshot: SourceSnapshot? = nil,
        diffSummary: SnapshotDiffSummary? = nil,
        reanchorResults: [ReAnchorResult] = [],
        mutatedSectionMarkdownByHeading: [String: String] = [:]
    ) {
        self.response = response
        self.source = source
        self.previousSnapshot = previousSnapshot
        self.currentSnapshot = currentSnapshot
        self.diffSummary = diffSummary
        self.reanchorResults = reanchorResults
        self.mutatedSectionMarkdownByHeading = mutatedSectionMarkdownByHeading
    }
}

/// Side-by-side stale evidence diff for a `StudyItem` awaiting user approval (PRD FR-2.4).
public struct StaleArtifactDiff: Identifiable, Codable, Sendable, Hashable {
    public var id: ULID { studyItem.id }
    public let studyItem: StudyItem
    public let anchor: SourceAnchor
    public let sourceID: ULID
    public let sourceTitle: String
    public let headingPath: String
    public let previousQuoteExact: String
    public let currentQuoteExact: String
    public let currentSectionText: String
    public let similarity: Double

    public init(
        studyItem: StudyItem,
        anchor: SourceAnchor,
        sourceID: ULID,
        sourceTitle: String,
        headingPath: String,
        previousQuoteExact: String,
        currentQuoteExact: String,
        currentSectionText: String,
        similarity: Double
    ) {
        self.studyItem = studyItem
        self.anchor = anchor
        self.sourceID = sourceID
        self.sourceTitle = sourceTitle
        self.headingPath = headingPath
        self.previousQuoteExact = previousQuoteExact
        self.currentQuoteExact = currentQuoteExact
        self.currentSectionText = currentSectionText
        self.similarity = similarity
    }
}

/// Side-by-side stale evidence diff for a `Note` citing a mutated or removed source passage.
public struct StaleNoteDiff: Identifiable, Codable, Sendable, Hashable {
    public var id: ULID { note.id }
    public let note: Note
    public let citationKey: String
    public let anchor: SourceAnchor
    public let sourceTitle: String
    public let headingPath: String
    public let previousQuoteExact: String
    public let currentSectionText: String
    public let similarity: Double

    public init(
        note: Note,
        citationKey: String,
        anchor: SourceAnchor,
        sourceTitle: String,
        headingPath: String,
        previousQuoteExact: String,
        currentSectionText: String,
        similarity: Double
    ) {
        self.note = note
        self.citationKey = citationKey
        self.anchor = anchor
        self.sourceTitle = sourceTitle
        self.headingPath = headingPath
        self.previousQuoteExact = previousQuoteExact
        self.currentSectionText = currentSectionText
        self.similarity = similarity
    }
}

// MARK: - Study Queue, Card Drafting & Stale Patching

/// Scheduled daily review entry pairing a `ScheduledReviewCard` with its 4 FSRS-6 rating previews.
public struct DailyReviewQueueCard: Identifiable, Codable, Sendable, Hashable {
    public var id: ULID { card.id }
    public let card: ScheduledReviewCard
    public let intervalPreviews: [FSRSIntervalPreview]

    public var studyItem: StudyItem { card.studyItem }
    public var conceptNames: [String] { card.conceptNames }
    public var anchors: [SourceAnchor] { card.anchors }
    public var retrievabilityNow: Double { card.retrievabilityNow }
    public var isOverdue: Bool { card.isOverdue }

    public init(
        card: ScheduledReviewCard,
        intervalPreviews: [FSRSIntervalPreview]
    ) {
        self.card = card
        self.intervalPreviews = intervalPreviews
    }
}

/// Synchronous result returned by `commitReview(...)` with updated FSRS state, ULID event,
/// recomputed `Concept` rollups, and refreshed `NotebookMasterySummary`.
public struct ReviewCommitResult: Codable, Sendable, Hashable {
    public let updatedItem: StudyItem
    public let event: ReviewEvent
    public let updatedConcepts: [Concept]
    public let masterySummary: NotebookMasterySummary

    public init(
        updatedItem: StudyItem,
        event: ReviewEvent,
        updatedConcepts: [Concept],
        masterySummary: NotebookMasterySummary
    ) {
        self.updatedItem = updatedItem
        self.event = event
        self.updatedConcepts = updatedConcepts
        self.masterySummary = masterySummary
    }
}

/// Output of `draftFlashcardsForSource(...)` routed strictly to `.stagedCandidate`.
public struct DraftedCardsReport: Codable, Sendable, Hashable {
    public let stagedItems: [StudyItem]
    public let anchors: [SourceAnchor]
    public let flaggedDuplicateItemIDs: [ULID]
    public let usage: TokenUsage?
    public let cacheHit: Bool
    public let usedOfflineFallback: Bool

    public init(
        stagedItems: [StudyItem],
        anchors: [SourceAnchor],
        flaggedDuplicateItemIDs: [ULID] = [],
        usage: TokenUsage? = nil,
        cacheHit: Bool = false,
        usedOfflineFallback: Bool = false
    ) {
        self.stagedItems = stagedItems
        self.anchors = anchors
        self.flaggedDuplicateItemIDs = flaggedDuplicateItemIDs
        self.usage = usage
        self.cacheHit = cacheHit
        self.usedOfflineFallback = usedOfflineFallback
    }
}

/// User-triggered AI draft (or offline fallback) proposing an update for a stale flashcard.
public struct StalePatchDraft: Codable, Sendable, Hashable {
    public let studyItemID: ULID
    public let patch: StaleCardPatchSchema
    public let usage: TokenUsage?
    public let usedOfflineFallback: Bool

    public init(
        studyItemID: ULID,
        patch: StaleCardPatchSchema,
        usage: TokenUsage? = nil,
        usedOfflineFallback: Bool = false
    ) {
        self.studyItemID = studyItemID
        self.patch = patch
        self.usage = usage
        self.usedOfflineFallback = usedOfflineFallback
    }
}

// MARK: - Notes, Backlinks & Lifecycle Reports

/// Loaded canonical Markdown note with parsed frontmatter, links, citations, and resolved anchors.
public struct NoteDocument: Identifiable, Sendable, Hashable {
    public var id: ULID { note.id }
    public let note: Note
    public let rawMarkdown: String
    public let bodyMarkdown: String
    public let frontmatter: NoteFrontmatter?
    public let wikilinks: [ExtractedWikilink]
    public let citations: [ExtractedCitationKey]
    public let anchors: [SourceAnchor]

    public init(
        note: Note,
        rawMarkdown: String,
        bodyMarkdown: String,
        frontmatter: NoteFrontmatter?,
        wikilinks: [ExtractedWikilink],
        citations: [ExtractedCitationKey],
        anchors: [SourceAnchor]
    ) {
        self.note = note
        self.rawMarkdown = rawMarkdown
        self.bodyMarkdown = bodyMarkdown
        self.frontmatter = frontmatter
        self.wikilinks = wikilinks
        self.citations = citations
        self.anchors = anchors
    }
}

/// Incoming `[[wikilink]]` reference pointing to a target `Note`.
public struct NoteBacklink: Identifiable, Codable, Sendable, Hashable {
    public var id: ULID { edgeID }
    public let edgeID: ULID
    public let sourceNote: Note
    public let edgeType: GraphEdgeType
    public let contextSnippet: String?

    public init(
        edgeID: ULID,
        sourceNote: Note,
        edgeType: GraphEdgeType,
        contextSnippet: String? = nil
    ) {
        self.edgeID = edgeID
        self.sourceNote = sourceNote
        self.edgeType = edgeType
        self.contextSnippet = contextSnippet
    }
}

/// Diagnostic summary returned after rebuilding `.cache/search-index.sqlite` from canonical disk + SQLite state.
public struct SearchRebuildReport: Codable, Sendable, Hashable {
    public let indexedSourceCount: Int
    public let indexedNoteCount: Int
    public let indexedChunkCount: Int
    public let updatedConceptEmbeddings: Int
    public let durationMs: Int

    public init(
        indexedSourceCount: Int,
        indexedNoteCount: Int,
        indexedChunkCount: Int,
        updatedConceptEmbeddings: Int,
        durationMs: Int
    ) {
        self.indexedSourceCount = indexedSourceCount
        self.indexedNoteCount = indexedNoteCount
        self.indexedChunkCount = indexedChunkCount
        self.updatedConceptEmbeddings = updatedConceptEmbeddings
        self.durationMs = durationMs
    }
}

/// Diagnostic summary returned by `enterDeepIdleWithReport()`.
public struct DeepIdleReport: Codable, Sendable, Hashable {
    public let reapedWarmWorkersBefore: Int
    public let activeWarmWorkersAfter: Int
    public let embedderUnloaded: Bool
    public let databasesShrunk: Bool

    public init(
        reapedWarmWorkersBefore: Int,
        activeWarmWorkersAfter: Int,
        embedderUnloaded: Bool,
        databasesShrunk: Bool
    ) {
        self.reapedWarmWorkersBefore = reapedWarmWorkersBefore
        self.activeWarmWorkersAfter = activeWarmWorkersAfter
        self.embedderUnloaded = embedderUnloaded
        self.databasesShrunk = databasesShrunk
    }
}
