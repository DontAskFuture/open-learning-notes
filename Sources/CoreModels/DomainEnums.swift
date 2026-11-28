import Foundation

// MARK: - Grounding & Source Classification

/// Closed-world grounding policy configured per notebook or per query (PRD FR-1.1 / FR-1.3).
public enum StrictGroundingMode: String, Codable, Sendable, Hashable, CaseIterable {
    /// Only Tier 1 `pinned_authoritative` sources may enter Q&A context; refuses outside claims.
    case pinnedOnly = "pinned_only"
    /// All selected notebook sources (Tier 1 + Tier 2, plus Tier 3 if opted in); refuses outside claims.
    case allSources = "all_sources"
    /// Allows parametric model knowledge, visibly badged amber ("Beyond Sources").
    case augmented = "augmented"
}

/// Concise alias for `StrictGroundingMode` used across conversation persistence and UI APIs.
public typealias GroundingMode = StrictGroundingMode

/// Speaker role for a persisted grounded Q&A `ConversationMessage`.
public enum ConversationRole: String, Codable, Sendable, Hashable, CaseIterable {
    case user
    case assistant
}

/// Origin/format taxonomy for ingested documentation sources (PRD Section 6.2).
public enum SourceType: String, Codable, Sendable, Hashable, CaseIterable {
    case llmsTxt = "llms_txt"
    case gitRepo = "git_repo"
    case sitemapDoc = "sitemap_doc"
    case webArticle = "web_article"
    case pdf = "pdf"
    case localMarkdown = "local_md"
}

/// Explicit corpus trust tier controlling retrieval weighting and UI badges (PRD FR-1.1).
public enum CorpusTrustTier: String, Codable, Sendable, Hashable, CaseIterable {
    /// Tier 1: Pinned official docs, specs, RFCs, `llms.txt`, GitHub `/docs`.
    case pinnedAuthoritative = "pinned_authoritative"
    /// Tier 2: Human-promoted supplemental articles from Reading Triage Inbox.
    case supplementalReading = "supplemental_reading"
    /// Tier 3: User Markdown notes (opt-in for Q&A RAG).
    case userNote = "user_note"

    /// Default multiplicative retrieval boost applied during hybrid RRF scoring.
    public var defaultRetrievalBoost: Double {
        switch self {
        case .pinnedAuthoritative: return 1.15
        case .supplementalReading: return 1.0
        case .userNote: return 0.95
        }
    }
}

/// Upstream tracking mode for pinned sources (PRD FR-2.1).
public enum VersionMode: String, Codable, Sendable, Hashable, CaseIterable {
    /// Tracks upstream updates via conditional HTTP Ping checks.
    case rollingLatest = "rolling_latest"
    /// Frozen at a specific snapshot, git tag, or commit SHA.
    case versionPinned = "version_pinned"
}

/// Operational reachability status of a source (PRD Section 6.2).
public enum SourceStatus: String, Codable, Sendable, Hashable, CaseIterable {
    case active = "active"
    case unreachable = "unreachable"
    case needsManualCapture = "needs_manual_capture"
    case archived = "archived"
}

/// Local background polling schedule cadence for living docs (PRD FR-2.5).
public enum WatchCadence: String, Codable, Sendable, Hashable, CaseIterable {
    case manual = "manual"
    case daily = "daily"
    case weekly = "weekly"
    case onRelease = "on_release"
}

/// Five-tier deterministic extraction waterfall level (PRD FR-3.1).
public enum ExtractionTier: Int, Codable, Sendable, Hashable, CaseIterable {
    /// Tier 0: `/llms.txt`, `/llms-full.txt`, `<url>.md`, `Accept: text/markdown`.
    case tier0MarkdownNative = 0
    /// Tier 1: `sitemap.xml`, RSS/Atom feeds, GitHub Trees API raw `/docs`.
    case tier1StructuredFeed = 1
    /// Tier 2: Concurrent HTTP + HTML readability + Markdown conversion.
    case tier2HTMLReadability = 2
    /// Tier 3 (V1.5): Ephemeral on-demand `WKWebView` SPA rendering.
    case tier3HeadlessWKWebView = 3
    /// Tier 4: Native `PDFKit` + Apple Vision on-device OCR.
    case tier4PDFAndVisionOCR = 4
}

// MARK: - Anchoring & Staleness

/// W3C `TextQuoteSelector` anchor health status after upstream diffs (PRD FR-2.3).
public enum AnchorStatus: String, Codable, Sendable, Hashable, CaseIterable {
    /// Verified exact match (`similarity == 1.0`).
    case intact = "intact"
    /// Minor copyedit (`0.85 <= similarity < 1.0`).
    case minorEdit = "minor_edit"
    /// Substantive change (`similarity < 0.85`); requires human review.
    case stalePendingReview = "stale_pending_review"
    /// Cited heading/paragraph deleted or source returned 404.
    case sourceRemoved = "source_removed"

    public var requiresReview: Bool {
        self == .stalePendingReview || self == .sourceRemoved
    }
}

/// Rollup staleness status on `Note` and `StudyItem` artifacts.
public enum StalenessStatus: String, Codable, Sendable, Hashable, CaseIterable {
    case fresh = "fresh"
    case minorEdit = "minor_edit"
    case stalePendingReview = "stale_pending_review"
    case sourceRemoved = "source_removed"

    public var requiresReview: Bool {
        self == .stalePendingReview || self == .sourceRemoved
    }
}

// MARK: - Auto-Crawl & Triage Inbox

/// Discovery mode for a bounded `CrawlJob` (PRD FR-3.2 / FR-3.5).
public enum CrawlMode: String, Codable, Sendable, Hashable, CaseIterable {
    case docTree = "doc_tree"
    case sitemap = "sitemap"
    case rssFeed = "rss_feed"
    case exploratoryRelated = "exploratory_related"
    case singleURL = "single_url"
}

/// Execution lifecycle of a `CrawlJob`.
public enum CrawlJobStatus: String, Codable, Sendable, Hashable, CaseIterable {
    case queued = "queued"
    case running = "running"
    case completed = "completed"
    case cancelled = "cancelled"
    case failed = "failed"
}

/// Human-gated quarantine state of a `CrawlCandidate` (PRD FR-3.4).
public enum TriageStatus: String, Codable, Sendable, Hashable, CaseIterable {
    /// Quarantined in Reading Triage Inbox; 100% invisible to Q&A RAG, FSRS, Graph, and CLIs.
    case pendingTriage = "pending_triage"
    case promotedSupplemental = "promoted_supplemental"
    case promotedPinned = "promoted_pinned"
    case savedLater = "saved_later"
    case dismissed = "dismissed"
    case domainMuted = "domain_muted"
}

// MARK: - Notes, Concepts & Pedagogical Graph

/// Semantic classification of a canonical Markdown note (PRD Section 6.2).
public enum NoteType: String, Codable, Sendable, Hashable, CaseIterable {
    case literature = "literature"
    case concept = "concept"
    case synthesis = "synthesis"
    case feynman = "feynman"
}

/// Verification lifecycle of a `Concept` node.
public enum ConceptStatus: String, Codable, Sendable, Hashable, CaseIterable {
    case verified = "verified"
    case aiSuggested = "ai_suggested"
    case rejected = "rejected"
}

/// Deterministic mastery-heatmap state for a `Concept` (PRD FR-5.3).
public enum MasteryState: String, Codable, Sendable, Hashable, CaseIterable {
    /// 0 active study items & 0 exams (`#64748B` Slate).
    case unexplored = "unexplored"
    /// `R_C < 0.75` or `>= 2` leeches or V1.5 `T_C < 0.60` (`#EF4444` Coral).
    case fragile = "fragile"
    /// `R_C >= 0.75` and `S_C < 14 d` (`#F59E0B` Amber).
    case consolidating = "consolidating"
    /// `R_C >= 0.85` and `S_C >= 14 d` (and V1.5 `T_C >= 0.75`) (`#10B981` Emerald).
    case mastered = "mastered"

    /// Canonical hex color from PRD FR-5.3.
    public var hexColor: String {
        switch self {
        case .unexplored: return "#64748B"
        case .fragile: return "#EF4444"
        case .consolidating: return "#F59E0B"
        case .mastered: return "#10B981"
        }
    }

    /// Default action call-to-action displayed on hover or Frontier card.
    public var recommendedCTA: String {
        switch self {
        case .unexplored: return "Draft Starter Cards"
        case .fragile: return "Review Weak Cards Now"
        case .consolidating: return "Continue Review / Micro-Exam"
        case .mastered: return "Maintain Mastery"
        }
    }
}

/// Disciplined 4-node pedagogical graph ontology (PRD FR-5.2).
public enum GraphNodeKind: String, Codable, Sendable, Hashable, CaseIterable {
    case concept = "concept"
    case note = "note"
    case source = "source"
    /// Always collapsed inside parent `Concept` badge on the canvas.
    case studyItem = "study_item"
}

/// Schema-validated directed edge types (PRD FR-5.2).
public enum GraphEdgeType: String, Codable, Sendable, Hashable, CaseIterable {
    // v0.1 Core (6 types)
    case prerequisiteOf = "prerequisite_of"
    case partOf = "part_of"
    case implements = "implements"
    case contrastsWith = "contrasts_with"
    case citedIn = "cited_in"
    case linksTo = "links_to"
    // V1.5
    case contradicts = "contradicts"
    // V2 FIRe compression
    case encompasses = "encompasses"
}

/// Origin provenance of a `GraphEdge`.
public enum EdgeProvenance: String, Codable, Sendable, Hashable, CaseIterable {
    case user = "user"
    case markdownWikilink = "markdown_wikilink"
    case aiSuggested = "ai_suggested"
}

/// Human-in-the-loop curation status of a `GraphEdge` (PRD FR-5.4).
public enum SuggestionStatus: String, Codable, Sendable, Hashable, CaseIterable {
    case verified = "verified"
    case suggested = "suggested"
    /// Persistent tombstone preventing duplicate AI re-suggestions.
    case rejected = "rejected"
}

// MARK: - Study Items, FSRS-6 & Micro-Exams

/// Pedagogical modality of a `StudyItem` (PRD FR-4.1 / FR-4.4).
public enum StudyItemType: String, Codable, Sendable, Hashable, CaseIterable {
    case flashcardQA = "flashcard_qa"
    case flashcardCloze = "flashcard_cloze"
    case contrastCard = "contrast_card"
    case codePrediction = "code_prediction"
    case mcq = "mcq"
    case shortAnswer = "short_answer"
}

/// Bloom's Taxonomy cognitive target level.
public enum BloomLevel: String, Codable, Sendable, Hashable, CaseIterable {
    case remember = "remember"
    case understand = "understand"
    case apply = "apply"
    case analyze = "analyze"
    case evaluate = "evaluate"
    case create = "create"
}

/// Queue enrollment lifecycle enforcing the mandatory Card Staging Queue (PRD FR-4.1 / FR-4.2).
public enum EnrollmentStatus: String, Codable, Sendable, Hashable, CaseIterable {
    /// Human-gated staging buffer; never enters active FSRS queue until ratified.
    case stagedCandidate = "staged_candidate"
    case active = "active"
    case suspended = "suspended"
    /// Auto-flagged after >= 4 lapses to interrupt failure spirals.
    case leech = "leech"
    case archived = "archived"
}

/// FSRS-6 discrete memory state.
public enum FSRSCardState: Int, Codable, Sendable, Hashable, CaseIterable {
    case new = 0
    case learning = 1
    case review = 2
    case relearning = 3
}

/// Standard 4-button FSRS-6 review rating (PRD FR-4.2).
public enum ReviewRating: Int, Codable, Sendable, Hashable, CaseIterable {
    case again = 1
    case hard = 2
    case good = 3
    case easy = 4

    public var isRecallSuccess: Bool {
        self != .again
    }
}

/// Origin surface of a `ReviewEvent` for multi-device reconciliation.
public enum ReviewOrigin: String, Codable, Sendable, Hashable, CaseIterable {
    case macDailyQueue = "mac_daily_queue"
    case macMicroExam = "mac_micro_exam"
    case pwaOfflineSync = "pwa_offline_sync"
    case iosCompanion = "ios_companion"
}

/// Assessment mode for V1.5 / V2 `ExamSession` (PRD FR-4.4 / FR-4.5).
public enum ExamMode: String, Codable, Sendable, Hashable, CaseIterable {
    case preTestDiagnostic = "pre_test_diagnostic"
    case targetedMicroExam = "targeted_micro_exam"
    case feynmanTeachBack = "feynman_teach_back"
}

/// Lifecycle state of an `ExamSession`.
public enum ExamSessionStatus: String, Codable, Sendable, Hashable, CaseIterable {
    case inProgress = "in_progress"
    case grading = "grading"
    case completed = "completed"
    case abandoned = "abandoned"
}

/// Lifecycle state of an `LLMRun` (supports V1.5 `seq`-resumable streaming).
public enum LLMRunStatus: String, Codable, Sendable, Hashable, CaseIterable {
    case queued = "queued"
    case running = "running"
    case completed = "completed"
    case cancelled = "cancelled"
    case failed = "failed"
}
