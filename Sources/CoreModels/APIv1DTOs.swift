import Foundation

/// Versioned wire DTO contracts for `/api/v1/*` and `/ws/v1` (PRD Epic 6 / FR-6.1..FR-6.7).
/// Shared between `CoreEngine`, the native macOS UI, V1.5 Hummingbird 2 Mobile PWA server, and V2 iOS Companion.
public enum APIVersion {
    public static let v1 = "v1"
}

// MARK: - Error Envelope

public struct APIErrorDTO: Codable, Sendable, Hashable {
    public let code: String
    public let message: String
    public let retryable: Bool

    public init(code: String, message: String, retryable: Bool = false) {
        self.code = code
        self.message = message
        self.retryable = retryable
    }
}

// MARK: - Projects, Notebooks & Sources

public struct ProjectDTO: Identifiable, Codable, Sendable, Hashable {
    public let id: ULID
    public let slug: String
    public let name: String
    public let summary: String
    public let iconName: String
    public let accentColorHex: String
    public let isArchived: Bool
    public let sortOrder: Int
    public let notebookCount: Int
    public let createdAt: Date
    public let updatedAt: Date

    public init(
        id: ULID,
        slug: String,
        name: String,
        summary: String = "",
        iconName: String = "folder",
        accentColorHex: String = "#3B82F6",
        isArchived: Bool = false,
        sortOrder: Int = 0,
        notebookCount: Int = 0,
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
        self.notebookCount = notebookCount
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public init(project: Project, notebookCount: Int = 0) {
        self.id = project.id
        self.slug = project.slug
        self.name = project.name
        self.summary = project.summary
        self.iconName = project.iconName
        self.accentColorHex = project.accentColorHex
        self.isArchived = project.isArchived
        self.sortOrder = project.sortOrder
        self.notebookCount = notebookCount
        self.createdAt = project.createdAt
        self.updatedAt = project.updatedAt
    }
}

public struct CreateProjectRequestDTO: Codable, Sendable, Hashable {
    public let name: String
    public let slug: String?
    public let summary: String
    public let iconName: String
    public let accentColorHex: String

    public init(
        name: String,
        slug: String? = nil,
        summary: String = "",
        iconName: String = "folder",
        accentColorHex: String = "#3B82F6"
    ) {
        self.name = name
        self.slug = slug
        self.summary = summary
        self.iconName = iconName
        self.accentColorHex = accentColorHex
    }
}

public struct NotebookDTO: Identifiable, Codable, Sendable, Hashable {
    public let id: ULID
    public let projectID: ULID?
    public let slug: String
    public let title: String
    public let summary: String
    public let iconName: String
    public let accentColorHex: String
    public let defaultTargetRetention: Double
    public let dailyNewCardLimit: Int
    public let strictGroundingMode: StrictGroundingMode
    public let includeUserNotesInRAG: Bool
    public let sourceCount: Int
    public let noteCount: Int
    public let dueCardCount: Int
    public let staleSourceCount: Int
    public let updatedAt: Date

    public init(
        id: ULID,
        projectID: ULID? = nil,
        slug: String,
        title: String,
        summary: String = "",
        iconName: String = "folder",
        accentColorHex: String = "#3B82F6",
        defaultTargetRetention: Double,
        dailyNewCardLimit: Int,
        strictGroundingMode: StrictGroundingMode,
        includeUserNotesInRAG: Bool,
        sourceCount: Int = 0,
        noteCount: Int = 0,
        dueCardCount: Int = 0,
        staleSourceCount: Int = 0,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.projectID = projectID
        self.slug = slug
        self.title = title
        self.summary = summary
        self.iconName = iconName
        self.accentColorHex = accentColorHex
        self.defaultTargetRetention = defaultTargetRetention
        self.dailyNewCardLimit = dailyNewCardLimit
        self.strictGroundingMode = strictGroundingMode
        self.includeUserNotesInRAG = includeUserNotesInRAG
        self.sourceCount = sourceCount
        self.noteCount = noteCount
        self.dueCardCount = dueCardCount
        self.staleSourceCount = staleSourceCount
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case projectID
        case slug
        case title
        case summary
        case iconName
        case accentColorHex
        case defaultTargetRetention
        case dailyNewCardLimit
        case strictGroundingMode
        case includeUserNotesInRAG
        case sourceCount
        case noteCount
        case dueCardCount
        case staleSourceCount
        case updatedAt
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(ULID.self, forKey: .id)
        self.projectID = try container.decodeIfPresent(ULID.self, forKey: .projectID)
        self.slug = try container.decode(String.self, forKey: .slug)
        self.title = try container.decode(String.self, forKey: .title)
        self.summary = try container.decodeIfPresent(String.self, forKey: .summary) ?? ""
        self.iconName = try container.decodeIfPresent(String.self, forKey: .iconName) ?? "folder"
        self.accentColorHex = try container.decodeIfPresent(String.self, forKey: .accentColorHex) ?? "#3B82F6"
        self.defaultTargetRetention = try container.decode(Double.self, forKey: .defaultTargetRetention)
        self.dailyNewCardLimit = try container.decode(Int.self, forKey: .dailyNewCardLimit)
        self.strictGroundingMode = try container.decode(StrictGroundingMode.self, forKey: .strictGroundingMode)
        self.includeUserNotesInRAG = try container.decode(Bool.self, forKey: .includeUserNotesInRAG)
        self.sourceCount = try container.decode(Int.self, forKey: .sourceCount)
        self.noteCount = try container.decode(Int.self, forKey: .noteCount)
        self.dueCardCount = try container.decode(Int.self, forKey: .dueCardCount)
        self.staleSourceCount = try container.decode(Int.self, forKey: .staleSourceCount)
        self.updatedAt = try container.decode(Date.self, forKey: .updatedAt)
    }
}

public struct CreateNotebookRequestDTO: Codable, Sendable, Hashable {
    public let title: String
    public let slug: String?
    public let projectID: ULID?
    public let summary: String
    public let iconName: String
    public let accentColorHex: String
    public let defaultTargetRetention: Double?
    public let dailyNewCardLimit: Int?
    public let strictGroundingMode: StrictGroundingMode?

    public init(
        title: String,
        slug: String? = nil,
        projectID: ULID? = nil,
        summary: String = "",
        iconName: String = "folder",
        accentColorHex: String = "#3B82F6",
        defaultTargetRetention: Double? = nil,
        dailyNewCardLimit: Int? = nil,
        strictGroundingMode: StrictGroundingMode? = nil
    ) {
        self.title = title
        self.slug = slug
        self.projectID = projectID
        self.summary = summary
        self.iconName = iconName
        self.accentColorHex = accentColorHex
        self.defaultTargetRetention = defaultTargetRetention
        self.dailyNewCardLimit = dailyNewCardLimit
        self.strictGroundingMode = strictGroundingMode
    }

    private enum CodingKeys: String, CodingKey {
        case title
        case slug
        case projectID
        case summary
        case iconName
        case accentColorHex
        case defaultTargetRetention
        case dailyNewCardLimit
        case strictGroundingMode
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.title = try container.decode(String.self, forKey: .title)
        self.slug = try container.decodeIfPresent(String.self, forKey: .slug)
        self.projectID = try container.decodeIfPresent(ULID.self, forKey: .projectID)
        self.summary = try container.decodeIfPresent(String.self, forKey: .summary) ?? ""
        self.iconName = try container.decodeIfPresent(String.self, forKey: .iconName) ?? "folder"
        self.accentColorHex = try container.decodeIfPresent(String.self, forKey: .accentColorHex) ?? "#3B82F6"
        self.defaultTargetRetention = try container.decodeIfPresent(Double.self, forKey: .defaultTargetRetention)
        self.dailyNewCardLimit = try container.decodeIfPresent(Int.self, forKey: .dailyNewCardLimit)
        self.strictGroundingMode = try container.decodeIfPresent(StrictGroundingMode.self, forKey: .strictGroundingMode)
    }
}

public struct ConversationDTO: Identifiable, Codable, Sendable, Hashable {
    public let id: ULID
    public let notebookID: ULID
    public let projectID: ULID?
    public let title: String
    public let providerKind: ProviderKind
    public let modelID: String?
    public let groundingMode: GroundingMode
    public let selectedSourceIDs: [ULID]
    public let providerSessionID: String?
    public let isPinned: Bool
    public let messageCount: Int
    public let lastMessagePreview: String
    public let createdAt: Date
    public let updatedAt: Date

    public init(
        id: ULID,
        notebookID: ULID,
        projectID: ULID? = nil,
        title: String,
        providerKind: ProviderKind,
        modelID: String? = nil,
        groundingMode: GroundingMode,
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

    public init(conversation: Conversation) {
        self.id = conversation.id
        self.notebookID = conversation.notebookID
        self.projectID = conversation.projectID
        self.title = conversation.title
        self.providerKind = conversation.providerKind
        self.modelID = conversation.modelID
        self.groundingMode = conversation.groundingMode
        self.selectedSourceIDs = conversation.selectedSourceIDs
        self.providerSessionID = conversation.providerSessionID
        self.isPinned = conversation.isPinned
        self.messageCount = conversation.messageCount
        self.lastMessagePreview = conversation.lastMessagePreview
        self.createdAt = conversation.createdAt
        self.updatedAt = conversation.updatedAt
    }
}

public struct ConversationMessageDTO: Identifiable, Codable, Sendable, Hashable {
    public let id: ULID
    public let conversationID: ULID
    public let role: ConversationRole
    public let contentMarkdown: String
    public let groundingMode: GroundingMode
    public let providerLabel: String
    public let railLatencyMs: Int?
    public let totalLatencyMs: Int?
    public let retrievedChips: [CitationChip]
    public let verifiedCitations: [CitationChip]
    public let warningMessage: String?
    public let createdAt: Date

    public init(
        id: ULID,
        conversationID: ULID,
        role: ConversationRole,
        contentMarkdown: String,
        groundingMode: GroundingMode,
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

    public init(message: ConversationMessage) {
        self.id = message.id
        self.conversationID = message.conversationID
        self.role = message.role
        self.contentMarkdown = message.contentMarkdown
        self.groundingMode = message.groundingMode
        self.providerLabel = message.providerLabel
        self.railLatencyMs = message.railLatencyMs
        self.totalLatencyMs = message.totalLatencyMs
        self.retrievedChips = message.retrievedChips
        self.verifiedCitations = message.verifiedCitations
        self.warningMessage = message.warningMessage
        self.createdAt = message.createdAt
    }
}

public struct SourceDTO: Identifiable, Codable, Sendable, Hashable {
    public let id: ULID
    public let notebookID: ULID
    public let canonicalURL: String
    public let title: String
    public let sourceType: SourceType
    public let trustTier: CorpusTrustTier
    public let versionMode: VersionMode
    public let status: SourceStatus
    public let isSelectedForQA: Bool
    public let currentSnapshotID: ULID?
    public let lastPingedAt: Date?
    public let updatedAt: Date

    public init(source: Source, lastPingedAt: Date? = nil) {
        self.id = source.id
        self.notebookID = source.notebookID
        self.canonicalURL = source.canonicalURL
        self.title = source.title
        self.sourceType = source.sourceType
        self.trustTier = source.trustTier
        self.versionMode = source.versionMode
        self.status = source.status
        self.isSelectedForQA = source.isSelectedForQA
        self.currentSnapshotID = source.currentSnapshotID
        self.lastPingedAt = lastPingedAt
        self.updatedAt = source.updatedAt
    }
}

public struct PinSourceRequestDTO: Codable, Sendable, Hashable {
    public let notebookID: ULID
    public let url: String
    public let title: String?
    public let trustTier: CorpusTrustTier
    public let versionMode: VersionMode
    public let watchCadence: WatchCadence

    public init(
        notebookID: ULID,
        url: String,
        title: String? = nil,
        trustTier: CorpusTrustTier = .pinnedAuthoritative,
        versionMode: VersionMode = .rollingLatest,
        watchCadence: WatchCadence = .manual
    ) {
        self.notebookID = notebookID
        self.url = url
        self.title = title
        self.trustTier = trustTier
        self.versionMode = versionMode
        self.watchCadence = watchCadence
    }
}

public struct PingResponseDTO: Codable, Sendable, Hashable {
    public let sourceID: ULID
    public let changed: Bool
    public let httpNotModified: Bool
    public let newSnapshotID: ULID?
    public let mutatedHeadingCount: Int
    public let staleAnchorCount: Int
    public let latencyMs: Int
    public let message: String?

    public init(
        sourceID: ULID,
        changed: Bool,
        httpNotModified: Bool,
        newSnapshotID: ULID? = nil,
        mutatedHeadingCount: Int = 0,
        staleAnchorCount: Int = 0,
        latencyMs: Int = 0,
        message: String? = nil
    ) {
        self.sourceID = sourceID
        self.changed = changed
        self.httpNotModified = httpNotModified
        self.newSnapshotID = newSnapshotID
        self.mutatedHeadingCount = mutatedHeadingCount
        self.staleAnchorCount = staleAnchorCount
        self.latencyMs = latencyMs
        self.message = message
    }
}

// MARK: - Hybrid Search (`Cmd+K` & Pre-Answer Grounding Rail)

public struct HybridSearchRequestDTO: Codable, Sendable, Hashable {
    public let notebookID: ULID
    public let query: String
    public let selectedSourceIDs: [ULID]?
    public let groundingMode: StrictGroundingMode?
    public let includeUserNotes: Bool?
    public let limit: Int

    public init(
        notebookID: ULID,
        query: String,
        selectedSourceIDs: [ULID]? = nil,
        groundingMode: StrictGroundingMode? = nil,
        includeUserNotes: Bool? = nil,
        limit: Int = 10
    ) {
        self.notebookID = notebookID
        self.query = query
        self.selectedSourceIDs = selectedSourceIDs
        self.groundingMode = groundingMode
        self.includeUserNotes = includeUserNotes
        self.limit = limit
    }
}

public struct HybridSearchResponseDTO: Codable, Sendable, Hashable {
    public let hits: [HybridSearchHit]
    public let latencyMs: Double

    public init(hits: [HybridSearchHit], latencyMs: Double) {
        self.hits = hits
        self.latencyMs = latencyMs
    }
}

// MARK: - Grounded Q&A Runs & `seq`-Resumable WebSocket Protocol (PRD FR-6.4)

public struct StartRunRequestDTO: Codable, Sendable, Hashable {
    public let notebookID: ULID
    public let conversationID: ULID?
    public let prompt: String
    public let providerKind: ProviderKind?
    public let modelID: String?
    public let effort: ReasoningEffort
    public let groundingMode: StrictGroundingMode?
    public let selectedSourceIDs: [ULID]?
    public let sessionID: String?

    public init(
        notebookID: ULID,
        conversationID: ULID? = nil,
        prompt: String,
        providerKind: ProviderKind? = nil,
        modelID: String? = nil,
        effort: ReasoningEffort = .low,
        groundingMode: StrictGroundingMode? = nil,
        selectedSourceIDs: [ULID]? = nil,
        sessionID: String? = nil
    ) {
        self.notebookID = notebookID
        self.conversationID = conversationID
        self.prompt = prompt
        self.providerKind = providerKind
        self.modelID = modelID
        self.effort = effort
        self.groundingMode = groundingMode
        self.selectedSourceIDs = selectedSourceIDs
        self.sessionID = sessionID
    }
}

public struct StartRunResponseDTO: Codable, Sendable, Hashable {
    public let runID: ULID
    public let initialGroundingRail: [CitationChip]
    public let retrievalLatencyMs: Double

    public init(runID: ULID, initialGroundingRail: [CitationChip], retrievalLatencyMs: Double) {
        self.runID = runID
        self.initialGroundingRail = initialGroundingRail
        self.retrievalLatencyMs = retrievalLatencyMs
    }
}

/// Alias keeping `/ws/v1` resumable stream envelopes aligned with `GroundedAnswerEvent`.
public typealias RunStreamEventDTO = GroundedAnswerEvent

/// Client-to-server WebSocket control frames over `/ws/v1`.
public enum WSClientMessageDTO: Codable, Sendable, Hashable {
    case subscribe(runID: ULID, afterSeq: Int)
    case cancel(runID: ULID)
    case ping(timestampMs: Int64)
}

// MARK: - Reading Triage & Mobile Share Inbox (`/api/v1/inbox`, PRD FR-6.6)

public enum TriageActionDTO: String, Codable, Sendable, Hashable, CaseIterable {
    case promoteSupplemental = "promote_supplemental"
    case promotePinned = "promote_pinned"
    case saveLater = "save_later"
    case dismiss = "dismiss"
    case muteDomain = "mute_domain"
}

public struct CrawlCandidateDTO: Identifiable, Codable, Sendable, Hashable {
    public let id: ULID
    public let notebookID: ULID
    public let canonicalURL: String
    public let title: String
    public let snippet: String
    public let wordCount: Int
    public let relevanceScore: Double
    public let matchedConceptIDs: [ULID]
    public let triageStatus: TriageStatus
    public let needsManualCaptureReason: String?
    public let discoveredAt: Date

    public init(candidate: CrawlCandidate) {
        self.id = candidate.id
        self.notebookID = candidate.notebookID
        self.canonicalURL = candidate.canonicalURL
        self.title = candidate.title
        self.snippet = candidate.snippet
        self.wordCount = candidate.wordCount
        self.relevanceScore = candidate.relevanceScore
        self.matchedConceptIDs = candidate.matchedConceptIDs
        self.triageStatus = candidate.triageStatus
        self.needsManualCaptureReason = candidate.needsManualCaptureReason
        self.discoveredAt = candidate.discoveredAt
    }
}

/// Scoped ingest-only payload submitted by iOS 1-Tap Apple Shortcut or PWA Share Target.
public struct InboxCaptureRequestDTO: Codable, Sendable, Hashable {
    public let url: String
    public let title: String?
    public let note: String?
    public let targetNotebookID: ULID

    public init(url: String, title: String? = nil, note: String? = nil, targetNotebookID: ULID) {
        self.url = url
        self.title = title
        self.note = note
        self.targetNotebookID = targetNotebookID
    }
}

// MARK: - Study Queue, Offline Bundle & Conflict-Free Sync (PRD FR-6.5)

public struct StudyQueueResponseDTO: Codable, Sendable, Hashable {
    public let notebookID: ULID
    public let dueCards: [ScheduledReviewCard]
    public let remainingNewCardQuota: Int
    public let stagedCandidateCount: Int
    public let generatedAt: Date

    public init(
        notebookID: ULID,
        dueCards: [ScheduledReviewCard],
        remainingNewCardQuota: Int,
        stagedCandidateCount: Int,
        generatedAt: Date = Date()
    ) {
        self.notebookID = notebookID
        self.dueCards = dueCards
        self.remainingNewCardQuota = remainingNewCardQuota
        self.stagedCandidateCount = stagedCandidateCount
        self.generatedAt = generatedAt
    }
}

/// Compact offline study snapshot cached in Mobile PWA IndexedDB (today + next 3 days + starred notes).
public struct OfflineStudyBundleDTO: Codable, Sendable, Hashable {
    public let bundleVersion: Int
    public let generatedAt: Date
    public let notebooks: [NotebookDTO]
    public let dueAndUpcomingCards: [ScheduledReviewCard]
    public let starredNotes: [Note]

    public init(
        bundleVersion: Int = 1,
        generatedAt: Date = Date(),
        notebooks: [NotebookDTO],
        dueAndUpcomingCards: [ScheduledReviewCard],
        starredNotes: [Note]
    ) {
        self.bundleVersion = bundleVersion
        self.generatedAt = generatedAt
        self.notebooks = notebooks
        self.dueAndUpcomingCards = dueAndUpcomingCards
        self.starredNotes = starredNotes
    }
}

public struct ReviewSyncRequestDTO: Codable, Sendable, Hashable {
    public let deviceID: String
    public let events: [ReviewEvent]

    public init(deviceID: String, events: [ReviewEvent]) {
        self.deviceID = deviceID
        self.events = events
    }
}

public struct ReviewSyncResponseDTO: Codable, Sendable, Hashable {
    public let acceptedEventIDs: [ULID]
    public let duplicateEventIDs: [ULID]
    public let deduplicatedSameSessionEventIDs: [ULID]
    public let updatedStudyItems: [StudyItem]

    public init(
        acceptedEventIDs: [ULID],
        duplicateEventIDs: [ULID] = [],
        deduplicatedSameSessionEventIDs: [ULID] = [],
        updatedStudyItems: [StudyItem] = []
    ) {
        self.acceptedEventIDs = acceptedEventIDs
        self.duplicateEventIDs = duplicateEventIDs
        self.deduplicatedSameSessionEventIDs = deduplicatedSameSessionEventIDs
        self.updatedStudyItems = updatedStudyItems
    }
}

// MARK: - Zero-Log QR Pairing Auth (`/api/v1/auth/pair`, PRD FR-6.3)

public struct PairAuthRequestDTO: Codable, Sendable, Hashable {
    public let pairingCode: String
    public let deviceName: String
    public let platform: String

    public init(pairingCode: String, deviceName: String, platform: String) {
        self.pairingCode = pairingCode
        self.deviceName = deviceName
        self.platform = platform
    }
}

public struct PairAuthResponseDTO: Codable, Sendable, Hashable {
    public let deviceID: String
    public let scopedIngestToken: String
    public let sessionExpiresAt: Date

    public init(deviceID: String, scopedIngestToken: String, sessionExpiresAt: Date) {
        self.deviceID = deviceID
        self.scopedIngestToken = scopedIngestToken
        self.sessionExpiresAt = sessionExpiresAt
    }
}
