import Foundation

// MARK: - FSRS-6 Memory State

/// Embedded FSRS-6 DSR state persisted alongside each `StudyItem` in `state/knowledge.sqlite`.
public struct FSRSState: Codable, Sendable, Hashable {
    public var state: FSRSCardState
    public var difficulty: Double
    public var stability: Double
    public var dueAt: Date
    public var lastReviewAt: Date?
    public var reps: Int
    public var lapses: Int
    public var elapsedDays: Double
    public var scheduledDays: Double

    public init(
        state: FSRSCardState = .new,
        difficulty: Double = 0.0,
        stability: Double = 0.0,
        dueAt: Date = Date(),
        lastReviewAt: Date? = nil,
        reps: Int = 0,
        lapses: Int = 0,
        elapsedDays: Double = 0.0,
        scheduledDays: Double = 0.0
    ) {
        self.state = state
        self.difficulty = difficulty
        self.stability = stability
        self.dueAt = dueAt
        self.lastReviewAt = lastReviewAt
        self.reps = reps
        self.lapses = lapses
        self.elapsedDays = elapsedDays
        self.scheduledDays = scheduledDays
    }
}

// MARK: - Rubric & Quality Linting

/// Pre-generated evaluation criterion anchored to a source passage (V1.5 Micro-Exams).
public struct RubricCriterion: Identifiable, Codable, Sendable, Hashable {
    public let id: String
    public var description: String
    public var weight: Double
    public var requiredAnchorID: ULID?

    public init(
        id: String,
        description: String,
        weight: Double = 1.0,
        requiredAnchorID: ULID? = nil
    ) {
        self.id = id
        self.description = description
        self.weight = weight
        self.requiredAnchorID = requiredAnchorID
    }
}

/// Diagnostic finding emitted by the Matuschak Prompt Quality Linter (PRD FR-4.1).
public struct QualityLintIssue: Codable, Sendable, Hashable {
    public let code: String
    public let severity: String
    public let message: String

    public init(code: String, severity: String, message: String) {
        self.code = code
        self.severity = severity
        self.message = message
    }
}

// MARK: - StudyItem

/// Citation-grounded flashcard, cloze, contrast card, code prediction, or micro-exam prompt.
/// Stored canonically in `state/knowledge.sqlite` + `state/backups/` JSONL.
public struct StudyItem: Identifiable, Codable, Sendable, Hashable {
    public let id: ULID
    public let notebookID: ULID
    public var itemType: StudyItemType
    public var bloomLevel: BloomLevel
    public var enrollmentStatus: EnrollmentStatus
    public var stalenessStatus: StalenessStatus
    public var promptMarkdown: String
    public var answerMarkdown: String
    public var choices: [String]?
    public var correctChoiceIndex: Int?
    public var rubric: [RubricCriterion]?
    public var qualityLintScore: Double
    public var qualityLintIssues: [QualityLintIssue]
    public var siblingGroupID: ULID?
    public var conceptIDs: [ULID]
    public var anchorIDs: [ULID]
    public var fsrs: FSRSState
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: ULID = .generate(),
        notebookID: ULID,
        itemType: StudyItemType = .flashcardQA,
        bloomLevel: BloomLevel = .understand,
        enrollmentStatus: EnrollmentStatus = .stagedCandidate,
        stalenessStatus: StalenessStatus = .fresh,
        promptMarkdown: String,
        answerMarkdown: String,
        choices: [String]? = nil,
        correctChoiceIndex: Int? = nil,
        rubric: [RubricCriterion]? = nil,
        qualityLintScore: Double = 1.0,
        qualityLintIssues: [QualityLintIssue] = [],
        siblingGroupID: ULID? = nil,
        conceptIDs: [ULID] = [],
        anchorIDs: [ULID] = [],
        fsrs: FSRSState = FSRSState(),
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.notebookID = notebookID
        self.itemType = itemType
        self.bloomLevel = bloomLevel
        self.enrollmentStatus = enrollmentStatus
        self.stalenessStatus = stalenessStatus
        self.promptMarkdown = promptMarkdown
        self.answerMarkdown = answerMarkdown
        self.choices = choices
        self.correctChoiceIndex = correctChoiceIndex
        self.rubric = rubric
        self.qualityLintScore = qualityLintScore
        self.qualityLintIssues = qualityLintIssues
        self.siblingGroupID = siblingGroupID
        self.conceptIDs = conceptIDs
        self.anchorIDs = anchorIDs
        self.fsrs = fsrs
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

// MARK: - ReviewEvent

/// Append-only immutable review log keyed by client ULID (PRD FR-4.2 / FR-6.5).
/// Enables deterministic conflict-free multi-device FSRS-6 replay.
public struct ReviewEvent: Identifiable, Codable, Sendable, Hashable {
    public let id: ULID
    public let studyItemID: ULID
    public let notebookID: ULID
    public let reviewedAt: Date
    public let deviceID: String
    public let reviewOrigin: ReviewOrigin
    public let rating: ReviewRating
    /// Optional pre-reveal metacognitive confidence (`0.25` Guess, `0.60` Unsure, `0.95` Certain).
    public let preConfidence: Double?
    /// `true` when `rating != .again`.
    public let outcomeBinary: Bool
    /// Squared calibration error `(p_i - y_i)^2` when `preConfidence` was supplied.
    public let brierError: Double?
    /// `true` when `preConfidence >= 0.90 && !outcomeBinary` (hypercorrection blind spot).
    public let isHypercorrectionEvent: Bool
    public let durationMs: Int
    public let fsrsStabilityBefore: Double
    public let fsrsStabilityAfter: Double
    public let fsrsDifficultyBefore: Double
    public let fsrsDifficultyAfter: Double
    /// `1.0` for direct review; `< 1.0` for V2 FIRe implicit repetition compression credit.
    public let creditFraction: Double

    public init(
        id: ULID = .generate(),
        studyItemID: ULID,
        notebookID: ULID,
        reviewedAt: Date = Date(),
        deviceID: String,
        reviewOrigin: ReviewOrigin = .macDailyQueue,
        rating: ReviewRating,
        preConfidence: Double? = nil,
        durationMs: Int = 0,
        fsrsStabilityBefore: Double = 0.0,
        fsrsStabilityAfter: Double = 0.0,
        fsrsDifficultyBefore: Double = 0.0,
        fsrsDifficultyAfter: Double = 0.0,
        creditFraction: Double = 1.0
    ) {
        self.id = id
        self.studyItemID = studyItemID
        self.notebookID = notebookID
        self.reviewedAt = reviewedAt
        self.deviceID = deviceID
        self.reviewOrigin = reviewOrigin
        self.rating = rating
        self.preConfidence = preConfidence
        let success = rating.isRecallSuccess
        self.outcomeBinary = success
        if let confidence = preConfidence {
            let outcomeValue = success ? 1.0 : 0.0
            let diff = confidence - outcomeValue
            self.brierError = diff * diff
            self.isHypercorrectionEvent = confidence >= 0.90 && !success
        } else {
            self.brierError = nil
            self.isHypercorrectionEvent = false
        }
        self.durationMs = durationMs
        self.fsrsStabilityBefore = fsrsStabilityBefore
        self.fsrsStabilityAfter = fsrsStabilityAfter
        self.fsrsDifficultyBefore = fsrsDifficultyBefore
        self.fsrsDifficultyAfter = fsrsDifficultyAfter
        self.creditFraction = creditFraction
    }
}

// MARK: - ExamSession & ExamAttempt (V1.5 / V2)

/// Per-criterion rubric evaluation returned from batched CLI grading (PRD FR-4.4).
public struct RubricCriterionGrade: Codable, Sendable, Hashable {
    public let criterionID: String
    public let verdict: String
    public let score: Double
    public let explanation: String
    public let citedChunkIDs: [String]

    public init(
        criterionID: String,
        verdict: String,
        score: Double,
        explanation: String,
        citedChunkIDs: [String] = []
    ) {
        self.criterionID = criterionID
        self.verdict = verdict
        self.score = score
        self.explanation = explanation
        self.citedChunkIDs = citedChunkIDs
    }
}

/// Pre-test diagnostic, targeted micro-exam, or Feynman teach-back session.
public struct ExamSession: Identifiable, Codable, Sendable, Hashable {
    public let id: ULID
    public let notebookID: ULID
    public var examMode: ExamMode
    public var scopeConceptIDs: [ULID]
    public var status: ExamSessionStatus
    public var overallScore: Double?
    public var sessionBrierScore: Double?
    public var highConfidenceMissCount: Int
    public let createdAt: Date
    public var completedAt: Date?

    public init(
        id: ULID = .generate(),
        notebookID: ULID,
        examMode: ExamMode,
        scopeConceptIDs: [ULID],
        status: ExamSessionStatus = .inProgress,
        overallScore: Double? = nil,
        sessionBrierScore: Double? = nil,
        highConfidenceMissCount: Int = 0,
        createdAt: Date = Date(),
        completedAt: Date? = nil
    ) {
        self.id = id
        self.notebookID = notebookID
        self.examMode = examMode
        self.scopeConceptIDs = scopeConceptIDs
        self.status = status
        self.overallScore = overallScore
        self.sessionBrierScore = sessionBrierScore
        self.highConfidenceMissCount = highConfidenceMissCount
        self.createdAt = createdAt
        self.completedAt = completedAt
    }
}

/// Single graded question attempt inside an `ExamSession`.
public struct ExamAttempt: Identifiable, Codable, Sendable, Hashable {
    public let id: ULID
    public let examSessionID: ULID
    public let studyItemID: ULID
    public var userResponseMarkdown: String
    public var preConfidence: Double
    public var rubricEvaluation: [RubricCriterionGrade]
    public var score: Double
    public var misconceptionDiagnosis: String?
    public var isHypercorrectionEvent: Bool
    public let submittedAt: Date

    public init(
        id: ULID = .generate(),
        examSessionID: ULID,
        studyItemID: ULID,
        userResponseMarkdown: String,
        preConfidence: Double,
        rubricEvaluation: [RubricCriterionGrade] = [],
        score: Double = 0.0,
        misconceptionDiagnosis: String? = nil,
        isHypercorrectionEvent: Bool = false,
        submittedAt: Date = Date()
    ) {
        self.id = id
        self.examSessionID = examSessionID
        self.studyItemID = studyItemID
        self.userResponseMarkdown = userResponseMarkdown
        self.preConfidence = preConfidence
        self.rubricEvaluation = rubricEvaluation
        self.score = score
        self.misconceptionDiagnosis = misconceptionDiagnosis
        self.isHypercorrectionEvent = isHypercorrectionEvent
        self.submittedAt = submittedAt
    }
}
