import Foundation

// MARK: - Notebook

/// Isolated learning workspace owning sources, notes, concepts, study items, and crawl jobs.
/// Stored canonically in `state/knowledge.sqlite` with portable config mirrored to `notebook.toml`.
public struct Notebook: Identifiable, Codable, Sendable, Hashable {
    public let id: ULID
    public var projectID: ULID?
    public var slug: String
    public var title: String
    public var summary: String
    public var iconName: String
    public var accentColorHex: String
    public var vaultRelPath: String
    public var defaultTargetRetention: Double
    public var dailyNewCardLimit: Int
    public var strictGroundingMode: StrictGroundingMode
    public var includeUserNotesInRAG: Bool
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: ULID = .generate(),
        projectID: ULID? = nil,
        slug: String,
        title: String,
        summary: String = "",
        iconName: String = "folder",
        accentColorHex: String = "#3B82F6",
        vaultRelPath: String,
        defaultTargetRetention: Double = 0.90,
        dailyNewCardLimit: Int = 15,
        strictGroundingMode: StrictGroundingMode = .allSources,
        includeUserNotesInRAG: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.projectID = projectID
        self.slug = slug
        self.title = title
        self.summary = summary
        self.iconName = iconName
        self.accentColorHex = accentColorHex
        self.vaultRelPath = vaultRelPath
        self.defaultTargetRetention = defaultTargetRetention
        self.dailyNewCardLimit = dailyNewCardLimit
        self.strictGroundingMode = strictGroundingMode
        self.includeUserNotesInRAG = includeUserNotesInRAG
        self.createdAt = createdAt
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
        case vaultRelPath
        case defaultTargetRetention
        case dailyNewCardLimit
        case strictGroundingMode
        case includeUserNotesInRAG
        case createdAt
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
        self.vaultRelPath = try container.decode(String.self, forKey: .vaultRelPath)
        self.defaultTargetRetention = try container.decode(Double.self, forKey: .defaultTargetRetention)
        self.dailyNewCardLimit = try container.decode(Int.self, forKey: .dailyNewCardLimit)
        self.strictGroundingMode = try container.decode(StrictGroundingMode.self, forKey: .strictGroundingMode)
        self.includeUserNotesInRAG = try container.decode(Bool.self, forKey: .includeUserNotesInRAG)
        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
        self.updatedAt = try container.decode(Date.self, forKey: .updatedAt)
    }
}

// MARK: - Source & WatchPolicy

/// Authoritative pinned doc, promoted supplemental article, PDF, or local Markdown source.
public struct Source: Identifiable, Codable, Sendable, Hashable {
    public let id: ULID
    public let notebookID: ULID
    public var canonicalURL: String
    public var title: String
    public var sourceType: SourceType
    public var trustTier: CorpusTrustTier
    public var versionMode: VersionMode
    public var pinnedRef: String?
    public var currentSnapshotID: ULID?
    public var etag: String?
    public var lastModified: String?
    public var status: SourceStatus
    /// Live checkbox toggle controlling whether this source's chunks enter Q&A retrieval (FR-1.1).
    public var isSelectedForQA: Bool
    public var extractionTier: ExtractionTier?
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: ULID = .generate(),
        notebookID: ULID,
        canonicalURL: String,
        title: String,
        sourceType: SourceType,
        trustTier: CorpusTrustTier = .pinnedAuthoritative,
        versionMode: VersionMode = .rollingLatest,
        pinnedRef: String? = nil,
        currentSnapshotID: ULID? = nil,
        etag: String? = nil,
        lastModified: String? = nil,
        status: SourceStatus = .active,
        isSelectedForQA: Bool = true,
        extractionTier: ExtractionTier? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.notebookID = notebookID
        self.canonicalURL = canonicalURL
        self.title = title
        self.sourceType = sourceType
        self.trustTier = trustTier
        self.versionMode = versionMode
        self.pinnedRef = pinnedRef
        self.currentSnapshotID = currentSnapshotID
        self.etag = etag
        self.lastModified = lastModified
        self.status = status
        self.isSelectedForQA = isSelectedForQA
        self.extractionTier = extractionTier
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// Living-documentation polling policy attached 1:1 to a `Source` (PRD FR-2.2 / FR-2.5).
public struct WatchPolicy: Identifiable, Codable, Sendable, Hashable {
    public let id: ULID
    public let sourceID: ULID
    public var enabled: Bool
    public var cadence: WatchCadence
    public var lastPingedAt: Date?
    public var lastChangedAt: Date?
    /// Opt-in only for explicitly pinned official doc-tree subpaths; default `false` (FR-3.4).
    public var autoPromoteChildPages: Bool
    public var consecutiveErrors: Int
    public var notifyImmediately: Bool

    public init(
        id: ULID = .generate(),
        sourceID: ULID,
        enabled: Bool = true,
        cadence: WatchCadence = .manual,
        lastPingedAt: Date? = nil,
        lastChangedAt: Date? = nil,
        autoPromoteChildPages: Bool = false,
        consecutiveErrors: Int = 0,
        notifyImmediately: Bool = false
    ) {
        self.id = id
        self.sourceID = sourceID
        self.enabled = enabled
        self.cadence = cadence
        self.lastPingedAt = lastPingedAt
        self.lastChangedAt = lastChangedAt
        self.autoPromoteChildPages = autoPromoteChildPages
        self.consecutiveErrors = consecutiveErrors
        self.notifyImmediately = notifyImmediately
    }
}

// MARK: - SourceSnapshot, SourceChunk & SourceAnchor

/// Summary of section-level mutations between two immutable snapshots.
public struct SnapshotDiffSummary: Codable, Sendable, Hashable {
    public var addedHeadings: [String]
    public var mutatedHeadings: [String]
    public var removedHeadings: [String]
    public var unchangedHeadingCount: Int

    public init(
        addedHeadings: [String] = [],
        mutatedHeadings: [String] = [],
        removedHeadings: [String] = [],
        unchangedHeadingCount: Int = 0
    ) {
        self.addedHeadings = addedHeadings
        self.mutatedHeadings = mutatedHeadings
        self.removedHeadings = removedHeadings
        self.unchangedHeadingCount = unchangedHeadingCount
    }

    public var hasSubstantiveChanges: Bool {
        !addedHeadings.isEmpty || !mutatedHeadings.isEmpty || !removedHeadings.isEmpty
    }
}

/// Immutable versioned snapshot of a `Source`.
/// Metadata lives in `state/knowledge.sqlite`; canonical Markdown/PDF files live under `sources/`.
public struct SourceSnapshot: Identifiable, Codable, Sendable, Hashable {
    public let id: ULID
    public let sourceID: ULID
    public let versionSeq: Int
    public let contentSHA256: String
    /// Map of normalized heading path (e.g. `H1 > H2`) to section content SHA-256.
    public let sectionHashes: [String: String]
    public let markdownRelPath: String
    public let rawArtifactRelPath: String?
    public let diffSummary: SnapshotDiffSummary?
    public let fetchedAt: Date

    public init(
        id: ULID = .generate(),
        sourceID: ULID,
        versionSeq: Int,
        contentSHA256: String,
        sectionHashes: [String: String],
        markdownRelPath: String,
        rawArtifactRelPath: String? = nil,
        diffSummary: SnapshotDiffSummary? = nil,
        fetchedAt: Date = Date()
    ) {
        self.id = id
        self.sourceID = sourceID
        self.versionSeq = versionSeq
        self.contentSHA256 = contentSHA256
        self.sectionHashes = sectionHashes
        self.markdownRelPath = markdownRelPath
        self.rawArtifactRelPath = rawArtifactRelPath
        self.diffSummary = diffSummary
        self.fetchedAt = fetchedAt
    }
}

/// Derived retrieval chunk stored exclusively in disposable `.cache/search-index.sqlite`.
/// Enforces `tokenCount <= 400` to fit bundled CoreML `bge-small-en-v1.5` 512-token context.
public struct SourceChunk: Identifiable, Codable, Sendable, Hashable {
    public let id: ULID
    public let snapshotID: ULID
    public let sourceID: ULID
    public let notebookID: ULID
    public let trustTier: CorpusTrustTier
    public let headingPath: String
    public let chunkIndex: Int
    public let charStart: Int
    public let charEnd: Int
    public let pageNumber: Int?
    public let text: String
    public let textSHA256: String
    public let tokenCount: Int
    public var embeddingModelID: String?

    public init(
        id: ULID = .generate(),
        snapshotID: ULID,
        sourceID: ULID,
        notebookID: ULID,
        trustTier: CorpusTrustTier,
        headingPath: String,
        chunkIndex: Int,
        charStart: Int,
        charEnd: Int,
        pageNumber: Int? = nil,
        text: String,
        textSHA256: String,
        tokenCount: Int,
        embeddingModelID: String? = nil
    ) {
        self.id = id
        self.snapshotID = snapshotID
        self.sourceID = sourceID
        self.notebookID = notebookID
        self.trustTier = trustTier
        self.headingPath = headingPath
        self.chunkIndex = chunkIndex
        self.charStart = charStart
        self.charEnd = charEnd
        self.pageNumber = pageNumber
        self.text = text
        self.textSHA256 = textSHA256
        self.tokenCount = tokenCount
        self.embeddingModelID = embeddingModelID
    }
}

/// Durable W3C `TextQuoteSelector` anchor stored in `state/knowledge.sqlite`.
/// Survives chunk re-indexing and supports 3-tier fuzzy re-anchoring across upstream doc updates.
public struct SourceAnchor: Identifiable, Codable, Sendable, Hashable {
    public let id: ULID
    public let sourceID: ULID
    public var snapshotID: ULID
    public var headingPath: String
    public var quoteExact: String
    /// ~64 characters immediately preceding `quoteExact`.
    public var quotePrefix: String
    /// ~64 characters immediately following `quoteExact`.
    public var quoteSuffix: String
    public var charStart: Int
    public var charEnd: Int
    public var pageNumber: Int?
    public var anchorStatus: AnchorStatus
    public var lastSimilarity: Double
    /// Preserved verbatim text from the prior snapshot when `anchorStatus == .stalePendingReview`.
    public var previousQuoteExact: String?
    public var updatedAt: Date

    public init(
        id: ULID = .generate(),
        sourceID: ULID,
        snapshotID: ULID,
        headingPath: String,
        quoteExact: String,
        quotePrefix: String,
        quoteSuffix: String,
        charStart: Int,
        charEnd: Int,
        pageNumber: Int? = nil,
        anchorStatus: AnchorStatus = .intact,
        lastSimilarity: Double = 1.0,
        previousQuoteExact: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.sourceID = sourceID
        self.snapshotID = snapshotID
        self.headingPath = headingPath
        self.quoteExact = quoteExact
        self.quotePrefix = quotePrefix
        self.quoteSuffix = quoteSuffix
        self.charStart = charStart
        self.charEnd = charEnd
        self.pageNumber = pageNumber
        self.anchorStatus = anchorStatus
        self.lastSimilarity = lastSimilarity
        self.previousQuoteExact = previousQuoteExact
        self.updatedAt = updatedAt
    }
}

// MARK: - CrawlJob & CrawlCandidate

/// Host and path scoping policy for a bounded `CrawlJob` (PRD FR-3.2).
public struct CrawlDomainRules: Codable, Sendable, Hashable {
    public var allowedHosts: [String]
    public var blockedHosts: [String]
    public var allowedPathPrefixes: [String]
    public var deniedPathPatterns: [String]

    public static let defaultDeniedPathPatterns: [String] = [
        "/login",
        "/signin",
        "/signup",
        "/register",
        "/search",
        "/tag/",
        "/tags/",
        "/page/\\d+"
    ]

    public init(
        allowedHosts: [String] = [],
        blockedHosts: [String] = [],
        allowedPathPrefixes: [String] = [],
        deniedPathPatterns: [String] = CrawlDomainRules.defaultDeniedPathPatterns
    ) {
        self.allowedHosts = allowedHosts
        self.blockedHosts = blockedHosts
        self.allowedPathPrefixes = allowedPathPrefixes
        self.deniedPathPatterns = deniedPathPatterns
    }
}

/// Bounded auto-crawl job configuration and progress record (PRD FR-3.2).
public struct CrawlJob: Identifiable, Codable, Sendable, Hashable {
    public static let hardCapMaxDepth: Int = 2
    public static let hardCapMaxPages: Int = 100
    public static let defaultMaxResponseBytes: Int = 5 * 1024 * 1024
    public static let defaultMaxTotalBytes: Int = 25 * 1024 * 1024

    public let id: ULID
    public let notebookID: ULID
    public var seedURLs: [String]
    public var mode: CrawlMode
    public var maxDepth: Int
    public var maxPages: Int
    public var maxResponseBytes: Int
    public var maxTotalBytes: Int
    public var domainRules: CrawlDomainRules
    public var relevanceThreshold: Double
    public var status: CrawlJobStatus
    public var pagesFetched: Int
    public var pagesStaged: Int
    public var pagesFiltered: Int
    public var errorSummary: String?
    public let createdAt: Date
    public var completedAt: Date?

    public init(
        id: ULID = .generate(),
        notebookID: ULID,
        seedURLs: [String],
        mode: CrawlMode = .docTree,
        maxDepth: Int = 1,
        maxPages: Int = 20,
        maxResponseBytes: Int = CrawlJob.defaultMaxResponseBytes,
        maxTotalBytes: Int = CrawlJob.defaultMaxTotalBytes,
        domainRules: CrawlDomainRules = CrawlDomainRules(),
        relevanceThreshold: Double = 0.55,
        status: CrawlJobStatus = .queued,
        pagesFetched: Int = 0,
        pagesStaged: Int = 0,
        pagesFiltered: Int = 0,
        errorSummary: String? = nil,
        createdAt: Date = Date(),
        completedAt: Date? = nil
    ) {
        self.id = id
        self.notebookID = notebookID
        self.seedURLs = seedURLs
        self.mode = mode
        self.maxDepth = min(max(0, maxDepth), Self.hardCapMaxDepth)
        self.maxPages = min(max(1, maxPages), Self.hardCapMaxPages)
        self.maxResponseBytes = maxResponseBytes
        self.maxTotalBytes = maxTotalBytes
        self.domainRules = domainRules
        self.relevanceThreshold = relevanceThreshold
        self.status = status
        self.pagesFetched = pagesFetched
        self.pagesStaged = pagesStaged
        self.pagesFiltered = pagesFiltered
        self.errorSummary = errorSummary
        self.createdAt = createdAt
        self.completedAt = completedAt
    }
}

/// Quarantined reading candidate awaiting human triage (PRD FR-3.4).
/// Strictly invisible to Q&A RAG, FSRS, Graph, and BYO CLIs while `triageStatus == .pendingTriage`.
public struct CrawlCandidate: Identifiable, Codable, Sendable, Hashable {
    public let id: ULID
    public let crawlJobID: ULID?
    public let notebookID: ULID
    public var canonicalURL: String
    public var title: String
    public var snippet: String
    public var previewMarkdownRelPath: String?
    public var wordCount: Int
    public var simhash64: UInt64
    public var contentSHA256: String
    public var relevanceScore: Double
    public var matchedConceptIDs: [ULID]
    public var triageStatus: TriageStatus
    public var extractionTier: ExtractionTier
    public var needsManualCaptureReason: String?
    public let discoveredAt: Date
    public var triagedAt: Date?

    public init(
        id: ULID = .generate(),
        crawlJobID: ULID? = nil,
        notebookID: ULID,
        canonicalURL: String,
        title: String,
        snippet: String = "",
        previewMarkdownRelPath: String? = nil,
        wordCount: Int = 0,
        simhash64: UInt64 = 0,
        contentSHA256: String = "",
        relevanceScore: Double = 0.0,
        matchedConceptIDs: [ULID] = [],
        triageStatus: TriageStatus = .pendingTriage,
        extractionTier: ExtractionTier = .tier2HTMLReadability,
        needsManualCaptureReason: String? = nil,
        discoveredAt: Date = Date(),
        triagedAt: Date? = nil
    ) {
        self.id = id
        self.crawlJobID = crawlJobID
        self.notebookID = notebookID
        self.canonicalURL = canonicalURL
        self.title = title
        self.snippet = snippet
        self.previewMarkdownRelPath = previewMarkdownRelPath
        self.wordCount = wordCount
        self.simhash64 = simhash64
        self.contentSHA256 = contentSHA256
        self.relevanceScore = relevanceScore
        self.matchedConceptIDs = matchedConceptIDs
        self.triageStatus = triageStatus
        self.extractionTier = extractionTier
        self.needsManualCaptureReason = needsManualCaptureReason
        self.discoveredAt = discoveredAt
        self.triagedAt = triagedAt
    }
}
