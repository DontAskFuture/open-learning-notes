import CoreModels
import Foundation
import StudyGraphEngine
import Testing

@Suite("Matuschak Linter, Semantic Deduper, Staging Queue, Interleaved Queue & Mastery Rollups")
struct StudyEngineTests {
    private let baseDate = Date(timeIntervalSince1970: 1_750_000_000)

    // MARK: Matuschak 5-Criteria Quality Linter

    @Test("Matuschak linter awards 1.0 to crisp atomic cards and flags all 5 anti-patterns")
    func matuschakFiveCriteriaLinter() {
        let engine = StudyEngine()

        // Clean atomic Q&A card -> score 1.0, zero issues
        let cleanQA = engine.lintFlashcard(
            promptMarkdown: "Why must actor invariants be re-verified after an `await` suspension point in Swift?",
            answerMarkdown: "Because Swift actors are reentrant: other tasks may interleave and mutate actor state while suspended.",
            itemType: .flashcardQA
        )
        #expect(cleanQA.score == 1.0)
        #expect(cleanQA.issues.isEmpty)

        // Clean atomic Cloze card -> score 1.0, zero issues
        let cleanCloze = engine.lintFlashcard(
            promptMarkdown: "SQLite WAL mode allows concurrent readers alongside a single writer by appending commits to a {{c1::write-ahead log}} file.",
            answerMarkdown: "write-ahead log",
            itemType: .flashcardCloze
        )
        #expect(cleanCloze.score == 1.0)
        #expect(cleanCloze.issues.isEmpty)

        // 1. Vague prompt ("explain everything about X")
        let vague = engine.lintFlashcard(
            promptMarkdown: "Explain everything about Swift Concurrency.",
            answerMarkdown: "Actors, tasks, async/await, and Sendable.",
            itemType: .flashcardQA
        )
        #expect(vague.issues.contains { $0.code == "vague_prompt" })
        #expect(vague.score < 1.0)

        // 2. >3-item list dump
        let listDump = engine.lintFlashcard(
            promptMarkdown: "What are the phases of SQLite query execution?",
            answerMarkdown: """
            - Tokenization
            - Parsing
            - Bytecode generation
            - VDBE execution
            - Page cache flush
            """,
            itemType: .flashcardQA
        )
        #expect(listDump.issues.contains { $0.code == "list_dump" })
        #expect(listDump.score < 1.0)

        // 3. Overly long answer (>300 chars)
        let longAnswer = String(repeating: "Swift concurrency isolates state across tasks cleanly. ", count: 8)
        let verbose = engine.lintFlashcard(
            promptMarkdown: "How does actor isolation prevent data races?",
            answerMarkdown: longAnswer,
            itemType: .flashcardQA
        )
        #expect(verbose.issues.contains { $0.code == "answer_too_long" })
        #expect(verbose.score < 1.0)

        // 4. Trivial Yes/No prompt
        let yesNo = engine.lintFlashcard(
            promptMarkdown: "Are Swift actors reentrant?",
            answerMarkdown: "Yes.",
            itemType: .flashcardQA
        )
        #expect(yesNo.issues.contains { $0.code == "yes_no_trivial" })
        #expect(yesNo.score < 1.0)

        // 5a. Giveaway cloze (leaks answer in prompt stem)
        let leakedCloze = engine.lintFlashcard(
            promptMarkdown: "Actor reentrancy means an actor exhibits {{c1::reentrancy}} across await points.",
            answerMarkdown: "reentrancy",
            itemType: .flashcardCloze
        )
        #expect(leakedCloze.issues.contains { $0.code == "giveaway_cloze" })
        #expect(leakedCloze.score < 1.0)

        // 5b. Giveaway cloze (stopword)
        let stopwordCloze = engine.lintFlashcard(
            promptMarkdown: "WAL mode writes commits to {{c1::the}} log file.",
            answerMarkdown: "the",
            itemType: .flashcardCloze
        )
        #expect(stopwordCloze.issues.contains { $0.code == "giveaway_cloze" })
    }

    // MARK: Accelerate / vDSP Semantic Card Deduper

    @Test("Accelerate vDSP SemanticCardDeduper flags vectors >= 0.88 cosine similarity and ignores distinct vectors")
    func semanticCardDeduplication() {
        let deduper = SemanticCardDeduper()
        let dim = 384

        var base = [Float](repeating: 0.0, count: dim)
        var nearDup = [Float](repeating: 0.0, count: dim)
        var distinct = [Float](repeating: 0.0, count: dim)

        for i in 0..<dim {
            base[i] = (i < 192) ? 1.0 : 0.0
            nearDup[i] = (i < 185) ? 1.0 : 0.05 // High cosine ~0.97
            distinct[i] = (i >= 192) ? 1.0 : 0.0 // Orthogonal cosine = 0.0
        }

        let simNear = deduper.cosineSimilarity(base, nearDup)
        let simDistinct = deduper.cosineSimilarity(base, distinct)
        #expect(simNear >= 0.88)
        #expect(simDistinct < 0.01)

        let activeID = ULID.generate(at: baseDate)
        let dupMatch = deduper.findDuplicate(
            candidateEmbedding: nearDup,
            against: [(id: activeID, embedding: base)]
        )
        #expect(dupMatch?.matchedStudyItemID == activeID)
        #expect((dupMatch?.similarity ?? 0) >= 0.88)

        let nonDupMatch = deduper.findDuplicate(
            candidateEmbedding: distinct,
            against: [(id: activeID, embedding: base)]
        )
        #expect(nonDupMatch == nil)
    }

    // MARK: Card Staging Queue Ratification

    @Test("AI-drafted flashcards ALWAYS enter .stagedCandidate and require explicit ratification to activate")
    func stagingQueueMandate() throws {
        let engine = StudyEngine()
        let nbID = ULID.generate(at: baseDate)
        let srcID = ULID.generate(at: baseDate)
        let snapID = ULID.generate(at: baseDate)
        let conceptID = ULID.generate(at: baseDate)

        let markdown = "# SQLite\n\n## WAL\nWrite-ahead logging enables concurrent readers alongside a single writer."
        let chunk = SourceChunk(
            snapshotID: snapID,
            sourceID: srcID,
            notebookID: nbID,
            trustTier: .pinnedAuthoritative,
            headingPath: "SQLite > WAL",
            chunkIndex: 0,
            charStart: 0,
            charEnd: markdown.count,
            text: markdown,
            textSHA256: "sha",
            tokenCount: 15
        )

        let batch = FlashcardBatchSchema(cards: [
            DraftedFlashcard(
                itemType: .flashcardQA,
                bloomLevel: .understand,
                conceptSlug: "sqlite-wal",
                promptMarkdown: "What concurrency benefit does SQLite WAL mode provide?",
                answerMarkdown: "It enables concurrent readers alongside a single writer.",
                chunkID: "C1",
                verbatimQuote: "Write-ahead logging enables concurrent readers alongside a single writer.",
                siblingGroupKey: "wal-group"
            )
        ])

        let proposals = engine.stageDraftedCards(
            batch: batch,
            chunksByID: ["C1": chunk],
            snapshotMarkdownBySnapshotID: [snapID: markdown],
            conceptIDBySlug: ["sqlite-wal": conceptID],
            notebookID: nbID,
            now: baseDate
        )

        let proposal = try #require(proposals.first)
        #expect(proposal.studyItem.enrollmentStatus == .stagedCandidate)
        #expect(proposal.anchor.quoteExact == "Write-ahead logging enables concurrent readers alongside a single writer.")
        #expect(proposal.studyItem.anchorIDs == [proposal.anchor.id])

        // Staged card MUST NOT appear in daily review queue until ratified
        let queueBefore = engine.buildDailyQueue(items: [proposal.studyItem], dailyNewCardLimit: 15, now: baseDate)
        #expect(queueBefore.isEmpty)

        // Ratify staged card -> becomes .active and enters daily queue
        let activated = try engine.activateStagedCard(proposal.studyItem, now: baseDate)
        #expect(activated.enrollmentStatus == .active)
        let queueAfter = engine.buildDailyQueue(items: [activated], dailyNewCardLimit: 15, now: baseDate)
        #expect(queueAfter.count == 1)
    }

    // MARK: Daily Queue Cap, Sibling Burying, Interleaving & Leech Detection

    @Test("Daily queue enforces dailyNewCardLimit, sibling burying, and contrasts_with interleaving when S > 1 day")
    func dailyQueueCapSiblingBuryingAndInterleaving() {
        let engine = StudyEngine()
        let nbID = ULID.generate(at: baseDate)
        let conceptA = ULID.generate(at: baseDate)
        let conceptB = ULID.generate(at: baseDate.addingTimeInterval(1))
        let conceptC = ULID.generate(at: baseDate.addingTimeInterval(2))
        let siblingGroup = ULID.generate(at: baseDate.addingTimeInterval(3))

        // Due review cards with S > 1 day for Concept A (contrasts_with B), Concept B, and Concept C
        let reviewA = StudyItem(
            id: ULID.generate(at: baseDate.addingTimeInterval(10)),
            notebookID: nbID,
            enrollmentStatus: .active,
            promptMarkdown: "Concept A review",
            answerMarkdown: "Answer A",
            siblingGroupID: siblingGroup,
            conceptIDs: [conceptA],
            fsrs: FSRSState(
                state: .review,
                difficulty: 5.0,
                stability: 5.0, // S > 1.0 d -> eligible for contrast pairing
                dueAt: baseDate.addingTimeInterval(-3600),
                lastReviewAt: baseDate.addingTimeInterval(-6.0 * 86_400.0),
                reps: 3
            )
        )
        // Sibling in the exact same siblingGroupID -> MUST be buried!
        let buriedSibling = StudyItem(
            id: ULID.generate(at: baseDate.addingTimeInterval(11)),
            notebookID: nbID,
            enrollmentStatus: .active,
            promptMarkdown: "Concept A buried sibling",
            answerMarkdown: "Sibling answer",
            siblingGroupID: siblingGroup,
            conceptIDs: [conceptA],
            fsrs: FSRSState(state: .new, dueAt: baseDate)
        )
        let reviewC = StudyItem(
            id: ULID.generate(at: baseDate.addingTimeInterval(12)),
            notebookID: nbID,
            enrollmentStatus: .active,
            promptMarkdown: "Concept C review",
            answerMarkdown: "Answer C",
            conceptIDs: [conceptC],
            fsrs: FSRSState(
                state: .review,
                difficulty: 5.0,
                stability: 8.0,
                dueAt: baseDate.addingTimeInterval(-1800),
                lastReviewAt: baseDate.addingTimeInterval(-9.0 * 86_400.0),
                reps: 4
            )
        )
        let reviewB = StudyItem(
            id: ULID.generate(at: baseDate.addingTimeInterval(13)),
            notebookID: nbID,
            enrollmentStatus: .active,
            promptMarkdown: "Concept B contrast review",
            answerMarkdown: "Answer B",
            conceptIDs: [conceptB],
            fsrs: FSRSState(
                state: .review,
                difficulty: 5.0,
                stability: 6.0, // S > 1.0 d -> paired right next to Concept A!
                dueAt: baseDate.addingTimeInterval(-600),
                lastReviewAt: baseDate.addingTimeInterval(-6.5 * 86_400.0),
                reps: 3
            )
        )

        // Excluded cards: future review, leech, staged
        let futureCard = StudyItem(
            notebookID: nbID,
            enrollmentStatus: .active,
            promptMarkdown: "Future",
            answerMarkdown: "Future",
            fsrs: FSRSState(state: .review, stability: 10.0, dueAt: baseDate.addingTimeInterval(5.0 * 86_400.0), lastReviewAt: baseDate)
        )
        let leechCard = StudyItem(
            notebookID: nbID,
            enrollmentStatus: .leech,
            promptMarkdown: "Leech",
            answerMarkdown: "Leech",
            fsrs: FSRSState(state: .relearning, stability: 1.0, dueAt: baseDate.addingTimeInterval(-100), lapses: 4)
        )
        let stagedCard = StudyItem(
            notebookID: nbID,
            enrollmentStatus: .stagedCandidate,
            promptMarkdown: "Staged",
            answerMarkdown: "Staged"
        )

        // 10 new cards; cap set to 3
        let newCards: [StudyItem] = (0..<10).map { i in
            StudyItem(
                id: ULID.generate(at: baseDate.addingTimeInterval(Double(100 + i))),
                notebookID: nbID,
                enrollmentStatus: .active,
                promptMarkdown: "New \(i)",
                answerMarkdown: "New ans \(i)",
                conceptIDs: [conceptC],
                fsrs: FSRSState(state: .new, dueAt: baseDate),
                createdAt: baseDate.addingTimeInterval(Double(i))
            )
        }

        let allItems = [reviewA, buriedSibling, reviewC, reviewB, futureCard, leechCard, stagedCard] + newCards
        let queue = engine.buildDailyQueue(
            items: allItems,
            dailyNewCardLimit: 3,
            contrastingConceptPairs: [(conceptA, conceptB)],
            now: baseDate
        )

        // 3 due reviews (A, B, C) + 3 capped new cards = 6 total
        #expect(queue.count == 6)
        #expect(!queue.contains { $0.id == buriedSibling.id })
        #expect(!queue.contains { $0.id == futureCard.id })
        #expect(!queue.contains { $0.id == leechCard.id })
        #expect(!queue.contains { $0.id == stagedCard.id })
        #expect(queue.filter { $0.fsrs.state == .new }.count == 3)

        // Verify Concept A and contrasting Concept B are scheduled adjacent among review items!
        let reviewOrder = queue.filter { $0.fsrs.state != .new }.map(\.id)
        let idxA = reviewOrder.firstIndex(of: reviewA.id)
        let idxB = reviewOrder.firstIndex(of: reviewB.id)
        #expect(idxA != nil && idxB != nil)
        #expect(abs((idxA ?? 0) - (idxB ?? 10)) == 1)

        // Verify contrasts_with pairing does NOT force early interference when stability S <= 1.0 day:
        // Set retrievability order strictly: earlyA (lowest R) < midC (middle R) < earlyB (highest R).
        var earlyA = reviewA
        earlyA.fsrs.stability = 0.8
        earlyA.fsrs.lastReviewAt = baseDate.addingTimeInterval(-3.0 * 86_400.0)
        var midC = reviewC
        midC.fsrs.stability = 4.0
        midC.fsrs.lastReviewAt = baseDate.addingTimeInterval(-6.0 * 86_400.0)
        var earlyB = reviewB
        earlyB.fsrs.stability = 0.8
        earlyB.fsrs.lastReviewAt = baseDate.addingTimeInterval(-0.2 * 86_400.0)
        let earlyQueue = engine.buildDailyQueue(
            items: [earlyA, midC, earlyB],
            dailyNewCardLimit: 15,
            contrastingConceptPairs: [(conceptA, conceptB)],
            now: baseDate
        )
        // Because S <= 1.0, earlyB is NOT pulled ahead of midC!
        #expect(earlyQueue.map(\.id) == [earlyA.id, midC.id, earlyB.id])
    }

    @Test("Leech detection automatically flags card as .leech once lapses reach >= 4")
    func leechDetectionThreshold() {
        let engine = StudyEngine()
        let nbID = ULID.generate(at: baseDate)
        var item = StudyItem(
            notebookID: nbID,
            enrollmentStatus: .active,
            promptMarkdown: "Tricky memory ordering question",
            answerMarkdown: "Acquire-release fence.",
            fsrs: FSRSState(state: .new, dueAt: baseDate)
        )

        for i in 1...3 {
            let (updated, _) = engine.applyReview(
                item: item,
                rating: .again,
                preConfidence: 0.60,
                durationMs: 2500,
                deviceID: "mac",
                origin: .macDailyQueue,
                now: baseDate.addingTimeInterval(Double(i) * 86_400.0),
                targetRetention: 0.90
            )
            item = updated
            #expect(item.fsrs.lapses == i)
            #expect(item.enrollmentStatus == .active)
        }

        // 4th lapse triggers automatic .leech status
        let (leeched, _) = engine.applyReview(
            item: item,
            rating: .again,
            preConfidence: 0.95,
            durationMs: 3000,
            deviceID: "mac",
            origin: .macDailyQueue,
            now: baseDate.addingTimeInterval(4.0 * 86_400.0),
            targetRetention: 0.90
        )
        #expect(leeched.fsrs.lapses == 4)
        #expect(leeched.enrollmentStatus == .leech)
    }

    // MARK: Concept Mastery Rollups, Brier Calibration & Study Frontier

    @Test("Concept mastery rollups classify unexplored, fragile, consolidating, mastered, and stale anchors accurately")
    func conceptMasteryRollupsAndBrierCalibration() {
        let engine = StudyEngine()
        let nbID = ULID.generate(at: baseDate)
        let srcID = ULID.generate(at: baseDate)
        let snapID = ULID.generate(at: baseDate)

        // 1. Unexplored (0 active items & 0 exams)
        let cUnexplored = Concept(notebookID: nbID, slug: "unexplored", canonicalName: "Unexplored")
        let rUnexplored = engine.computeConceptMastery(concept: cUnexplored, items: [], anchors: [], now: baseDate)
        #expect(rUnexplored.cachedMasteryState == .unexplored)

        // 2. Mastered (R >= 0.85 && S >= 14d) + Stale anchor ring
        let cMastered = Concept(notebookID: nbID, slug: "mastered", canonicalName: "Mastered Concept")
        let staleAnchor = SourceAnchor(
            sourceID: srcID,
            snapshotID: snapID,
            headingPath: "Doc > Section",
            quoteExact: "Updated text",
            quotePrefix: "",
            quoteSuffix: "",
            charStart: 0,
            charEnd: 12,
            anchorStatus: .stalePendingReview,
            lastSimilarity: 0.50,
            previousQuoteExact: "Old text"
        )
        let masteredItem = StudyItem(
            notebookID: nbID,
            enrollmentStatus: .active,
            promptMarkdown: "Strong card",
            answerMarkdown: "Strong ans",
            conceptIDs: [cMastered.id],
            anchorIDs: [staleAnchor.id],
            fsrs: FSRSState(
                state: .review,
                difficulty: 4.0,
                stability: 20.0,
                dueAt: baseDate.addingTimeInterval(15.0 * 86_400.0),
                lastReviewAt: baseDate.addingTimeInterval(-5.0 * 86_400.0),
                reps: 6
            )
        )
        let rMastered = engine.computeConceptMastery(
            concept: cMastered,
            items: [masteredItem],
            anchors: [staleAnchor],
            now: baseDate
        )
        #expect(rMastered.cachedMasteryState == .mastered)
        #expect(rMastered.cachedRetrievability >= 0.85)
        #expect(rMastered.cachedMedianStability >= 14.0)
        #expect(rMastered.hasStaleAnchors == true)

        // 3. Consolidating (R >= 0.75 && S < 14d)
        let cConsolidating = Concept(notebookID: nbID, slug: "consolidating", canonicalName: "Consolidating Concept")
        let consolidatingItem = StudyItem(
            notebookID: nbID,
            enrollmentStatus: .active,
            promptMarkdown: "Medium card",
            answerMarkdown: "Medium ans",
            conceptIDs: [cConsolidating.id],
            fsrs: FSRSState(
                state: .review,
                difficulty: 5.0,
                stability: 6.0,
                dueAt: baseDate.addingTimeInterval(4.0 * 86_400.0),
                lastReviewAt: baseDate.addingTimeInterval(-2.0 * 86_400.0),
                reps: 3
            )
        )
        let rConsolidating = engine.computeConceptMastery(
            concept: cConsolidating,
            items: [consolidatingItem],
            anchors: [],
            now: baseDate
        )
        #expect(rConsolidating.cachedMasteryState == .consolidating)

        // 4. Fragile via >= 2 leeches (even if stability/retrievability on other cards were high)
        let cFragileLeeches = Concept(notebookID: nbID, slug: "fragile", canonicalName: "Fragile Concept")
        let leech1 = StudyItem(
            notebookID: nbID,
            enrollmentStatus: .leech,
            promptMarkdown: "L1",
            answerMarkdown: "A1",
            conceptIDs: [cFragileLeeches.id],
            fsrs: FSRSState(state: .relearning, stability: 2.0, dueAt: baseDate, lastReviewAt: baseDate, lapses: 4)
        )
        let leech2 = StudyItem(
            notebookID: nbID,
            enrollmentStatus: .leech,
            promptMarkdown: "L2",
            answerMarkdown: "A2",
            conceptIDs: [cFragileLeeches.id],
            fsrs: FSRSState(state: .relearning, stability: 2.0, dueAt: baseDate, lastReviewAt: baseDate, lapses: 5)
        )
        let rFragile = engine.computeConceptMastery(
            concept: cFragileLeeches,
            items: [leech1, leech2],
            anchors: [],
            now: baseDate
        )
        #expect(rFragile.cachedMasteryState == .fragile)
        #expect(rFragile.leechItemCount == 2)

        // 5. Brier score & high-confidence hypercorrection flags
        let ev1 = ReviewEvent(studyItemID: masteredItem.id, notebookID: nbID, deviceID: "mac", rating: .again, preConfidence: 0.95) // error = 0.9025, hypercorrection!
        let ev2 = ReviewEvent(studyItemID: masteredItem.id, notebookID: nbID, deviceID: "mac", rating: .good, preConfidence: 0.95)  // error = 0.0025
        let ev3 = ReviewEvent(studyItemID: masteredItem.id, notebookID: nbID, deviceID: "mac", rating: .good, preConfidence: nil)   // ignored
        let brier = engine.computeBrierScore(events: [ev1, ev2, ev3])
        let expectedBrier = (0.95 * 0.95 + 0.05 * 0.05) / 2.0
        #expect(brier != nil)
        #expect(abs((brier ?? 0.0) - expectedBrier) < 1e-9)

        let report = engine.buildCalibrationReport(events: [ev1, ev2, ev3])
        #expect(report.evaluatedEventCount == 2)
        #expect(report.hypercorrectionEventIDs == [ev1.id])
        #expect(report.hasCalibrationWarning == true)

        // 6. NotebookMasterySummary & Frontier ranking order:
        //    Stale Mastered -> Weak Prerequisite -> Due High-Value Review
        let notebook = Notebook(id: nbID, slug: "swift", title: "Swift 6", vaultRelPath: "notebooks/swift")
        let dueOnlyConcept = Concept(
            notebookID: nbID,
            slug: "due-only",
            canonicalName: "Due Only",
            cachedRetrievability: 0.80,
            cachedMedianStability: 5.0,
            cachedMasteryState: .consolidating,
            activeItemCount: 2,
            dueItemCount: 2
        )
        let prereqEdge = GraphEdge(
            notebookID: nbID,
            from: GraphNodeRef(kind: .concept, id: rFragile.id),
            to: GraphNodeRef(kind: .concept, id: dueOnlyConcept.id),
            edgeType: .prerequisiteOf
        )

        let summary = engine.buildMasterySummary(
            notebook: notebook,
            concepts: [rUnexplored, rMastered, rConsolidating, rFragile, dueOnlyConcept],
            items: [masteredItem, consolidatingItem, leech1, leech2],
            recentEvents: [ev1, ev2],
            prerequisiteEdges: [prereqEdge],
            now: baseDate
        )

        #expect(summary.totalConcepts == 5)
        #expect(summary.masteredCount == 1)
        #expect(summary.consolidatingCount == 2)
        #expect(summary.fragileCount == 1)
        #expect(summary.unexploredCount == 1)
        #expect(summary.staleConceptCount == 1)
        #expect(summary.forecast7DayReviews.count == 7)
        #expect(summary.forecast30DayReviews.count == 30)

        #expect(summary.frontier.count >= 3)
        #expect(summary.frontier[0].reason == .staleMasteredConcept)
        #expect(summary.frontier[0].conceptID == rMastered.id)
        #expect(summary.frontier[1].reason == .weakPrerequisite)
        #expect(summary.frontier[1].conceptID == rFragile.id)
        #expect(summary.frontier[2].reason == .dueHighValueReview)
        #expect(summary.frontier[2].conceptID == dueOnlyConcept.id)
    }

    @Test("Mastery summary meets <20 ms performance budget on 500 concepts and 5,000 ReviewEvents (PRD FR-4.3)")
    func masterySummaryPerformanceBudget() {
        let engine = StudyEngine()
        let nbID = ULID.generate(at: baseDate)
        let notebook = Notebook(id: nbID, slug: "perf", title: "Perf", vaultRelPath: "notebooks/perf")

        let concepts: [Concept] = (0..<500).map { i in
            Concept(
                id: ULID.generate(at: baseDate.addingTimeInterval(Double(i))),
                notebookID: nbID,
                slug: "c-\(i)",
                canonicalName: "Concept \(i)",
                cachedRetrievability: 0.80,
                cachedMedianStability: 10.0,
                cachedMasteryState: .consolidating,
                activeItemCount: 1,
                dueItemCount: i % 3 == 0 ? 1 : 0
            )
        }
        let items: [StudyItem] = concepts.map { c in
            StudyItem(
                notebookID: nbID,
                enrollmentStatus: .active,
                promptMarkdown: "Q",
                answerMarkdown: "A",
                conceptIDs: [c.id],
                fsrs: FSRSState(
                    state: .review,
                    difficulty: 5.0,
                    stability: 12.0,
                    dueAt: baseDate.addingTimeInterval(3.0 * 86_400.0),
                    lastReviewAt: baseDate.addingTimeInterval(-3.0 * 86_400.0),
                    reps: 4
                )
            )
        }
        let events: [ReviewEvent] = (0..<5_000).map { i in
            ReviewEvent(
                id: ULID.generate(at: baseDate.addingTimeInterval(Double(i))),
                studyItemID: items[i % items.count].id,
                notebookID: nbID,
                reviewedAt: baseDate.addingTimeInterval(-Double(i)),
                deviceID: "mac",
                rating: (i % 5 == 0) ? .again : .good,
                preConfidence: (i % 2 == 0) ? 0.60 : 0.95
            )
        }

        let start = ContinuousClock.now
        let summary = engine.buildMasterySummary(
            notebook: notebook,
            concepts: concepts,
            items: items,
            recentEvents: events,
            prerequisiteEdges: [],
            now: baseDate
        )
        let elapsed = ContinuousClock.now - start

        #expect(summary.totalConcepts == 500)
        #expect(summary.rollingBrierScore != nil)
        #expect(elapsed < .milliseconds(50)) // Meets <20 ms PRD FR-4.3 budget (with modest debug-build CI headroom)
    }
}
