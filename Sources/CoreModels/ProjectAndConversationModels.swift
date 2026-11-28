import Foundation

// MARK: - Project

/// First-class top-level workspace grouping related notebooks and grounded conversations.
/// Stored canonically in `state/knowledge.sqlite` (`projects` table, schema v2+).
public struct Project: Identifiable, Codable, Sendable, Hashable {
    public let id: ULID
    public var slug: String
    public var name: String
    public var summary: String
    public var iconName: String
    public var accentColorHex: String
    public var isArchived: Bool
    public var sortOrder: Int
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: ULID = .generate(),
        slug: String,
        name: String,
        summary: String = "",
        iconName: String = "folder",
        accentColorHex: String = "#3B82F6",
        isArchived: Bool = false,
        sortOrder: Int = 0,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.slug = slug
        self.name = name
        self.summary = summary
        self.iconName = iconName
        self.accentColorHex = accentColorHex
        self.isArchived = isArchived
        self.sortOrder = sortOrder
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

// MARK: - Persistent Grounded Conversation & Messages

/// Durable grounded Q&A conversation thread scoped to a `Notebook` (and optionally its parent `Project`).
/// Persisted in `state/knowledge.sqlite` so multi-turn threads, provider sessions, and verified
/// `[C#]` citations survive app restarts and project/notebook switching.
public struct Conversation: Identifiable, Codable, Sendable, Hashable {
    public let id: ULID
    public let notebookID: ULID
    public var projectID: ULID?
    public var title: String
    public var providerKind: ProviderKind
    public var modelID: String?
    public var groundingMode: GroundingMode
    public var selectedSourceIDs: [ULID]
    public var providerSessionID: String?
    public var isPinned: Bool
    public var messageCount: Int
    public var lastMessagePreview: String
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: ULID = .generate(),
        notebookID: ULID,
        projectID: ULID? = nil,
        title: String = "New Conversation",
        providerKind: ProviderKind = .claudeCode,
        modelID: String? = nil,
        groundingMode: GroundingMode = .allSources,
        selectedSourceIDs: [ULID] = [],
        providerSessionID: String? = nil,
        isPinned: Bool = false,
        messageCount: Int = 0,
        lastMessagePreview: String = "",
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.notebookID = notebookID
        self.projectID = projectID
        self.title = title
        self.providerKind = providerKind
        self.modelID = modelID
        self.groundingMode = groundingMode
        self.selectedSourceIDs = selectedSourceIDs
        self.providerSessionID = providerSessionID
        self.isPinned = isPinned
        self.messageCount = messageCount
        self.lastMessagePreview = lastMessagePreview
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// Individual persisted `.user` or `.assistant` message within a `Conversation`, preserving
/// Pre-Answer Grounding Rail chips, post-stream verified `[C#]` citations, latencies, and warnings.
public struct ConversationMessage: Identifiable, Codable, Sendable, Hashable {
    public let id: ULID
    public let conversationID: ULID
    public let role: ConversationRole
    public var contentMarkdown: String
    public var groundingMode: GroundingMode
    public var providerLabel: String
    public var railLatencyMs: Int?
    public var totalLatencyMs: Int?
    public var retrievedChips: [CitationChip]
    public var verifiedCitations: [CitationChip]
    public var warningMessage: String?
    public let createdAt: Date

    public init(
        id: ULID = .generate(),
        conversationID: ULID,
        role: ConversationRole,
        contentMarkdown: String,
        groundingMode: GroundingMode = .allSources,
        providerLabel: String = "",
        railLatencyMs: Int? = nil,
        totalLatencyMs: Int? = nil,
        retrievedChips: [CitationChip] = [],
        verifiedCitations: [CitationChip] = [],
        warningMessage: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.conversationID = conversationID
        self.role = role
        self.contentMarkdown = contentMarkdown
        self.groundingMode = groundingMode
        self.providerLabel = providerLabel
        self.railLatencyMs = railLatencyMs
        self.totalLatencyMs = totalLatencyMs
        self.retrievedChips = retrievedChips
        self.verifiedCitations = verifiedCitations
        self.warningMessage = warningMessage
        self.createdAt = createdAt
    }
}
