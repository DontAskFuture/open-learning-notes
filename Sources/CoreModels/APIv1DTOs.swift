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

// MARK: - Notebooks & Sources

public struct NotebookDTO: Identifiable, Codable, Sendable, Hashable {
    public let id: ULID
    public let slug: String
    public let title: String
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
        slug: String,
        title: String,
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
        self.slug = slug
        self.title = title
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
}

public struct CreateNotebookRequestDTO: Codable, Sendable, Hashable {
    public let title: String
    public let slug: String?
    public let defaultTargetRetention: Double?
    public let dailyNewCardLimit: Int?
    public let strictGroundingMode: StrictGroundingMode?

    public init(
        title: String,
        slug: String? = nil,
        defaultTargetRetention: Double? = nil,
        dailyNewCardLimit: Int? = nil,
        strictGroundingMode: StrictGroundingMode? = nil
    ) {
        self.title = title
        self.slug = slug
        self.defaultTargetRetention = defaultTargetRetention
        self.dailyNewCardLimit = dailyNewCardLimit
        self.strictGroundingMode = strictGroundingMode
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
    public let prompt: String
    public let providerKind: ProviderKind?
    public let modelID: String?
    public let effort: ReasoningEffort
    public let groundingMode: StrictGroundingMode?
    public let selectedSourceIDs: [ULID]?
    public let sessionID: String?

    public init(
        notebookID: ULID,
        prompt: String,
        providerKind: ProviderKind? = nil,
        modelID: String? = nil,
        effort: ReasoningEffort = .low,
        groundingMode: StrictGroundingMode? = nil,
        selectedSourceIDs: [ULID]? = nil,
        sessionID: String? = nil
    ) {
        self.notebookID = notebookID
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
