import Foundation

// MARK: - Note & NoteAnchor

/// Relational index record for a canonical Markdown note living at `notebooks/<slug>/notes/*.md`.
public struct Note: Identifiable, Codable, Sendable, Hashable {
    /// Canonical ULID mirrored in the note's YAML frontmatter (`id:`).
    public let id: ULID
    public let notebookID: ULID
    public var fileRelPath: String
    public var title: String
    public var noteType: NoteType
    public var conceptIDs: [ULID]
    public var bodySHA256: String
    public var stalenessStatus: StalenessStatus
    public var isStarred: Bool
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: ULID = .generate(),
        notebookID: ULID,
        fileRelPath: String,
        title: String,
        noteType: NoteType = .concept,
        conceptIDs: [ULID] = [],
        bodySHA256: String = "",
        stalenessStatus: StalenessStatus = .fresh,
        isStarred: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.notebookID = notebookID
        self.fileRelPath = fileRelPath
        self.title = title
        self.noteType = noteType
        self.conceptIDs = conceptIDs
        self.bodySHA256 = bodySHA256
        self.stalenessStatus = stalenessStatus
        self.isStarred = isStarred
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// Join binding a Markdown footnote citation key (`[^cite_8f2a]`) in a `Note` to a durable `SourceAnchor`.
public struct NoteAnchor: Codable, Sendable, Hashable {
    public let noteID: ULID
    public let anchorID: ULID
    public let citationKey: String

    public init(noteID: ULID, anchorID: ULID, citationKey: String) {
        self.noteID = noteID
        self.anchorID = anchorID
        self.citationKey = citationKey
    }
}

// MARK: - Concept & Mastery Rollup

/// Primary visible pedagogical graph node with synchronously materialized mastery rollups (PRD FR-5.2 / FR-5.3).
public struct Concept: Identifiable, Codable, Sendable, Hashable {
    public let id: ULID
    public let notebookID: ULID
    public var slug: String
    public var canonicalName: String
    public var aliases: [String]
    public var summary: String
    public var primaryNoteID: ULID?
    public var status: ConceptStatus
    public var cachedRetrievability: Double
    public var cachedMedianStability: Double
    public var cachedTransferScore: Double?
    public var cachedMasteryState: MasteryState
    public var activeItemCount: Int
    public var dueItemCount: Int
    public var leechItemCount: Int
    public var hasStaleAnchors: Bool
    public var hasCalibrationWarning: Bool
    public var updatedAt: Date

    public init(
        id: ULID = .generate(),
        notebookID: ULID,
        slug: String,
        canonicalName: String,
        aliases: [String] = [],
        summary: String = "",
        primaryNoteID: ULID? = nil,
        status: ConceptStatus = .verified,
        cachedRetrievability: Double = 0.0,
        cachedMedianStability: Double = 0.0,
        cachedTransferScore: Double? = nil,
        cachedMasteryState: MasteryState = .unexplored,
        activeItemCount: Int = 0,
        dueItemCount: Int = 0,
        leechItemCount: Int = 0,
        hasStaleAnchors: Bool = false,
        hasCalibrationWarning: Bool = false,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.notebookID = notebookID
        self.slug = slug
        self.canonicalName = canonicalName
        self.aliases = aliases
        self.summary = summary
        self.primaryNoteID = primaryNoteID
        self.status = status
        self.cachedRetrievability = cachedRetrievability
        self.cachedMedianStability = cachedMedianStability
        self.cachedTransferScore = cachedTransferScore
        self.cachedMasteryState = cachedMasteryState
        self.activeItemCount = activeItemCount
        self.dueItemCount = dueItemCount
        self.leechItemCount = leechItemCount
        self.hasStaleAnchors = hasStaleAnchors
        self.hasCalibrationWarning = hasCalibrationWarning
        self.updatedAt = updatedAt
    }
}

// MARK: - GraphNodeRef & GraphEdge

/// Typed polymorphic node endpoint in the 4-node pedagogical knowledge graph.
public struct GraphNodeRef: Codable, Sendable, Hashable {
    public let kind: GraphNodeKind
    public let id: ULID

    public init(kind: GraphNodeKind, id: ULID) {
        self.kind = kind
        self.id = id
    }
}

/// Directed typed relationship in the pedagogical knowledge graph (PRD FR-5.2 / FR-5.4).
public struct GraphEdge: Identifiable, Codable, Sendable, Hashable {
    public let id: ULID
    public let notebookID: ULID
    public let from: GraphNodeRef
    public let to: GraphNodeRef
    public let edgeType: GraphEdgeType
    public var weight: Double
    public var provenance: EdgeProvenance
    public var status: SuggestionStatus
    public var confidence: Double?
    public var evidenceAnchorID: ULID?
    public var rationale: String?
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: ULID = .generate(),
        notebookID: ULID,
        from: GraphNodeRef,
        to: GraphNodeRef,
        edgeType: GraphEdgeType,
        weight: Double = 1.0,
        provenance: EdgeProvenance = .user,
        status: SuggestionStatus = .verified,
        confidence: Double? = nil,
        evidenceAnchorID: ULID? = nil,
        rationale: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.notebookID = notebookID
        self.from = from
        self.to = to
        self.edgeType = edgeType
        self.weight = weight
        self.provenance = provenance
        self.status = status
        self.confidence = confidence
        self.evidenceAnchorID = evidenceAnchorID
        self.rationale = rationale
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}
