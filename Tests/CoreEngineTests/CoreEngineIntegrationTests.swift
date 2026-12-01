import CoreEngine
import CoreModels
import Foundation
import IngestionEngine
import LLMBackends
import StorageEngine
import StudyGraphEngine
import Testing

@Suite("CoreEngine End-to-End Integration (All 6 Epics)")
struct CoreEngineIntegrationTests {

    // MARK: - 1. Demo Vault Seeder + Production Factory & Full Vault Lifecycle

    @Test("Production open(vaultURL:) + DemoVaultSeeder creates multi-project workspace with persisted conversations idempotently")
    func demoSeederAndVaultLifecycle() async throws {
        let vaultURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("oln-demo-vault-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: vaultURL) }

        let engine = try OpenLearningCoreEngine.open(
            vaultURL: vaultURL,
            apiKeyStore: InMemoryAPIKeyStore(),
            enableMemoryPressureMonitor: false
        )

        let seeded = try await engine.seedDemoVaultIfEmpty()
        #expect(seeded.title == DemoVaultSeeder.starterNotebookTitle)

        // Second call must be strictly idempotent
        let secondCall = try await engine.seedDemoVaultIfEmpty()
        #expect(secondCall.id == seeded.id)

        // Verify 2 Projects: "Systems Engineering" (2 notebooks) & "AI & Local Retrieval" (1 notebook)
        let projects = try await engine.listProjects()
        #expect(projects.count == 2)
        let systemsProject = try #require(projects.first(where: { $0.name == DemoVaultSeeder.systemsProjectName }))
        let aiProject = try #require(projects.first(where: { $0.name == DemoVaultSeeder.aiRetrievalProjectName }))
        #expect(systemsProject.iconName == "cpu")
        #expect(systemsProject.accentColorHex == "#3B82F6")
        #expect(aiProject.iconName == "sparkles")
        #expect(aiProject.accentColorHex == "#10B981")

        let systemsNotebooks = try await engine.listNotebookEntities(projectID: systemsProject.id)
        let aiNotebooks = try await engine.listNotebookEntities(projectID: aiProject.id)
        #expect(systemsNotebooks.count == 2)
        #expect(aiNotebooks.count == 1)
        #expect(seeded.projectID == systemsProject.id)

        let notebooks = try await engine.listNotebooks()
        #expect(notebooks.count == 3)
        let starterDTO = try #require(notebooks.first(where: { $0.id == seeded.id }))
        #expect(starterDTO.projectID == systemsProject.id)
        #expect(starterDTO.iconName == "cpu")
        #expect(starterDTO.accentColorHex == "#3B82F6")
        #expect(starterDTO.summary == "Actor isolation, structured concurrency, SQLite WAL & FTS5 internals.")
        #expect(starterDTO.sourceCount == 2)
        #expect(starterDTO.noteCount == 2)
        #expect(starterDTO.dueCardCount == 3)
        #expect(starterDTO.staleSourceCount == 1)

        let posixDTO = try #require(notebooks.first(where: { $0.title == DemoVaultSeeder.posixNotebookTitle }))
        #expect(posixDTO.iconName == "terminal")
        #expect(posixDTO.accentColorHex == "#8B5CF6")
        #expect(posixDTO.summary == "Process-group teardown, Mode A isolation, and CLI sandboxing.")

        let hybridDTO = try #require(notebooks.first(where: { $0.title == DemoVaultSeeder.hybridRetrievalNotebookTitle }))
        #expect(hybridDTO.iconName == "sparkles")
        #expect(hybridDTO.accentColorHex == "#10B981")
        #expect(hybridDTO.summary == "Local BM25 + SIMD embeddings and Reciprocal Rank Fusion.")

        // Verify Notebook 1 has 2 rich persisted Conversations (pinned first, with real verified [C#] citations!)
        let starterConversations = try await engine.listConversations(notebookID: seeded.id)
        #expect(starterConversations.count == 2)
        #expect(starterConversations[0].isPinned == true)
        #expect(starterConversations[0].title == "Actor Reentrancy & Suspension Invariants")
        #expect(starterConversations[0].messageCount == 4)
        #expect(starterConversations[1].isPinned == false)
        #expect(starterConversations[1].title == "SQLite WAL Reader Concurrency")
        #expect(starterConversations[1].messageCount == 2)

        let conv1Messages = try await engine.loadConversationMessages(conversationID: starterConversations[0].id)
        #expect(conv1Messages.count == 4)
        #expect(conv1Messages[0].role == .user)
        #expect(conv1Messages[1].role == .assistant)
        #expect(!conv1Messages[1].verifiedCitations.isEmpty)
        let resolvedSeededCite = try await engine.resolveCitation(chunkID: conv1Messages[1].verifiedCitations[0].chunkID)
        #expect(resolvedSeededCite.sourceID == conv1Messages[1].verifiedCitations[0].sourceID)

        // Verify Notebook 2 ("POSIX Process Groups & Sandboxing") & Notebook 3 ("Hybrid FTS5 & Vector RRF Notes")
        let posixNotebook = try #require(systemsNotebooks.first(where: { $0.title == DemoVaultSeeder.posixNotebookTitle }))
        #expect(try await engine.listSourceEntities(notebookID: posixNotebook.id).count == 1)
        #expect(try await engine.listNotes(notebookID: posixNotebook.id).count == 1)

        let aiNotebook = try #require(aiNotebooks.first)
        #expect(aiNotebook.title == DemoVaultSeeder.hybridRetrievalNotebookTitle)
        #expect(try await engine.listSourceEntities(notebookID: aiNotebook.id).count == 1)
        #expect(try await engine.listNotes(notebookID: aiNotebook.id).count == 1)
        #expect(try await engine.listConcepts(notebookID: aiNotebook.id).count == 2)
        let aiConversations = try await engine.listConversations(notebookID: aiNotebook.id)
        #expect(aiConversations.count == 1)
        #expect(aiConversations[0].messageCount == 2)

        // 2 Pinned Tier 1 Docs with canonical Markdown snapshots on disk
        let sources = try await engine.listSourceEntities(notebookID: seeded.id)
        #expect(sources.count == 2)
        #expect(sources.allSatisfy { $0.trustTier == .pinnedAuthoritative })
        for source in sources {
            let md = try await engine.loadSourceSnapshotMarkdown(sourceID: source.id)
            #expect(md.count > 200)
        }

        // 2 Markdown notes with [[wikilinks]] & verified [^cite_...] W3C SourceAnchors
        let notes = try await engine.listNotes(notebookID: seeded.id)
        #expect(notes.count == 2)
        for note in notes {
            let doc = try await engine.loadNoteContent(noteID: note.id)
            #expect(!doc.wikilinks.isEmpty)
            #expect(!doc.citations.isEmpty)
            #expect(!doc.anchors.isEmpty)
        }

        // 6 Concepts spanning Mastered, Consolidating, Fragile, Unexplored, and Stale
        let concepts = try await engine.listConcepts(notebookID: seeded.id)
        #expect(concepts.count == 6)
        let masteryStates = Set(concepts.map(\.cachedMasteryState))
        #expect(masteryStates.contains(.mastered))
        #expect(masteryStates.contains(.consolidating))
        #expect(masteryStates.contains(.fragile))
        #expect(masteryStates.contains(.unexplored))
        #expect(concepts.contains(where: { $0.hasStaleAnchors }))

        let edges = try await engine.listGraphEdges(notebookID: seeded.id)
        #expect(edges.contains(where: { $0.edgeType == .prerequisiteOf }))
        #expect(edges.contains(where: { $0.edgeType == .contrastsWith }))

        // 5 active FSRS-6 flashcards (3 due today, 1 with realistic stale_pending_review diff)
        let activeCards = try await engine.knowledgeStore.listStudyItems(notebookID: seeded.id, status: .active)
        #expect(activeCards.count == 5)
        let dueQueue = try await engine.fetchScheduledDailyQueue(notebookID: seeded.id)
        #expect(dueQueue.count == 3)
        #expect(dueQueue.allSatisfy { $0.intervalPreviews.count == 4 })

        let staleDiffs = try await engine.listStaleArtifacts(notebookID: seeded.id)
        #expect(staleDiffs.count == 1)
        #expect(staleDiffs[0].previousQuoteExact != staleDiffs[0].currentQuoteExact)
        #expect(staleDiffs[0].anchor.anchorStatus == .stalePendingReview)

        // 4 staged AI flashcard candidates (including >= 1 triggering Matuschak quality lint warning!)
        let staged = try await engine.listStagedCards(notebookID: seeded.id)
        #expect(staged.count == 4)
        #expect(staged.contains(where: { !$0.qualityLintIssues.isEmpty && $0.qualityLintScore < 1.0 }))
        #expect(staged.contains(where: { $0.qualityLintIssues.isEmpty && $0.qualityLintScore == 1.0 }))

        // 3 quarantined CrawlCandidates in Reading Triage Inbox (0% RAG leakage!)
        let triage = try await engine.listTriageCandidates(notebookID: seeded.id)
        #expect(triage.count == 3)
        #expect(triage.allSatisfy { $0.triageStatus == .pendingTriage })

        let leakageHits = try await engine.instantGroundingRail(
            notebookID: seeded.id,
            query: "SE-0414 flow-sensitive disconnected"
        )
        #expect(leakageHits.allSatisfy { !$0.sourceTitle.contains("SE-0414") })

        // Verify portable vault files on disk
        let fm = FileManager.default
        #expect(fm.fileExists(atPath: vaultURL.appendingPathComponent("state/knowledge.sqlite").path))
        #expect(fm.fileExists(atPath: vaultURL.appendingPathComponent(".cache/search-index.sqlite").path))
        #expect(fm.fileExists(atPath: vaultURL.appendingPathComponent("notebooks/\(seeded.slug)/notebook.toml").path))
    }

    // MARK: - 2. Epic 1: Instant <30ms Grounding Rail, Mode A Streaming, [C#] Validation, seq Replay & Offline Fallback

    @Test("Epic 1: Instant grounding rail (<30 ms), Mode A Q&A streaming, [C#] validation, seq replay, citation resolution & clip-to-note")
    func epic1GroundingQAAndResumableReplay() async throws {
        let harness = try TestEngineHarness.make()
        defer { harness.cleanup() }
        let engine = harness.engine

        let notebook = try await engine.seedDemoVaultIfEmpty()

        // Warm once so NaturalLanguage word-embedding load isn't charged to interactive search latency
        _ = try await engine.instantGroundingRail(notebookID: notebook.id, query: "SQLite WAL")

        let clock = ContinuousClock()
        let start = clock.now
        let rail = try await engine.instantGroundingRail(
            notebookID: notebook.id,
            query: "actor reentrancy await suspension",
            pinnedOnly: true
        )
        let elapsedMs = (clock.now - start).components
        let totalMs = Double(elapsedMs.seconds) * 1000.0 + Double(elapsedMs.attoseconds) / 1e15

        #expect(!rail.isEmpty)
        #expect(rail[0].citationKey == "C1")
        #expect(rail.allSatisfy { $0.trustTier == .pinnedAuthoritative })
        #expect(totalMs < 30.0, "Expected instant grounding rail <30 ms, got \(totalMs) ms")

        // Script Mode A LLM stream emitting valid [C1] AND hallucinated [C99]
        await harness.llmAdapter.setStreamScript([
            .sessionInitialized(sessionID: "sess-1", model: "mock-sonnet"),
            .thinkingDelta("Checking actor reentrancy chunks..."),
            .textDelta("Swift actors remain reentrant across await suspension points [C1]. "),
            .textDelta("Fabricated link test [C99]."),
            .completed(
                sessionID: "sess-1",
                usage: TokenUsage(inputTokens: 210, outputTokens: 48),
                durationMs: 12
            )
        ])

        let started = try await engine.startGroundedRun(
            StartRunRequestDTO(
                notebookID: notebook.id,
                prompt: "How does actor reentrancy work across await?",
                providerKind: .claudeCode,
                effort: .low,
                groundingMode: .pinnedOnly
            )
        )
        #expect(!started.initialGroundingRail.isEmpty)

        // Verify Mode A lockdown was enforced on the adapter request
        var fullEvents: [GroundedAnswerEvent] = []
        for try await event in engine.streamRunEvents(runID: started.runID, afterSeq: 0) {
            fullEvents.append(event)
        }

        let lastRequest = await harness.llmAdapter.lastStreamRequest
        #expect(lastRequest?.trustMode == .closedWorldNoTools)
        #expect(lastRequest?.userPrompt.contains("<source_chunks>") == true)

        // Monotonic seq starting at 1 (.groundingRail) -> ... -> .citationsVerified -> .completed
        let seqs = fullEvents.map(\.seq)
        #expect(seqs == Array(1...fullEvents.count))
        if case .groundingRail(let chips) = fullEvents.first?.payload {
            #expect(!chips.isEmpty)
        } else {
            Issue.record("First event must be .groundingRail")
        }

        // Verify [C99] stripped warning + ONLY valid [C1] verified chip (0 dead links!)
        let strippedWarning = fullEvents.contains { event in
            if case .warning(let code, let msg) = event.payload {
                return code == "stripped_invalid_citations" && msg.contains("C99")
            }
            return false
        }
        #expect(strippedWarning)

        var verifiedChips: [CitationChip] = []
        for event in fullEvents {
            if case .citationsVerified(let chips) = event.payload {
                verifiedChips = chips
            }
        }
        #expect(verifiedChips.count == 1)
        #expect(verifiedChips[0].citationKey == "C1")

        // Verify `seq`-resumable stream replay from `afterSeq: 2` (exact tail, 0 duplicates, 0 gaps)
        var replayedEvents: [GroundedAnswerEvent] = []
        for try await event in engine.streamRunEvents(runID: started.runID, afterSeq: 2) {
            replayedEvents.append(event)
        }
        #expect(replayedEvents.map(\.seq) == Array(3...fullEvents.count))

        // Resolve citation chip to exact Source + full canonical snapshot + charStart..<charEnd
        let resolved = try await engine.resolveCitation(chunkID: verifiedChips[0].chunkID)
        #expect(resolved.sourceID == verifiedChips[0].sourceID)
        #expect(resolved.charEnd > resolved.charStart)
        let sliced = MarkdownSectionProcessor.substring(
            in: resolved.snapshotMarkdown,
            charStart: resolved.charStart,
            charEnd: resolved.charEnd
        )
        #expect(sliced != nil && !(sliced?.isEmpty ?? true))

        // Test Clip-to-Note creating verified W3C SourceAnchor + [^cite_...] footnote
        let clipResult = try await engine.clipSelectionToNote(
            notebookID: notebook.id,
            sourceID: resolved.sourceID,
            quote: "Every await keyword marks a potential suspension point",
            newNoteTitle: "Clipped Suspension Note"
        )
        #expect(clipResult.citationKey.hasPrefix("cite_"))
        #expect(clipResult.updatedMarkdown.contains("[^\(clipResult.citationKey)]"))
        #expect(clipResult.anchor.anchorStatus == .intact)

        // Test graceful offline grounded fallback when provider is unauthenticated
        await harness.llmAdapter.setStreamScript(
            [],
            error: ProviderError.notAuthenticated(provider: .claudeCode, guidance: "Run claude auth login")
        )
        var fallbackEvents: [GroundedAnswerEvent] = []
        for try await event in engine.askGroundedQuestion(
            notebookID: notebook.id,
            question: "How does SQLite WAL handle concurrent readers?"
        ) {
            fallbackEvents.append(event)
        }
        #expect(fallbackEvents.contains {
            if case .warning(let code, _) = $0.payload { return code == "offline_grounded_fallback" }
            return false
        })
        #expect(fallbackEvents.contains {
            if case .citationsVerified(let chips) = $0.payload { return !chips.isEmpty }
            return false
        })
        #expect(fallbackEvents.contains {
            if case .completed = $0.payload { return true }
            return false
        })
    }

    // MARK: - 3. Epic 2: Pin -> Ping 304 -> Upstream Edit -> Targeted Re-Index -> Fuzzy Re-Anchor -> Stale Diff -> Soft FSRS Reset

    @Test("Epic 2: Pin -> Ping 304 -> upstream edit -> SourceSectionsChanged -> fuzzy re-anchor -> stale diff -> soft FSRS reset (<= 3.0 d)")
    func epic2PinPingReanchorAndSoftReset() async throws {
        let harness = try TestEngineHarness.make()
        defer { harness.cleanup() }
        let engine = harness.engine

        let nbDTO = try await engine.createNotebook(CreateNotebookRequestDTO(title: "Living Docs Test"))
        let docURL = "https://docs.example.dev/guide/concurrency.md"

        let v1Markdown = """
        # Concurrency Guide

        ## Unchanged Foundations

        Structured tasks run cooperatively on a shared thread pool without blocking kernel threads.

        ## Default Isolation Policy

        In version 1, modules default to nonisolated execution and require explicit @MainActor annotations on every view controller class.
        """

        await harness.httpTransport.register(
            url: docURL,
            response: .init(etag: "\"etag-v1\"", bodyString: v1Markdown)
        )

        let pinnedDTO = try await engine.pinSource(
            PinSourceRequestDTO(notebookID: nbDTO.id, url: docURL, title: "Concurrency Guide")
        )

        let concept = try await engine.addConcept(
            notebookID: nbDTO.id,
            canonicalName: "Default Isolation Policy",
            slug: "default-isolation-policy"
        )

        // Create verified W3C anchor + high-stability active StudyItem (S = 28.0 d) + Note citing it
        let snapMD = try await engine.loadSourceSnapshotMarkdown(sourceID: pinnedDTO.id)
        let chunks = engine.ingestionService.chunkMarkdown(
            snapMD,
            snapshotID: pinnedDTO.currentSnapshotID!,
            sourceID: pinnedDTO.id,
            notebookID: nbDTO.id,
            trustTier: .pinnedAuthoritative,
            maxTokens: 400,
            headingFilter: nil
        )
        let oldQuote = "In version 1, modules default to nonisolated execution and require explicit @MainActor annotations on every view controller class."
        let targetChunk = try #require(chunks.first(where: { $0.text.contains(oldQuote) }))
        let anchor = engine.studyEngine.verifyAndCreateAnchor(
            quote: oldQuote,
            in: targetChunk,
            snapshotMarkdown: snapMD
        )
        try await engine.knowledgeStore.upsertAnchor(anchor)

        let now = Date()
        let masteredCard = StudyItem(
            notebookID: nbDTO.id,
            itemType: .flashcardQA,
            bloomLevel: .understand,
            enrollmentStatus: .active,
            stalenessStatus: .fresh,
            promptMarkdown: "What is the default module isolation policy in Concurrency Guide?",
            answerMarkdown: "Modules default to nonisolated execution and require explicit @MainActor annotations.",
            conceptIDs: [concept.id],
            anchorIDs: [anchor.id],
            fsrs: FSRSState(
                state: .review,
                difficulty: 4.0,
                stability: 28.0,
                dueAt: now.addingTimeInterval(25 * 86_400),
                lastReviewAt: now.addingTimeInterval(-3 * 86_400),
                reps: 5,
                lapses: 0,
                elapsedDays: 3.0,
                scheduledDays: 28.0
            )
        )
        try await engine.knowledgeStore.upsertStudyItem(masteredCard)

        let noteDoc = try await engine.createNote(
            notebookID: nbDTO.id,
            title: "Isolation Notes",
            markdownBody: "Modules default to nonisolated execution [^cite_iso].\n\n[^cite_iso]: Concurrency Guide",
            conceptIDs: [concept.id],
            initialAnchorBindings: [("cite_iso", anchor.id)]
        )

        // Ping #1: HTTP 304 Not Modified -> 0 parsing, 0 snapshot writes
        let ping304 = try await engine.pingSource(sourceID: pinnedDTO.id)
        #expect(ping304.changed == false)
        #expect(ping304.httpNotModified == true)

        // Upstream substantive change in "Default Isolation Policy" while "Unchanged Foundations" stays identical
        let v2Markdown = """
        # Concurrency Guide

        ## Unchanged Foundations

        Structured tasks run cooperatively on a shared thread pool without blocking kernel threads.

        ## Default Isolation Policy

        Starting in Swift 6.2 approachable concurrency mode, app targets may opt into MainActor-by-default isolation so UI types inherit MainActor automatically unless marked nonisolated.
        """
        await harness.httpTransport.register(
            url: docURL,
            response: .init(etag: "\"etag-v2\"", bodyString: v2Markdown)
        )

        // Ping #2: detects SourceSectionsChanged -> targeted re-index -> W3C fuzzy re-anchoring -> stale_pending_review!
        let pingReport = try await engine.pingSourceWithDiff(sourceID: pinnedDTO.id)
        #expect(pingReport.response.changed == true)
        #expect(pingReport.response.httpNotModified == false)
        #expect(pingReport.response.staleAnchorCount == 1)
        #expect(pingReport.diffSummary?.mutatedHeadings == ["Concurrency Guide > Default Isolation Policy"])
        #expect(pingReport.diffSummary?.unchangedHeadingCount == 2)

        // Verify targeted search index has new v2 content AND preserved unchanged section
        let newHits = try await engine.instantGroundingRail(notebookID: nbDTO.id, query: "approachable concurrency MainActor-by-default")
        #expect(newHits.contains(where: { $0.verbatimExcerpt.contains("approachable concurrency") || $0.headingPath.contains("Default Isolation Policy") }))
        let unchangedHits = try await engine.instantGroundingRail(notebookID: nbDTO.id, query: "shared thread pool without blocking kernel threads")
        #expect(!unchangedHits.isEmpty)

        // Verify downstream staleness propagated to StudyItem, Note, and Concept
        let staleItem = try #require(try await engine.knowledgeStore.fetchStudyItem(id: masteredCard.id))
        #expect(staleItem.stalenessStatus == .stalePendingReview)
        let staleNote = try #require(try await engine.knowledgeStore.fetchNote(id: noteDoc.note.id))
        #expect(staleNote.stalenessStatus == .stalePendingReview)
        let staleConcept = try #require(try await engine.knowledgeStore.fetchConcept(id: concept.id))
        #expect(staleConcept.hasStaleAnchors == true)

        // Verify side-by-side diff via listStaleArtifacts
        let diffs = try await engine.listStaleArtifacts(notebookID: nbDTO.id)
        #expect(diffs.count == 1)
        #expect(diffs[0].previousQuoteExact == oldQuote)
        #expect(diffs[0].currentSectionText.contains("MainActor-by-default"))

        // User-triggered draftStaleCardPatch via Mode A structured JSON
        let scriptedPatch = StaleCardPatchSchema(
            studyItemID: masteredCard.id.canonicalString,
            changeSeverity: .substantiveChange,
            updatedPromptMarkdown: "How does Swift 6.2 approachable concurrency change default isolation for app targets?",
            updatedAnswerMarkdown: "App targets can opt into MainActor-by-default isolation so UI types inherit MainActor unless marked nonisolated.",
            supportingVerbatimQuote: "app targets may opt into MainActor-by-default isolation",
            changeSummary: "Default isolation policy changed substantively in Swift 6.2.",
            recommendedSoftReset: true
        )
        try await harness.llmAdapter.setStructuredResponse(scriptedPatch, schemaHint: "change_severity")

        let draft = try await engine.draftStaleCardPatch(studyItemID: masteredCard.id)
        #expect(draft.usedOfflineFallback == false)
        #expect(draft.patch.changeSeverity == .substantiveChange)
        #expect(draft.patch.recommendedSoftReset == true)

        // User approves substantive update -> soft FSRS reset S_new = min(S, 3.0) + staleness cleared!
        let resolvedItem = try await engine.approveStaleCardUpdate(
            studyItemID: masteredCard.id,
            updatedPrompt: draft.patch.updatedPromptMarkdown,
            updatedAnswer: draft.patch.updatedAnswerMarkdown,
            isSubstantive: true
        )
        #expect(resolvedItem.stalenessStatus == .fresh)
        #expect(resolvedItem.fsrs.stability <= 3.0)
        #expect(resolvedItem.fsrs.state == .relearning)

        let refreshedConcept = try #require(try await engine.knowledgeStore.fetchConcept(id: concept.id))
        #expect(refreshedConcept.hasStaleAnchors == false)

        // Also verify `simulateDocUpdateForDemo` works cleanly offline
        let simReport = try await engine.simulateDocUpdateForDemo(
            sourceID: pinnedDTO.id,
            updatedMarkdown: v2Markdown + "\n\n## Added Demo Section\n\nLive simulated update verifying instant local diffing."
        )
        #expect(simReport.response.changed == true)
        #expect(simReport.diffSummary?.addedHeadings == ["Concurrency Guide > Added Demo Section"])
    }

    // MARK: - 4. Epic 3: Bounded Auto-Crawl -> 0% RAG Leakage -> Promote -> Immediately Searchable

    @Test("Epic 3: Bounded Auto-Crawl quarantines candidates with 0% RAG leakage until promoted")
    func epic3AutoCrawlQuarantineAndPromotion() async throws {
        let harness = try TestEngineHarness.make()
        defer { harness.cleanup() }
        let engine = harness.engine

        let nbDTO = try await engine.createNotebook(CreateNotebookRequestDTO(title: "SQLite Research"))
        let seedURLString = "https://docs.sqlite-lab.test/overview"
        let childURLString = "https://docs.sqlite-lab.test/wal-checkpoints"

        let seedParagraphs = """
        <p>Deep dive into ZirconiumTelemetryAlpha storage architecture, B-tree page frames, pager cache eviction, and atomic journal rollback semantics across POSIX filesystems. Every database page maintains checksummed header pointers so readers inspect immutable snapshots without contending on global exclusive locks during analytical workloads.</p>
        <p>When multiple connections query analytical tables simultaneously, memory-mapped input and output reduces kernel copy overhead while keeping working sets bounded inside desktop application budgets. Schema migrations advance pragma user_version monotonically inside explicit savepoint transactions so partial failures leave durable state intact and recoverable.</p>
        <p>Additional sections detail index selectivity histograms, covering indexes for foreign-key joins, prepared statement reuse across tight loops, and deterministic collation orders for canonical Crockford Base32 identifiers stored as UTF-8 text columns. Query planners evaluate cost estimates across primary keys and secondary covering indexes before choosing nested loops or sorted merge scans.</p>
        <p>Benchmarks on Apple Silicon NVMe storage demonstrate sustained multi-reader throughput exceeding tens of thousands of point lookups per second when statement handles are finalized cleanly and WAL checkpoints stay incremental. Combining structured relational state with portable plain Markdown files ensures human readability alongside strict transactional integrity across years of personal study and engineering research.</p>
        <p>Furthermore, explicit foreign-key enforcement guarantees referential integrity between source snapshots, W3C text quote anchors, study items, and append-only review history logs even under sudden power loss or concurrent background indexing.</p>
        """

        let childParagraphs = """
        <p>Explains ObsidianCheckpointBeta synchronization modes including Passive, Full, Restart, and Truncate behaviors when transferring committed frames from the append-only write-ahead log back into the main database file safely.</p>
        <p>Passive checkpoints copy as many frames as possible without waiting for active readers or writers, avoiding latency spikes during interactive user typing sessions. Full checkpoints wait until writers conclude and attempt to flush every committed frame cleanly. Restart checkpoints additionally wait for straggling readers to catch up before resetting the log cursor back to frame zero.</p>
        <p>Truncate checkpoints reclaim filesystem blocks once every reader advances past the trailing frame boundary, shrinking disk usage after large bulk ingestion jobs finish. Operators should tune wal_autocheckpoint thresholds alongside busy_timeout durations so background ingestion workers cooperate smoothly with foreground user interfaces without starving either lane.</p>
        <p>Diagnostic counters exposed by sqlite3_wal_checkpoint_v2 report total log frames versus successfully checkpointed frames, enabling deterministic telemetry alerts whenever long-lived read transactions pin old snapshots. Careful transaction scoping ensures read transactions close promptly after hydrating view models, allowing WAL files to stay compact and cache-friendly on laptops with constrained unified memory.</p>
        <p>Finally, separating ephemeral derived vector caches from canonical relational ledgers means any checkpoint anomaly or embedding upgrade never endangers user flashcards, concept graphs, or verbatim source annotations.</p>
        """

        let seedHTML = """
        <!doctype html>
        <html>
        <head><title>SQLite Lab Overview</title></head>
        <body>
            <main>
                <h1>SQLite Lab Overview</h1>
                \(seedParagraphs)
                <a href="\(childURLString)">WAL Checkpoints Deep Dive</a>
            </main>
        </body>
        </html>
        """

        let childHTML = """
        <!doctype html>
        <html>
        <head><title>WAL Checkpoints Deep Dive</title></head>
        <body>
            <main>
                <h1>WAL Checkpoints Deep Dive</h1>
                \(childParagraphs)
            </main>
        </body>
        </html>
        """

        await harness.httpTransport.register(
            url: seedURLString,
            response: .init(contentType: "text/html; charset=utf-8", bodyString: seedHTML)
        )
        await harness.httpTransport.register(
            url: childURLString,
            response: .init(contentType: "text/html; charset=utf-8", bodyString: childHTML)
        )

        var discoveredCandidates: [CrawlCandidate] = []
        var completedJob: CrawlJob?
        for try await event in engine.startAutoCrawl(
            notebookID: nbDTO.id,
            seedURL: URL(string: seedURLString)!,
            mode: .docTree,
            maxDepth: 1,
            maxPages: 5,
            relevanceThreshold: 0.0
        ) {
            switch event {
            case .candidateDiscovered(let candidate):
                discoveredCandidates.append(candidate)
            case .completed(let job):
                completedJob = job
            default:
                break
            }
        }

        #expect(completedJob?.status == .completed)
        #expect(discoveredCandidates.count == 2)
        #expect(discoveredCandidates.allSatisfy { $0.triageStatus == .pendingTriage })

        // Verify 0% RAG leakage while candidates are quarantined in `.pendingTriage`!
        let prePromoteRail = try await engine.instantGroundingRail(
            notebookID: nbDTO.id,
            query: "ZirconiumTelemetryAlpha ObsidianCheckpointBeta"
        )
        #expect(prePromoteRail.isEmpty)

        let triageList = try await engine.listTriageCandidates(notebookID: nbDTO.id)
        #expect(triageList.count == 2)

        // Promote first candidate -> immediately indexed and searchable!
        let firstCandidate = try #require(triageList.first(where: { $0.canonicalURL == seedURLString }))
        let promoted = try await engine.triageCandidate(
            candidateID: firstCandidate.id,
            action: .promoteSupplemental
        )
        #expect(promoted.triageStatus == .promotedSupplemental)

        let postPromoteRail = try await engine.instantGroundingRail(
            notebookID: nbDTO.id,
            query: "ZirconiumTelemetryAlpha"
        )
        #expect(!postPromoteRail.isEmpty)
        #expect(postPromoteRail[0].trustTier == .supplementalReading)

        // Second candidate still quarantined -> strictly 0% RAG leakage from unpromoted child page!
        let stillQuarantinedHits = try await engine.instantGroundingRail(
            notebookID: nbDTO.id,
            query: "ObsidianCheckpointBeta"
        )
        #expect(stillQuarantinedHits.allSatisfy {
            $0.sourceTitle != "WAL Checkpoints Deep Dive"
                && !$0.verbatimExcerpt.contains("ObsidianCheckpointBeta")
        })

        // Mute domain via triage and verify mobile inbox capture blocks muted host
        let secondCandidate = try #require(triageList.first(where: { $0.canonicalURL == childURLString }))
        let muted = try await engine.triageCandidate(candidateID: secondCandidate.id, action: .muteDomain)
        #expect(muted.triageStatus == .domainMuted)

        await #expect(throws: DomainError.self) {
            _ = try await engine.captureInboxURL(
                InboxCaptureRequestDTO(
                    url: "https://docs.sqlite-lab.test/another-page",
                    targetNotebookID: nbDTO.id
                )
            )
        }
    }

    // MARK: - 5. Epic 4: Card Drafting -> Staging Queue -> Matuschak Lint -> FSRS-6 Review -> Multi-Device ULID Sync (<4h Dedupe) -> Mastery Frontier

    @Test("Epic 4: Card drafting, PromptCache memoization, Matuschak lint, FSRS-6 review, multi-device ULID sync (<4h dedupe) & Mastery Summary")
    func epic4CardStagingReviewSyncAndMastery() async throws {
        let harness = try TestEngineHarness.make()
        defer { harness.cleanup() }
        let engine = harness.engine

        let nbDTO = try await engine.createNotebook(CreateNotebookRequestDTO(title: "FSRS Mastery Lab"))
        let source = try await engine.pinMarkdownSource(
            notebookID: nbDTO.id,
            title: "FSRS-6 Algorithm Spec",
            markdown: """
            # FSRS-6 Spec

            ## Power-Law Forgetting Curve

            FSRS-6 models retrievability with a trainable power-law decay parameter w20 so memory decay adapts to individual learners while normalizing R(S, S) = 0.90.

            ## Same-Session Deduplication

            Multi-device sync replays append-only client-ULID ReviewEvents sorted by (reviewedAt, id) and collapses overlapping reviews within 4 hours on the same card.
            """
        )

        let concept = try await engine.addConcept(
            notebookID: nbDTO.id,
            canonicalName: "FSRS-6 Scheduling",
            slug: "fsrs-6-scheduling"
        )

        // 1. Upfront turn estimator
        let estimate = try await engine.estimateStudyPackTurns(sourceID: source.id, targetCardCount: 6)
        #expect(estimate.estimatedTurns >= 1)
        #expect(estimate.displayLabel.contains("Claude"))

        // 2. Script Mode A FlashcardBatchSchema (1 crisp card + 1 vague/long lint-warning card)
        let batch = FlashcardBatchSchema(
            cards: [
                DraftedFlashcard(
                    itemType: .flashcardQA,
                    bloomLevel: .understand,
                    conceptSlug: "fsrs-6-scheduling",
                    promptMarkdown: "What role does parameter `w20` play in the FSRS-6 forgetting curve?",
                    answerMarkdown: "It acts as a trainable power-law forgetting decay exponent while preserving R(S, S) = 0.90.",
                    chunkID: "C1",
                    verbatimQuote: "FSRS-6 models retrievability with a trainable power-law decay parameter w20"
                ),
                DraftedFlashcard(
                    itemType: .flashcardQA,
                    bloomLevel: .remember,
                    conceptSlug: "fsrs-6-scheduling",
                    promptMarkdown: "Explain everything about FSRS-6 and spaced repetition?",
                    answerMarkdown: String(repeating: "Overly verbose multi-topic dump that violates Matuschak tractability. ", count: 8),
                    chunkID: "C1",
                    verbatimQuote: "Multi-device sync replays append-only client-ULID ReviewEvents"
                )
            ]
        )
        try await harness.llmAdapter.setStructuredResponse(batch, schemaHint: "verbatim_quote")

        let drafted = try await engine.draftFlashcardsForSource(sourceID: source.id, targetCardCount: 2)
        #expect(drafted.usedOfflineFallback == false)
        #expect(drafted.cacheHit == false)
        #expect(drafted.stagedItems.count == 2)
        #expect(drafted.stagedItems.allSatisfy { $0.enrollmentStatus == .stagedCandidate })

        // Active queue MUST still be empty (0 cards bypassed Card Staging Queue!)
        let queueBeforeApproval = try await engine.fetchScheduledDailyQueue(notebookID: nbDTO.id)
        #expect(queueBeforeApproval.isEmpty)

        // Verify Matuschak linter flagged card #2 and passed card #1
        let cleanCard = try #require(drafted.stagedItems.first(where: { $0.qualityLintIssues.isEmpty }))
        let lintedCard = try #require(drafted.stagedItems.first(where: { !$0.qualityLintIssues.isEmpty }))
        #expect(cleanCard.qualityLintScore == 1.0)
        #expect(lintedCard.qualityLintScore < 1.0)

        // Verify PromptCache memoization returns cached batch with 0 additional LLM calls
        let callsBeforeCache = await harness.llmAdapter.structuredCallCount
        let cachedRun = try await engine.draftFlashcardsForSource(sourceID: source.id, targetCardCount: 2)
        let callsAfterCache = await harness.llmAdapter.structuredCallCount
        #expect(cachedRun.cacheHit == true)
        #expect(callsAfterCache == callsBeforeCache)

        // Reject the extra duplicate staged cards and linted card; activate the clean card
        for item in cachedRun.stagedItems {
            _ = try await engine.rejectStagedCard(studyItemID: item.id)
        }
        _ = try await engine.rejectStagedCard(studyItemID: lintedCard.id)

        let activated = try await engine.approveStagedCard(studyItemID: cleanCard.id)
        #expect(activated.enrollmentStatus == .active)

        // 3. Commit FSRS-6 Review -> verify synchronous Concept mastery & Brier score update
        let t0 = Date(timeIntervalSince1970: 1_750_000_000)
        let commit = try await engine.commitReview(
            studyItemID: activated.id,
            rating: .good,
            preConfidence: 0.95,
            durationMs: 3200,
            origin: .macDailyQueue,
            now: t0
        )
        #expect(commit.updatedItem.fsrs.reps == 1)
        #expect(commit.updatedItem.fsrs.stability > 0.0)
        #expect(commit.masterySummary.rollingBrierScore != nil)
        let updatedConcept = try #require(commit.updatedConcepts.first(where: { $0.id == concept.id }))
        #expect(updatedConcept.activeItemCount == 1)
        #expect(updatedConcept.cachedMasteryState != .unexplored)

        // 4. Multi-device conflict-free ULID sync with duplicate ULID + <4h same-session dedupe + later valid review
        let sameSessionMobileEvent = ReviewEvent(
            id: .generate(at: t0.addingTimeInterval(25 * 60)), // 25 min later (< 4h!)
            studyItemID: activated.id,
            notebookID: nbDTO.id,
            reviewedAt: t0.addingTimeInterval(25 * 60),
            deviceID: "iphone-pwa",
            reviewOrigin: .pwaOfflineSync,
            rating: .easy,
            preConfidence: 0.95,
            durationMs: 2100
        )
        let day3MobileEvent = ReviewEvent(
            id: .generate(at: t0.addingTimeInterval(3 * 86_400)), // 3 days later (valid!)
            studyItemID: activated.id,
            notebookID: nbDTO.id,
            reviewedAt: t0.addingTimeInterval(3 * 86_400),
            deviceID: "iphone-pwa",
            reviewOrigin: .pwaOfflineSync,
            rating: .good,
            preConfidence: 0.95,
            durationMs: 2400
        )

        let syncResult = try await engine.syncReviewEvents(
            ReviewSyncRequestDTO(
                deviceID: "iphone-pwa",
                events: [commit.event, sameSessionMobileEvent, day3MobileEvent]
            )
        )
        #expect(syncResult.duplicateEventIDs == [commit.event.id])
        #expect(Set(syncResult.acceptedEventIDs) == Set([sameSessionMobileEvent.id, day3MobileEvent.id]))
        #expect(syncResult.deduplicatedSameSessionEventIDs.contains(sameSessionMobileEvent.id))
        #expect(syncResult.updatedStudyItems.count == 1)
        #expect(syncResult.updatedStudyItems[0].fsrs.reps == 2) // t0 + day3 (25-min overlap collapsed!)

        let summary = try await engine.fetchMasterySummary(notebookID: nbDTO.id)
        #expect(summary.totalConcepts == 1)
        #expect(summary.forecast7DayReviews.count == 7)
        #expect(summary.forecast30DayReviews.count == 30)

        let backup = try await engine.exportJSONLBackup()
        #expect(backup.appendedReviewEventCount == 3)
        #expect(FileManager.default.fileExists(atPath: backup.reviewEventsURL.path))
    }

    // MARK: - 6. Epic 5: Notes, [[wikilinks]], Backlinks, Prerequisite DAG, 2-Hop Ego View & Bottleneck BFS

    @Test("Epic 5: Notes, [[wikilinks]], backlinks, Prerequisite DAG, 2-Hop Ego layout & Bottleneck BFS")
    func epic5NotesWikilinksAndPedagogicalGraph() async throws {
        let harness = try TestEngineHarness.make()
        defer { harness.cleanup() }
        let engine = harness.engine

        let nbDTO = try await engine.createNotebook(CreateNotebookRequestDTO(title: "Graph Topology Lab"))

        // Build Concept chain: Foundation (Fragile) -> Middle (Consolidating) -> TargetGoal (Unexplored)
        let cFoundation = try await engine.addConcept(notebookID: nbDTO.id, canonicalName: "Memory Safety", slug: "memory-safety")
        let cMiddle = try await engine.addConcept(notebookID: nbDTO.id, canonicalName: "Actor Isolation", slug: "actor-isolation")
        let cGoal = try await engine.addConcept(notebookID: nbDTO.id, canonicalName: "Distributed Actors", slug: "distributed-actors")
        let cContrast = try await engine.addConcept(notebookID: nbDTO.id, canonicalName: "Mutex Locks", slug: "mutex-locks")

        var fragileFoundation = cFoundation
        fragileFoundation.cachedMasteryState = .fragile
        fragileFoundation.cachedRetrievability = 0.45
        try await engine.knowledgeStore.upsertConcept(fragileFoundation)

        var consolidatingMiddle = cMiddle
        consolidatingMiddle.cachedMasteryState = .consolidating
        consolidatingMiddle.cachedRetrievability = 0.82
        try await engine.knowledgeStore.upsertConcept(consolidatingMiddle)

        _ = try await engine.addGraphEdge(
            notebookID: nbDTO.id,
            from: GraphNodeRef(kind: .concept, id: cFoundation.id),
            to: GraphNodeRef(kind: .concept, id: cMiddle.id),
            edgeType: .prerequisiteOf
        )
        _ = try await engine.addGraphEdge(
            notebookID: nbDTO.id,
            from: GraphNodeRef(kind: .concept, id: cMiddle.id),
            to: GraphNodeRef(kind: .concept, id: cGoal.id),
            edgeType: .prerequisiteOf
        )
        _ = try await engine.addGraphEdge(
            notebookID: nbDTO.id,
            from: GraphNodeRef(kind: .concept, id: cMiddle.id),
            to: GraphNodeRef(kind: .concept, id: cContrast.id),
            edgeType: .contrastsWith
        )

        // Notes with [[wikilinks]] and typed `prereq::` shorthand
        let noteA = try await engine.createNote(
            notebookID: nbDTO.id,
            title: "Distributed Actors Sketch",
            markdownBody: "Initial draft about location transparency."
        )
        let noteB = try await engine.createNote(
            notebookID: nbDTO.id,
            title: "Actor Isolation Deep Note",
            markdownBody: """
            prereq:: [[Memory Safety]]
            Leads toward [[Distributed Actors Sketch]] with UniqueNoteTermOmega.
            """
        )

        // Verify backlinks on Note A find Note B with snippet
        let backlinks = try await engine.fetchNoteBacklinks(noteID: noteA.note.id)
        #expect(backlinks.count == 1)
        #expect(backlinks[0].sourceNote.id == noteB.note.id)
        #expect(backlinks[0].contextSnippet?.contains("Distributed Actors Sketch") == true)

        // Verify `.userNote` opt-in RAG toggle
        let withoutNotes = try await engine.instantGroundingRail(
            notebookID: nbDTO.id,
            query: "UniqueNoteTermOmega",
            includeNotes: false
        )
        #expect(withoutNotes.isEmpty)

        let withNotes = try await engine.instantGroundingRail(
            notebookID: nbDTO.id,
            query: "UniqueNoteTermOmega",
            includeNotes: true
        )
        #expect(!withNotes.isEmpty)
        #expect(withNotes[0].trustTier == .userNote)

        // Edit note atomically & verify updated body indexed
        let edited = try await engine.saveNoteContent(
            noteID: noteA.note.id,
            markdown: "Updated body referencing [[Actor Isolation Deep Note]] and UpdatedNoteSentinel42."
        )
        #expect(edited.bodyMarkdown.contains("UpdatedNoteSentinel42"))
        let editedHits = try await engine.instantGroundingRail(
            notebookID: nbDTO.id,
            query: "UpdatedNoteSentinel42",
            includeNotes: true
        )
        #expect(!editedHits.isEmpty)

        // Verify Prerequisite DAG topological layers & Bottleneck BFS
        let bottlenecks = try await engine.findPrerequisiteBottlenecks(
            notebookID: nbDTO.id,
            goalConceptID: cGoal.id
        )
        #expect(bottlenecks == [cFoundation.id])

        let dag = try await engine.fetchPrerequisiteGraph(
            notebookID: nbDTO.id,
            goalConceptID: cGoal.id
        )
        #expect(dag.nodes.allSatisfy { $0.ref.kind == .concept }) // strict 4-node ontology (zero StudyItem nodes)
        let layerByID = Dictionary(uniqueKeysWithValues: dag.nodes.map { ($0.ref.id, $0.layer) })
        #expect((layerByID[cFoundation.id] ?? 99) < (layerByID[cMiddle.id] ?? -1))
        #expect((layerByID[cMiddle.id] ?? 99) < (layerByID[cGoal.id] ?? -1))

        // Verify 2-Hop Ego Graph semantic quadrant positioning around `cMiddle`
        let ego = try await engine.fetchEgoGraph(
            notebookID: nbDTO.id,
            center: GraphNodeRef(kind: .concept, id: cMiddle.id),
            maxHops: 2
        )
        let posByID = Dictionary(uniqueKeysWithValues: ego.nodes.map { ($0.ref.id, $0.position) })
        let centerPos = try #require(posByID[cMiddle.id])
        let prereqPos = try #require(posByID[cFoundation.id])
        let dependentPos = try #require(posByID[cGoal.id])
        let contrastPos = try #require(posByID[cContrast.id])

        #expect(prereqPos.x < centerPos.x)     // Prerequisites on the left
        #expect(dependentPos.x > centerPos.x)  // Dependents on the right
        #expect(contrastPos.y < centerPos.y)   // Contrasts above
    }

    // MARK: - 7. Two-DB Durability (`rebuildSearchIndex` after deleting `.cache/search-index.sqlite`) + `enterDeepIdle()`

    @Test("Binding #1 & §3.5: Deleting .cache/search-index.sqlite and calling rebuildSearchIndex preserves 100% of durable data; enterDeepIdle reaps workers")
    func twoDBDurabilityAndDeepIdle() async throws {
        let harness = try TestEngineHarness.make()
        defer { harness.cleanup() }
        let engine = harness.engine

        let notebook = try await engine.seedDemoVaultIfEmpty()
        let dueQueue = try await engine.fetchScheduledDailyQueue(notebookID: notebook.id)
        let firstCard = try #require(dueQueue.first)
        _ = try await engine.commitReview(studyItemID: firstCard.id, rating: .good, preConfidence: 0.95)

        let notesBefore = try await engine.listNotes(notebookID: notebook.id)
        let conceptsBefore = try await engine.listConcepts(notebookID: notebook.id)
        let reviewsBefore = try await engine.knowledgeStore.listReviewEvents(notebookID: notebook.id, since: nil)
        let staleAnchorsBefore = try await engine.knowledgeStore.listStaleAnchors(notebookID: notebook.id)

        // Physically delete `.cache/search-index.sqlite` (and WAL/SHM sidecars) on disk!
        let searchDBBase = harness.vaultURL.appendingPathComponent(".cache/search-index.sqlite").path
        for suffix in ["", "-wal", "-shm"] {
            if FileManager.default.fileExists(atPath: searchDBBase + suffix) {
                try FileManager.default.removeItem(atPath: searchDBBase + suffix)
            }
        }
        #expect(!FileManager.default.fileExists(atPath: searchDBBase))

        // Rebuild disposable index cleanly from canonical disk + state/knowledge.sqlite
        let rebuild = try await engine.rebuildSearchIndex()
        #expect(FileManager.default.fileExists(atPath: searchDBBase))
        #expect(rebuild.indexedSourceCount == 4)
        #expect(rebuild.indexedNoteCount == 4)
        #expect(rebuild.indexedChunkCount >= 6)
        #expect(rebuild.updatedConceptEmbeddings == 8)

        // Verify Projects & Persistent Conversations survived deleting `.cache/search-index.sqlite` untouched
        #expect(try await engine.listProjects().count == 2)
        #expect(try await engine.listConversations(notebookID: notebook.id).count == 2)

        // Verify search works identically after rebuild
        let hitsAfterRebuild = try await engine.instantGroundingRail(
            notebookID: notebook.id,
            query: "Write-Ahead Logging concurrent readers"
        )
        #expect(!hitsAfterRebuild.isEmpty)

        // Verify 100% of durable data in `state/knowledge.sqlite` survived untouched
        let notesAfter = try await engine.listNotes(notebookID: notebook.id)
        let conceptsAfter = try await engine.listConcepts(notebookID: notebook.id)
        let reviewsAfter = try await engine.knowledgeStore.listReviewEvents(notebookID: notebook.id, since: nil)
        let staleAnchorsAfter = try await engine.knowledgeStore.listStaleAnchors(notebookID: notebook.id)

        #expect(notesAfter.count == notesBefore.count)
        #expect(conceptsAfter.count == conceptsBefore.count)
        #expect(reviewsAfter.count == reviewsBefore.count)
        #expect(staleAnchorsAfter.count == staleAnchorsBefore.count)

        // Warm up CLI worker -> call enterDeepIdleWithReport() -> verify workers reaped & embedder unloaded
        try await engine.orchestrator.warmUpWorker(provider: .claudeCode, notebookID: notebook.id)
        #expect(await harness.llmAdapter.activeWarmWorkerCount() == 1)

        let idleReport = await engine.enterDeepIdleWithReport()
        #expect(idleReport.reapedWarmWorkersBefore == 1)
        #expect(idleReport.activeWarmWorkersAfter == 0)
        #expect(idleReport.embedderUnloaded == true)
        #expect(idleReport.databasesShrunk == true)
        #expect(await harness.llmAdapter.activeWarmWorkerCount() == 0)

        // Verify BYOK Direct API key setup & provider switching
        try await engine.setDirectAPIKey(provider: .openAI, apiKey: "sk-test-byok-key")
        await engine.setSelectedProvider(providerKind: .directAPI, modelID: "gpt-4.1-mini", effort: .medium, directAPIProvider: .openAI)
        let selection = await engine.currentProviderSelection()
        #expect(selection.providerKind == .directAPI)
        #expect(selection.directAPIProvider == .openAI)
        #expect(selection.modelID == "gpt-4.1-mini")
        #expect(try await harness.apiKeyStore.apiKey(for: .openAI) == "sk-test-byok-key")
    }

    // MARK: - 8. Projects & Persistent Conversations Surviving App Restart (Reopening Engine on Same Vault)

    @Test("Projects CRUD, moveNotebook, Conversation auto-titling, pin/rename/delete & full persistence across engine reopen")
    func projectsAndPersistentConversationsSurviveRestart() async throws {
        let harness = try TestEngineHarness.make()
        defer { harness.cleanup() }
        let engine = harness.engine

        // 1. Create 2 Projects & assign notebooks
        let projA = try await engine.createProject(
            name: "Distributed Systems",
            summary: "Consensus, replication, and WAL durability.",
            iconName: "network",
            accentColorHex: "#6366F1"
        )
        let projB = try await engine.createProject(
            name: "Compiler Design",
            summary: "SSA IR, register allocation, and borrowing.",
            iconName: "hammer",
            accentColorHex: "#F59E0B"
        )

        let nbA = try await engine.createNotebook(
            CreateNotebookRequestDTO(title: "Raft & WAL Notes", projectID: projA.id)
        )
        let nbB = try await engine.createNotebook(
            CreateNotebookRequestDTO(title: "SSA Optimization", projectID: projB.id)
        )
        #expect(nbA.projectID == projA.id)
        #expect(try await engine.listNotebookEntities(projectID: projA.id).map(\.id) == [nbA.id])
        #expect(try await engine.listNotebookEntities(projectID: projB.id).map(\.id) == [nbB.id])

        // Pin authoritative doc to nbA so grounded Q&A retrieves real chunks
        let raftSource = try await engine.pinMarkdownSource(
            notebookID: nbA.id,
            title: "Raft Consensus Paper Notes",
            markdown: """
            # Raft Consensus

            ## Leader Election & Term Monotonicity

            Raft guarantees Election Safety: at most one leader can be elected in a given term by requiring candidates to win votes from a strict majority quorum.

            ## Log Matching Property

            If two logs contain an entry with the same index and term, then the logs are identical in all entries up through the given index.
            """
        )

        // 2. Create a conversation with default "New Conversation" title -> verify auto-titling & live persistence
        let conv1 = try await engine.createConversation(
            notebookID: nbA.id,
            groundingMode: .pinnedOnly,
            selectedSourceIDs: [raftSource.id]
        )
        #expect(conv1.title == "New Conversation")
        #expect(conv1.projectID == projA.id)
        #expect(conv1.messageCount == 0)

        await harness.llmAdapter.setStreamScript([
            .sessionInitialized(sessionID: "sess-raft-42", model: "mock-sonnet"),
            .textDelta("Raft guarantees Election Safety by requiring a strict majority quorum per term [C1] [C99]."),
            .completed(
                sessionID: "sess-raft-42",
                usage: TokenUsage(inputTokens: 180, outputTokens: 28),
                durationMs: 14
            )
        ])

        var turn1Events: [GroundedAnswerEvent] = []
        for try await event in engine.askGroundedQuestion(
            notebookID: nbA.id,
            question: "How does Raft guarantee Election Safety across terms?",
            groundingMode: .pinnedOnly,
            selectedSourceIDs: [raftSource.id],
            conversationID: conv1.id
        ) {
            turn1Events.append(event)
        }
        #expect(turn1Events.contains {
            if case .completed = $0.payload { return true }
            return false
        })

        let convAfterTurn1 = try #require(try await engine.fetchConversation(id: conv1.id))
        #expect(convAfterTurn1.title == "How does Raft guarantee Election Safety across terms?")
        #expect(convAfterTurn1.messageCount == 2)
        #expect(convAfterTurn1.providerSessionID == "sess-raft-42")
        #expect(convAfterTurn1.lastMessagePreview.contains("Election Safety"))

        let messagesAfterTurn1 = try await engine.loadConversationMessages(conversationID: conv1.id)
        #expect(messagesAfterTurn1.count == 2)
        #expect(messagesAfterTurn1[0].role == .user)
        #expect(messagesAfterTurn1[0].contentMarkdown == "How does Raft guarantee Election Safety across terms?")
        #expect(messagesAfterTurn1[1].role == .assistant)
        #expect(messagesAfterTurn1[1].contentMarkdown.contains("[C1]"))
        #expect(!messagesAfterTurn1[1].contentMarkdown.contains("[C99]"))
        #expect(messagesAfterTurn1[1].verifiedCitations.count == 1)
        #expect(messagesAfterTurn1[1].verifiedCitations[0].citationKey == "C1")
        #expect(!messagesAfterTurn1[1].retrievedChips.isEmpty)
        #expect(messagesAfterTurn1[1].railLatencyMs != nil)
        #expect(messagesAfterTurn1[1].totalLatencyMs == 14)
        #expect(messagesAfterTurn1[1].warningMessage?.contains("C99") == true)

        // 3. Second turn using offline local grounded fallback -> verifies fallback persistence + preserved title + auto session resume!
        await harness.llmAdapter.setStreamScript(
            [],
            error: ProviderError.notAuthenticated(provider: .claudeCode, guidance: "Sign in to Claude")
        )
        for try await _ in engine.askGroundedQuestion(
            notebookID: nbA.id,
            question: "What is the Log Matching Property?",
            groundingMode: .pinnedOnly,
            selectedSourceIDs: [raftSource.id],
            conversationID: conv1.id
        ) {}

        // Verify the provider adapter automatically received the prior persisted `providerSessionID`
        #expect(await harness.llmAdapter.lastStreamRequest?.sessionID == "sess-raft-42")

        let convAfterTurn2 = try #require(try await engine.fetchConversation(id: conv1.id))
        #expect(convAfterTurn2.title == "How does Raft guarantee Election Safety across terms?") // NOT overwritten!
        #expect(convAfterTurn2.messageCount == 4)

        let messagesAfterTurn2 = try await engine.loadConversationMessages(conversationID: conv1.id)
        #expect(messagesAfterTurn2.count == 4)
        #expect(messagesAfterTurn2[2].role == .user)
        #expect(messagesAfterTurn2[3].role == .assistant)
        #expect(messagesAfterTurn2[3].providerLabel == "Local Grounded Fallback")
        #expect(messagesAfterTurn2[3].warningMessage?.contains("No authenticated LLM provider") == true)
        #expect(!messagesAfterTurn2[3].verifiedCitations.isEmpty)

        // 4. Create a second conversation, rename, pin, move notebook between projects
        let conv2 = try await engine.createConversation(notebookID: nbA.id, title: "Quorum Sizing")
        let renamedConv1 = try await engine.renameConversation(conversationID: conv1.id, title: "Raft Election & Log Safety")
        #expect(renamedConv1.title == "Raft Election & Log Safety")

        let pinnedConv1 = try await engine.setConversationPinned(conversationID: conv1.id, isPinned: true)
        #expect(pinnedConv1.isPinned == true)
        // Even if conv2 is touched after conv1, pinned conv1 sorts first!
        _ = try await engine.renameConversation(conversationID: conv2.id, title: "Quorum Sizing Notes")
        let orderedConvs = try await engine.listConversations(notebookID: nbA.id)
        #expect(orderedConvs.map(\.id) == [conv1.id, conv2.id])

        // Move nbA from projA -> projB and verify conversations follow projB!
        let movedNbA = try await engine.moveNotebook(notebookID: nbA.id, toProjectID: projB.id)
        #expect(movedNbA.projectID == projB.id)
        #expect(try await engine.listNotebookEntities(projectID: projA.id).isEmpty)
        #expect(Set(try await engine.listNotebookEntities(projectID: projB.id).map(\.id)) == Set([nbA.id, nbB.id]))
        #expect(try await engine.listConversations(projectID: projB.id).map(\.id) == [conv1.id, conv2.id])

        // 5. Simulate full app restart: shutdown current engine & open a brand-new engine against the SAME vault!
        await engine.shutdown()
        let reopenedEngine = try OpenLearningCoreEngine.open(
            vaultURL: harness.vaultURL,
            apiKeyStore: InMemoryAPIKeyStore(),
            enableMemoryPressureMonitor: false
        )
        defer { Task { await reopenedEngine.shutdown() } }

        let persistedProjects = try await reopenedEngine.listProjects()
        #expect(persistedProjects.count == 2)
        #expect(Set(persistedProjects.map(\.name)) == Set(["Distributed Systems", "Compiler Design"]))

        let persistedNotebooksInB = try await reopenedEngine.listNotebookEntities(projectID: projB.id)
        #expect(Set(persistedNotebooksInB.map(\.id)) == Set([nbA.id, nbB.id]))

        let persistedConvs = try await reopenedEngine.listConversations(notebookID: nbA.id)
        #expect(persistedConvs.map(\.id) == [conv1.id, conv2.id])
        #expect(persistedConvs[0].title == "Raft Election & Log Safety")
        #expect(persistedConvs[0].isPinned == true)
        #expect(persistedConvs[0].messageCount == 4)
        #expect(persistedConvs[0].providerSessionID == "sess-raft-42")

        let persistedMessages = try await reopenedEngine.loadConversationMessages(conversationID: conv1.id)
        #expect(persistedMessages.count == 4)
        #expect(persistedMessages[1].verifiedCitations.count == 1)
        #expect(persistedMessages[3].providerLabel == "Local Grounded Fallback")

        // Verify saved citation chips resolve cleanly IMMEDIATELY after restart (both by chunkID and by chip!)
        let savedChip = persistedMessages[1].verifiedCitations[0]
        let resolvedByID = try await reopenedEngine.resolveCitation(chunkID: savedChip.chunkID)
        let resolvedByChip = try await reopenedEngine.resolveCitation(chip: savedChip)
        #expect(resolvedByID.sourceID == raftSource.id)
        #expect(resolvedByChip.sourceID == raftSource.id)
        #expect(resolvedByChip.snapshotMarkdown.contains("Election Safety"))

        // 6. Verify deleteConversation cascades messages & deleteProject detaches notebooks cleanly
        try await reopenedEngine.deleteConversation(conversationID: conv1.id)
        #expect(try await reopenedEngine.fetchConversation(id: conv1.id) == nil)
        #expect(try await reopenedEngine.knowledgeStore.listConversationMessages(conversationID: conv1.id).isEmpty)

        try await reopenedEngine.deleteProject(id: projB.id)
        #expect(try await reopenedEngine.fetchProject(id: projB.id) == nil)
        let detachedAfterDelete = try #require(try await reopenedEngine.fetchNotebook(id: nbA.id))
        #expect(detachedAfterDelete.projectID == nil)
    }

    // MARK: - 9. Per-Turn Model Switching, Session Safety & Conversation Model Persistence

    @Test("Model toggle in chat passes exact modelID into TurnRequest, resets stale CLI session on switch, and persists model & per-turn providerLabel")
    func chatModelTogglePersistenceAndSessionSafety() async throws {
        let harness = try TestEngineHarness.make()
        defer { harness.cleanup() }
        let engine = harness.engine

        // Register a second mock provider (.antigravity) alongside .claudeCode
        let antigravityAdapter = MockCoreLLMAdapter(kind: .antigravity)
        await engine.orchestrator.register(adapter: antigravityAdapter, for: .antigravity)

        let nbDTO = try await engine.createNotebook(CreateNotebookRequestDTO(title: "Model Toggle Test"))
        let source = try await engine.pinMarkdownSource(
            notebookID: nbDTO.id,
            title: "Actors & WAL Notes",
            markdown: """
            # Concurrency & Storage

            ## Actor Reentrancy

            Swift actors guarantee mutual exclusion for synchronous code while remaining reentrant across await suspension points.

            ## Write-Ahead Logging

            SQLite WAL mode appends page updates sequentially so readers never block writers.
            """
        )

        let conv = try await engine.createConversation(
            notebookID: nbDTO.id,
            title: "Multi-Model Thread",
            groundingMode: .pinnedOnly,
            selectedSourceIDs: [source.id]
        )

        // Turn 1: Claude Code + explicit `sonnet`
        await engine.setSelectedProvider(providerKind: .claudeCode, modelID: "sonnet", effort: .low)
        await harness.llmAdapter.setStreamScript([
            .sessionInitialized(sessionID: "claude-sess-sonnet-1", model: "sonnet"),
            .textDelta("Actors are reentrant across await [C1]."),
            .completed(sessionID: "claude-sess-sonnet-1", usage: TokenUsage(inputTokens: 100, outputTokens: 20), durationMs: 11)
        ])
        for try await _ in engine.askGroundedQuestion(
            notebookID: nbDTO.id,
            question: "Are actors reentrant across await?",
            providerKind: .claudeCode,
            modelID: "sonnet",
            effort: .low,
            groundingMode: .pinnedOnly,
            selectedSourceIDs: [source.id],
            conversationID: conv.id
        ) {}

        let req1 = try #require(await harness.llmAdapter.lastStreamRequest)
        #expect(req1.modelID == "sonnet")
        #expect(req1.effort == .low)
        #expect(req1.sessionID == nil)

        let convAfter1 = try #require(try await engine.fetchConversation(id: conv.id))
        #expect(convAfter1.providerKind == .claudeCode)
        #expect(convAfter1.modelID == "sonnet")
        #expect(convAfter1.providerSessionID == "claude-sess-sonnet-1")

        // Turn 2: Switch model on same provider to `opus` with `.high` effort -> MUST NOT reuse sonnet session!
        await engine.setSelectedProvider(providerKind: .claudeCode, modelID: "opus", effort: .high)
        await harness.llmAdapter.setStreamScript([
            .sessionInitialized(sessionID: "claude-sess-opus-2", model: "opus"),
            .textDelta("Yes, callers must re-check invariants after await [C1]."),
            .completed(sessionID: "claude-sess-opus-2", usage: TokenUsage(inputTokens: 120, outputTokens: 25), durationMs: 18)
        ])
        for try await _ in engine.askGroundedQuestion(
            notebookID: nbDTO.id,
            question: "What should callers re-check after await?",
            providerKind: .claudeCode,
            modelID: "opus",
            effort: .high,
            groundingMode: .pinnedOnly,
            selectedSourceIDs: [source.id],
            sessionID: nil,
            conversationID: conv.id
        ) {}

        let req2 = try #require(await harness.llmAdapter.lastStreamRequest)
        #expect(req2.modelID == "opus")
        #expect(req2.effort == .high)
        #expect(req2.sessionID == nil) // Stale sonnet session cleared automatically!

        let convAfter2 = try #require(try await engine.fetchConversation(id: conv.id))
        #expect(convAfter2.providerKind == .claudeCode)
        #expect(convAfter2.modelID == "opus")
        #expect(convAfter2.providerSessionID == "claude-sess-opus-2")

        // Turn 3: Switch provider to `.antigravity` + `gemini-3.8-flash` -> clears Claude session & routes to Antigravity!
        let preSwitched = try await engine.updateConversationModel(
            conversationID: conv.id,
            providerKind: .antigravity,
            modelID: "gemini-3.8-flash"
        )
        #expect(preSwitched.providerKind == .antigravity)
        #expect(preSwitched.modelID == "gemini-3.8-flash")
        #expect(preSwitched.providerSessionID == nil)

        await engine.setSelectedProvider(providerKind: .antigravity, modelID: "gemini-3.8-flash", effort: .medium)
        await antigravityAdapter.setStreamScript([
            .sessionInitialized(sessionID: "agy-sess-flash-3", model: "gemini-3.8-flash"),
            .textDelta("SQLite WAL mode appends updates sequentially so readers never block writers [C1]."),
            .completed(sessionID: "agy-sess-flash-3", usage: TokenUsage(inputTokens: 90, outputTokens: 18), durationMs: 9)
        ])
        for try await _ in engine.askGroundedQuestion(
            notebookID: nbDTO.id,
            question: "How does SQLite WAL mode avoid blocking readers?",
            providerKind: .antigravity,
            modelID: "gemini-3.8-flash",
            effort: .medium,
            groundingMode: .pinnedOnly,
            selectedSourceIDs: [source.id],
            sessionID: nil,
            conversationID: conv.id
        ) {}

        let req3 = try #require(await antigravityAdapter.lastStreamRequest)
        #expect(req3.modelID == "gemini-3.8-flash")
        #expect(req3.effort == .medium)
        #expect(req3.sessionID == nil)

        // Verify persisted Conversation and distinct per-turn providerLabels survive reload!
        let persistedConv = try #require(try await engine.fetchConversation(id: conv.id))
        #expect(persistedConv.providerKind == .antigravity)
        #expect(persistedConv.modelID == "gemini-3.8-flash")
        #expect(persistedConv.providerSessionID == "agy-sess-flash-3")

        let persistedMessages = try await engine.loadConversationMessages(conversationID: conv.id)
        let assistantLabels = persistedMessages.filter { $0.role == .assistant }.map(\.providerLabel)
        #expect(assistantLabels == [
            "Claude Code · sonnet",
            "Claude Code · opus",
            "Antigravity · gemini-3.8-flash"
        ])
    }

    // MARK: - 10. Flattened Single-Level Projects (`Notebook` Appearance & `updateProjectAppearance`)

    @Test("Flattened Projects: createNotebook persists icon/color/summary, updateProjectAppearance updates atomically and survives reopen")
    func flattenedProjectAppearanceCreateUpdateAndReopen() async throws {
        let harness = try TestEngineHarness.make()
        defer { harness.cleanup() }
        let engine = harness.engine

        // 1. Create single-level Project (Notebook) with explicit icon, color, and summary
        let createdDTO = try await engine.createNotebook(
            CreateNotebookRequestDTO(
                title: "Distributed Consensus Lab",
                summary: "  Raft, Paxos, and replication invariants.  ",
                iconName: "network",
                accentColorHex: "#6366F1"
            )
        )
        #expect(createdDTO.title == "Distributed Consensus Lab")
        #expect(createdDTO.summary == "Raft, Paxos, and replication invariants.")
        #expect(createdDTO.iconName == "network")
        #expect(createdDTO.accentColorHex == "#6366F1")

        // Verify listNotebooks() returns the mapped appearance fields
        let listed = try await engine.listNotebooks()
        let listedMatch = try #require(listed.first(where: { $0.id == createdDTO.id }))
        #expect(listedMatch.summary == "Raft, Paxos, and replication invariants.")
        #expect(listedMatch.iconName == "network")
        #expect(listedMatch.accentColorHex == "#6366F1")

        // 2. Partial update via updateProjectAppearance leaves nil fields unchanged
        let iconOnlyUpdated = try await engine.updateProjectAppearance(
            notebookID: createdDTO.id,
            title: nil,
            summary: nil,
            iconName: "server.rack",
            accentColorHex: "#EC4899"
        )
        #expect(iconOnlyUpdated.title == "Distributed Consensus Lab")
        #expect(iconOnlyUpdated.summary == "Raft, Paxos, and replication invariants.")
        #expect(iconOnlyUpdated.iconName == "server.rack")
        #expect(iconOnlyUpdated.accentColorHex == "#EC4899")

        // 3. Full update via updateProjectAppearance + empty title validation guard
        let fullyUpdated = try await engine.updateProjectAppearance(
            notebookID: createdDTO.id,
            title: "Consensus & Replication",
            summary: "Linearizability and log safety proofs.",
            iconName: "cpu",
            accentColorHex: "#0EA5E9"
        )
        #expect(fullyUpdated.title == "Consensus & Replication")
        #expect(fullyUpdated.summary == "Linearizability and log safety proofs.")
        #expect(fullyUpdated.iconName == "cpu")
        #expect(fullyUpdated.accentColorHex == "#0EA5E9")

        await #expect(throws: DomainError.self) {
            _ = try await engine.updateProjectAppearance(
                notebookID: createdDTO.id,
                title: "   ",
                summary: nil,
                iconName: nil,
                accentColorHex: nil
            )
        }

        // 4. Verify persistence across full engine restart
        await engine.shutdown()
        let reopenedEngine = try OpenLearningCoreEngine.open(
            vaultURL: harness.vaultURL,
            apiKeyStore: InMemoryAPIKeyStore(),
            enableMemoryPressureMonitor: false
        )
        defer { Task { await reopenedEngine.shutdown() } }

        let persisted = try #require(try await reopenedEngine.fetchNotebook(id: createdDTO.id))
        #expect(persisted.title == "Consensus & Replication")
        #expect(persisted.summary == "Linearizability and log safety proofs.")
        #expect(persisted.iconName == "cpu")
        #expect(persisted.accentColorHex == "#0EA5E9")

        let persistedDTO = try #require(try await reopenedEngine.listNotebooks().first(where: { $0.id == createdDTO.id }))
        #expect(persistedDTO.summary == "Linearizability and log safety proofs.")
        #expect(persistedDTO.iconName == "cpu")
        #expect(persistedDTO.accentColorHex == "#0EA5E9")
    }

    // MARK: - 11. Uncovered Topic Seamless LLM Fallback (Zero Sources, Unrelated Sources & Offline Guidance)

    @Test("Grounded Q&A seamlessly falls back to Mode A LLM when 0 sources match, persists model-knowledge badge without altering notebook setting, and guides offline users")
    func groundedQASeamlessLLMFallbackWhenUncovered() async throws {
        let harness = try TestEngineHarness.make()
        defer { harness.cleanup() }
        let engine = harness.engine

        // 1. Brand-new notebook with 0 sources in strict `.pinnedOnly` mode
        let emptyNotebook = try await engine.createNotebook(
            CreateNotebookRequestDTO(
                title: "AI Evaluation Study",
                strictGroundingMode: .pinnedOnly
            )
        )
        let conv = try await engine.createConversation(
            notebookID: emptyNotebook.id,
            title: "LLM Eval Core Concepts",
            groundingMode: .pinnedOnly
        )

        let question = "hi i want to start study ai eval specifically for llm eval, what's the core concepts"
        await harness.llmAdapter.setStreamScript([
            .sessionInitialized(sessionID: "sess-eval-1", model: "mock-sonnet"),
            .textDelta("Your selected sources don't cover LLM evaluation yet. Here are the core concepts: golden datasets, LLM-as-a-judge rubrics, and regression harnesses [C1]."),
            .completed(
                sessionID: "sess-eval-1",
                usage: TokenUsage(inputTokens: 140, outputTokens: 42),
                durationMs: 15
            )
        ])

        var fallbackEvents: [GroundedAnswerEvent] = []
        for try await event in engine.askGroundedQuestion(
            notebookID: emptyNotebook.id,
            question: question,
            groundingMode: .pinnedOnly,
            conversationID: conv.id
        ) {
            fallbackEvents.append(event)
        }

        // Verify the LLM adapter WAS invoked in Mode A (never short-circuited to a dead-end refusal!)
        let req = try #require(await harness.llmAdapter.lastStreamRequest)
        #expect(req.trustMode == .closedWorldNoTools)
        #expect(req.userPrompt.contains("<source_chunks>"))
        #expect(req.userPrompt.contains(question))
        #expect(req.systemPrompt.contains("Do NOT stop at \"\(ModeAPromptBuilder.closedWorldRefusalPhrase)\""))
        #expect(req.systemPrompt.contains("general model knowledge"))

        // Verify streamed events: empty rail, LLM answer (not bare refusal), 0 fabricated citations, beyond-sources pill, completed
        if case .groundingRail(let rail) = fallbackEvents.first?.payload {
            #expect(rail.isEmpty)
        } else {
            Issue.record("Expected initial .groundingRail([]) event")
        }

        let streamedText = fallbackEvents.compactMap { event -> String? in
            if case .textDelta(let delta) = event.payload { return delta }
            return nil
        }.joined()
        #expect(streamedText.contains("golden datasets"))
        #expect(streamedText != ModeAPromptBuilder.closedWorldRefusalPhrase)

        #expect(fallbackEvents.contains {
            if case .citationsVerified(let chips) = $0.payload { return chips.isEmpty }
            return false
        })
        #expect(fallbackEvents.contains {
            if case .beyondSourcesWarning(let isBeyond) = $0.payload { return isBeyond == true }
            return false
        })
        #expect(fallbackEvents.contains {
            if case .completed = $0.payload { return true }
            return false
        })

        // Verify persisted assistant message has 0 fabricated citations and `.augmented` badge marker
        // while keeping the notebook's and conversation's `.pinnedOnly` setting untouched!
        let messages = try await engine.loadConversationMessages(conversationID: conv.id)
        #expect(messages.count == 2)
        let assistantMsg = messages[1]
        #expect(assistantMsg.role == .assistant)
        #expect(assistantMsg.contentMarkdown.contains("golden datasets"))
        #expect(!assistantMsg.contentMarkdown.contains("[C1]")) // fabricated [C1] stripped!
        #expect(assistantMsg.verifiedCitations.isEmpty)
        #expect(assistantMsg.retrievedChips.isEmpty)
        #expect(assistantMsg.groundingMode == .augmented)

        let persistedNotebook = try #require(try await engine.fetchNotebook(id: emptyNotebook.id))
        #expect(persistedNotebook.strictGroundingMode == .pinnedOnly)
        let persistedConv = try #require(try await engine.fetchConversation(id: conv.id))
        #expect(persistedConv.groundingMode == .pinnedOnly)

        // 2. Unrelated pinned source present (`hits` non-empty or empty) where LLM falls back with 0 `[C#]` citations
        let unrelatedSource = try await engine.pinMarkdownSource(
            notebookID: emptyNotebook.id,
            title: "SQLite WAL Internals",
            markdown: """
            # SQLite WAL

            Write-Ahead Logging appends modified pages to a sequential WAL file so readers never block writers.
            """
        )
        #expect(unrelatedSource.trustTier == .pinnedAuthoritative)

        await harness.llmAdapter.setStreamScript([
            .sessionInitialized(sessionID: "sess-eval-2", model: "mock-sonnet"),
            .textDelta("Your selected sources focus on SQLite WAL rather than LLM evals. Key eval metrics include faithfulness, groundedness, and pass@k."),
            .completed(
                sessionID: "sess-eval-2",
                usage: TokenUsage(inputTokens: 165, outputTokens: 35),
                durationMs: 12
            )
        ])

        var unrelatedEvents: [GroundedAnswerEvent] = []
        for try await event in engine.askGroundedQuestion(
            notebookID: emptyNotebook.id,
            question: "What metrics are used to evaluate RAG hallucination?",
            groundingMode: .allSources,
            conversationID: conv.id
        ) {
            unrelatedEvents.append(event)
        }
        #expect(unrelatedEvents.contains {
            if case .citationsVerified(let chips) = $0.payload { return chips.isEmpty }
            return false
        })
        #expect(unrelatedEvents.contains {
            if case .beyondSourcesWarning(let isBeyond) = $0.payload { return isBeyond == true }
            return false
        })

        let messagesAfterTurn2 = try await engine.loadConversationMessages(conversationID: conv.id)
        #expect(messagesAfterTurn2.count == 4)
        #expect(messagesAfterTurn2[3].verifiedCitations.isEmpty)
        #expect(messagesAfterTurn2[3].groundingMode == .augmented)
        #expect(try await engine.fetchNotebook(id: emptyNotebook.id)?.strictGroundingMode == .pinnedOnly)

        // 3. Offline fallback with 0 matching sources emits helpful Settings/source guidance (not bare refusal)
        let emptyOfflineNotebook = try await engine.createNotebook(
            CreateNotebookRequestDTO(title: "Offline Empty Notebook")
        )
        await harness.llmAdapter.setStreamScript(
            [],
            error: ProviderError.notAuthenticated(provider: .claudeCode, guidance: "Run claude auth login")
        )

        var offlineEvents: [GroundedAnswerEvent] = []
        for try await event in engine.askGroundedQuestion(
            notebookID: emptyOfflineNotebook.id,
            question: "What are LLM evals?"
        ) {
            offlineEvents.append(event)
        }

        let offlineText = offlineEvents.compactMap { event -> String? in
            if case .textDelta(let delta) = event.payload { return delta }
            return nil
        }.joined()
        #expect(offlineText != ModeAPromptBuilder.closedWorldRefusalPhrase)
        #expect(offlineText.contains("Settings"))
        #expect(offlineText.contains("pin a source"))
        #expect(offlineEvents.contains {
            if case .warning(let code, _) = $0.payload { return code == "offline_grounded_fallback" }
            return false
        })
        #expect(offlineEvents.contains {
            if case .completed = $0.payload { return true }
            return false
        })
    }
}
