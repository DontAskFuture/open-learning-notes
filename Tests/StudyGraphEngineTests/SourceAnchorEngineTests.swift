import CoreModels
import Foundation
import StudyGraphEngine
import Testing

@Suite("W3C TextQuoteSelector Materializer, 3-Tier Re-Anchorer & Soft FSRS Reset")
struct SourceAnchorEngineTests {
    private let baseDate = Date(timeIntervalSince1970: 1_750_000_000)

    private let sampleDocV1 = """
    # Swift Concurrency

    ## Actors
    Actors protect mutable state by serializing access on a dedicated executor. Swift actors are reentrant across await suspension points, so invariants must be re-checked after suspension. Never hold locks across an await boundary.

    ## Sendable
    Value types composed solely of Sendable stored properties conform implicitly to Sendable within a module. Reference types require immutable state or explicit synchronization via Mutex or locks.

    ## Legacy Tasks
    Detached tasks inherit neither actor context nor task-local values from their caller.
    """

    @Test("Materializer verifies exact quote, slices ~64-char prefix/suffix, and never trusts bogus chunk offsets")
    func materializerExactAndBogusOffsets() {
        let engine = SourceAnchorEngine()
        let sourceID = ULID.generate(at: baseDate)
        let snapID = ULID.generate(at: baseDate)
        let nbID = ULID.generate(at: baseDate)

        let chunkText = "Actors protect mutable state by serializing access on a dedicated executor. Swift actors are reentrant across await suspension points, so invariants must be re-checked after suspension. Never hold locks across an await boundary."
        // Intentionally supply WRONG charStart/charEnd to prove the materializer never trusts supplied offsets
        let chunk = SourceChunk(
            snapshotID: snapID,
            sourceID: sourceID,
            notebookID: nbID,
            trustTier: .pinnedAuthoritative,
            headingPath: "Swift Concurrency > Actors",
            chunkIndex: 0,
            charStart: 9999,
            charEnd: 10050,
            text: chunkText,
            textSHA256: "abc",
            tokenCount: 40
        )

        let quote = "Swift actors are reentrant across await suspension points, so invariants must be re-checked after suspension."
        let anchor = engine.verifyAndCreateAnchor(quote: quote, in: chunk, snapshotMarkdown: sampleDocV1, now: baseDate)

        #expect(anchor.quoteExact == quote)
        #expect(anchor.headingPath == "Swift Concurrency > Actors")
        #expect(anchor.anchorStatus == .intact)
        #expect(anchor.lastSimilarity == 1.0)
        #expect(anchor.quotePrefix.count <= 64 && !anchor.quotePrefix.isEmpty)
        #expect(anchor.quoteSuffix.count <= 64 && !anchor.quoteSuffix.isEmpty)

        // Slicing snapshotMarkdown using computed charStart..<charEnd MUST yield verbatim quoteExact
        let startIdx = sampleDocV1.index(sampleDocV1.startIndex, offsetBy: anchor.charStart)
        let endIdx = sampleDocV1.index(sampleDocV1.startIndex, offsetBy: anchor.charEnd)
        #expect(String(sampleDocV1[startIdx..<endIdx]) == quote)
    }

    @Test("Materializer normalizes whitespace/casing and falls back to best verbatim sentence when paraphrased")
    func materializerNormalizedAndParaphrasedFallback() {
        let engine = SourceAnchorEngine()
        let sourceID = ULID.generate(at: baseDate)
        let snapID = ULID.generate(at: baseDate)
        let nbID = ULID.generate(at: baseDate)

        let chunkText = "Actors protect mutable state by serializing access on a dedicated executor. Swift actors are reentrant across await suspension points, so invariants must be re-checked after suspension. Never hold locks across an await boundary."
        let chunk = SourceChunk(
            snapshotID: snapID,
            sourceID: sourceID,
            notebookID: nbID,
            trustTier: .pinnedAuthoritative,
            headingPath: "Swift Concurrency > Actors",
            chunkIndex: 0,
            charStart: 0,
            charEnd: 10,
            text: chunkText,
            textSHA256: "abc",
            tokenCount: 40
        )

        // 1. Whitespace + case mismatch -> still produces exact verbatim substring from snapshotMarkdown
        let messyQuote = "  swift   actors   are reentrant across await suspension points  "
        let normAnchor = engine.verifyAndCreateAnchor(quote: messyQuote, in: chunk, snapshotMarkdown: sampleDocV1, now: baseDate)
        #expect(normAnchor.quoteExact == "Swift actors are reentrant across await suspension points")
        #expect(sampleDocV1.contains(normAnchor.quoteExact))

        // 2. Slightly paraphrased LLM quote -> falls back to best verbatim sentence
        let paraphrased = "Swift actors can re-enter across await points, requiring invariants to be verified again after suspension."
        let fallbackAnchor = engine.verifyAndCreateAnchor(quote: paraphrased, in: chunk, snapshotMarkdown: sampleDocV1, now: baseDate)
        #expect(fallbackAnchor.quoteExact.contains("Swift actors are reentrant across await suspension points"))
        #expect(sampleDocV1.contains(fallbackAnchor.quoteExact))
    }

    @Test("3-Tier Re-Anchorer covers all 4 outcomes (intact T1/T2, minorEdit, stalePendingReview, sourceRemoved) and skips untouched headings")
    func reanchorAllFourOutcomesAndScopeIsolation() throws {
        let engine = SourceAnchorEngine()
        let sourceID = ULID.generate(at: baseDate)
        let snapV1 = ULID.generate(at: baseDate)
        let snapV2 = ULID.generate(at: baseDate.addingTimeInterval(60))
        let nbID = ULID.generate(at: baseDate)

        func makeAnchor(heading: String, text: String, quote: String) -> SourceAnchor {
            let chunk = SourceChunk(
                snapshotID: snapV1,
                sourceID: sourceID,
                notebookID: nbID,
                trustTier: .pinnedAuthoritative,
                headingPath: heading,
                chunkIndex: 0,
                charStart: 0,
                charEnd: 0,
                text: text,
                textSHA256: "h",
                tokenCount: 30
            )
            return engine.verifyAndCreateAnchor(quote: quote, in: chunk, snapshotMarkdown: sampleDocV1, now: baseDate)
        }

        // Anchor 1 (Tier 1 intact): in mutated section "Actors", shifted downward by new intro sentence, exact+prefix+suffix intact
        let aTier1 = makeAnchor(
            heading: "Swift Concurrency > Actors",
            text: "Actors protect mutable state by serializing access on a dedicated executor. Swift actors are reentrant across await suspension points, so invariants must be re-checked after suspension. Never hold locks across an await boundary.",
            quote: "Swift actors are reentrant across await suspension points, so invariants must be re-checked after suspension."
        )

        // Anchor 2 (Tier 2 intact): exact quote unchanged, but prefix & suffix around it were rewritten
        let docForT2V1 = """
        # Guide

        ## Isolation
        Old intro sentence right before quote. Always isolate shared mutable state inside actors. Old outro sentence right after quote.

        ## Copyedit
        Write-ahead logging enables concurrent readers alongside a single writer without blocking checkpoint reads.

        ## Substantive
        Global actors default to MainActor execution only when explicitly annotated on the declaration.

        ## Removed
        Legacy API uses completion handlers on the global dispatch queue.

        ## Untouched
        Immutable structs require zero synchronization across tasks.
        """

        let docForT2V2 = """
        # Guide

        ## Shifted
        Inserted brand new banner paragraph shifting all byte offsets significantly forward in the updated documentation snapshot.

        ## Isolation
        Completely different opening context here! Always isolate shared mutable state inside actors. Brand new closing context here!

        ## Copyedit
        Write-ahead logging enables concurrent readers alongside a single writer without blocking checkpoint read operations.

        ## Substantive
        Swift 6.2 introduces nonisolated(nonsending) functions that inherit the caller's isolation domain dynamically by default.

        ## Untouched
        Immutable structs require zero synchronization across tasks.
        """

        func anchorIn(_ doc: String, heading: String, quote: String) -> SourceAnchor {
            let chunk = SourceChunk(
                snapshotID: snapV1,
                sourceID: sourceID,
                notebookID: nbID,
                trustTier: .pinnedAuthoritative,
                headingPath: heading,
                chunkIndex: 0,
                charStart: 0,
                charEnd: 0,
                text: doc,
                textSHA256: "h",
                tokenCount: 50
            )
            return engine.verifyAndCreateAnchor(quote: quote, in: chunk, snapshotMarkdown: doc, now: baseDate)
        }

        // Tier 1 test on sampleDocV1 -> sampleDocV2Shifted
        let sampleDocV2Shifted = """
        # Swift Concurrency

        ## Preamble
        Added a brand-new section at the top so every downstream character offset shifts forward.

        ## Actors
        Actors protect mutable state by serializing access on a dedicated executor. Swift actors are reentrant across await suspension points, so invariants must be re-checked after suspension. Never hold locks across an await boundary.
        """
        let t1Results = engine.reanchor(
            anchors: [aTier1],
            oldSnapshotMarkdown: sampleDocV1,
            newSnapshotMarkdown: sampleDocV2Shifted,
            newSnapshotID: snapV2,
            mutatedHeadings: ["Swift Concurrency > Actors"],
            removedHeadings: [],
            now: baseDate.addingTimeInterval(60)
        )
        let t1 = try #require(t1Results.first)
        #expect(t1.newStatus == .intact)
        #expect(t1.similarity == 1.0)
        #expect(t1.updatedAnchor.snapshotID == snapV2)
        #expect(t1.updatedAnchor.charStart > aTier1.charStart)

        // Multi-outcome test on docForT2V1 -> docForT2V2
        let aTier2 = anchorIn(docForT2V1, heading: "Guide > Isolation", quote: "Always isolate shared mutable state inside actors.")
        let aMinor = anchorIn(docForT2V1, heading: "Guide > Copyedit", quote: "Write-ahead logging enables concurrent readers alongside a single writer without blocking checkpoint reads.")
        let aStale = anchorIn(docForT2V1, heading: "Guide > Substantive", quote: "Global actors default to MainActor execution only when explicitly annotated on the declaration.")
        let aRemoved = anchorIn(docForT2V1, heading: "Guide > Removed", quote: "Legacy API uses completion handlers on the global dispatch queue.")
        let aUntouched = anchorIn(docForT2V1, heading: "Guide > Untouched", quote: "Immutable structs require zero synchronization across tasks.")

        let event = SourceSectionsChanged(
            sourceID: sourceID,
            notebookID: nbID,
            oldSnapshotID: snapV1,
            newSnapshotID: snapV2,
            addedHeadingPaths: ["Guide > Shifted"],
            mutatedHeadingPaths: ["Guide > Isolation", "Guide > Copyedit", "Guide > Substantive"],
            removedHeadingPaths: ["Guide > Removed"]
        )

        let results = engine.reanchor(
            anchors: [aTier2, aMinor, aStale, aRemoved, aUntouched],
            event: event,
            oldSnapshotMarkdown: docForT2V1,
            newSnapshotMarkdown: docForT2V2,
            now: baseDate.addingTimeInterval(120)
        )

        // Untouched section anchor MUST NOT be inspected or emitted
        #expect(results.count == 4)
        #expect(!results.contains { $0.anchorID == aUntouched.id })

        let byID = Dictionary(uniqueKeysWithValues: results.map { ($0.anchorID, $0) })

        // Tier 2 exact match -> .intact (similarity 1.0) with updated prefix/suffix
        let rTier2 = try #require(byID[aTier2.id])
        #expect(rTier2.newStatus == .intact)
        #expect(rTier2.similarity == 1.0)
        #expect(rTier2.updatedAnchor.quotePrefix.contains("Completely different opening"))

        // Tier 3 minor copyedit -> 0.85 <= sim < 1.0 -> .minorEdit
        let rMinor = try #require(byID[aMinor.id])
        #expect(rMinor.newStatus == .minorEdit)
        #expect(rMinor.similarity >= 0.85 && rMinor.similarity < 1.0)
        #expect(rMinor.updatedAnchor.quoteExact.contains("checkpoint read operations"))

        // Tier 3 substantive rewrite -> sim < 0.85 -> .stalePendingReview preserving previousQuoteExact
        let rStale = try #require(byID[aStale.id])
        #expect(rStale.newStatus == .stalePendingReview)
        #expect(rStale.similarity < 0.85)
        #expect(rStale.updatedAnchor.previousQuoteExact == aStale.quoteExact)

        // Removed section -> .sourceRemoved preserving previousQuoteExact & old snapshotID
        let rRemoved = try #require(byID[aRemoved.id])
        #expect(rRemoved.newStatus == .sourceRemoved)
        #expect(rRemoved.similarity == 0.0)
        #expect(rRemoved.updatedAnchor.previousQuoteExact == aRemoved.quoteExact)
        #expect(rRemoved.updatedAnchor.snapshotID == snapV1)

        // Empty / 404 new snapshot -> .sourceRemoved
        let emptyResults = engine.reanchor(
            anchors: [aTier2],
            oldSnapshotMarkdown: docForT2V1,
            newSnapshotMarkdown: "",
            newSnapshotID: snapV2,
            mutatedHeadings: ["Guide > Isolation"],
            removedHeadings: []
        )
        let rEmpty = try #require(emptyResults.first)
        #expect(rEmpty.newStatus == .sourceRemoved)
        #expect(rEmpty.updatedAnchor.previousQuoteExact == aTier2.quoteExact)
    }

    @Test("Soft FSRS reset clamps stability to <= 3.0 days, schedules relearning, and preserves review history")
    func softFSRSResetAndPatchSeverities() {
        let engine = SourceAnchorEngine()
        let nbID = ULID.generate(at: baseDate)
        let lastReviewed = baseDate.addingTimeInterval(-10.0 * 86_400.0)
        let futureDue = baseDate.addingTimeInterval(20.0 * 86_400.0)

        let masteredStaleCard = StudyItem(
            notebookID: nbID,
            enrollmentStatus: .active,
            stalenessStatus: .stalePendingReview,
            promptMarkdown: "Old prompt",
            answerMarkdown: "Old answer",
            fsrs: FSRSState(
                state: .review,
                difficulty: 4.2,
                stability: 30.0,
                dueAt: futureDue,
                lastReviewAt: lastReviewed,
                reps: 8,
                lapses: 1,
                elapsedDays: 10.0,
                scheduledDays: 30.0
            )
        )

        // 1. Substantive change -> clamps stability to 3.0d, schedules immediate relearning, preserves reps/lapses/difficulty
        let substantivePatch = StaleCardPatchSchema(
            studyItemID: masteredStaleCard.id.canonicalString,
            changeSeverity: .substantiveChange,
            updatedPromptMarkdown: "Updated prompt",
            updatedAnswerMarkdown: "Updated answer",
            supportingVerbatimQuote: "New spec text",
            changeSummary: "API behavior changed",
            recommendedSoftReset: true
        )
        let resetCard = engine.applyStaleCardPatch(item: masteredStaleCard, patch: substantivePatch, now: baseDate)
        #expect(resetCard.fsrs.stability == 3.0)
        #expect(resetCard.fsrs.state == .relearning)
        #expect(resetCard.fsrs.dueAt == baseDate)
        #expect(resetCard.fsrs.reps == 8)
        #expect(resetCard.fsrs.lapses == 1)
        #expect(resetCard.fsrs.difficulty == 4.2)
        #expect(resetCard.stalenessStatus == .fresh)
        #expect(resetCard.promptMarkdown == "Updated prompt")

        // 2. Card with stability already < 3.0 keeps lower stability (never inflated up to 3.0)
        var lowStabilityCard = masteredStaleCard
        lowStabilityCard.fsrs.stability = 1.4
        let lowReset = engine.applySoftReset(item: lowStabilityCard, maxStabilityDays: 3.0, now: baseDate)
        #expect(abs(lowReset.fsrs.stability - 1.4) < 1e-9)

        // 3. Minor wording fix preserves existing stability (30.0d) and future dueAt
        let minorPatch = StaleCardPatchSchema(
            studyItemID: masteredStaleCard.id.canonicalString,
            changeSeverity: .minorWording,
            updatedPromptMarkdown: "Clarified prompt",
            updatedAnswerMarkdown: "Clarified answer",
            supportingVerbatimQuote: "Clarified spec text",
            changeSummary: "Minor wording tweak",
            recommendedSoftReset: false
        )
        let minorUpdated = engine.applyStaleCardPatch(item: masteredStaleCard, patch: minorPatch, now: baseDate)
        #expect(minorUpdated.fsrs.stability == 30.0)
        #expect(minorUpdated.fsrs.dueAt == futureDue)
        #expect(minorUpdated.fsrs.state == .review)
        #expect(minorUpdated.stalenessStatus == .fresh)

        // 4. Obsolete archive moves card to .archived
        let obsoletePatch = StaleCardPatchSchema(
            studyItemID: masteredStaleCard.id.canonicalString,
            changeSeverity: .obsoleteArchive,
            updatedPromptMarkdown: masteredStaleCard.promptMarkdown,
            updatedAnswerMarkdown: masteredStaleCard.answerMarkdown,
            supportingVerbatimQuote: "",
            changeSummary: "API removed",
            recommendedSoftReset: false
        )
        let archived = engine.applyStaleCardPatch(item: masteredStaleCard, patch: obsoletePatch, now: baseDate)
        #expect(archived.enrollmentStatus == .archived)
        #expect(archived.stalenessStatus == .fresh)
    }
}
