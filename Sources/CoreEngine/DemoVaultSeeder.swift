import CoreModels
import Foundation
import IngestionEngine
import StorageEngine
import StudyGraphEngine

/// Seeds a rich, self-contained starter notebook (*"Swift Concurrency & SQLite Internals"*)
/// whenever a freshly opened vault has zero notebooks, enabling immediate first-launch
/// exploration of Grounded Q&A, Pin+Ping Stale Diffs, FSRS-6 Review, Card Staging,
/// Reading Triage, and the Pedagogical Knowledge Graph with zero external dependencies.
public enum DemoVaultSeeder {
    public static let starterNotebookTitle = "Swift Concurrency & SQLite Internals"
    public static let starterNotebookSlug = "swift-concurrency-sqlite-internals"

    public static func seedStarterNotebook(into engine: OpenLearningCoreEngine) async throws -> Notebook {
        let now = Date()

        // 1. Create Starter Notebook
        let notebookDTO = try await engine.createNotebook(
            CreateNotebookRequestDTO(
                title: starterNotebookTitle,
                slug: starterNotebookSlug,
                defaultTargetRetention: 0.90,
                dailyNewCardLimit: 15,
                strictGroundingMode: .allSources
            )
        )
        guard let notebook = try await engine.fetchNotebook(id: notebookDTO.id) else {
            throw DomainError.entityNotFound(entity: "Notebook", id: notebookDTO.id.canonicalString)
        }

        // 2. Pin 2 Rich Tier 1 Authoritative Docs (with full canonical Markdown snapshots + indexed chunks)
        let swiftDocSource = try await engine.pinMarkdownSource(
            notebookID: notebook.id,
            title: "Swift 6 Concurrency & Actor Isolation Reference",
            markdown: swiftConcurrencyV2Markdown,
            canonicalURL: "https://docs.swift.org/swift-book/documentation/the-swift-programming-language/concurrency",
            sourceType: .llmsTxt,
            trustTier: .pinnedAuthoritative,
            versionMode: .rollingLatest,
            watchCadence: .daily,
            extractionTier: .tier0MarkdownNative,
            etag: "\"swift6-concurrency-v2\""
        )

        let sqliteDocSource = try await engine.pinMarkdownSource(
            notebookID: notebook.id,
            title: "SQLite WAL, FTS5 & Two-DB Internals Guide",
            markdown: sqliteInternalsMarkdown,
            canonicalURL: "https://www.sqlite.org/wal.html",
            sourceType: .sitemapDoc,
            trustTier: .pinnedAuthoritative,
            versionMode: .rollingLatest,
            watchCadence: .weekly,
            extractionTier: .tier0MarkdownNative,
            etag: "\"sqlite-wal-fts5-v1\""
        )

        // Load chunks for deterministic W3C SourceAnchor creation
        let swiftMarkdown = try await engine.loadSourceSnapshotMarkdown(sourceID: swiftDocSource.id)
        let sqliteMarkdown = try await engine.loadSourceSnapshotMarkdown(sourceID: sqliteDocSource.id)
        let swiftSnapID = swiftDocSource.currentSnapshotID!
        let sqliteSnapID = sqliteDocSource.currentSnapshotID!

        let swiftChunks = engine.ingestionService.chunkMarkdown(
            swiftMarkdown,
            snapshotID: swiftSnapID,
            sourceID: swiftDocSource.id,
            notebookID: notebook.id,
            trustTier: .pinnedAuthoritative,
            maxTokens: MarkdownSectionProcessor.defaultMaxTokens,
            headingFilter: nil
        )
        let sqliteChunks = engine.ingestionService.chunkMarkdown(
            sqliteMarkdown,
            snapshotID: sqliteSnapID,
            sourceID: sqliteDocSource.id,
            notebookID: notebook.id,
            trustTier: .pinnedAuthoritative,
            maxTokens: MarkdownSectionProcessor.defaultMaxTokens,
            headingFilter: nil
        )

        func makeAnchor(quote: String, chunks: [SourceChunk], fullMarkdown: String) async throws -> SourceAnchor {
            let matchedChunk = chunks.first(where: { $0.text.contains(quote) }) ?? chunks[0]
            let anchor = engine.studyEngine.verifyAndCreateAnchor(
                quote: quote,
                in: matchedChunk,
                snapshotMarkdown: fullMarkdown
            )
            try await engine.knowledgeStore.upsertAnchor(anchor)
            return anchor
        }

        // 3. Create 6 Pedagogical Concepts spanning Mastered, Consolidating, Fragile, Unexplored, and Stale
        let cAsyncAwait = try await engine.addConcept(
            notebookID: notebook.id,
            canonicalName: "Async/Await & Suspension Points",
            slug: "async-await-suspension",
            aliases: ["Cooperative Suspension", "async/await"],
            summary: "Cooperative suspension yields the executor thread at every await without blocking OS threads."
        )
        let cActorIsolation = try await engine.addConcept(
            notebookID: notebook.id,
            canonicalName: "Actor Isolation & Reentrancy",
            slug: "actor-isolation",
            aliases: ["Actor Reentrancy", "Swift Actors"],
            summary: "Actors serialize mutable state access but allow interleaved execution across await suspension points."
        )
        let cStructuredConcurrency = try await engine.addConcept(
            notebookID: notebook.id,
            canonicalName: "Structured Concurrency & TaskGroup",
            slug: "structured-concurrency",
            aliases: ["TaskGroup", "Cancellation Propagation"],
            summary: "Child tasks never outlive their enclosing TaskGroup scope and inherit cooperative cancellation."
        )
        let cSendable = try await engine.addConcept(
            notebookID: notebook.id,
            canonicalName: "Sendable & Compile-Time Isolation",
            slug: "sendable-data-races",
            aliases: ["Sendable", "Region-Based Isolation"],
            summary: "Swift 6 enforces compile-time data-race safety across isolation domains via Sendable and region analysis."
        )
        let cSQLiteWAL = try await engine.addConcept(
            notebookID: notebook.id,
            canonicalName: "SQLite WAL & Reader Concurrency",
            slug: "sqlite-wal-mode",
            aliases: ["Write-Ahead Logging", "WAL"],
            summary: "WAL mode appends page mutations to a separate log so concurrent readers never block a single writer."
        )
        let cFTS5RRF = try await engine.addConcept(
            notebookID: notebook.id,
            canonicalName: "FTS5 BM25 & Reciprocal Rank Fusion",
            slug: "fts5-bm25-rrf",
            aliases: ["FTS5", "RRF", "Hybrid Search"],
            summary: "Reciprocal Rank Fusion merges FTS5 BM25 lexical ranks and SIMD vector similarity ranks with k = 60."
        )

        // 4. Add `prerequisite_of` & `contrasts_with` Pedagogical Graph Edges
        let conceptEdges: [(Concept, Concept, GraphEdgeType, String)] = [
            (cAsyncAwait, cActorIsolation, .prerequisiteOf, "Understanding await suspension points is required before reasoning about actor reentrancy."),
            (cAsyncAwait, cStructuredConcurrency, .prerequisiteOf, "TaskGroup child tasks build directly on async/await cooperative scheduling."),
            (cActorIsolation, cSendable, .prerequisiteOf, "Sendable checks govern which values may safely cross actor isolation boundaries."),
            (cStructuredConcurrency, cActorIsolation, .contrastsWith, "TaskGroup structures task lifetimes while actors serialize shared mutable state."),
            (cSQLiteWAL, cFTS5RRF, .prerequisiteOf, "WAL snapshot isolation enables concurrent FTS5 queries while background ingestion writes chunks."),
            (cActorIsolation, cSQLiteWAL, .contrastsWith, "Actors serialize in-memory state turns whereas SQLite WAL uses MVCC page snapshots on disk.")
        ]
        for (fromC, toC, edgeType, rationale) in conceptEdges {
            _ = try await engine.addGraphEdge(
                notebookID: notebook.id,
                from: GraphNodeRef(kind: .concept, id: fromC.id),
                to: GraphNodeRef(kind: .concept, id: toC.id),
                edgeType: edgeType,
                provenance: .user,
                status: .verified,
                rationale: rationale
            )
        }

        // 5. Create Verified W3C Anchors (including 1 realistic `stale_pending_review` anchor!)
        let aAsyncQuote = "Every await keyword marks a potential suspension point where the task yields its thread back to Swift's cooperative thread pool without blocking an OS thread."
        let anchorAsync = try await makeAnchor(quote: aAsyncQuote, chunks: swiftChunks, fullMarkdown: swiftMarkdown)

        let aActorCurrentQuote = "Swift actors guarantee mutual exclusion for synchronous code, yet actor methods remain reentrant across every await suspension point; under Swift 6, callers must re-validate invariants after resuming because another task may have mutated actor state during suspension."
        var anchorActorStale = try await makeAnchor(quote: aActorCurrentQuote, chunks: swiftChunks, fullMarkdown: swiftMarkdown)
        anchorActorStale.anchorStatus = .stalePendingReview
        anchorActorStale.lastSimilarity = 0.61
        anchorActorStale.previousQuoteExact = "Swift actors serialize all method calls from start to finish, preventing concurrent tasks from interleaving while an actor method executes."
        anchorActorStale.updatedAt = now
        try await engine.knowledgeStore.upsertAnchor(anchorActorStale)

        let aStructuredQuote = "A TaskGroup guarantees structured lifetimes: the parent scope cannot return until every child task finishes or responds to cooperative cancellation."
        let anchorStructured = try await makeAnchor(quote: aStructuredQuote, chunks: swiftChunks, fullMarkdown: swiftMarkdown)

        let aSendableQuote = "Swift 6 combines Sendable conformance with region-based isolation so non-Sendable values can safely transfer across isolation boundaries when the compiler proves no alias remains in the sender's region."
        let anchorSendable = try await makeAnchor(quote: aSendableQuote, chunks: swiftChunks, fullMarkdown: swiftMarkdown)

        let aWALQuote = "In Write-Ahead Logging (WAL) mode, writers append modified database pages sequentially to a -wal file while concurrent readers continue reading consistent snapshots without blocking."
        let anchorWAL = try await makeAnchor(quote: aWALQuote, chunks: sqliteChunks, fullMarkdown: sqliteMarkdown)

        let aRRFQuote = "Reciprocal Rank Fusion combines FTS5 BM25 lexical rankings and ARM64 vDSP SIMD cosine rankings via 1 / (60 + rank), rewarding passages that match both exact technical identifiers and semantic context."
        let anchorRRF = try await makeAnchor(quote: aRRFQuote, chunks: sqliteChunks, fullMarkdown: sqliteMarkdown)

        // 6. Create 2 Rich Markdown Notes with `[[wikilinks]]` and verified `[^cite_...]` W3C SourceAnchor pills
        let note1Body = """
        # Actor Reentrancy & Suspension Invariants

        prereq:: [[Async/Await & Suspension Points]]
        See also: [[SQLite WAL & FTS5 Architecture]]

        ## Why Reentrancy Surprises Engineers

        An actor prevents low-level data races, yet every `await` releases the actor's executor so queued callers can interleave before the suspended method resumes [^cite_reentrancy].

        To avoid check-then-act bugs:
        - Check preconditions **after** every `await`, not only before it.
        - Store in-flight `Task` handles in a dictionary to coalesce duplicate fetches cleanly.

        ## Crossing Boundaries in Swift 6

        Region-based isolation lets non-`Sendable` values cross into an actor when the compiler proves the caller retains no alias [^cite_sendable].

        [^cite_reentrancy]: Swift 6 Concurrency & Actor Isolation Reference — Actor Isolation & Reentrancy
        [^cite_sendable]: Swift 6 Concurrency & Actor Isolation Reference — Sendable & Data-Race Safety
        """

        let note2Body = """
        # SQLite WAL & FTS5 Architecture

        Related concurrency model: [[Actor Reentrancy & Suspension Invariants]]
        prereq:: [[SQLite WAL & Reader Concurrency]]

        ## Two-Database Durability Split

        Durable user knowledge (`state/knowledge.sqlite`) uses WAL mode so readers never block writers during interactive review commits [^cite_wal].

        Disposable retrieval artifacts live in `.cache/search-index.sqlite`, merging `FTS5` BM25 lexical matches with SIMD vector search using Reciprocal Rank Fusion (`k = 60`) [^cite_rrf].

        [^cite_wal]: SQLite WAL, FTS5 & Two-DB Internals Guide — Write-Ahead Logging (WAL)
        [^cite_rrf]: SQLite WAL, FTS5 & Two-DB Internals Guide — FTS5 Full-Text Indexing & BM25
        """

        let note1Doc = try await engine.createNote(
            notebookID: notebook.id,
            title: "Actor Reentrancy & Suspension Invariants",
            noteType: .concept,
            markdownBody: note1Body,
            conceptIDs: [cActorIsolation.id, cSendable.id],
            initialAnchorBindings: [
                ("cite_reentrancy", anchorActorStale.id),
                ("cite_sendable", anchorSendable.id)
            ]
        )
        let note2Doc = try await engine.createNote(
            notebookID: notebook.id,
            title: "SQLite WAL & FTS5 Architecture",
            noteType: .synthesis,
            markdownBody: note2Body,
            conceptIDs: [cSQLiteWAL.id, cFTS5RRF.id],
            initialAnchorBindings: [
                ("cite_wal", anchorWAL.id),
                ("cite_rrf", anchorRRF.id)
            ]
        )

        // Re-sync note1 wikilinks now that note2 exists so both directional links materialize cleanly
        _ = try await engine.saveNoteContent(noteID: note1Doc.note.id, markdown: note1Doc.rawMarkdown)

        // Mark note1 stale because `cite_reentrancy` references `anchorActorStale`
        var staleNote1 = note1Doc.note
        staleNote1.stalenessStatus = .stalePendingReview
        try await engine.knowledgeStore.upsertNote(staleNote1)

        // Add `cited_in` edges from Notes -> Sources for 2-Hop Ego Graph richness
        _ = try await engine.addGraphEdge(
            notebookID: notebook.id,
            from: GraphNodeRef(kind: .note, id: note1Doc.note.id),
            to: GraphNodeRef(kind: .source, id: swiftDocSource.id),
            edgeType: .citedIn,
            provenance: .user,
            status: .verified
        )
        _ = try await engine.addGraphEdge(
            notebookID: notebook.id,
            from: GraphNodeRef(kind: .note, id: note2Doc.note.id),
            to: GraphNodeRef(kind: .source, id: sqliteDocSource.id),
            edgeType: .citedIn,
            provenance: .user,
            status: .verified
        )

        // 7. Create 5 Active FSRS-6 Flashcards (3 due today, 1 with realistic `stale_pending_review` diff!)
        let day: TimeInterval = 86_400

        let activeCards: [StudyItem] = [
            // Card 1 — Mastered (NOT due today): Async/Await
            StudyItem(
                notebookID: notebook.id,
                itemType: .flashcardQA,
                bloomLevel: .understand,
                enrollmentStatus: .active,
                stalenessStatus: .fresh,
                promptMarkdown: "What happens to the underlying OS thread when a Swift task hits an `await` suspension point?",
                answerMarkdown: "The task yields the thread back to Swift's cooperative thread pool without blocking the OS thread.",
                qualityLintScore: 1.0,
                conceptIDs: [cAsyncAwait.id],
                anchorIDs: [anchorAsync.id],
                fsrs: FSRSState(
                    state: .review,
                    difficulty: 4.1,
                    stability: 24.0,
                    dueAt: now.addingTimeInterval(22 * day),
                    lastReviewAt: now.addingTimeInterval(-2 * day),
                    reps: 4,
                    lapses: 0,
                    elapsedDays: 2.0,
                    scheduledDays: 24.0
                ),
                createdAt: now.addingTimeInterval(-30 * day),
                updatedAt: now.addingTimeInterval(-2 * day)
            ),

            // Card 2 — Mastered (NOT due today): SQLite WAL
            StudyItem(
                notebookID: notebook.id,
                itemType: .flashcardQA,
                bloomLevel: .understand,
                enrollmentStatus: .active,
                stalenessStatus: .fresh,
                promptMarkdown: "Why do concurrent SQLite readers never block a writer when `PRAGMA journal_mode = WAL` is enabled?",
                answerMarkdown: "Writers append modified pages sequentially to the `-wal` file while readers continue querying a consistent snapshot.",
                qualityLintScore: 1.0,
                conceptIDs: [cSQLiteWAL.id],
                anchorIDs: [anchorWAL.id],
                fsrs: FSRSState(
                    state: .review,
                    difficulty: 4.3,
                    stability: 21.0,
                    dueAt: now.addingTimeInterval(20 * day),
                    lastReviewAt: now.addingTimeInterval(-1 * day),
                    reps: 3,
                    lapses: 0,
                    elapsedDays: 1.0,
                    scheduledDays: 21.0
                ),
                createdAt: now.addingTimeInterval(-25 * day),
                updatedAt: now.addingTimeInterval(-1 * day)
            ),

            // Card 3 — Consolidating + DUE TODAY + `stale_pending_review` diff: Actor Reentrancy!
            StudyItem(
                notebookID: notebook.id,
                itemType: .flashcardQA,
                bloomLevel: .analyze,
                enrollmentStatus: .active,
                stalenessStatus: .stalePendingReview,
                promptMarkdown: "Can a second task execute on the same Swift actor while an `async` actor method is suspended at `await`?",
                answerMarkdown: "Older note draft: No, actors serialize an entire async method from start to finish before starting the next call. (Stale — check updated Swift 6 reentrancy doc!)",
                qualityLintScore: 1.0,
                conceptIDs: [cActorIsolation.id],
                anchorIDs: [anchorActorStale.id],
                fsrs: FSRSState(
                    state: .review,
                    difficulty: 5.4,
                    stability: 7.5,
                    dueAt: now.addingTimeInterval(-0.25 * day),
                    lastReviewAt: now.addingTimeInterval(-7.0 * day),
                    reps: 2,
                    lapses: 0,
                    elapsedDays: 7.0,
                    scheduledDays: 7.0
                ),
                createdAt: now.addingTimeInterval(-14 * day),
                updatedAt: now.addingTimeInterval(-7 * day)
            ),

            // Card 4 — Fragile + DUE TODAY (overdue): Structured Concurrency & TaskGroup
            StudyItem(
                notebookID: notebook.id,
                itemType: .flashcardQA,
                bloomLevel: .apply,
                enrollmentStatus: .active,
                stalenessStatus: .fresh,
                promptMarkdown: "What lifetime guarantee does `withTaskGroup` enforce when a parent scope exits or cancels?",
                answerMarkdown: "The parent scope cannot return until all child tasks finish or observe cooperative cancellation; no child task can outlive the group.",
                qualityLintScore: 1.0,
                conceptIDs: [cStructuredConcurrency.id],
                anchorIDs: [anchorStructured.id],
                fsrs: FSRSState(
                    state: .relearning,
                    difficulty: 7.2,
                    stability: 1.4,
                    dueAt: now.addingTimeInterval(-6 * day),
                    lastReviewAt: now.addingTimeInterval(-8 * day),
                    reps: 3,
                    lapses: 2,
                    elapsedDays: 8.0,
                    scheduledDays: 1.4
                ),
                createdAt: now.addingTimeInterval(-18 * day),
                updatedAt: now.addingTimeInterval(-8 * day)
            ),

            // Card 5 — Consolidating + DUE TODAY: FTS5 BM25 & RRF
            StudyItem(
                notebookID: notebook.id,
                itemType: .contrastCard,
                bloomLevel: .analyze,
                enrollmentStatus: .active,
                stalenessStatus: .fresh,
                promptMarkdown: "How does Reciprocal Rank Fusion (`k = 60`) combine `FTS5` BM25 and SIMD vector search ranks?",
                answerMarkdown: "It sums `1 / (60 + rank)` across both ranked lists, boosting passages that match both exact symbols and semantic meaning.",
                qualityLintScore: 1.0,
                conceptIDs: [cFTS5RRF.id],
                anchorIDs: [anchorRRF.id],
                fsrs: FSRSState(
                    state: .review,
                    difficulty: 5.0,
                    stability: 5.5,
                    dueAt: now.addingTimeInterval(-0.15 * day),
                    lastReviewAt: now.addingTimeInterval(-5.0 * day),
                    reps: 2,
                    lapses: 0,
                    elapsedDays: 5.0,
                    scheduledDays: 5.0
                ),
                createdAt: now.addingTimeInterval(-12 * day),
                updatedAt: now.addingTimeInterval(-5 * day)
            )
        ]

        for card in activeCards {
            try await engine.knowledgeStore.upsertStudyItem(card)
        }

        // Seed realistic historical ReviewEvents with pre-confidence for live Brier calibration metrics
        let historicalEvents: [ReviewEvent] = [
            ReviewEvent(
                studyItemID: activeCards[0].id,
                notebookID: notebook.id,
                reviewedAt: now.addingTimeInterval(-2 * day),
                deviceID: engine.deviceID,
                reviewOrigin: .macDailyQueue,
                rating: .good,
                preConfidence: 0.95,
                durationMs: 4200,
                fsrsStabilityBefore: 11.2,
                fsrsStabilityAfter: 24.0,
                fsrsDifficultyBefore: 4.2,
                fsrsDifficultyAfter: 4.1
            ),
            ReviewEvent(
                studyItemID: activeCards[1].id,
                notebookID: notebook.id,
                reviewedAt: now.addingTimeInterval(-1 * day),
                deviceID: engine.deviceID,
                reviewOrigin: .macDailyQueue,
                rating: .easy,
                preConfidence: 0.95,
                durationMs: 3100,
                fsrsStabilityBefore: 9.8,
                fsrsStabilityAfter: 21.0,
                fsrsDifficultyBefore: 4.5,
                fsrsDifficultyAfter: 4.3
            ),
            ReviewEvent(
                studyItemID: activeCards[3].id,
                notebookID: notebook.id,
                reviewedAt: now.addingTimeInterval(-8 * day),
                deviceID: engine.deviceID,
                reviewOrigin: .macDailyQueue,
                rating: .again,
                preConfidence: 0.60,
                durationMs: 7600,
                fsrsStabilityBefore: 3.1,
                fsrsStabilityAfter: 1.4,
                fsrsDifficultyBefore: 6.4,
                fsrsDifficultyAfter: 7.2
            )
        ]
        for event in historicalEvents {
            _ = try await engine.knowledgeStore.appendReviewEvent(event)
        }

        // 8. Create 4 Staged AI Flashcard Candidates (including 1 triggering a Matuschak quality lint warning!)
        let stagedSpecs: [(StudyItemType, BloomLevel, String, String, Concept, SourceAnchor)] = [
            (
                .flashcardQA,
                .understand,
                "How does Swift 6 region-based isolation allow transferring a non-`Sendable` value across actor boundaries?",
                "The compiler proves no alias to the value remains usable in the caller's isolation region after the transfer.",
                cSendable,
                anchorSendable
            ),
            (
                .flashcardCloze,
                .remember,
                "In SQLite WAL mode, setting `PRAGMA synchronous = {{c1::NORMAL}}` avoids extra fsyncs on every commit while preserving crash durability.",
                "NORMAL",
                cSQLiteWAL,
                anchorWAL
            ),
            (
                .contrastCard,
                .analyze,
                "Why are derived FTS5 tables and SIMD vectors kept in `.cache/search-index.sqlite` instead of `state/knowledge.sqlite`?",
                "Keeping derived caches disposable lets you wipe and rebuild embeddings cleanly without risking canonical notes, reviews, or W3C anchors.",
                cFTS5RRF,
                anchorRRF
            ),
            // Intentionally vague + overly long prompt/answer to demonstrate live Matuschak Quality Linter badge!
            (
                .flashcardQA,
                .remember,
                "Explain everything about Swift Concurrency actors, tasks, Sendable, and SQLite WAL mode?",
                "Swift Concurrency includes async/await, actors, TaskGroups, Sendable checking, region-based isolation, global actors like MainActor, executors, structured cancellation, unstructured Task.detached, and AsyncSequence, while SQLite WAL mode adds write-ahead logging, checkpointing, shared-memory -shm indexes, FTS5 full-text search tables, BM25 ranking, and Accelerate vDSP cosine vector scans all in one giant card that should be split into atomic prompts.",
                cStructuredConcurrency,
                anchorStructured
            )
        ]

        for (itemType, bloom, prompt, answer, concept, anchor) in stagedSpecs {
            let (score, issues) = engine.studyEngine.lintFlashcard(
                promptMarkdown: prompt,
                answerMarkdown: answer,
                itemType: itemType
            )
            let staged = StudyItem(
                notebookID: notebook.id,
                itemType: itemType,
                bloomLevel: bloom,
                enrollmentStatus: .stagedCandidate,
                stalenessStatus: .fresh,
                promptMarkdown: prompt,
                answerMarkdown: answer,
                qualityLintScore: score,
                qualityLintIssues: issues,
                conceptIDs: [concept.id],
                anchorIDs: [anchor.id],
                fsrs: FSRSState(state: .new, dueAt: now)
            )
            try await engine.knowledgeStore.upsertStudyItem(staged)
        }

        // 9. Create 3 Quarantined `CrawlCandidate`s in Reading Triage Inbox (0% RAG leakage!)
        let triageCandidates: [CrawlCandidate] = [
            CrawlCandidate(
                notebookID: notebook.id,
                canonicalURL: "https://github.com/swiftlang/swift-evolution/blob/main/proposals/0414-region-based-isolation.md",
                title: "SE-0414: Region-Based Isolation",
                snippet: "Introduces flow-sensitive isolation regions in Swift 6 so disconnected non-Sendable values can safely move across actor boundaries without boilerplate.",
                wordCount: 4120,
                simhash64: 0x1A2B_3C4D_5E6F_0001,
                contentSHA256: "demo-se-0414-sha256",
                relevanceScore: 0.91,
                matchedConceptIDs: [cSendable.id, cActorIsolation.id],
                triageStatus: .pendingTriage,
                extractionTier: .tier1StructuredFeed
            ),
            CrawlCandidate(
                notebookID: notebook.id,
                canonicalURL: "https://www.sqlite.org/fts5.html",
                title: "SQLite FTS5 Extension — BM25 & Custom Tokenizers",
                snippet: "Covers FTS5 auxiliary functions, bm25() column weighting, porter stemming, and incremental delete/insert performance for local full-text search.",
                wordCount: 6850,
                simhash64: 0x1A2B_3C4D_5E6F_0002,
                contentSHA256: "demo-sqlite-fts5-sha256",
                relevanceScore: 0.84,
                matchedConceptIDs: [cFTS5RRF.id, cSQLiteWAL.id],
                triageStatus: .pendingTriage,
                extractionTier: .tier2HTMLReadability
            ),
            CrawlCandidate(
                notebookID: notebook.id,
                canonicalURL: "https://swift.org/blog/swift-6-concurrency-migration-guide/",
                title: "Migrating to Swift 6 Strict Concurrency Checking",
                snippet: "Practical checklist for auditing MainActor isolation, eliminating global mutable state, and refactoring completion handlers into structured TaskGroups.",
                wordCount: 2940,
                simhash64: 0x1A2B_3C4D_5E6F_0003,
                contentSHA256: "demo-swift6-migration-sha256",
                relevanceScore: 0.76,
                matchedConceptIDs: [cStructuredConcurrency.id, cSendable.id],
                triageStatus: .pendingTriage,
                extractionTier: .tier0MarkdownNative
            )
        ]

        for candidate in triageCandidates {
            try await engine.knowledgeStore.upsertCrawlCandidate(candidate)
        }

        // 10. Synchronously compute Concept Mastery Rollups & Notebook Centroid
        _ = try await engine.recomputeConceptMastery(notebookID: notebook.id, now: now)
        try await engine.refreshNotebookCentroid(notebookID: notebook.id)

        return notebook
    }

    // MARK: - Canonical Starter Markdown Documents

    private static let swiftConcurrencyV2Markdown = """
    # Swift Concurrency

    ## Async/Await & Cooperative Scheduling

    Swift's concurrency runtime schedules lightweight tasks onto a cooperative thread pool sized to the system's CPU cores. Every await keyword marks a potential suspension point where the task yields its thread back to Swift's cooperative thread pool without blocking an OS thread.

    Because suspension is explicit in the type system, functions that never suspend run straight through on the active executor without context-switching overhead.

    ## Actor Isolation & Reentrancy

    Actors protect mutable reference state by ensuring only one task accesses isolated properties at any instant. Swift actors guarantee mutual exclusion for synchronous code, yet actor methods remain reentrant across every await suspension point; under Swift 6, callers must re-validate invariants after resuming because another task may have mutated actor state during suspension.

    To avoid duplicate work during reentrant network or disk calls, cache the in-flight `Task` handle before awaiting so concurrent callers join the same work item.

    ## Structured Concurrency & TaskGroup

    A TaskGroup guarantees structured lifetimes: the parent scope cannot return until every child task finishes or responds to cooperative cancellation.

    Child tasks inherit priority, task-local values, and cancellation state automatically, preventing leaked background work when a view disappears or a user cancels a query.

    ## Sendable & Data-Race Safety

    Swift 6 combines Sendable conformance with region-based isolation so non-Sendable values can safely transfer across isolation boundaries when the compiler proves no alias remains in the sender's region.

    Value types composed of Sendable fields conform implicitly inside a module, while reference types must either be immutable (`final class` with `let` Sendable properties) or isolated to an actor.
    """

    private static let sqliteInternalsMarkdown = """
    # SQLite Storage Internals

    ## Write-Ahead Logging (WAL)

    In Write-Ahead Logging (WAL) mode, writers append modified database pages sequentially to a -wal file while concurrent readers continue reading consistent snapshots without blocking.

    Pairing `PRAGMA journal_mode = WAL` with `PRAGMA synchronous = NORMAL` avoids redundant fsync stalls on every small transaction while maintaining atomic crash recovery on Apple Silicon APFS volumes.

    ## FTS5 Full-Text Indexing & BM25

    SQLite FTS5 provides built-in inverted indexing with the `porter unicode61` tokenizer and native `bm25()` scoring across weighted title, heading, and body columns.

    Reciprocal Rank Fusion combines FTS5 BM25 lexical rankings and ARM64 vDSP SIMD cosine rankings via 1 / (60 + rank), rewarding passages that match both exact technical identifiers and semantic context.

    ## Two-Database Durability Split

    Separating canonical durable knowledge (`state/knowledge.sqlite`) from derived retrieval indexes (`.cache/search-index.sqlite`) guarantees that embedding model upgrades or cache wipes never risk user notes, review history, or W3C source anchors.
    """
}
