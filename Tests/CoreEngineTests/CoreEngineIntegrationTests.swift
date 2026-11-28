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

    @Test("Production open(vaultURL:) + DemoVaultSeeder creates complete starter notebook idempotently")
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

        let notebooks = try await engine.listNotebooks()
        #expect(notebooks.count == 1)
        #expect(notebooks[0].sourceCount == 2)
        #expect(notebooks[0].noteCount == 2)
        #expect(notebooks[0].dueCardCount == 3)
        #expect(notebooks[0].staleSourceCount == 1)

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
        #expect(rebuild.indexedSourceCount == 2)
        #expect(rebuild.indexedNoteCount == 2)
        #expect(rebuild.indexedChunkCount >= 4)
        #expect(rebuild.updatedConceptEmbeddings == 6)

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
}
