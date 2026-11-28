import CoreModels
import Foundation

// MARK: - FSRS-6 Parameters & Forecast Models

/// Immutable FSRS-6 21-parameter configuration (`w[0...20]`) with official FSRS-6 defaults.
public struct FSRS6Parameters: Codable, Sendable, Hashable {
    /// Official FSRS-6 default 21 weights (`w[0]` through `w[20]`).
    public static let defaultWeights: [Double] = [
        0.212,   // w0: initial stability for Again (1)
        1.2931,  // w1: initial stability for Hard (2)
        2.3065,  // w2: initial stability for Good (3)
        8.2956,  // w3: initial stability for Easy (4)
        6.4133,  // w4: initial difficulty baseline
        0.8334,  // w5: initial difficulty rating slope
        3.0194,  // w6: difficulty delta scale
        0.001,   // w7: difficulty mean reversion weight
        1.8722,  // w8: recall stability gain exponent
        0.1666,  // w9: recall stability power decay
        0.796,   // w10: recall retrievability factor
        1.4835,  // w11: lapse stability base
        0.0614,  // w12: lapse difficulty power
        0.2629,  // w13: lapse stability power
        1.6483,  // w14: lapse retrievability factor
        0.6014,  // w15: hard recall penalty
        1.8729,  // w16: easy recall bonus
        0.5425,  // w17: same-day stability exponent scale
        0.0912,  // w18: same-day rating offset
        0.0658,  // w19: same-day stability power (FSRS-6)
        0.1542   // w20: trainable power-law forgetting decay (FSRS-6)
    ]

    public static let `default` = FSRS6Parameters()

    public let weights: [Double]
    public let maximumIntervalDays: Double
    public let minimumStabilityDays: Double
    /// Multi-device same-session deduplication guard window (`<4 hours` per PRD Binding #6).
    public let sameSessionDedupeWindowSeconds: TimeInterval
    /// Immediate short-term re-learning step in minutes when rating `.again`.
    public let relearningStepMinutes: Double
    /// Enables FSRS-6 same-day review stability formula when `elapsedDays < 1.0`.
    public let enableShortTerm: Bool

    public init(
        weights: [Double] = FSRS6Parameters.defaultWeights,
        maximumIntervalDays: Double = 36_500.0,
        minimumStabilityDays: Double = 0.01,
        sameSessionDedupeWindowSeconds: TimeInterval = 4.0 * 3600.0,
        relearningStepMinutes: Double = 10.0,
        enableShortTerm: Bool = true
    ) {
        if weights.count == 21 {
            self.weights = weights
        } else {
            self.weights = FSRS6Parameters.defaultWeights
        }
        self.maximumIntervalDays = max(1.0, maximumIntervalDays)
        self.minimumStabilityDays = max(0.001, minimumStabilityDays)
        self.sameSessionDedupeWindowSeconds = max(0.0, sameSessionDedupeWindowSeconds)
        self.relearningStepMinutes = max(1.0, relearningStepMinutes)
        self.enableShortTerm = enableShortTerm
    }

    /// Power-law forgetting decay `decay = -w[20]`.
    public var decay: Double {
        -weights[20]
    }

    /// Normalization factor ensuring `R(S, S) == 0.90`.
    public var factor: Double {
        pow(0.9, 1.0 / decay) - 1.0
    }
}

/// Result of applying a single FSRS-6 review transition.
public struct FSRS6ReviewOutcome: Codable, Sendable, Hashable {
    public let nextState: FSRSState
    public let retrievabilityBefore: Double
    public let scheduledDays: Double

    public init(nextState: FSRSState, retrievabilityBefore: Double, scheduledDays: Double) {
        self.nextState = nextState
        self.retrievabilityBefore = retrievabilityBefore
        self.scheduledDays = scheduledDays
    }
}

/// Deterministic outcome of replaying an append-only stream of client-ULID `ReviewEvent`s.
public struct FSRS6ReplayResult: Codable, Sendable, Hashable {
    public let finalState: FSRSState
    /// IDs of overlapping cross-device reviews collapsed under the `<4 h` same-session guard.
    public let deduplicatedEventIDs: Set<ULID>
    public let processedEventCount: Int
    public let ignoredDuplicateIDCount: Int

    public init(
        finalState: FSRSState,
        deduplicatedEventIDs: Set<ULID>,
        processedEventCount: Int,
        ignoredDuplicateIDCount: Int
    ) {
        self.finalState = finalState
        self.deduplicatedEventIDs = deduplicatedEventIDs
        self.processedEventCount = processedEventCount
        self.ignoredDuplicateIDCount = ignoredDuplicateIDCount
    }
}

/// Projected review workload and aggregate retrievability over a multi-day horizon (7d / 30d).
public struct RetentionForecast: Codable, Sendable, Hashable {
    public let horizonDays: Int
    /// Predicted number of reviews due on each day offset `0..<horizonDays` (`0` = today incl. overdue).
    public let dailyDueCounts: [Int]
    /// Projected aggregate mean retrievability of enrolled items on each day `0..<horizonDays`.
    public let dailyAggregateRetrievability: [Double]
    public let averageRetrievabilityNow: Double
    /// Estimated average daily study time in minutes across the horizon.
    public let estimatedDailyReviewMinutes: Double

    public init(
        horizonDays: Int,
        dailyDueCounts: [Int],
        dailyAggregateRetrievability: [Double],
        averageRetrievabilityNow: Double,
        estimatedDailyReviewMinutes: Double
    ) {
        self.horizonDays = horizonDays
        self.dailyDueCounts = dailyDueCounts
        self.dailyAggregateRetrievability = dailyAggregateRetrievability
        self.averageRetrievabilityNow = averageRetrievabilityNow
        self.estimatedDailyReviewMinutes = estimatedDailyReviewMinutes
    }
}

// MARK: - Pure Swift 6 FSRS-6 DSR Scheduler

/// Pure Swift 6 implementation of the FSRS-6 (Difficulty, Stability, Retrievability) spaced-repetition scheduler.
/// Zero external dependencies, 100% deterministic, and strict-concurrency `Sendable`.
public struct FSRS6Scheduler: Sendable, Hashable {
    public static let supportedRetentionRange: ClosedRange<Double> = 0.80...0.95
    public static let defaultTargetRetention: Double = 0.90

    public let parameters: FSRS6Parameters

    public init(parameters: FSRS6Parameters = .default) {
        self.parameters = parameters
    }

    // MARK: Core FSRS-6 Equations

    /// Clamps target retention into the supported PRD range (`0.80...0.95`).
    public func clampTargetRetention(_ retention: Double) -> Double {
        guard retention.isFinite else { return Self.defaultTargetRetention }
        return min(max(retention, Self.supportedRetentionRange.lowerBound), Self.supportedRetentionRange.upperBound)
    }

    /// Initial stability `S_0(G) = max(minS, w[G - 1])` for a first-time review rating.
    public func initialStability(for rating: ReviewRating) -> Double {
        let index = max(0, min(3, rating.rawValue - 1))
        return max(parameters.minimumStabilityDays, parameters.weights[index])
    }

    /// Initial difficulty `D_0(G) = clamp(w[4] - exp(w[5] * (G - 1)) + 1, 1, 10)`.
    public func initialDifficulty(for rating: ReviewRating) -> Double {
        let w = parameters.weights
        let raw = w[4] - exp(w[5] * Double(rating.rawValue - 1)) + 1.0
        return clampDifficulty(raw)
    }

    /// Power-law forgetting curve `R(t, S) = (1 + factor * t / S)^(-w[20])`, guaranteed `R(S, S) == 0.90`.
    public func retrievability(elapsedDays: Double, stability: Double) -> Double {
        guard stability > 0.0, stability.isFinite else { return 0.0 }
        let t = max(0.0, elapsedDays)
        if t == 0.0 { return 1.0 }
        let value = pow(1.0 + parameters.factor * (t / stability), parameters.decay)
        return min(max(value, 0.0), 1.0)
    }

    /// Computes instantaneous retrievability `R(t, S)` for a persisted `FSRSState` at timestamp `now`.
    public func retrievability(for state: FSRSState, at now: Date) -> Double {
        guard state.state != .new, state.stability > 0.0 else { return 0.0 }
        let lastReview = state.lastReviewAt ?? now
        let elapsedDays = max(0.0, now.timeIntervalSince(lastReview) / 86_400.0)
        return retrievability(elapsedDays: elapsedDays, stability: state.stability)
    }

    /// Solves `R(I, S) = r_d` for the next interval `I` in days:
    /// `I = (S / factor) * (r_d^(1 / decay) - 1)`.
    public func intervalDays(
        stability: Double,
        targetRetention: Double = FSRS6Scheduler.defaultTargetRetention
    ) -> Double {
        let s = max(parameters.minimumStabilityDays, stability)
        let r = clampTargetRetention(targetRetention)
        let rawInterval = (s / parameters.factor) * (pow(r, 1.0 / parameters.decay) - 1.0)
        return min(max(rawInterval, parameters.minimumStabilityDays), parameters.maximumIntervalDays)
    }

    /// Next difficulty with FSRS-6 linear damping and mean reversion toward `D_0(Easy)`.
    public func nextDifficulty(current: Double, rating: ReviewRating) -> Double {
        let w = parameters.weights
        let d = clampDifficulty(current)
        let deltaD = -w[6] * Double(rating.rawValue - 3)
        let damped = d + deltaD * ((10.0 - d) / 9.0)
        let target = initialDifficulty(for: .easy)
        let reverted = w[7] * target + (1.0 - w[7]) * damped
        return clampDifficulty(reverted)
    }

    /// Next stability after a successful multi-day recall (`rating` in `.hard`, `.good`, `.easy`).
    public func nextRecallStability(
        difficulty: Double,
        stability: Double,
        retrievability: Double,
        rating: ReviewRating
    ) -> Double {
        let w = parameters.weights
        let d = clampDifficulty(difficulty)
        let s = max(parameters.minimumStabilityDays, stability)
        let r = min(max(retrievability, 0.0), 1.0)
        let hardPenalty = (rating == .hard) ? w[15] : 1.0
        let easyBonus = (rating == .easy) ? w[16] : 1.0

        let growth =
            exp(w[8]) *
            (11.0 - d) *
            pow(s, -w[9]) *
            (exp(w[10] * (1.0 - r)) - 1.0) *
            hardPenalty *
            easyBonus

        let nextS = s * (growth + 1.0)
        return max(parameters.minimumStabilityDays, min(nextS, parameters.maximumIntervalDays))
    }

    /// Next stability after a lapse (`rating == .again`) on a reviewed item.
    public func nextLapseStability(
        difficulty: Double,
        stability: Double,
        retrievability: Double
    ) -> Double {
        let w = parameters.weights
        let d = clampDifficulty(difficulty)
        let s = max(parameters.minimumStabilityDays, stability)
        let r = min(max(retrievability, 0.0), 1.0)

        let rawLapse =
            w[11] *
            pow(d, -w[12]) *
            (pow(s + 1.0, w[13]) - 1.0) *
            exp(w[14] * (1.0 - r))

        let bounded = min(rawLapse, s)
        return max(parameters.minimumStabilityDays, min(bounded, parameters.maximumIntervalDays))
    }

    /// FSRS-6 same-day review stability update (`w[17]`, `w[18]`, `w[19]`):
    /// `S' = S * exp(w[17] * (G - 3 + w[18])) * S^(-w[19])`, clamped so `.good`/`.easy` never decrease `S`.
    public func sameDayStability(stability: Double, rating: ReviewRating) -> Double {
        let w = parameters.weights
        let s = max(parameters.minimumStabilityDays, stability)
        var multiplier = exp(w[17] * (Double(rating.rawValue) - 3.0 + w[18])) * pow(s, -w[19])
        if rating.rawValue >= ReviewRating.good.rawValue {
            multiplier = max(1.0, multiplier)
        } else if rating == .again {
            multiplier = min(multiplier, 1.0)
        }
        let nextS = s * multiplier
        return max(parameters.minimumStabilityDays, min(nextS, parameters.maximumIntervalDays))
    }

    // MARK: Review Transitions & Previews

    /// Applies one review to `state` at `now` and returns the updated `FSRSState`.
    public func review(
        state: FSRSState,
        rating: ReviewRating,
        now: Date,
        targetRetention: Double = FSRS6Scheduler.defaultTargetRetention,
        creditFraction: Double = 1.0
    ) -> FSRS6ReviewOutcome {
        let clampedRetention = clampTargetRetention(targetRetention)
        let clampedCredit = min(max(creditFraction, 0.0), 1.0)
        let relearnDays = parameters.relearningStepMinutes / 1_440.0

        // First review of a brand-new card
        if state.state == .new || (state.reps == 0 && state.stability <= 0.0) {
            let initS = initialStability(for: rating)
            let initD = initialDifficulty(for: rating)
            let rawInterval = intervalDays(stability: initS, targetRetention: clampedRetention)

            let nextCardState: FSRSCardState
            let scheduledDays: Double
            switch rating {
            case .again:
                nextCardState = .learning
                scheduledDays = min(rawInterval, relearnDays)
            case .hard:
                nextCardState = .learning
                scheduledDays = rawInterval
            case .good, .easy:
                nextCardState = .review
                scheduledDays = rawInterval
            }

            let nextDue = now.addingTimeInterval(scheduledDays * 86_400.0)
            let updated = FSRSState(
                state: nextCardState,
                difficulty: initD,
                stability: initS,
                dueAt: nextDue,
                lastReviewAt: now,
                reps: state.reps + 1,
                lapses: state.lapses + (rating == .again ? 1 : 0),
                elapsedDays: 0.0,
                scheduledDays: scheduledDays
            )
            return FSRS6ReviewOutcome(
                nextState: updated,
                retrievabilityBefore: 0.0,
                scheduledDays: scheduledDays
            )
        }

        // Subsequent review
        let lastReview = state.lastReviewAt ?? now
        let elapsedDays = max(0.0, now.timeIntervalSince(lastReview) / 86_400.0)
        let currentS = max(parameters.minimumStabilityDays, state.stability)
        let currentD = state.difficulty > 0.0 ? clampDifficulty(state.difficulty) : initialDifficulty(for: .good)
        let currentR = retrievability(elapsedDays: elapsedDays, stability: currentS)
        let nextD = nextDifficulty(current: currentD, rating: rating)

        let nextS: Double
        let nextCardState: FSRSCardState
        let scheduledDays: Double

        if parameters.enableShortTerm && elapsedDays < 1.0 {
            let computedS = sameDayStability(stability: currentS, rating: rating)
            nextS = interpolateStability(from: currentS, to: computedS, creditFraction: clampedCredit)
            let rawInterval = intervalDays(stability: nextS, targetRetention: clampedRetention)
            switch rating {
            case .again:
                nextCardState = .relearning
                scheduledDays = min(rawInterval, relearnDays)
            case .hard:
                nextCardState = (state.state == .learning || state.state == .relearning) ? state.state : .review
                scheduledDays = rawInterval
            case .good, .easy:
                nextCardState = .review
                scheduledDays = rawInterval
            }
        } else {
            switch rating {
            case .again:
                let lapseS = nextLapseStability(difficulty: currentD, stability: currentS, retrievability: currentR)
                nextS = interpolateStability(from: currentS, to: lapseS, creditFraction: clampedCredit)
                let rawInterval = intervalDays(stability: nextS, targetRetention: clampedRetention)
                nextCardState = .relearning
                scheduledDays = min(rawInterval, relearnDays)
            case .hard, .good, .easy:
                let recallS = nextRecallStability(
                    difficulty: currentD,
                    stability: currentS,
                    retrievability: currentR,
                    rating: rating
                )
                nextS = interpolateStability(from: currentS, to: recallS, creditFraction: clampedCredit)
                nextCardState = .review
                scheduledDays = intervalDays(stability: nextS, targetRetention: clampedRetention)
            }
        }

        let nextDue = now.addingTimeInterval(scheduledDays * 86_400.0)
        let updated = FSRSState(
            state: nextCardState,
            difficulty: nextD,
            stability: nextS,
            dueAt: nextDue,
            lastReviewAt: now,
            reps: state.reps + 1,
            lapses: state.lapses + (rating == .again ? 1 : 0),
            elapsedDays: elapsedDays,
            scheduledDays: scheduledDays
        )
        return FSRS6ReviewOutcome(
            nextState: updated,
            retrievabilityBefore: currentR,
            scheduledDays: scheduledDays
        )
    }

    /// Computes next-interval previews for all 4 FSRS ratings (`Again`, `Hard`, `Good`, `Easy`).
    public func previewIntervals(
        state: FSRSState,
        now: Date,
        targetRetention: Double = FSRS6Scheduler.defaultTargetRetention
    ) -> [FSRSIntervalPreview] {
        ReviewRating.allCases.map { rating in
            let outcome = review(
                state: state,
                rating: rating,
                now: now,
                targetRetention: targetRetention
            )
            return FSRSIntervalPreview(
                rating: rating,
                nextDueAt: outcome.nextState.dueAt,
                scheduledDays: outcome.scheduledDays,
                projectedStability: outcome.nextState.stability
            )
        }
    }

    // MARK: Multi-Device ULID Replay & <4 h Same-Session Deduplication Guard (Binding #6)

    /// Deterministically replays append-only `ReviewEvent` streams sorted by `(reviewedAt, id)`.
    ///
    /// - Exact duplicate ULIDs are ignored idempotently.
    /// - Overlapping reviews of the same card from distinct `deviceID`s within `<4 hours`
    ///   trigger the multi-device same-session deduplication guard: they are recorded in
    ///   `deduplicatedEventIDs` and collapsed using conservative FSRS-6 same-day logic
    ///   so stability is never double-multiplied across offline devices.
    public func replay(
        from initialState: FSRSState = FSRSState(),
        events: [ReviewEvent],
        targetRetention: Double = FSRS6Scheduler.defaultTargetRetention
    ) -> FSRS6ReplayResult {
        guard !events.isEmpty else {
            return FSRS6ReplayResult(
                finalState: initialState,
                deduplicatedEventIDs: [],
                processedEventCount: 0,
                ignoredDuplicateIDCount: 0
            )
        }

        // 1. Deduplicate exact ULIDs idempotently
        var seenIDs: Set<ULID> = []
        seenIDs.reserveCapacity(events.count)
        var uniqueEvents: [ReviewEvent] = []
        uniqueEvents.reserveCapacity(events.count)
        var ignoredDuplicateIDCount = 0

        for event in events {
            if seenIDs.insert(event.id).inserted {
                uniqueEvents.append(event)
            } else {
                ignoredDuplicateIDCount += 1
            }
        }

        // 2. Deterministic total order: (reviewedAt, id)
        uniqueEvents.sort { lhs, rhs in
            if lhs.reviewedAt != rhs.reviewedAt {
                return lhs.reviewedAt < rhs.reviewedAt
            }
            return lhs.id < rhs.id
        }

        let clampedRetention = clampTargetRetention(targetRetention)
        let relearnDays = parameters.relearningStepMinutes / 1_440.0

        var state = initialState
        var deduplicatedIDs: Set<ULID> = []
        var sessionAnchorEvent: ReviewEvent?
        var sessionRecordedLapse = false

        for event in uniqueEvents {
            if let anchor = sessionAnchorEvent {
                let deltaSeconds = abs(event.reviewedAt.timeIntervalSince(anchor.reviewedAt))
                let isDistinctDeviceOverlap =
                    event.deviceID != anchor.deviceID &&
                    deltaSeconds < parameters.sameSessionDedupeWindowSeconds

                if isDistinctDeviceOverlap {
                    deduplicatedIDs.insert(event.id)
                    state = applySameSessionDeduplicatedOverlay(
                        currentState: state,
                        event: event,
                        sessionAlreadyLapsed: &sessionRecordedLapse,
                        targetRetention: clampedRetention,
                        relearnDays: relearnDays
                    )
                    continue
                }
            }

            // Standard primary review application
            let outcome = review(
                state: state,
                rating: event.rating,
                now: event.reviewedAt,
                targetRetention: clampedRetention,
                creditFraction: event.creditFraction
            )
            state = outcome.nextState
            sessionAnchorEvent = event
            sessionRecordedLapse = (event.rating == .again)
        }

        return FSRS6ReplayResult(
            finalState: state,
            deduplicatedEventIDs: deduplicatedIDs,
            processedEventCount: uniqueEvents.count,
            ignoredDuplicateIDCount: ignoredDuplicateIDCount
        )
    }

    // MARK: 7-Day / 30-Day Review Workload & Aggregate Retrievability Forecast

    /// Projects daily due review workload and aggregate retrievability across `horizonDays` (e.g. 7 or 30 days).
    public func forecast(
        items: [StudyItem],
        horizonDays: Int,
        targetRetention: Double = FSRS6Scheduler.defaultTargetRetention,
        dailyNewCardLimit: Int = 15,
        secondsPerReview: Double = 12.0,
        now: Date
    ) -> RetentionForecast {
        let clampedHorizon = max(1, horizonDays)
        let clampedRetention = clampTargetRetention(targetRetention)
        let clampedNewCap = max(0, dailyNewCardLimit)

        let activeItems = items
            .filter { $0.enrollmentStatus == .active }
            .sorted { $0.id < $1.id }

        guard !activeItems.isEmpty else {
            return RetentionForecast(
                horizonDays: clampedHorizon,
                dailyDueCounts: [Int](repeating: 0, count: clampedHorizon),
                dailyAggregateRetrievability: [Double](repeating: 0.0, count: clampedHorizon),
                averageRetrievabilityNow: 0.0,
                estimatedDailyReviewMinutes: 0.0
            )
        }

        let reviewedNow = activeItems.filter { $0.fsrs.state != .new && $0.fsrs.stability > 0.0 }
        let avgRNow: Double
        if reviewedNow.isEmpty {
            avgRNow = 0.0
        } else {
            let sumR = reviewedNow.reduce(0.0) { $0 + retrievability(for: $1.fsrs, at: now) }
            avgRNow = sumR / Double(reviewedNow.count)
        }

        var simulatedStates = activeItems.map(\.fsrs)
        var dailyCounts = [Int](repeating: 0, count: clampedHorizon)
        var dailyRetrievability = [Double](repeating: 0.0, count: clampedHorizon)

        for dayOffset in 0..<clampedHorizon {
            let dayStart = now.addingTimeInterval(Double(dayOffset) * 86_400.0)
            let dayEnd = now.addingTimeInterval(Double(dayOffset + 1) * 86_400.0)

            // Snapshot aggregate retrievability at the start of this day for reviewed cards
            var sumR = 0.0
            var reviewedCount = 0
            for state in simulatedStates where state.state != .new && state.stability > 0.0 {
                sumR += retrievability(for: state, at: dayStart)
                reviewedCount += 1
            }
            dailyRetrievability[dayOffset] = reviewedCount > 0 ? (sumR / Double(reviewedCount)) : 0.0

            // Count & simulate due reviews and capped new cards for this day
            var newIntroducedToday = 0
            var dueCountToday = 0

            for idx in simulatedStates.indices {
                let state = simulatedStates[idx]
                if state.state == .new {
                    if newIntroducedToday < clampedNewCap {
                        newIntroducedToday += 1
                        dueCountToday += 1
                        let outcome = review(
                            state: state,
                            rating: .good,
                            now: dayStart,
                            targetRetention: clampedRetention
                        )
                        simulatedStates[idx] = outcome.nextState
                    }
                } else if state.dueAt < dayEnd {
                    dueCountToday += 1
                    let reviewMoment = max(dayStart, state.dueAt)
                    let outcome = review(
                        state: state,
                        rating: .good,
                        now: reviewMoment,
                        targetRetention: clampedRetention
                    )
                    simulatedStates[idx] = outcome.nextState
                }
            }

            dailyCounts[dayOffset] = dueCountToday
        }

        let totalReviews = dailyCounts.reduce(0, +)
        let averageDailyReviews = Double(totalReviews) / Double(clampedHorizon)
        let estimatedMinutes = (averageDailyReviews * max(1.0, secondsPerReview)) / 60.0

        return RetentionForecast(
            horizonDays: clampedHorizon,
            dailyDueCounts: dailyCounts,
            dailyAggregateRetrievability: dailyRetrievability,
            averageRetrievabilityNow: avgRNow,
            estimatedDailyReviewMinutes: estimatedMinutes
        )
    }

    // MARK: Private Helpers

    private func clampDifficulty(_ difficulty: Double) -> Double {
        min(max(difficulty, 1.0), 10.0)
    }

    private func interpolateStability(from oldS: Double, to newS: Double, creditFraction: Double) -> Double {
        guard creditFraction < 1.0 else { return newS }
        let interpolated = oldS + (newS - oldS) * creditFraction
        return max(parameters.minimumStabilityDays, min(interpolated, parameters.maximumIntervalDays))
    }

    /// Applies conservative FSRS-6 same-day collapse for an overlapping `<4 h` cross-device review.
    /// Guarantees `0` stability double-counting while still honoring genuine lapses (`.again`).
    private func applySameSessionDeduplicatedOverlay(
        currentState: FSRSState,
        event: ReviewEvent,
        sessionAlreadyLapsed: inout Bool,
        targetRetention: Double,
        relearnDays: Double
    ) -> FSRSState {
        let currentS = max(parameters.minimumStabilityDays, currentState.stability)
        let currentD = currentState.difficulty > 0.0 ? clampDifficulty(currentState.difficulty) : initialDifficulty(for: .good)

        switch event.rating {
        case .again:
            // Genuine failure on the second device within the same session: apply same-day
            // downward stability correction without double-counting lapses in the same session.
            let sameDayS = min(currentS, sameDayStability(stability: currentS, rating: .again))
            let nextD = nextDifficulty(current: currentD, rating: .again)
            let rawInterval = intervalDays(stability: sameDayS, targetRetention: targetRetention)
            let scheduledDays = min(rawInterval, relearnDays)
            let lapseIncrement = sessionAlreadyLapsed ? 0 : 1
            sessionAlreadyLapsed = true
            return FSRSState(
                state: .relearning,
                difficulty: nextD,
                stability: sameDayS,
                dueAt: event.reviewedAt.addingTimeInterval(scheduledDays * 86_400.0),
                lastReviewAt: max(currentState.lastReviewAt ?? event.reviewedAt, event.reviewedAt),
                reps: currentState.reps,
                lapses: currentState.lapses + lapseIncrement,
                elapsedDays: currentState.elapsedDays,
                scheduledDays: scheduledDays
            )

        case .hard:
            // Conservative same-day hesitation adjustment capped strictly <= current stability.
            let sameDayS = min(currentS, sameDayStability(stability: currentS, rating: .hard))
            let nextD = max(currentD, nextDifficulty(current: currentD, rating: .hard))
            let scheduledDays = intervalDays(stability: sameDayS, targetRetention: targetRetention)
            let anchorTime = currentState.lastReviewAt ?? event.reviewedAt
            return FSRSState(
                state: currentState.state,
                difficulty: nextD,
                stability: sameDayS,
                dueAt: min(currentState.dueAt, anchorTime.addingTimeInterval(scheduledDays * 86_400.0)),
                lastReviewAt: max(anchorTime, event.reviewedAt),
                reps: currentState.reps,
                lapses: currentState.lapses,
                elapsedDays: currentState.elapsedDays,
                scheduledDays: min(currentState.scheduledDays, scheduledDays)
            )

        case .good, .easy:
            // Redundant recall within <4 h from another offline device: collapse cleanly
            // via same-day cap so stability is NEVER multiplied twice and due dates stay identical.
            let collapsedS = min(currentS, sameDayStability(stability: currentS, rating: event.rating))
            return FSRSState(
                state: currentState.state,
                difficulty: currentD,
                stability: collapsedS,
                dueAt: currentState.dueAt,
                lastReviewAt: currentState.lastReviewAt,
                reps: currentState.reps,
                lapses: currentState.lapses,
                elapsedDays: currentState.elapsedDays,
                scheduledDays: currentState.scheduledDays
            )
        }
    }
}
