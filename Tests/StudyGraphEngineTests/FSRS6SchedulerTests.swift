import CoreModels
import Foundation
import StudyGraphEngine
import Testing

@Suite("FSRS-6 DSR Scheduler & Multi-Device ULID Replay")
struct FSRS6SchedulerTests {
    private let baseDate = Date(timeIntervalSince1970: 1_750_000_000)

    @Test("Default FSRS-6 parameters yield monotonic initial S and inverse initial D")
    func initialStabilityAndDifficulty() {
        let scheduler = FSRS6Scheduler()
        #expect(scheduler.parameters.weights.count == 21)

        let sAgain = scheduler.initialStability(for: .again)
        let sHard = scheduler.initialStability(for: .hard)
        let sGood = scheduler.initialStability(for: .good)
        let sEasy = scheduler.initialStability(for: .easy)

        #expect(sAgain < sHard)
        #expect(sHard < sGood)
        #expect(sGood < sEasy)

        let dAgain = scheduler.initialDifficulty(for: .again)
        let dHard = scheduler.initialDifficulty(for: .hard)
        let dGood = scheduler.initialDifficulty(for: .good)
        let dEasy = scheduler.initialDifficulty(for: .easy)

        #expect(dAgain > dHard)
        #expect(dHard > dGood)
        #expect(dGood > dEasy)
        for d in [dAgain, dHard, dGood, dEasy] {
            #expect(d >= 1.0 && d <= 10.0)
        }
    }

    @Test("Power-law forgetting curve satisfies R(0,S)=1, R(S,S)=0.90, and decays monotonically")
    func forgettingCurveInvariants() {
        let scheduler = FSRS6Scheduler()
        let stability = 12.5

        let r0 = scheduler.retrievability(elapsedDays: 0.0, stability: stability)
        let rHalf = scheduler.retrievability(elapsedDays: stability * 0.5, stability: stability)
        let rAtS = scheduler.retrievability(elapsedDays: stability, stability: stability)
        let rDouble = scheduler.retrievability(elapsedDays: stability * 2.0, stability: stability)

        #expect(abs(r0 - 1.0) < 1e-9)
        #expect(abs(rAtS - 0.90) < 1e-6)
        #expect(r0 > rHalf)
        #expect(rHalf > rAtS)
        #expect(rAtS > rDouble)
        #expect(rDouble > 0.0)
    }

    @Test("Target retention interval calculation scales accurately across 0.80...0.95")
    func targetRetentionIntervals() {
        let scheduler = FSRS6Scheduler()
        let stability = 15.0

        let i80 = scheduler.intervalDays(stability: stability, targetRetention: 0.80)
        let i90 = scheduler.intervalDays(stability: stability, targetRetention: 0.90)
        let i95 = scheduler.intervalDays(stability: stability, targetRetention: 0.95)

        // At 0.90 target retention, interval equals stability S
        #expect(abs(i90 - stability) < 1e-6)
        // Higher retention requires shorter intervals; lower retention permits longer intervals
        #expect(i95 < i90)
        #expect(i90 < i80)

        // Out-of-range retentions clamp into 0.80...0.95
        #expect(abs(scheduler.intervalDays(stability: stability, targetRetention: 0.50) - i80) < 1e-9)
        #expect(abs(scheduler.intervalDays(stability: stability, targetRetention: 0.99) - i95) < 1e-9)

        // Round-trip verification: R(interval(S, r), S) == r
        for target in [0.80, 0.85, 0.90, 0.95] {
            let interval = scheduler.intervalDays(stability: stability, targetRetention: target)
            let predictedR = scheduler.retrievability(elapsedDays: interval, stability: stability)
            #expect(abs(predictedR - target) < 1e-6)
        }
    }

    @Test("Recall grows stability monotonically by rating while lapse drops stability and enters relearning")
    func recallVsLapseAndPreviews() {
        let scheduler = FSRS6Scheduler()

        // First review: Good -> enters .review
        let first = scheduler.review(state: FSRSState(dueAt: baseDate), rating: .good, now: baseDate)
        #expect(first.nextState.state == .review)
        #expect(first.nextState.reps == 1)
        #expect(first.nextState.lapses == 0)

        // Review 3 days later
        let reviewDate = baseDate.addingTimeInterval(3.0 * 86_400.0)
        let previews = scheduler.previewIntervals(state: first.nextState, now: reviewDate)
        #expect(previews.count == 4)

        let again = previews[0]
        let hard = previews[1]
        let good = previews[2]
        let easy = previews[3]

        #expect(again.rating == .again)
        #expect(hard.rating == .hard)
        #expect(good.rating == .good)
        #expect(easy.rating == .easy)

        #expect(again.scheduledDays < hard.scheduledDays)
        #expect(hard.scheduledDays < good.scheduledDays)
        #expect(good.scheduledDays < easy.scheduledDays)

        // Recall grows stability above prior stability
        #expect(hard.projectedStability > first.nextState.stability)
        #expect(good.projectedStability > hard.projectedStability)
        #expect(easy.projectedStability > good.projectedStability)

        // Lapse drops stability, increments lapses, increases difficulty, sets .relearning
        let lapse = scheduler.review(state: first.nextState, rating: .again, now: reviewDate)
        #expect(lapse.nextState.state == .relearning)
        #expect(lapse.nextState.stability < first.nextState.stability)
        #expect(lapse.nextState.difficulty > first.nextState.difficulty)
        #expect(lapse.nextState.lapses == 1)
    }

    @Test("Same-day review uses FSRS-6 short-term stability update without runaway multiplication")
    func sameDayReviewUpdate() {
        let scheduler = FSRS6Scheduler()
        let day0 = baseDate
        let s1 = scheduler.review(state: FSRSState(dueAt: day0), rating: .good, now: day0).nextState
        let day5 = day0.addingTimeInterval(5.0 * 86_400.0)
        let s2 = scheduler.review(state: s1, rating: .good, now: day5).nextState
        #expect(s2.stability > 5.0)

        // Review again just 2 hours later on the same day
        let twoHoursLater = day5.addingTimeInterval(2.0 * 3600.0)
        let sameDayGood = scheduler.review(state: s2, rating: .good, now: twoHoursLater).nextState
        // FSRS-6 same-day Good should not shrink stability and should not double-multiply it
        #expect(sameDayGood.stability >= s2.stability)
        #expect(sameDayGood.stability < s2.stability * 1.15)
        #expect(sameDayGood.state == .review)

        // Same-day Again should decrease stability
        let sameDayAgain = scheduler.review(state: s2, rating: .again, now: twoHoursLater).nextState
        #expect(sameDayAgain.stability < s2.stability)
        #expect(sameDayAgain.state == .relearning)
    }

    @Test("Multi-device ULID replay is permutation-invariant and deduplicates <4 h overlapping cross-device reviews")
    func multiDeviceReplayAndFourHourDedupeGuard() {
        let engine = StudyEngine()
        let notebookID = ULID.generate(at: baseDate)
        let item = StudyItem(
            id: ULID.generate(at: baseDate),
            notebookID: notebookID,
            enrollmentStatus: .active,
            promptMarkdown: "What guarantees actor isolation in Swift 6?",
            answerMarkdown: "Compile-time Sendable checking and serialized actor executor access.",
            fsrs: FSRSState(state: .new, dueAt: baseDate),
            createdAt: baseDate,
            updatedAt: baseDate
        )

        // Day 0: Mac reviews Good
        let t0 = baseDate
        let e0 = ReviewEvent(
            id: ULID.generate(at: t0),
            studyItemID: item.id,
            notebookID: notebookID,
            reviewedAt: t0,
            deviceID: "mac-studio",
            reviewOrigin: .macDailyQueue,
            rating: .good
        )

        // Day 3: Mac reviews Good at 10:00
        let t1 = t0.addingTimeInterval(3.0 * 86_400.0)
        let e1Mac = ReviewEvent(
            id: ULID.generate(at: t1),
            studyItemID: item.id,
            notebookID: notebookID,
            reviewedAt: t1,
            deviceID: "mac-studio",
            reviewOrigin: .macDailyQueue,
            rating: .good
        )

        // Day 3 + 90 min (<4 h): Offline iPhone PWA also reviewed the same card Good!
        let t2 = t1.addingTimeInterval(90.0 * 60.0)
        let e2PhoneOverlap = ReviewEvent(
            id: ULID.generate(at: t2),
            studyItemID: item.id,
            notebookID: notebookID,
            reviewedAt: t2,
            deviceID: "iphone-pwa",
            reviewOrigin: .pwaOfflineSync,
            rating: .good
        )

        // Day 15 (>4 h later): iPhone reviews Good
        let t3 = t1.addingTimeInterval(12.0 * 86_400.0)
        let e3PhoneLater = ReviewEvent(
            id: ULID.generate(at: t3),
            studyItemID: item.id,
            notebookID: notebookID,
            reviewedAt: t3,
            deviceID: "iphone-pwa",
            reviewOrigin: .pwaOfflineSync,
            rating: .good
        )

        // Reference replay WITHOUT the overlapping duplicate event
        let (baselineItem, baselineDeduped) = engine.replayReviewEvents(
            initialItem: item,
            events: [e0, e1Mac, e3PhoneLater],
            targetRetention: 0.90
        )
        #expect(baselineDeduped.isEmpty)

        // Replay WITH overlapping <4 h cross-device event in shuffled order + duplicate ULID copy
        let shuffledWithDupID = [e3PhoneLater, e2PhoneOverlap, e0, e1Mac, e2PhoneOverlap]
        let (replayedA, dedupedA) = engine.replayReviewEvents(
            initialItem: item,
            events: shuffledWithDupID,
            targetRetention: 0.90
        )

        // Reverse order must produce byte-identical FSRS state
        let (replayedB, dedupedB) = engine.replayReviewEvents(
            initialItem: item,
            events: shuffledWithDupID.reversed(),
            targetRetention: 0.90
        )

        #expect(dedupedA == Set([e2PhoneOverlap.id]))
        #expect(dedupedB == dedupedA)
        #expect(abs(replayedA.fsrs.stability - replayedB.fsrs.stability) < 1e-12)
        #expect(replayedA.fsrs.dueAt == replayedB.fsrs.dueAt)
        #expect(replayedA.fsrs.reps == replayedB.fsrs.reps)

        // Zero stability double-counting compared to single-session baseline!
        #expect(abs(replayedA.fsrs.stability - baselineItem.fsrs.stability) < 1e-9)
        #expect(replayedA.fsrs.dueAt == baselineItem.fsrs.dueAt)
        #expect(replayedA.fsrs.reps == 3)
    }

    @Test("Same-device <4 h relearning is NOT deduplicated, while cross-device >=4 h is NOT deduplicated")
    func sameDeviceVsFourHourBoundary() {
        let scheduler = FSRS6Scheduler()
        let itemID = ULID.generate(at: baseDate)
        let nbID = ULID.generate(at: baseDate)

        // Same device: Again at t0, then Good 15 min later -> legitimate relearning step
        let eAgain = ReviewEvent(
            id: ULID.generate(at: baseDate),
            studyItemID: itemID,
            notebookID: nbID,
            reviewedAt: baseDate,
            deviceID: "mac-1",
            rating: .again
        )
        let eRelearn = ReviewEvent(
            id: ULID.generate(at: baseDate.addingTimeInterval(900)),
            studyItemID: itemID,
            notebookID: nbID,
            reviewedAt: baseDate.addingTimeInterval(900),
            deviceID: "mac-1",
            rating: .good
        )
        let sameDevResult = scheduler.replay(events: [eAgain, eRelearn])
        #expect(sameDevResult.deduplicatedEventIDs.isEmpty)
        #expect(sameDevResult.finalState.reps == 2)
        #expect(sameDevResult.finalState.state == .review)

        // Cross-device exactly 4 hours + 1 second apart -> outside `<4 h` guard
        let eCrossAfterWindow = ReviewEvent(
            id: ULID.generate(at: baseDate.addingTimeInterval(4.0 * 3600.0 + 1.0)),
            studyItemID: itemID,
            notebookID: nbID,
            reviewedAt: baseDate.addingTimeInterval(4.0 * 3600.0 + 1.0),
            deviceID: "iphone-2",
            rating: .good
        )
        let boundaryResult = scheduler.replay(events: [eAgain, eCrossAfterWindow])
        #expect(boundaryResult.deduplicatedEventIDs.isEmpty)
        #expect(boundaryResult.finalState.reps == 2)
    }

    @Test("Overlapping <4 h cross-device Again rating applies conservative downward adjustment without double-lapsing")
    func crossDeviceOverlapLapseHonored() {
        let scheduler = FSRS6Scheduler()
        let itemID = ULID.generate(at: baseDate)
        let nbID = ULID.generate(at: baseDate)

        let e0 = ReviewEvent(id: ULID.generate(at: baseDate), studyItemID: itemID, notebookID: nbID, reviewedAt: baseDate, deviceID: "mac", rating: .good)
        let tDay4 = baseDate.addingTimeInterval(4.0 * 86_400.0)
        let e1 = ReviewEvent(id: ULID.generate(at: tDay4), studyItemID: itemID, notebookID: nbID, reviewedAt: tDay4, deviceID: "mac", rating: .good)
        let e2OverlapAgain = ReviewEvent(
            id: ULID.generate(at: tDay4.addingTimeInterval(1800)),
            studyItemID: itemID,
            notebookID: nbID,
            reviewedAt: tDay4.addingTimeInterval(1800),
            deviceID: "iphone",
            rating: .again
        )

        let onlyGood = scheduler.replay(events: [e0, e1])
        let withOverlapAgain = scheduler.replay(events: [e0, e1, e2OverlapAgain])

        #expect(withOverlapAgain.deduplicatedEventIDs == Set([e2OverlapAgain.id]))
        #expect(withOverlapAgain.finalState.stability < onlyGood.finalState.stability)
        #expect(withOverlapAgain.finalState.state == .relearning)
        #expect(withOverlapAgain.finalState.lapses == 1)
    }

    @Test("7-day and 30-day workload and aggregate retrievability forecast respects daily new cap and retention")
    func workloadAndRetrievabilityForecast() {
        let scheduler = FSRS6Scheduler()
        let nbID = ULID.generate(at: baseDate)

        // 10 due review items + 25 new items + 5 staged candidates (must be ignored)
        var items: [StudyItem] = []
        for i in 0..<10 {
            let reviewedAt = baseDate.addingTimeInterval(-Double(i + 2) * 86_400.0)
            items.append(
                StudyItem(
                    id: ULID.generate(at: baseDate.addingTimeInterval(Double(i))),
                    notebookID: nbID,
                    enrollmentStatus: .active,
                    promptMarkdown: "Review card \(i)",
                    answerMarkdown: "Answer \(i)",
                    fsrs: FSRSState(
                        state: .review,
                        difficulty: 5.0,
                        stability: 4.0,
                        dueAt: baseDate.addingTimeInterval(Double(i % 3) * 86_400.0),
                        lastReviewAt: reviewedAt,
                        reps: 3
                    )
                )
            )
        }
        for i in 0..<25 {
            items.append(
                StudyItem(
                    id: ULID.generate(at: baseDate.addingTimeInterval(Double(100 + i))),
                    notebookID: nbID,
                    enrollmentStatus: .active,
                    promptMarkdown: "New card \(i)",
                    answerMarkdown: "New answer \(i)",
                    fsrs: FSRSState(state: .new, dueAt: baseDate)
                )
            )
        }
        for i in 0..<5 {
            items.append(
                StudyItem(
                    id: ULID.generate(at: baseDate.addingTimeInterval(Double(200 + i))),
                    notebookID: nbID,
                    enrollmentStatus: .stagedCandidate,
                    promptMarkdown: "Staged \(i)",
                    answerMarkdown: "Staged answer \(i)"
                )
            )
        }

        let f7 = scheduler.forecast(items: items, horizonDays: 7, targetRetention: 0.90, dailyNewCardLimit: 5, now: baseDate)
        let f30 = scheduler.forecast(items: items, horizonDays: 30, targetRetention: 0.90, dailyNewCardLimit: 5, now: baseDate)
        let f30HighRetention = scheduler.forecast(items: items, horizonDays: 30, targetRetention: 0.95, dailyNewCardLimit: 5, now: baseDate)

        #expect(f7.dailyDueCounts.count == 7)
        #expect(f30.dailyDueCounts.count == 30)
        #expect(f30.dailyAggregateRetrievability.count == 30)
        #expect(f7.dailyDueCounts == Array(f30.dailyDueCounts.prefix(7)))
        #expect(f30.averageRetrievabilityNow > 0.0 && f30.averageRetrievabilityNow <= 1.0)
        #expect(f30.estimatedDailyReviewMinutes > 0.0)

        // Higher target retention (0.95 vs 0.90) generates strictly greater 30-day review workload
        let total90 = f30.dailyDueCounts.reduce(0, +)
        let total95 = f30HighRetention.dailyDueCounts.reduce(0, +)
        #expect(total95 > total90)
    }
}
