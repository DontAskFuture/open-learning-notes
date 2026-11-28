import CoreModels
import Foundation

// MARK: - Card Staging & Calibration Supporting Types

/// Human-gated card candidate produced from an LLM `FlashcardBatchSchema` (PRD FR-4.1).
/// Always enters `.stagedCandidate`; never enters the active FSRS queue until explicitly ratified.
public struct StagedCardProposal: Codable, Sendable, Hashable {
    public let studyItem: StudyItem
    public let anchor: SourceAnchor
    public let duplicateMatch: SemanticDuplicateMatch?

    public var isFlaggedDuplicate: Bool {
        duplicateMatch != nil
    }

    public init(studyItem: StudyItem, anchor: SourceAnchor, duplicateMatch: SemanticDuplicateMatch? = nil) {
        self.studyItem = studyItem
        self.anchor = anchor
        self.duplicateMatch = duplicateMatch
    }
}

/// Metacognitive calibration telemetry derived from pre-reveal confidence ratings (PRD FR-4.4).
public struct CalibrationReport: Codable, Sendable, Hashable {
    /// Rolling Brier score `(1/N) * sum((p_i - y_i)^2)`; `nil` when no confidence ratings were recorded.
    public let brierScore: Double?
    public let evaluatedEventCount: Int
    /// IDs of high-confidence misses (`preConfidence >= 0.90 && !outcomeBinary`).
    public let hypercorrectionEventIDs: [ULID]
    public let hypercorrectionRate: Double
    public let hasCalibrationWarning: Bool

    public init(
        brierScore: Double?,
        evaluatedEventCount: Int,
        hypercorrectionEventIDs: [ULID],
        hypercorrectionRate: Double,
        hasCalibrationWarning: Bool
    ) {
        self.brierScore = brierScore
        self.evaluatedEventCount = evaluatedEventCount
        self.hypercorrectionEventIDs = hypercorrectionEventIDs
        self.hypercorrectionRate = hypercorrectionRate
        self.hasCalibrationWarning = hasCalibrationWarning
    }
}

// MARK: - StudyEngine (StudyEngineProtocol)

/// Unified learning-science engine implementing `StudyEngineProtocol`:
/// FSRS-6 DSR scheduling, multi-device ULID replay with `<4 h` dedupe guard, W3C fuzzy re-anchoring,
/// Matuschak prompt quality linting, SIMD semantic deduping, card staging, interleaved daily queue building,
/// leech detection, concept mastery rollups, Brier calibration, and "What to Study Next" Frontier ranking.
public struct StudyEngine: StudyEngineProtocol, Sendable, Hashable {
    public static let defaultLeechLapseThreshold: Int = 4

    public let scheduler: FSRS6Scheduler
    public let anchorEngine: SourceAnchorEngine
    public let linter: MatuschakQualityLinter
    public let deduper: SemanticCardDeduper
    public let leechLapseThreshold: Int

    public init(
        scheduler: FSRS6Scheduler = FSRS6Scheduler(),
        anchorEngine: SourceAnchorEngine = SourceAnchorEngine(),
        linter: MatuschakQualityLinter = MatuschakQualityLinter(),
        deduper: SemanticCardDeduper = SemanticCardDeduper(),
        leechLapseThreshold: Int = StudyEngine.defaultLeechLapseThreshold
    ) {
        self.scheduler = scheduler
        self.anchorEngine = anchorEngine
        self.linter = linter
        self.deduper = deduper
        self.leechLapseThreshold = max(1, leechLapseThreshold)
    }

    // MARK: 1. FSRS-6 Scheduling, Replay & Leech Detection

    public func previewIntervals(
        for item: StudyItem,
        now: Date,
        targetRetention: Double = FSRS6Scheduler.defaultTargetRetention
    ) -> [FSRSIntervalPreview] {
        scheduler.previewIntervals(state: item.fsrs, now: now, targetRetention: targetRetention)
    }

    public func applyReview(
        item: StudyItem,
        rating: ReviewRating,
        preConfidence: Double?,
        durationMs: Int,
        deviceID: String,
        origin: ReviewOrigin,
        now: Date,
        targetRetention: Double = FSRS6Scheduler.defaultTargetRetention
    ) -> (updatedItem: StudyItem, event: ReviewEvent) {
        let stabilityBefore = item.fsrs.stability
        let difficultyBefore = item.fsrs.difficulty

        let outcome = scheduler.review(
            state: item.fsrs,
            rating: rating,
            now: now,
            targetRetention: targetRetention
        )

        var updatedItem = item
        updatedItem.fsrs = outcome.nextState
        updatedItem.updatedAt = now

        // Automatic Leech Detection (PRD FR-4.2: lapses >= 4 -> .leech)
        if updatedItem.enrollmentStatus == .active && updatedItem.fsrs.lapses >= leechLapseThreshold {
            updatedItem.enrollmentStatus = .leech
        }

        let event = ReviewEvent(
            id: .generate(at: now),
            studyItemID: item.id,
            notebookID: item.notebookID,
            reviewedAt: now,
            deviceID: deviceID,
            reviewOrigin: origin,
            rating: rating,
            preConfidence: preConfidence,
            durationMs: durationMs,
            fsrsStabilityBefore: stabilityBefore,
            fsrsStabilityAfter: outcome.nextState.stability,
            fsrsDifficultyBefore: difficultyBefore,
            fsrsDifficultyAfter: outcome.nextState.difficulty,
            creditFraction: 1.0
        )

        return (updatedItem, event)
    }

    public func replayReviewEvents(
        initialItem: StudyItem,
        events: [ReviewEvent],
        targetRetention: Double = FSRS6Scheduler.defaultTargetRetention
    ) -> (replayedItem: StudyItem, deduplicatedEventIDs: Set<ULID>) {
        let matchingEvents = events.filter { $0.studyItemID == initialItem.id }
        guard !matchingEvents.isEmpty else {
            return (initialItem, [])
        }

        // Start cleanly from genesis FSRS state so full append-only logs replay deterministically
        // regardless of whether `initialItem` carried a cached snapshot of prior state.
        let genesis = FSRSState(dueAt: initialItem.createdAt)
        let replayResult = scheduler.replay(
            from: genesis,
            events: matchingEvents,
            targetRetention: targetRetention
        )

        var replayed = initialItem
        replayed.fsrs = replayResult.finalState
        if let lastReviewAt = replayResult.finalState.lastReviewAt {
            replayed.updatedAt = max(initialItem.updatedAt, lastReviewAt)
        }
        if replayed.enrollmentStatus == .active && replayed.fsrs.lapses >= leechLapseThreshold {
            replayed.enrollmentStatus = .leech
        }

        return (replayed, replayResult.deduplicatedEventIDs)
    }

    public func applySoftReset(
        item: StudyItem,
        maxStabilityDays: Double = SourceAnchorEngine.defaultSoftResetMaxStabilityDays,
        now: Date
    ) -> StudyItem {
        anchorEngine.applySoftReset(item: item, maxStabilityDays: maxStabilityDays, now: now)
    }

    // MARK: 2. Card Staging Queue & Semantic Deduplication (PRD FR-4.1)

    /// Converts AI-drafted flashcards into verified, linted, deduplicated `.stagedCandidate` proposals.
    /// Guarantees `0` AI cards ever bypass `.stagedCandidate` into the active FSRS queue.
    public func stageDraftedCards(
        batch: FlashcardBatchSchema,
        chunksByID: [String: SourceChunk],
        snapshotMarkdownBySnapshotID: [ULID: String],
        conceptIDBySlug: [String: ULID],
        notebookID: ULID,
        candidateEmbeddings: [[Float]] = [],
        activeCardEmbeddings: [(id: ULID, embedding: [Float])] = [],
        now: Date = Date()
    ) -> [StagedCardProposal] {
        var siblingGroups: [String: ULID] = [:]
        var stagedItems: [(item: StudyItem, anchor: SourceAnchor, embedding: [Float]?)] = []

        for (index, draft) in batch.cards.enumerated() {
            guard let chunk = chunksByID[draft.chunkID] else { continue }
            let snapshotMarkdown = snapshotMarkdownBySnapshotID[chunk.snapshotID] ?? chunk.text

            // (a) Deterministic W3C SourceAnchor verification (never trusts LLM offsets)
            let anchor = anchorEngine.verifyAndCreateAnchor(
                quote: draft.verbatimQuote,
                in: chunk,
                snapshotMarkdown: snapshotMarkdown,
                now: now
            )

            // (b) Matuschak 5-criteria prompt quality linter
            let (lintScore, lintIssues) = lintFlashcard(
                promptMarkdown: draft.promptMarkdown,
                answerMarkdown: draft.answerMarkdown,
                itemType: draft.itemType
            )

            let siblingID: ULID?
            if let key = draft.siblingGroupKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
                if let existing = siblingGroups[key] {
                    siblingID = existing
                } else {
                    let created = ULID.generate(at: now)
                    siblingGroups[key] = created
                    siblingID = created
                }
            } else {
                siblingID = nil
            }

            let conceptIDs = conceptIDBySlug[draft.conceptSlug].map { [$0] } ?? []

            let item = StudyItem(
                id: .generate(at: now),
                notebookID: notebookID,
                itemType: draft.itemType,
                bloomLevel: draft.bloomLevel,
                enrollmentStatus: .stagedCandidate, // Mandatory human-gated staging buffer!
                stalenessStatus: .fresh,
                promptMarkdown: draft.promptMarkdown,
                answerMarkdown: draft.answerMarkdown,
                qualityLintScore: lintScore,
                qualityLintIssues: lintIssues,
                siblingGroupID: siblingID,
                conceptIDs: conceptIDs,
                anchorIDs: [anchor.id],
                fsrs: FSRSState(state: .new, dueAt: now),
                createdAt: now,
                updatedAt: now
            )

            let embedding = index < candidateEmbeddings.count ? candidateEmbeddings[index] : nil
            stagedItems.append((item, anchor, embedding))
        }

        // (c) Accelerate/vDSP semantic deduplication against active cards and within the batch
        let candidateVectors: [(id: ULID, embedding: [Float])] = stagedItems.compactMap { entry in
            guard let vector = entry.embedding, !vector.isEmpty else { return nil }
            return (entry.item.id, vector)
        }
        let duplicateMap = deduper.findDuplicates(candidates: candidateVectors, against: activeCardEmbeddings)

        return stagedItems.map { entry in
            StagedCardProposal(
                studyItem: entry.item,
                anchor: entry.anchor,
                duplicateMatch: duplicateMap[entry.item.id]
            )
        }
    }

    /// Ratifies a `.stagedCandidate` card into `.active` enrollment (keyboard `A` / `E` in Staging Queue).
    public func activateStagedCard(
        _ item: StudyItem,
        editedPromptMarkdown: String? = nil,
        editedAnswerMarkdown: String? = nil,
        now: Date = Date()
    ) throws -> StudyItem {
        guard item.enrollmentStatus == .stagedCandidate else {
            throw DomainError.invalidStateTransition(
                entity: "StudyItem",
                from: item.enrollmentStatus.rawValue,
                to: EnrollmentStatus.active.rawValue
            )
        }

        var activated = item
        if let editedPromptMarkdown {
            activated.promptMarkdown = editedPromptMarkdown
        }
        if let editedAnswerMarkdown {
            activated.answerMarkdown = editedAnswerMarkdown
        }
        if editedPromptMarkdown != nil || editedAnswerMarkdown != nil {
            let (score, issues) = lintFlashcard(
                promptMarkdown: activated.promptMarkdown,
                answerMarkdown: activated.answerMarkdown,
                itemType: activated.itemType
            )
            activated.qualityLintScore = score
            activated.qualityLintIssues = issues
        }
        activated.enrollmentStatus = .active
        activated.fsrs.dueAt = now
        activated.updatedAt = now
        return activated
    }

    /// Rejects a `.stagedCandidate` card into `.archived` (keyboard `X` in Staging Queue).
    public func rejectStagedCard(_ item: StudyItem, now: Date = Date()) throws -> StudyItem {
        guard item.enrollmentStatus == .stagedCandidate else {
            throw DomainError.invalidStateTransition(
                entity: "StudyItem",
                from: item.enrollmentStatus.rawValue,
                to: EnrollmentStatus.archived.rawValue
            )
        }
        var rejected = item
        rejected.enrollmentStatus = .archived
        rejected.updatedAt = now
        return rejected
    }

    // MARK: 3. Interleaved Daily Queue Builder (PRD FR-4.2)

    /// Builds today's study queue enforcing:
    /// 1. Only `.active` items (strictly excluding `.stagedCandidate`, `.leech`, `.suspended`, `.archived`).
    /// 2. Sibling burying (`siblingGroupID`: at most 1 card per sibling group per day).
    /// 3. `dailyNewCardLimit` cap (default 15).
    /// 4. Interleaving across concepts and pairing `contrasts_with` concepts when `S > 1.0` day.
    public func buildDailyQueue(
        items: [StudyItem],
        dailyNewCardLimit: Int = 15,
        contrastingConceptPairs: [(ULID, ULID)] = [],
        now: Date
    ) -> [StudyItem] {
        let clampedNewCap = max(0, dailyNewCardLimit)
        let activeItems = items.filter { $0.enrollmentStatus == .active }
        guard !activeItems.isEmpty else { return [] }

        // Separate due reviews/learning/relearning from new cards
        let dueReviewsRaw = activeItems.filter { $0.fsrs.state != .new && $0.fsrs.dueAt <= now }
        let newCardsRaw = activeItems.filter { $0.fsrs.state == .new }

        // Sort due reviews deterministically:
        // relearning/learning first, then lowest retrievability (most overdue), tie-break by dueAt & id
        let sortedDueReviews = dueReviewsRaw.sorted { lhs, rhs in
            let lhsUrgent = (lhs.fsrs.state == .relearning || lhs.fsrs.state == .learning)
            let rhsUrgent = (rhs.fsrs.state == .relearning || rhs.fsrs.state == .learning)
            if lhsUrgent != rhsUrgent { return lhsUrgent }

            let lhsR = scheduler.retrievability(for: lhs.fsrs, at: now)
            let rhsR = scheduler.retrievability(for: rhs.fsrs, at: now)
            if abs(lhsR - rhsR) > 1e-9 { return lhsR < rhsR }

            if lhs.fsrs.dueAt != rhs.fsrs.dueAt { return lhs.fsrs.dueAt < rhs.fsrs.dueAt }
            return lhs.id < rhs.id
        }

        // Apply sibling burying to due reviews first (at most 1 card per siblingGroupID)
        var buriedSiblingGroups: Set<ULID> = []
        var selectedDueReviews: [StudyItem] = []
        selectedDueReviews.reserveCapacity(sortedDueReviews.count)

        for card in sortedDueReviews {
            if let groupID = card.siblingGroupID {
                if !buriedSiblingGroups.insert(groupID).inserted {
                    continue
                }
            }
            selectedDueReviews.append(card)
        }

        // Apply sibling burying + dailyNewCardLimit to new cards
        let sortedNewCards = newCardsRaw.sorted { lhs, rhs in
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
            return lhs.id < rhs.id
        }

        var selectedNewCards: [StudyItem] = []
        selectedNewCards.reserveCapacity(min(clampedNewCap, sortedNewCards.count))

        for card in sortedNewCards {
            guard selectedNewCards.count < clampedNewCap else { break }
            if let groupID = card.siblingGroupID {
                if !buriedSiblingGroups.insert(groupID).inserted {
                    continue
                }
            }
            selectedNewCards.append(card)
        }

        // Build symmetric `contrasts_with` lookup map
        var contrastMap: [ULID: Set<ULID>] = [:]
        for (a, b) in contrastingConceptPairs where a != b {
            contrastMap[a, default: []].insert(b)
            contrastMap[b, default: []].insert(a)
        }

        // Interleave reviews with `contrasts_with` pairing (when S > 1.0 d) and concept rotation
        let interleavedReviews = interleavePool(selectedDueReviews, contrastMap: contrastMap)
        let interleavedNew = interleavePool(selectedNewCards, contrastMap: [:])

        // Merge interleaved reviews and new cards smoothly (sprinkling new cards evenly into reviews)
        return mergeReviewsAndNew(reviews: interleavedReviews, newCards: interleavedNew)
    }

    // MARK: 4. Linter & W3C Anchor Forwarding

    public func lintFlashcard(
        promptMarkdown: String,
        answerMarkdown: String,
        itemType: StudyItemType
    ) -> (score: Double, issues: [QualityLintIssue]) {
        linter.lint(promptMarkdown: promptMarkdown, answerMarkdown: answerMarkdown, itemType: itemType)
    }

    public func verifyAndCreateAnchor(
        quote: String,
        in chunk: SourceChunk,
        snapshotMarkdown: String
    ) -> SourceAnchor {
        anchorEngine.verifyAndCreateAnchor(quote: quote, in: chunk, snapshotMarkdown: snapshotMarkdown)
    }

    public func reanchor(
        anchors: [SourceAnchor],
        oldSnapshotMarkdown: String,
        newSnapshotMarkdown: String,
        newSnapshotID: ULID,
        mutatedHeadings: Set<String>,
        removedHeadings: Set<String>
    ) -> [ReAnchorResult] {
        anchorEngine.reanchor(
            anchors: anchors,
            oldSnapshotMarkdown: oldSnapshotMarkdown,
            newSnapshotMarkdown: newSnapshotMarkdown,
            newSnapshotID: newSnapshotID,
            mutatedHeadings: mutatedHeadings,
            removedHeadings: removedHeadings
        )
    }

    // MARK: 5. Concept Mastery Rollups, Calibration & "What to Study Next" Frontier (PRD FR-4.3 / FR-5.3)

    public func computeConceptMastery(
        concept: Concept,
        items: [StudyItem],
        anchors: [SourceAnchor],
        now: Date
    ) -> Concept {
        computeConceptMastery(
            concept: concept,
            items: items,
            anchors: anchors,
            recentEvents: [],
            now: now
        )
    }

    /// Computes concept mastery rollup including optional calibration warning analysis from recent `ReviewEvent`s.
    public func computeConceptMastery(
        concept: Concept,
        items: [StudyItem],
        anchors: [SourceAnchor],
        recentEvents: [ReviewEvent],
        now: Date
    ) -> Concept {
        let conceptItems = items.filter { $0.conceptIDs.contains(concept.id) }
        let activeItems = conceptItems.filter { $0.enrollmentStatus == .active }
        let leechItems = conceptItems.filter { $0.enrollmentStatus == .leech }
        let enrolledItems = activeItems + leechItems

        let dueItemCount = activeItems.filter { $0.fsrs.state == .new || $0.fsrs.dueAt <= now }.count
        let leechCount = leechItems.count

        // Check staleness via linked anchors and item staleness statuses
        let anchorByID = Dictionary(anchors.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let referencedAnchorIDs = Set(enrolledItems.flatMap(\.anchorIDs))
        let hasStaleReferencedAnchor = referencedAnchorIDs.contains { anchorByID[$0]?.anchorStatus.requiresReview == true }
        let hasStaleItem = enrolledItems.contains { $0.stalenessStatus.requiresReview }
        let hasStaleAnchors = hasStaleReferencedAnchor || hasStaleItem

        // Compute R_C (mean retrievability) and S_C (median stability)
        let retrievabilities: [Double] = enrolledItems.map { item in
            scheduler.retrievability(for: item.fsrs, at: now)
        }
        let stabilities: [Double] = enrolledItems.map { item in
            item.fsrs.state == .new ? 0.0 : max(0.0, item.fsrs.stability)
        }

        let meanR: Double = retrievabilities.isEmpty
            ? 0.0
            : (retrievabilities.reduce(0.0, +) / Double(retrievabilities.count))
        let medianS: Double = computeMedian(stabilities)

        // Deterministic MasteryState classification (PRD FR-5.3)
        let masteryState: MasteryState
        if enrolledItems.isEmpty && concept.cachedTransferScore == nil {
            masteryState = .unexplored
        } else if leechCount >= 2 {
            masteryState = .fragile
        } else if let transfer = concept.cachedTransferScore, transfer < 0.60 {
            masteryState = .fragile
        } else if !enrolledItems.isEmpty && meanR < 0.75 {
            masteryState = .fragile
        } else if meanR >= 0.85 && medianS >= 14.0 && (concept.cachedTransferScore == nil || concept.cachedTransferScore! >= 0.75) {
            masteryState = .mastered
        } else {
            masteryState = .consolidating
        }

        // Calibration warning check when recent events exist for this concept's items
        var hasCalibrationWarning = concept.hasCalibrationWarning
        if !recentEvents.isEmpty {
            let itemIDSet = Set(conceptItems.map(\.id))
            let conceptEvents = recentEvents.filter { itemIDSet.contains($0.studyItemID) }
            if !conceptEvents.isEmpty {
                hasCalibrationWarning = buildCalibrationReport(events: conceptEvents).hasCalibrationWarning
            }
        }

        var updated = concept
        updated.cachedRetrievability = meanR
        updated.cachedMedianStability = medianS
        updated.cachedMasteryState = masteryState
        updated.activeItemCount = activeItems.count
        updated.dueItemCount = dueItemCount
        updated.leechItemCount = leechCount
        updated.hasStaleAnchors = hasStaleAnchors
        updated.hasCalibrationWarning = hasCalibrationWarning
        updated.updatedAt = now
        return updated
    }

    public func computeBrierScore(events: [ReviewEvent]) -> Double? {
        var sumSquaredError = 0.0
        var count = 0

        for event in events {
            if let precomputed = event.brierError {
                sumSquaredError += precomputed
                count += 1
            } else if let confidence = event.preConfidence {
                let outcome = event.outcomeBinary ? 1.0 : 0.0
                let diff = confidence - outcome
                sumSquaredError += diff * diff
                count += 1
            }
        }

        guard count > 0 else { return nil }
        return sumSquaredError / Double(count)
    }

    /// Computes Brier score, high-confidence hypercorrection misses (`preConfidence >= 0.90 && !outcomeBinary`),
    /// and calibration warning flag.
    public func buildCalibrationReport(events: [ReviewEvent]) -> CalibrationReport {
        let confidenceEvents = events.filter { $0.preConfidence != nil || $0.brierError != nil }
        let brier = computeBrierScore(events: confidenceEvents)
        let hyperEvents = confidenceEvents.filter { event in
            if event.isHypercorrectionEvent { return true }
            if let confidence = event.preConfidence {
                return confidence >= 0.90 && !event.outcomeBinary
            }
            return false
        }
        let rate = confidenceEvents.isEmpty ? 0.0 : Double(hyperEvents.count) / Double(confidenceEvents.count)
        let hasWarning = (brier ?? 0.0) >= 0.25 || hyperEvents.count >= 2 || rate >= 0.20

        return CalibrationReport(
            brierScore: brier,
            evaluatedEventCount: confidenceEvents.count,
            hypercorrectionEventIDs: hyperEvents.map(\.id),
            hypercorrectionRate: rate,
            hasCalibrationWarning: hasWarning
        )
    }

    public func buildMasterySummary(
        notebook: Notebook,
        concepts: [Concept],
        items: [StudyItem],
        recentEvents: [ReviewEvent],
        prerequisiteEdges: [GraphEdge],
        now: Date
    ) -> NotebookMasterySummary {
        let validConcepts = concepts.filter { $0.status != .rejected }

        // Group items by concept and recent events by studyItemID once in O(I + E)
        // so mastery summary stays well under the <20 ms budget (PRD FR-4.3).
        var itemsByConceptID: [ULID: [StudyItem]] = [:]
        itemsByConceptID.reserveCapacity(validConcepts.count)
        for item in items {
            for conceptID in item.conceptIDs {
                itemsByConceptID[conceptID, default: []].append(item)
            }
        }

        var eventsByItemID: [ULID: [ReviewEvent]] = [:]
        eventsByItemID.reserveCapacity(min(items.count, recentEvents.count))
        for event in recentEvents where event.preConfidence != nil || event.brierError != nil {
            eventsByItemID[event.studyItemID, default: []].append(event)
        }

        let evaluatedConcepts: [Concept] = validConcepts.map { concept in
            if let linked = itemsByConceptID[concept.id], !linked.isEmpty {
                var conceptEvents: [ReviewEvent] = []
                for item in linked {
                    if let evs = eventsByItemID[item.id] {
                        conceptEvents.append(contentsOf: evs)
                    }
                }
                var computed = computeConceptMastery(
                    concept: concept,
                    items: linked,
                    anchors: [],
                    recentEvents: conceptEvents,
                    now: now
                )
                // Preserve pre-flagged staleness if anchors weren't passed directly into summary builder
                computed.hasStaleAnchors = computed.hasStaleAnchors || concept.hasStaleAnchors
                return computed
            }
            return concept
        }

        var masteredCount = 0
        var consolidatingCount = 0
        var fragileCount = 0
        var unexploredCount = 0
        var staleConceptCount = 0

        for concept in evaluatedConcepts {
            switch concept.cachedMasteryState {
            case .mastered: masteredCount += 1
            case .consolidating: consolidatingCount += 1
            case .fragile: fragileCount += 1
            case .unexplored: unexploredCount += 1
            }
            if concept.hasStaleAnchors {
                staleConceptCount += 1
            }
        }

        let activeItems = items.filter { $0.enrollmentStatus == .active }
        let stagedCardCount = items.filter { $0.enrollmentStatus == .stagedCandidate }.count
        let dueTodayCount = activeItems.filter { $0.fsrs.state == .new || $0.fsrs.dueAt <= now }.count

        let forecast30 = scheduler.forecast(
            items: items,
            horizonDays: 30,
            targetRetention: notebook.defaultTargetRetention,
            dailyNewCardLimit: notebook.dailyNewCardLimit,
            now: now
        )
        let forecast7Counts = Array(forecast30.dailyDueCounts.prefix(7))

        // Aggregate retrievability across active reviewed items (falling back to concept average if items empty)
        let averageRetrievability: Double
        if !activeItems.filter({ $0.fsrs.state != .new && $0.fsrs.stability > 0.0 }).isEmpty {
            averageRetrievability = forecast30.averageRetrievabilityNow
        } else {
            let explored = evaluatedConcepts.filter { $0.cachedMasteryState != .unexplored }
            averageRetrievability = explored.isEmpty
                ? 0.0
                : (explored.reduce(0.0) { $0 + $1.cachedRetrievability } / Double(explored.count))
        }

        let rollingBrier = computeBrierScore(events: recentEvents)

        let frontier = buildStudyFrontier(
            concepts: evaluatedConcepts,
            prerequisiteEdges: prerequisiteEdges
        )

        return NotebookMasterySummary(
            notebookID: notebook.id,
            totalConcepts: evaluatedConcepts.count,
            masteredCount: masteredCount,
            consolidatingCount: consolidatingCount,
            fragileCount: fragileCount,
            unexploredCount: unexploredCount,
            staleConceptCount: staleConceptCount,
            dueTodayCount: dueTodayCount,
            stagedCardCount: stagedCardCount,
            averageRetrievability: averageRetrievability,
            rollingBrierScore: rollingBrier,
            forecast7DayReviews: forecast7Counts,
            forecast30DayReviews: forecast30.dailyDueCounts,
            frontier: frontier
        )
    }

    // MARK: Private Helpers

    private func interleavePool(
        _ pool: [StudyItem],
        contrastMap: [ULID: Set<ULID>]
    ) -> [StudyItem] {
        guard pool.count > 1 else { return pool }

        var remaining = pool
        var result: [StudyItem] = []
        result.reserveCapacity(pool.count)

        // Pick the highest-priority item first
        var lastEmitted = remaining.removeFirst()
        result.append(lastEmitted)

        while !remaining.isEmpty {
            let lastConcepts = Set(lastEmitted.conceptIDs)
            var chosenIndex: Int?

            // 1. Prefer a `contrasts_with` partner when BOTH items have S > 1.0 day (PRD FR-4.2)
            if lastEmitted.fsrs.stability > 1.0, !lastConcepts.isEmpty {
                var partnerConcepts: Set<ULID> = []
                for cID in lastConcepts {
                    if let partners = contrastMap[cID] {
                        partnerConcepts.formUnion(partners)
                    }
                }
                if !partnerConcepts.isEmpty {
                    chosenIndex = remaining.firstIndex { candidate in
                        candidate.fsrs.stability > 1.0 &&
                        !Set(candidate.conceptIDs).isDisjoint(with: partnerConcepts) &&
                        Set(candidate.conceptIDs) != lastConcepts
                    }
                }
            }

            // 2. Otherwise avoid consecutive items from the exact same concept when possible
            if chosenIndex == nil, !lastConcepts.isEmpty {
                chosenIndex = remaining.firstIndex { candidate in
                    let candConcepts = Set(candidate.conceptIDs)
                    return candConcepts.isEmpty || candConcepts.isDisjoint(with: lastConcepts)
                }
            }

            let nextIndex = chosenIndex ?? 0
            lastEmitted = remaining.remove(at: nextIndex)
            result.append(lastEmitted)
        }

        return result
    }

    private func mergeReviewsAndNew(reviews: [StudyItem], newCards: [StudyItem]) -> [StudyItem] {
        guard !newCards.isEmpty else { return reviews }
        guard !reviews.isEmpty else { return newCards }

        // Interleave new cards smoothly across the review session rather than dumping them all at once
        let strideSize = max(1, reviews.count / newCards.count)
        var merged: [StudyItem] = []
        merged.reserveCapacity(reviews.count + newCards.count)

        var rIdx = 0
        var nIdx = 0
        while rIdx < reviews.count || nIdx < newCards.count {
            for _ in 0..<strideSize where rIdx < reviews.count {
                merged.append(reviews[rIdx])
                rIdx += 1
            }
            if nIdx < newCards.count {
                merged.append(newCards[nIdx])
                nIdx += 1
            }
        }
        return merged
    }

    /// Ranks the "What to Study Next" Frontier per PRD FR-4.3:
    /// (1) Stale Mastered / Stale Concepts, (2) Weak Prerequisites blocking dependents, (3) Due High-Value Reviews.
    private func buildStudyFrontier(
        concepts: [Concept],
        prerequisiteEdges: [GraphEdge]
    ) -> [StudyFrontierItem] {
        let conceptIDSet = Set(concepts.map(\.id))

        // Count verified downstream dependents unlocked by each prerequisite concept
        var dependentCountByPrereq: [ULID: Int] = [:]
        for edge in prerequisiteEdges where
            edge.edgeType == .prerequisiteOf &&
            edge.status == .verified &&
            edge.from.kind == .concept &&
            edge.to.kind == .concept &&
            edge.from.id != edge.to.id &&
            conceptIDSet.contains(edge.from.id) &&
            conceptIDSet.contains(edge.to.id) {
            dependentCountByPrereq[edge.from.id, default: 0] += 1
        }

        var includedIDs: Set<ULID> = []
        var items: [StudyFrontierItem] = []

        // Tier 1: Stale Mastered Concepts (and other stale concepts right behind mastered)
        let staleCandidates = concepts
            .filter { $0.hasStaleAnchors }
            .sorted { lhs, rhs in
                let lhsMastered = lhs.cachedMasteryState == .mastered
                let rhsMastered = rhs.cachedMasteryState == .mastered
                if lhsMastered != rhsMastered { return lhsMastered }
                if lhs.dueItemCount != rhs.dueItemCount { return lhs.dueItemCount > rhs.dueItemCount }
                return lhs.id < rhs.id
            }

        for concept in staleCandidates {
            includedIDs.insert(concept.id)
            items.append(
                StudyFrontierItem(
                    priorityRank: items.count + 1,
                    reason: .staleMasteredConcept,
                    conceptID: concept.id,
                    conceptName: concept.canonicalName,
                    masteryState: concept.cachedMasteryState,
                    hasStaleAnchors: true,
                    dueCardCount: concept.dueItemCount,
                    recommendedCTA: "Inspect Upstream Diff"
                )
            )
        }

        // Tier 2: Weak Prerequisites (fragile or unexplored concepts with >= 1 downstream dependent)
        let weakPrereqCandidates = concepts
            .filter { concept in
                !includedIDs.contains(concept.id) &&
                (dependentCountByPrereq[concept.id] ?? 0) > 0 &&
                (concept.cachedMasteryState == .fragile || concept.cachedMasteryState == .unexplored)
            }
            .sorted { lhs, rhs in
                let lhsDeps = dependentCountByPrereq[lhs.id] ?? 0
                let rhsDeps = dependentCountByPrereq[rhs.id] ?? 0
                if lhsDeps != rhsDeps { return lhsDeps > rhsDeps }
                if (lhs.cachedMasteryState == .fragile) != (rhs.cachedMasteryState == .fragile) {
                    return lhs.cachedMasteryState == .fragile
                }
                if lhs.cachedRetrievability != rhs.cachedRetrievability {
                    return lhs.cachedRetrievability < rhs.cachedRetrievability
                }
                return lhs.id < rhs.id
            }

        for concept in weakPrereqCandidates {
            includedIDs.insert(concept.id)
            items.append(
                StudyFrontierItem(
                    priorityRank: items.count + 1,
                    reason: .weakPrerequisite,
                    conceptID: concept.id,
                    conceptName: concept.canonicalName,
                    masteryState: concept.cachedMasteryState,
                    hasStaleAnchors: concept.hasStaleAnchors,
                    dueCardCount: concept.dueItemCount,
                    recommendedCTA: concept.cachedMasteryState.recommendedCTA
                )
            )
        }

        // Tier 3: Due High-Value Reviews
        let dueCandidates = concepts
            .filter { !includedIDs.contains($0.id) && $0.dueItemCount > 0 }
            .sorted { lhs, rhs in
                if (lhs.cachedMasteryState == .fragile) != (rhs.cachedMasteryState == .fragile) {
                    return lhs.cachedMasteryState == .fragile
                }
                if lhs.dueItemCount != rhs.dueItemCount { return lhs.dueItemCount > rhs.dueItemCount }
                if lhs.cachedRetrievability != rhs.cachedRetrievability {
                    return lhs.cachedRetrievability < rhs.cachedRetrievability
                }
                return lhs.id < rhs.id
            }

        for concept in dueCandidates {
            includedIDs.insert(concept.id)
            items.append(
                StudyFrontierItem(
                    priorityRank: items.count + 1,
                    reason: .dueHighValueReview,
                    conceptID: concept.id,
                    conceptName: concept.canonicalName,
                    masteryState: concept.cachedMasteryState,
                    hasStaleAnchors: concept.hasStaleAnchors,
                    dueCardCount: concept.dueItemCount,
                    recommendedCTA: concept.cachedMasteryState.recommendedCTA
                )
            )
        }

        return items
    }

    private func computeMedian(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0.0 }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 1 {
            return sorted[mid]
        }
        return (sorted[mid - 1] + sorted[mid]) / 2.0
    }
}
