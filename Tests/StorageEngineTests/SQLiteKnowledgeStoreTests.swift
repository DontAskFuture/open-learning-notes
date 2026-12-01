import CoreModels
import Foundation
import StorageEngine
import Testing

@Suite("SQLiteKnowledgeStore Canonical Persistence, Retention Guard, JSONL Backups & Two-DB Durability")
struct SQLiteKnowledgeStoreTests {
    private func makeTempVaultURL(prefix: String = "oln-store-test") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("On-disk knowledge.sqlite enforces WAL, synchronous=NORMAL, foreign keys ON, schema v1, and ZERO derived vectors")
    func pragmasSchemaAndZeroVectors() async throws {
        let vaultURL = try makeTempVaultURL()
        defer { try? FileManager.default.removeItem(at: vaultURL) }

        let store = try SQLiteKnowledgeStore(vaultRootURL: vaultURL)
        #expect(try await store.journalMode() == "wal")
        #expect(try await store.foreignKeysEnabled() == true)
        #expect(try await store.schemaVersion() == SQLiteKnowledgeStore.currentSchemaVersion)

        let dbPath = vaultURL
            .appendingPathComponent("state")
            .appendingPathComponent("knowledge.sqlite").path
        #expect(FileManager.default.fileExists(atPath: dbPath))

        // Verify synchronous=NORMAL (1) and strictly zero derived chunk/FTS5/vector tables or columns (Binding #1)
        let rawConn = try SQLiteConnection(path: dbPath)
        defer { rawConn.close() }
        let syncMode = try rawConn.scalarInt64("PRAGMA synchronous;")
        #expect(syncMode == 1)

        let tables = try await store.tableNames()
        let forbiddenSubstrings = ["chunk", "fts", "vec", "embedding", "centroid"]
        for table in tables {
            let lower = table.lowercased()
            for forbidden in forbiddenSubstrings {
                #expect(!lower.contains(forbidden), "Canonical state/knowledge.sqlite must NOT contain derived table '\(table)'")
            }

            let columns = try rawConn.query("PRAGMA table_info(\(table));")
            for colRow in columns {
                let colName = try colRow.string("name").lowercased()
                for forbidden in forbiddenSubstrings {
                    #expect(!colName.contains(forbidden), "Canonical table '\(table)' must NOT contain derived vector column '\(colName)'")
                }
            }
        }

        await store.close()
    }

    @Test("Full CRUD and query round-trip across all 17 canonical domain entities")
    func fullCanonicalEntitiesCRUD() async throws {
        let store = try SQLiteKnowledgeStore(inMemory: true)
        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)

        // 1. Notebook
        var notebook = Notebook(
            slug: "swift-concurrency",
            title: "Swift Concurrency Mastery",
            summary: "Actors, structured concurrency, and Sendable regions.",
            iconName: "cpu",
            accentColorHex: "#3B82F6",
            vaultRelPath: "notebooks/swift-concurrency",
            defaultTargetRetention: 0.92,
            dailyNewCardLimit: 20,
            strictGroundingMode: .pinnedOnly,
            includeUserNotesInRAG: true,
            createdAt: baseDate,
            updatedAt: baseDate
        )
        try await store.createNotebook(notebook)
        #expect(try await store.fetchNotebook(id: notebook.id) == notebook)
        #expect(try await store.fetchNotebook(slug: "swift-concurrency") == notebook)
        #expect(try await store.listNotebooks() == [notebook])

        // Duplicate slug must throw constraintViolation
        let dupSlugNotebook = Notebook(
            slug: "swift-concurrency",
            title: "Duplicate Slug",
            vaultRelPath: "notebooks/dup"
        )
        await #expect(throws: StorageError.self) {
            try await store.createNotebook(dupSlugNotebook)
        }

        notebook.title = "Swift 6 Concurrency Mastery"
        notebook.summary = "Updated summary for Swift 6."
        notebook.iconName = "bolt"
        notebook.accentColorHex = "#8B5CF6"
        notebook.updatedAt = baseDate.addingTimeInterval(60)
        try await store.updateNotebook(notebook)
        let updatedNB = try #require(try await store.fetchNotebook(id: notebook.id))
        #expect(updatedNB.title == "Swift 6 Concurrency Mastery")
        #expect(updatedNB.summary == "Updated summary for Swift 6.")
        #expect(updatedNB.iconName == "bolt")
        #expect(updatedNB.accentColorHex == "#8B5CF6")

        // 2. Source & 3. WatchPolicy
        let snap1ID = ULID.generate()
        let source = Source(
            notebookID: notebook.id,
            canonicalURL: "https://docs.swift.org/swift-book/llms.txt",
            title: "Swift Concurrency Official Spec",
            sourceType: .llmsTxt,
            trustTier: .pinnedAuthoritative,
            versionMode: .rollingLatest,
            pinnedRef: nil,
            currentSnapshotID: snap1ID,
            etag: "\"v6.1\"",
            lastModified: "Wed, 27 Nov 2026 12:00:00 GMT",
            status: .active,
            isSelectedForQA: true,
            extractionTier: .tier0MarkdownNative,
            createdAt: baseDate,
            updatedAt: baseDate
        )
        try await store.upsertSource(source)
        #expect(try await store.fetchSource(id: source.id) == source)
        #expect(try await store.listSources(notebookID: notebook.id) == [source])

        try await store.setSourceSelected(sourceID: source.id, isSelected: false)
        #expect(try await store.fetchSource(id: source.id)?.isSelectedForQA == false)
        try await store.setSourceSelected(sourceID: source.id, isSelected: true)

        var policy = WatchPolicy(
            sourceID: source.id,
            enabled: true,
            cadence: .daily,
            lastPingedAt: baseDate,
            lastChangedAt: nil,
            autoPromoteChildPages: false,
            consecutiveErrors: 0,
            notifyImmediately: true
        )
        try await store.upsertWatchPolicy(policy)
        #expect(try await store.fetchWatchPolicy(sourceID: source.id) == policy)
        policy.consecutiveErrors = 1
        try await store.upsertWatchPolicy(policy)
        #expect(try await store.fetchWatchPolicy(sourceID: source.id)?.consecutiveErrors == 1)

        // 4. SourceSnapshot & 5. SourceAnchor
        let snapshot1 = SourceSnapshot(
            id: snap1ID,
            sourceID: source.id,
            versionSeq: 1,
            contentSHA256: "sha256-v1",
            sectionHashes: ["Actors > Reentrancy": "sec-h1"],
            markdownRelPath: "notebooks/swift-concurrency/sources/swift-v1.md",
            rawArtifactRelPath: nil,
            diffSummary: SnapshotDiffSummary(addedHeadings: ["Actors > Reentrancy"], unchangedHeadingCount: 0),
            fetchedAt: baseDate
        )
        try await store.saveSnapshot(snapshot1)
        #expect(try await store.fetchSnapshot(id: snapshot1.id) == snapshot1)
        #expect(try await store.listSnapshots(sourceID: source.id) == [snapshot1])

        let intactAnchor = SourceAnchor(
            sourceID: source.id,
            snapshotID: snapshot1.id,
            headingPath: "Actors > Reentrancy",
            quoteExact: "Actors are reentrant across await points",
            quotePrefix: "In Swift 6, ",
            quoteSuffix: " and may interleave tasks.",
            charStart: 12,
            charEnd: 52,
            pageNumber: 3,
            anchorStatus: .intact,
            lastSimilarity: 1.0,
            updatedAt: baseDate
        )
        let staleAnchor = SourceAnchor(
            sourceID: source.id,
            snapshotID: snapshot1.id,
            headingPath: "Actors > Isolation",
            quoteExact: "Updated isolation rules apply",
            quotePrefix: "Note: ",
            quoteSuffix: " at compile time.",
            charStart: 100,
            charEnd: 129,
            anchorStatus: .stalePendingReview,
            lastSimilarity: 0.71,
            previousQuoteExact: "Old isolation rules apply",
            updatedAt: baseDate.addingTimeInterval(10)
        )
        try await store.upsertAnchor(intactAnchor)
        try await store.upsertAnchor(staleAnchor)
        #expect(try await store.fetchAnchor(id: intactAnchor.id) == intactAnchor)
        #expect(try await store.listAnchors(sourceID: source.id).count == 2)
        #expect(try await store.listAnchors(snapshotID: snapshot1.id).count == 2)
        #expect(try await store.listStaleAnchors(notebookID: notebook.id) == [staleAnchor])

        // 6. CrawlJob & 7. CrawlCandidate
        let job = CrawlJob(
            notebookID: notebook.id,
            seedURLs: ["https://docs.swift.org/"],
            mode: .docTree,
            maxDepth: 2,
            maxPages: 25,
            domainRules: CrawlDomainRules(allowedHosts: ["docs.swift.org"]),
            relevanceThreshold: 0.60,
            status: .completed,
            pagesFetched: 12,
            pagesStaged: 8,
            pagesFiltered: 4,
            createdAt: baseDate,
            completedAt: baseDate.addingTimeInterval(30)
        )
        try await store.upsertCrawlJob(job)
        #expect(try await store.fetchCrawlJob(id: job.id) == job)

        let conceptID = ULID.generate()
        let candidate = CrawlCandidate(
            crawlJobID: job.id,
            notebookID: notebook.id,
            canonicalURL: "https://SpamBlog.example.com/articles/actors",
            title: "Actors Guide",
            snippet: "Quick overview of actors.",
            wordCount: 840,
            simhash64: 0xDEAD_BEEF_CAFE_BABE,
            contentSHA256: "cand-sha",
            relevanceScore: 0.78,
            matchedConceptIDs: [conceptID],
            triageStatus: .pendingTriage,
            extractionTier: .tier2HTMLReadability,
            discoveredAt: baseDate
        )
        try await store.upsertCrawlCandidate(candidate)
        let fetchedCand = try await store.fetchCrawlCandidate(id: candidate.id)
        #expect(fetchedCand == candidate)
        #expect(fetchedCand?.simhash64 == 0xDEAD_BEEF_CAFE_BABE)
        #expect(try await store.listCrawlCandidates(notebookID: notebook.id, status: .pendingTriage) == [candidate])
        #expect(try await store.isDomainMuted(notebookID: notebook.id, host: "spamblog.example.com") == false)

        try await store.updateCandidateTriage(
            candidateID: candidate.id,
            status: .domainMuted,
            triagedAt: baseDate.addingTimeInterval(45)
        )
        #expect(try await store.isDomainMuted(notebookID: notebook.id, host: "SPAMBLOG.EXAMPLE.COM") == true)
        #expect(try await store.listCrawlCandidates(notebookID: notebook.id, status: .pendingTriage).isEmpty)

        // 8. Note & 9. NoteAnchor
        let note = Note(
            notebookID: notebook.id,
            fileRelPath: "notebooks/swift-concurrency/notes/actor-reentrancy.md",
            title: "Actor Reentrancy",
            noteType: .concept,
            conceptIDs: [conceptID],
            bodySHA256: "body-sha-1",
            stalenessStatus: .fresh,
            isStarred: true,
            createdAt: baseDate,
            updatedAt: baseDate
        )
        try await store.upsertNote(note)
        #expect(try await store.fetchNote(id: note.id) == note)
        #expect(try await store.listNotes(notebookID: notebook.id) == [note])

        let na1 = NoteAnchor(noteID: note.id, anchorID: intactAnchor.id, citationKey: "cite_8f2a")
        let na2 = NoteAnchor(noteID: note.id, anchorID: staleAnchor.id, citationKey: "cite_9b1c")
        try await store.replaceNoteAnchors(noteID: note.id, anchors: [na1, na2])
        #expect(try await store.listNoteAnchors(noteID: note.id) == [na1, na2])
        try await store.replaceNoteAnchors(noteID: note.id, anchors: [na1])
        #expect(try await store.listNoteAnchors(noteID: note.id) == [na1])

        // 10. Concept & 11. GraphEdge
        let concept = Concept(
            id: conceptID,
            notebookID: notebook.id,
            slug: "actor-reentrancy",
            canonicalName: "Actor Reentrancy",
            aliases: ["Reentrant Actors"],
            summary: "Actors release exclusivity across await suspension points.",
            primaryNoteID: note.id,
            status: .verified,
            cachedRetrievability: 0.91,
            cachedMedianStability: 18.0,
            cachedTransferScore: 0.88,
            cachedMasteryState: .mastered,
            activeItemCount: 3,
            dueItemCount: 1,
            leechItemCount: 0,
            hasStaleAnchors: false,
            hasCalibrationWarning: false,
            updatedAt: baseDate
        )
        try await store.upsertConcept(concept)
        #expect(try await store.fetchConcept(id: concept.id) == concept)
        #expect(try await store.listConcepts(notebookID: notebook.id) == [concept])

        let prereqConceptID = ULID.generate()
        let userEdge = GraphEdge(
            notebookID: notebook.id,
            from: GraphNodeRef(kind: .concept, id: prereqConceptID),
            to: GraphNodeRef(kind: .concept, id: conceptID),
            edgeType: .prerequisiteOf,
            provenance: .user,
            status: .verified,
            evidenceAnchorID: intactAnchor.id,
            rationale: "Sendable precedes actor reentrancy",
            createdAt: baseDate,
            updatedAt: baseDate
        )
        let suggestedEdge = GraphEdge(
            notebookID: notebook.id,
            from: GraphNodeRef(kind: .concept, id: conceptID),
            to: GraphNodeRef(kind: .concept, id: prereqConceptID),
            edgeType: .contrastsWith,
            provenance: .aiSuggested,
            status: .suggested,
            confidence: 0.82,
            createdAt: baseDate.addingTimeInterval(1),
            updatedAt: baseDate.addingTimeInterval(1)
        )
        let rejectedTombstone = GraphEdge(
            notebookID: notebook.id,
            from: GraphNodeRef(kind: .note, id: note.id),
            to: GraphNodeRef(kind: .concept, id: prereqConceptID),
            edgeType: .contradicts,
            provenance: .aiSuggested,
            status: .rejected,
            createdAt: baseDate.addingTimeInterval(2),
            updatedAt: baseDate.addingTimeInterval(2)
        )
        let wikiEdgeOld = GraphEdge(
            notebookID: notebook.id,
            from: GraphNodeRef(kind: .note, id: note.id),
            to: GraphNodeRef(kind: .concept, id: conceptID),
            edgeType: .linksTo,
            provenance: .markdownWikilink,
            status: .verified,
            createdAt: baseDate.addingTimeInterval(3),
            updatedAt: baseDate.addingTimeInterval(3)
        )
        try await store.upsertGraphEdge(userEdge)
        try await store.upsertGraphEdge(suggestedEdge)
        try await store.upsertGraphEdge(rejectedTombstone)
        try await store.upsertGraphEdge(wikiEdgeOld)

        #expect(try await store.listGraphEdges(notebookID: notebook.id, includeSuggested: false, includeRejected: false).count == 2)
        #expect(try await store.listGraphEdges(notebookID: notebook.id, includeSuggested: true, includeRejected: false).count == 3)
        #expect(try await store.listGraphEdges(notebookID: notebook.id, includeSuggested: true, includeRejected: true).count == 4)

        // replaceWikilinkEdges replaces ONLY markdown_wikilink edges from note.id; user & rejected tombstones stay intact!
        let wikiEdgeNew = GraphEdge(
            notebookID: notebook.id,
            from: GraphNodeRef(kind: .note, id: note.id),
            to: GraphNodeRef(kind: .concept, id: prereqConceptID),
            edgeType: .prerequisiteOf,
            provenance: .markdownWikilink,
            status: .verified,
            createdAt: baseDate.addingTimeInterval(5),
            updatedAt: baseDate.addingTimeInterval(5)
        )
        try await store.replaceWikilinkEdges(notebookID: notebook.id, fromNoteID: note.id, edges: [wikiEdgeNew])
        let allEdges = try await store.listGraphEdges(notebookID: notebook.id, includeSuggested: true, includeRejected: true)
        #expect(allEdges.contains(userEdge))
        #expect(allEdges.contains(suggestedEdge))
        #expect(allEdges.contains(rejectedTombstone))
        #expect(allEdges.contains(wikiEdgeNew))
        #expect(!allEdges.contains(wikiEdgeOld))

        // 12. StudyItem & 13. ReviewEvent
        let studyItem = StudyItem(
            notebookID: notebook.id,
            itemType: .codePrediction,
            bloomLevel: .analyze,
            enrollmentStatus: .active,
            stalenessStatus: .fresh,
            promptMarkdown: "Why must actor invariants be re-checked after `await`?",
            answerMarkdown: "Because Swift actors are reentrant at suspension points.",
            choices: ["Reentrant", "Deadlock", "Serial"],
            correctChoiceIndex: 0,
            rubric: [RubricCriterion(id: "r1", description: "Mentions reentrancy", weight: 1.0, requiredAnchorID: intactAnchor.id)],
            qualityLintScore: 0.96,
            qualityLintIssues: [],
            siblingGroupID: ULID.generate(),
            conceptIDs: [conceptID, prereqConceptID],
            anchorIDs: [intactAnchor.id, staleAnchor.id],
            fsrs: FSRSState(
                state: .review,
                difficulty: 4.2,
                stability: 14.5,
                dueAt: baseDate.addingTimeInterval(86_400),
                lastReviewAt: baseDate,
                reps: 4,
                lapses: 1,
                elapsedDays: 5.0,
                scheduledDays: 14.5
            ),
            createdAt: baseDate,
            updatedAt: baseDate
        )
        try await store.upsertStudyItem(studyItem)
        #expect(try await store.fetchStudyItem(id: studyItem.id) == studyItem)
        #expect(try await store.listStudyItems(notebookID: notebook.id, status: .active) == [studyItem])
        #expect(try await store.listStudyItems(notebookID: notebook.id, status: .stagedCandidate).isEmpty)

        let event1 = ReviewEvent(
            studyItemID: studyItem.id,
            notebookID: notebook.id,
            reviewedAt: baseDate,
            deviceID: "macbook-pro",
            reviewOrigin: .macDailyQueue,
            rating: .good,
            preConfidence: 0.60,
            durationMs: 2_800,
            fsrsStabilityBefore: 5.0,
            fsrsStabilityAfter: 14.5,
            fsrsDifficultyBefore: 4.5,
            fsrsDifficultyAfter: 4.2
        )
        let event2 = ReviewEvent(
            studyItemID: studyItem.id,
            notebookID: notebook.id,
            reviewedAt: baseDate.addingTimeInterval(3_600),
            deviceID: "iphone-pwa",
            reviewOrigin: .pwaOfflineSync,
            rating: .again,
            preConfidence: 0.95,
            durationMs: 3_100,
            fsrsStabilityBefore: 14.5,
            fsrsStabilityAfter: 2.3,
            fsrsDifficultyBefore: 4.2,
            fsrsDifficultyAfter: 5.9
        )
        #expect(try await store.appendReviewEvent(event1) == true)
        #expect(try await store.appendReviewEvent(event1) == false) // Idempotent ULID dedupe!
        #expect(try await store.appendReviewEvent(event2) == true)
        #expect(try await store.reviewEventExists(id: event1.id) == true)
        #expect(try await store.listReviewEvents(studyItemID: studyItem.id) == [event1, event2])
        #expect(try await store.listReviewEvents(notebookID: notebook.id, since: baseDate.addingTimeInterval(1_800)) == [event2])

        // 14. ExamSession & 15. ExamAttempt
        let session = ExamSession(
            notebookID: notebook.id,
            examMode: .targetedMicroExam,
            scopeConceptIDs: [conceptID],
            status: .completed,
            overallScore: 0.85,
            sessionBrierScore: 0.11,
            highConfidenceMissCount: 1,
            createdAt: baseDate,
            completedAt: baseDate.addingTimeInterval(600)
        )
        try await store.upsertExamSession(session)
        #expect(try await store.listExamSessions(notebookID: notebook.id) == [session])

        let attempt = ExamAttempt(
            examSessionID: session.id,
            studyItemID: studyItem.id,
            userResponseMarkdown: "Actors yield at await, allowing other calls to run.",
            preConfidence: 0.95,
            rubricEvaluation: [
                RubricCriterionGrade(
                    criterionID: "r1",
                    verdict: "pass",
                    score: 1.0,
                    explanation: "Accurate explanation.",
                    citedChunkIDs: ["C1"]
                )
            ],
            score: 1.0,
            misconceptionDiagnosis: nil,
            isHypercorrectionEvent: false,
            submittedAt: baseDate.addingTimeInterval(500)
        )
        try await store.upsertExamAttempt(attempt)
        #expect(try await store.listExamAttempts(examSessionID: session.id) == [attempt])

        // 16. LLMRun & 17. PromptCacheEntry
        let run = LLMRun(
            notebookID: notebook.id,
            providerKind: .claudeCode,
            modelID: "claude-sonnet",
            status: .completed,
            lastSeq: 18,
            usage: TokenUsage(inputTokens: 1_500, outputTokens: 420, cacheReadTokens: 900, cacheCreationTokens: 0),
            promptSummary: "Explain actor reentrancy",
            startedAt: baseDate,
            completedAt: baseDate.addingTimeInterval(4)
        )
        try await store.upsertLLMRun(run)
        #expect(try await store.fetchLLMRun(id: run.id) == run)

        let cacheEntry = PromptCacheEntry(
            contentSHA256: "doc-sha-abc",
            templateVersion: "cards-v1",
            schemaVersion: "v1",
            providerKind: .antigravity,
            modelID: "gemini-3.8-flash-low",
            resultJSON: Data("{\"cards\":[]}".utf8),
            createdAt: baseDate,
            lastHitAt: baseDate
        )
        try await store.savePromptCache(cacheEntry)
        let cacheHit = try await store.lookupPromptCache(
            contentSHA256: "doc-sha-abc",
            templateVersion: "cards-v1",
            schemaVersion: "v1"
        )
        #expect(cacheHit?.resultJSON == cacheEntry.resultJSON)
        #expect(cacheHit?.modelID == "gemini-3.8-flash-low")
        #expect(try await store.lookupPromptCache(contentSHA256: "miss", templateVersion: "cards-v1", schemaVersion: "v1") == nil)

        // shrinkMemory executes cleanly without breaking subsequent queries
        await store.shrinkMemory()
        #expect(try await store.fetchNotebook(id: notebook.id)?.id == notebook.id)

        // Clean whole-notebook deletion succeeds even when stale anchors exist
        try await store.deleteNotebook(id: notebook.id)
        #expect(try await store.fetchNotebook(id: notebook.id) == nil)
    }

    @Test("Snapshot Retention Guard refuses deleting snapshots with stale_pending_review or source_removed anchors")
    func snapshotRetentionGuard() async throws {
        let vaultURL = try makeTempVaultURL(prefix: "oln-retention-test")
        defer { try? FileManager.default.removeItem(at: vaultURL) }

        let store = try SQLiteKnowledgeStore(vaultRootURL: vaultURL)
        let notebook = Notebook(slug: "retention", title: "Retention", vaultRelPath: "notebooks/retention")
        try await store.createNotebook(notebook)

        let source = Source(
            notebookID: notebook.id,
            canonicalURL: "https://docs.example.com/spec",
            title: "Spec",
            sourceType: .webArticle
        )
        try await store.upsertSource(source)

        let snapV1 = SourceSnapshot(
            sourceID: source.id,
            versionSeq: 1,
            contentSHA256: "sha-v1",
            sectionHashes: ["Intro": "h1"],
            markdownRelPath: "notebooks/retention/sources/v1.md"
        )
        let snapV2 = SourceSnapshot(
            sourceID: source.id,
            versionSeq: 2,
            contentSHA256: "sha-v2",
            sectionHashes: ["Intro": "h2"],
            markdownRelPath: "notebooks/retention/sources/v2.md"
        )
        try await store.saveSnapshot(snapV1)
        try await store.saveSnapshot(snapV2)

        // 1. Anchor in .stalePendingReview MUST block deletion of snapV1
        var anchorStale = SourceAnchor(
            sourceID: source.id,
            snapshotID: snapV1.id,
            headingPath: "Intro",
            quoteExact: "Old rule",
            quotePrefix: "",
            quoteSuffix: "",
            charStart: 0,
            charEnd: 8,
            anchorStatus: .stalePendingReview,
            lastSimilarity: 0.65,
            previousQuoteExact: "Old rule"
        )
        try await store.upsertAnchor(anchorStale)
        #expect(try await store.canDeleteSnapshot(id: snapV1.id) == false)

        await #expect(throws: StorageError.self) {
            try await store.deleteSnapshot(id: snapV1.id)
        }
        #expect(try await store.fetchSnapshot(id: snapV1.id) != nil)

        // Verify database-level BEFORE DELETE trigger also guards against raw SQL deletion
        let rawConn = try SQLiteConnection(
            path: vaultURL.appendingPathComponent("state/knowledge.sqlite").path
        )
        defer { rawConn.close() }
        #expect(throws: StorageError.self) {
            try rawConn.run("DELETE FROM source_snapshots WHERE id = ?;", bindings: [.ulid(snapV1.id)])
        }
        #expect(try await store.fetchSnapshot(id: snapV1.id) != nil)

        // 2. Anchor in .sourceRemoved MUST ALSO block deletion of snapV1
        anchorStale.anchorStatus = .sourceRemoved
        try await store.upsertAnchor(anchorStale)
        #expect(try await store.canDeleteSnapshot(id: snapV1.id) == false)
        await #expect(throws: StorageError.self) {
            try await store.deleteSnapshot(id: snapV1.id)
        }

        // 3. Resolving the anchor (re-anchored to snapV2 as .intact) unlocks deletion of snapV1
        anchorStale.snapshotID = snapV2.id
        anchorStale.anchorStatus = .intact
        anchorStale.lastSimilarity = 1.0
        try await store.upsertAnchor(anchorStale)

        #expect(try await store.canDeleteSnapshot(id: snapV1.id) == true)
        try await store.deleteSnapshot(id: snapV1.id)
        #expect(try await store.fetchSnapshot(id: snapV1.id) == nil)
        #expect(try await store.fetchSnapshot(id: snapV2.id) != nil)

        await store.close()
    }

    @Test("VaultBackupExporter exports ReviewEvents and StudyItems append-only and idempotently")
    func appendOnlyIdempotentJSONLBackup() async throws {
        let vaultURL = try makeTempVaultURL(prefix: "oln-backup-test")
        defer { try? FileManager.default.removeItem(at: vaultURL) }

        let store = try SQLiteKnowledgeStore(vaultRootURL: vaultURL)
        let backupsDir = vaultURL.appendingPathComponent("state/backups", isDirectory: true)
        let baseDate = Date(timeIntervalSince1970: 1_760_100_000)

        let notebook = Notebook(slug: "fsrs", title: "FSRS", vaultRelPath: "notebooks/fsrs")
        try await store.createNotebook(notebook)

        var item = StudyItem(
            notebookID: notebook.id,
            enrollmentStatus: .active,
            promptMarkdown: "What is stability S?",
            answerMarkdown: "Interval in days for 90% retrievability.",
            createdAt: baseDate,
            updatedAt: baseDate
        )
        try await store.upsertStudyItem(item)

        let rev1 = ReviewEvent(
            studyItemID: item.id,
            notebookID: notebook.id,
            reviewedAt: baseDate,
            deviceID: "mac",
            rating: .good,
            preConfidence: 0.95,
            fsrsStabilityBefore: 0,
            fsrsStabilityAfter: 3.1
        )
        _ = try await store.appendReviewEvent(rev1)

        // First export writes 1 review event + 1 study item
        let first = try await store.exportJSONLBackupWithSummary(to: backupsDir)
        #expect(first.appendedReviewEventCount == 1)
        #expect(first.appendedStudyItemCount == 1)
        let reviewBytesAfterFirst = try Data(contentsOf: first.reviewEventsURL)
        let studyBytesAfterFirst = try Data(contentsOf: first.studyItemsURL)

        // Second export without changes appends 0 lines (strictly idempotent)
        let second = try await store.exportJSONLBackupWithSummary(to: backupsDir)
        #expect(second.appendedReviewEventCount == 0)
        #expect(second.appendedStudyItemCount == 0)
        #expect(try Data(contentsOf: first.reviewEventsURL) == reviewBytesAfterFirst)
        #expect(try Data(contentsOf: first.studyItemsURL) == studyBytesAfterFirst)

        // Add new review event + mutate study item -> strictly appends without rewriting prior prefix
        item.fsrs.stability = 9.4
        item.fsrs.reps = 2
        item.updatedAt = baseDate.addingTimeInterval(86_400)
        try await store.upsertStudyItem(item)

        let rev2 = ReviewEvent(
            studyItemID: item.id,
            notebookID: notebook.id,
            reviewedAt: baseDate.addingTimeInterval(86_400),
            deviceID: "iphone",
            reviewOrigin: .pwaOfflineSync,
            rating: .easy,
            fsrsStabilityBefore: 3.1,
            fsrsStabilityAfter: 9.4
        )
        _ = try await store.appendReviewEvent(rev2)

        let third = try await store.exportJSONLBackupWithSummary(to: backupsDir)
        #expect(third.appendedReviewEventCount == 1)
        #expect(third.appendedStudyItemCount == 1)

        // Prefix bytes MUST remain identical (proving append-only, never truncated/rewritten)
        let reviewBytesAfterThird = try Data(contentsOf: third.reviewEventsURL)
        let studyBytesAfterThird = try Data(contentsOf: third.studyItemsURL)
        #expect(reviewBytesAfterThird.starts(with: reviewBytesAfterFirst))
        #expect(studyBytesAfterThird.starts(with: studyBytesAfterFirst))

        // Recovery reads exact events and latest StudyItem snapshot
        let exporter = VaultBackupExporter()
        let recoveredEvents = try exporter.readReviewEvents(from: backupsDir)
        let recoveredItems = try exporter.readLatestStudyItems(from: backupsDir)
        #expect(recoveredEvents == [rev1, rev2])
        #expect(recoveredItems == [item])

        await store.close()
    }

    @Test("Two-DB Durability: deleting .cache/search-index.sqlite loses 0 canonical records and rebuilds search cleanly")
    func twoDatabaseDurability() async throws {
        let vaultURL = try makeTempVaultURL(prefix: "oln-two-db-test")
        defer { try? FileManager.default.removeItem(at: vaultURL) }

        let vaultManager = MarkdownVaultManager(vaultRootURL: vaultURL)
        try vaultManager.ensureVaultStructure()

        let store = try SQLiteKnowledgeStore(vaultRootURL: vaultURL)
        let embedder = LocalAppleEmbedder()
        var searchIndex = try SQLiteSearchIndex(vaultRootURL: vaultURL)

        let notebook = Notebook(slug: "sqlite-wal", title: "SQLite Internals", vaultRelPath: "notebooks/sqlite-wal")
        try await store.createNotebook(notebook)

        let source = Source(
            notebookID: notebook.id,
            canonicalURL: "https://sqlite.org/wal.html",
            title: "SQLite Write-Ahead Logging",
            sourceType: .webArticle,
            trustTier: .pinnedAuthoritative
        )
        try await store.upsertSource(source)

        let snapshotMarkdown = """
        # Write-Ahead Logging

        WAL mode allows concurrent readers while a single writer appends pages to the WAL file.
        """
        let savedSnapFile = try vaultManager.saveSourceSnapshot(
            notebookSlug: notebook.slug,
            filename: "sqlite-wal-v1.md",
            markdown: snapshotMarkdown
        )
        let snapshot = SourceSnapshot(
            sourceID: source.id,
            versionSeq: 1,
            contentSHA256: savedSnapFile.fingerprint.sha256,
            sectionHashes: ["Write-Ahead Logging": savedSnapFile.fingerprint.sha256],
            markdownRelPath: savedSnapFile.relPath
        )
        try await store.saveSnapshot(snapshot)

        let anchor = SourceAnchor(
            sourceID: source.id,
            snapshotID: snapshot.id,
            headingPath: "Write-Ahead Logging",
            quoteExact: "WAL mode allows concurrent readers",
            quotePrefix: "",
            quoteSuffix: " while a single writer appends pages",
            charStart: 23,
            charEnd: 57
        )
        try await store.upsertAnchor(anchor)

        let studyItem = StudyItem(
            notebookID: notebook.id,
            enrollmentStatus: .active,
            promptMarkdown: "What concurrency benefit does SQLite WAL mode provide?",
            answerMarkdown: "Concurrent readers alongside a single writer.",
            anchorIDs: [anchor.id]
        )
        try await store.upsertStudyItem(studyItem)

        let reviewEvent = ReviewEvent(
            studyItemID: studyItem.id,
            notebookID: notebook.id,
            deviceID: "mac-studio",
            rating: .good,
            preConfidence: 0.95
        )
        _ = try await store.appendReviewEvent(reviewEvent)

        // Populate disposable search index
        let chunkText = "WAL mode allows concurrent readers while a single writer appends pages to the WAL file."
        let chunkVec = try await embedder.embed(text: chunkText)
        let chunkRecord = IndexedChunkRecord(
            chunk: SourceChunk(
                snapshotID: snapshot.id,
                sourceID: source.id,
                notebookID: notebook.id,
                trustTier: .pinnedAuthoritative,
                headingPath: "Write-Ahead Logging",
                chunkIndex: 0,
                charStart: 23,
                charEnd: 23 + chunkText.count,
                text: chunkText,
                textSHA256: MarkdownVaultManager.sha256Hex(Data(chunkText.utf8)),
                tokenCount: 16
            ),
            sourceTitle: source.title,
            embedding: chunkVec
        )
        try await searchIndex.indexChunks([chunkRecord])
        let queryVec = try await embedder.embed(text: "concurrent readers WAL writer")
        let initialHits = try await searchIndex.hybridSearch(
            HybridSearchQuery(notebookID: notebook.id, queryText: "concurrent readers WAL"),
            queryEmbedding: queryVec
        )
        #expect(initialHits.count == 1)

        // Physically destroy the entire `.cache/search-index.sqlite` (+ WAL/SHM) on disk!
        await searchIndex.close()
        let cacheDBPath = vaultURL.appendingPathComponent(".cache/search-index.sqlite").path
        for suffix in ["", "-wal", "-shm"] {
            let p = cacheDBPath + suffix
            if FileManager.default.fileExists(atPath: p) {
                try FileManager.default.removeItem(atPath: p)
            }
        }
        #expect(!FileManager.default.fileExists(atPath: cacheDBPath))

        // Reopen canonical store: ZERO data loss across ReviewEvent, StudyItem, SourceAnchor!
        await store.close()
        let reopenedStore = try SQLiteKnowledgeStore(vaultRootURL: vaultURL)
        #expect(try await reopenedStore.listReviewEvents(studyItemID: studyItem.id) == [reviewEvent])
        #expect(try await reopenedStore.fetchStudyItem(id: studyItem.id) == studyItem)
        #expect(try await reopenedStore.fetchAnchor(id: anchor.id) == anchor)
        #expect(try await reopenedStore.fetchSnapshot(id: snapshot.id) == snapshot)

        // Rebuild disposable `.cache/search-index.sqlite` from canonical disk Markdown + store metadata
        searchIndex = try SQLiteSearchIndex(vaultRootURL: vaultURL)
        #expect(try await searchIndex.chunkCount(notebookID: notebook.id) == 0)

        let diskMarkdown = try String(
            contentsOf: vaultURL.appendingPathComponent(snapshot.markdownRelPath),
            encoding: .utf8
        )
        let rebuiltVec = try await embedder.embed(text: diskMarkdown)
        let rebuiltRecord = IndexedChunkRecord(
            chunk: SourceChunk(
                snapshotID: snapshot.id,
                sourceID: source.id,
                notebookID: notebook.id,
                trustTier: .pinnedAuthoritative,
                headingPath: "Write-Ahead Logging",
                chunkIndex: 0,
                charStart: 0,
                charEnd: diskMarkdown.count,
                text: diskMarkdown,
                textSHA256: MarkdownVaultManager.sha256Hex(Data(diskMarkdown.utf8)),
                tokenCount: 18
            ),
            sourceTitle: source.title,
            embedding: rebuiltVec
        )
        try await searchIndex.wipeAndRebuild(
            embeddingModelID: embedder.modelID,
            dimension: embedder.dimension,
            records: [rebuiltRecord]
        )

        let rebuiltHits = try await searchIndex.hybridSearch(
            HybridSearchQuery(notebookID: notebook.id, queryText: "concurrent readers WAL"),
            queryEmbedding: queryVec
        )
        #expect(rebuiltHits.count == 1)
        #expect(rebuiltHits[0].sourceID == source.id)

        await searchIndex.close()
        await reopenedStore.close()
    }

    @Test("Schema v2+: Project CRUD, notebook assignment, project deletion detachment & Conversation/Message persistence with cascade")
    func projectAndConversationPersistenceCRUD() async throws {
        let store = try SQLiteKnowledgeStore(inMemory: true)
        #expect(try await store.schemaVersion() == 3)
        #expect(SQLiteKnowledgeStore.currentSchemaVersion == 3)

        let baseDate = Date(timeIntervalSince1970: 1_760_200_000)

        // 1. Projects CRUD & archive filtering
        var proj1 = Project(
            slug: "systems-engineering",
            name: "Systems Engineering",
            summary: "Concurrency & storage internals",
            iconName: "cpu",
            accentColorHex: "#3B82F6",
            isArchived: false,
            sortOrder: 0,
            createdAt: baseDate,
            updatedAt: baseDate
        )
        let proj2 = Project(
            slug: "archived-lab",
            name: "Archived Lab",
            summary: "Old experiments",
            iconName: "archivebox",
            accentColorHex: "#64748B",
            isArchived: true,
            sortOrder: 1,
            createdAt: baseDate.addingTimeInterval(10),
            updatedAt: baseDate.addingTimeInterval(10)
        )
        try await store.createProject(proj1)
        try await store.createProject(proj2)

        #expect(try await store.fetchProject(id: proj1.id) == proj1)
        #expect(try await store.listProjects(includeArchived: false) == [proj1])
        #expect(try await store.listProjects(includeArchived: true) == [proj1, proj2])

        proj1.name = "Systems & Runtime Engineering"
        proj1.updatedAt = baseDate.addingTimeInterval(20)
        try await store.updateProject(proj1)
        #expect(try await store.fetchProject(id: proj1.id)?.name == "Systems & Runtime Engineering")

        // 2. Notebooks assigned to project & project filtering
        let nb1 = Notebook(
            projectID: proj1.id,
            slug: "swift-concurrency",
            title: "Swift Concurrency",
            vaultRelPath: "notebooks/swift-concurrency",
            createdAt: baseDate,
            updatedAt: baseDate
        )
        let nbUnassigned = Notebook(
            projectID: nil,
            slug: "scratchpad",
            title: "Scratchpad",
            vaultRelPath: "notebooks/scratchpad",
            createdAt: baseDate.addingTimeInterval(5),
            updatedAt: baseDate.addingTimeInterval(5)
        )
        try await store.createNotebook(nb1)
        try await store.createNotebook(nbUnassigned)

        #expect(try await store.listNotebooks().count == 2)
        #expect(try await store.listNotebooks(projectID: nil).count == 2)
        #expect(try await store.listNotebooks(projectID: proj1.id) == [nb1])
        #expect(try await store.listNotebooks(projectID: proj2.id).isEmpty)

        // 3. Conversations & Messages CRUD, pinned-first ordering, and cascade deletes
        let sourceID = ULID.generate()
        let snapshotID = ULID.generate()
        let chip = CitationChip(
            citationKey: "C1",
            chunkID: ULID.generate(),
            sourceID: sourceID,
            snapshotID: snapshotID,
            sourceTitle: "Swift 6 Spec",
            headingPath: "Actors > Reentrancy",
            trustTier: .pinnedAuthoritative,
            charStart: 0,
            charEnd: 40,
            verbatimExcerpt: "Actors are reentrant across await."
        )

        var convPinnedOlder = Conversation(
            notebookID: nb1.id,
            projectID: proj1.id,
            title: "Pinned Older Thread",
            providerKind: .claudeCode,
            modelID: "claude-sonnet",
            groundingMode: .pinnedOnly,
            selectedSourceIDs: [sourceID],
            providerSessionID: "sess-1",
            isPinned: true,
            createdAt: baseDate,
            updatedAt: baseDate
        )
        let convRecentUnpinned = Conversation(
            notebookID: nb1.id,
            projectID: proj1.id,
            title: "Recent Unpinned Thread",
            providerKind: .directAPI,
            modelID: "gpt-4.1-mini",
            groundingMode: .allSources,
            selectedSourceIDs: [],
            isPinned: false,
            createdAt: baseDate.addingTimeInterval(600),
            updatedAt: baseDate.addingTimeInterval(600)
        )
        try await store.createConversation(convPinnedOlder)
        try await store.createConversation(convRecentUnpinned)

        let listedByNb = try await store.listConversations(notebookID: nb1.id)
        #expect(listedByNb.map(\.id) == [convPinnedOlder.id, convRecentUnpinned.id])
        let listedByProj = try await store.listConversations(projectID: proj1.id)
        #expect(listedByProj.map(\.id) == [convPinnedOlder.id, convRecentUnpinned.id])

        let userMsg = ConversationMessage(
            conversationID: convPinnedOlder.id,
            role: .user,
            contentMarkdown: "Why are Swift actors reentrant?",
            groundingMode: .pinnedOnly,
            providerLabel: "You",
            createdAt: baseDate.addingTimeInterval(10)
        )
        let assistantMsg = ConversationMessage(
            conversationID: convPinnedOlder.id,
            role: .assistant,
            contentMarkdown: "Because awaiting yields the actor's executor [C1].",
            groundingMode: .pinnedOnly,
            providerLabel: "Claude Code · claude-sonnet",
            railLatencyMs: 11,
            totalLatencyMs: 920,
            retrievedChips: [chip],
            verifiedCitations: [chip],
            warningMessage: nil,
            createdAt: baseDate.addingTimeInterval(12)
        )
        try await store.appendConversationMessage(userMsg)
        try await store.appendConversationMessage(assistantMsg)

        let loadedMsgs = try await store.listConversationMessages(conversationID: convPinnedOlder.id)
        #expect(loadedMsgs == [userMsg, assistantMsg])

        let updatedConv = try #require(try await store.fetchConversation(id: convPinnedOlder.id))
        #expect(updatedConv.messageCount == 2)
        #expect(updatedConv.lastMessagePreview.contains("awaiting yields"))

        convPinnedOlder = updatedConv
        convPinnedOlder.title = "Renamed Thread"
        convPinnedOlder.providerSessionID = "sess-updated"
        try await store.updateConversation(convPinnedOlder)
        #expect(try await store.fetchConversation(id: convPinnedOlder.id)?.title == "Renamed Thread")
        #expect(try await store.fetchConversation(id: convPinnedOlder.id)?.providerSessionID == "sess-updated")

        // Deleting project detaches notebooks & conversations cleanly (never deletes user notebooks!)
        try await store.deleteProject(id: proj1.id)
        #expect(try await store.fetchProject(id: proj1.id) == nil)
        let detachedNotebook = try #require(try await store.fetchNotebook(id: nb1.id))
        #expect(detachedNotebook.projectID == nil)
        let detachedConv = try #require(try await store.fetchConversation(id: convPinnedOlder.id))
        #expect(detachedConv.projectID == nil)

        // Deleting a conversation cascades its messages cleanly
        try await store.deleteConversation(id: convPinnedOlder.id)
        #expect(try await store.fetchConversation(id: convPinnedOlder.id) == nil)
        #expect(try await store.listConversationMessages(conversationID: convPinnedOlder.id).isEmpty)

        // Deleting the notebook cascades remaining conversations
        try await store.deleteNotebook(id: nb1.id)
        #expect(try await store.fetchConversation(id: convRecentUnpinned.id) == nil)
    }

    @Test("Schema migration v1 -> v2 upgrades an existing on-disk v1 vault cleanly and idempotently")
    func schemaMigrationV1ToV2OnSimulatedV1Database() async throws {
        let vaultURL = try makeTempVaultURL(prefix: "oln-migration-v1-v2")
        defer { try? FileManager.default.removeItem(at: vaultURL) }

        let dbURL = vaultURL.appendingPathComponent("state/knowledge.sqlite")
        let legacyNotebookID = ULID.generate()
        let legacySourceID = ULID.generate()
        let baseDate = Date(timeIntervalSince1970: 1_755_000_000)

        // 1. Construct a genuine v1 SQLite database on disk (user_version = 1, NO project_id, NO v2 tables)
        do {
            let v1Conn = try SQLiteConnection(path: dbURL.path, configuration: .canonicalDefault)
            defer { v1Conn.close() }

            try v1Conn.inTransaction { conn in
                try conn.execute(
                    """
                    CREATE TABLE notebooks (
                        id TEXT PRIMARY KEY,
                        slug TEXT NOT NULL UNIQUE,
                        title TEXT NOT NULL,
                        vault_rel_path TEXT NOT NULL,
                        default_target_retention REAL NOT NULL,
                        daily_new_card_limit INTEGER NOT NULL,
                        strict_grounding_mode TEXT NOT NULL,
                        include_user_notes_in_rag INTEGER NOT NULL DEFAULT 0,
                        created_at REAL NOT NULL,
                        updated_at REAL NOT NULL
                    );
                    CREATE TABLE sources (
                        id TEXT PRIMARY KEY,
                        notebook_id TEXT NOT NULL REFERENCES notebooks(id) ON DELETE CASCADE,
                        canonical_url TEXT NOT NULL,
                        title TEXT NOT NULL,
                        source_type TEXT NOT NULL,
                        trust_tier TEXT NOT NULL,
                        version_mode TEXT NOT NULL,
                        pinned_ref TEXT,
                        current_snapshot_id TEXT,
                        etag TEXT,
                        last_modified TEXT,
                        status TEXT NOT NULL,
                        is_selected_for_qa INTEGER NOT NULL DEFAULT 1,
                        extraction_tier INTEGER,
                        created_at REAL NOT NULL,
                        updated_at REAL NOT NULL
                    );
                    """
                )
                try conn.run(
                    """
                    INSERT INTO notebooks (
                        id, slug, title, vault_rel_path,
                        default_target_retention, daily_new_card_limit,
                        strict_grounding_mode, include_user_notes_in_rag,
                        created_at, updated_at
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                    """,
                    bindings: [
                        .ulid(legacyNotebookID),
                        .text("v1-legacy-notebook"),
                        .text("Legacy v1 Notebook"),
                        .text("notebooks/v1-legacy-notebook"),
                        .real(0.90),
                        .int(15),
                        .text(StrictGroundingMode.allSources.rawValue),
                        .bool(false),
                        .date(baseDate),
                        .date(baseDate)
                    ]
                )
                try conn.run(
                    """
                    INSERT INTO sources (
                        id, notebook_id, canonical_url, title, source_type, trust_tier,
                        version_mode, status, is_selected_for_qa, created_at, updated_at
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                    """,
                    bindings: [
                        .ulid(legacySourceID),
                        .ulid(legacyNotebookID),
                        .text("https://docs.swift.org/v1"),
                        .text("Legacy v1 Source"),
                        .text(SourceType.llmsTxt.rawValue),
                        .text(CorpusTrustTier.pinnedAuthoritative.rawValue),
                        .text(VersionMode.rollingLatest.rawValue),
                        .text(SourceStatus.active.rawValue),
                        .bool(true),
                        .date(baseDate),
                        .date(baseDate)
                    ]
                )
                try conn.setUserVersion(1)
            }
            #expect(try v1Conn.userVersion() == 1)
            #expect(try !v1Conn.tableNames().contains("projects"))
            #expect(try !v1Conn.tableNames().contains("conversations"))
        }

        // 2. Open the v1 database with SQLiteKnowledgeStore -> automatic v1 -> v2 -> v3 migration!
        let migratedStore = try SQLiteKnowledgeStore(databaseURL: dbURL)
        #expect(try await migratedStore.schemaVersion() == 3)
        let tables = try await migratedStore.tableNames()
        #expect(tables.contains("projects"))
        #expect(tables.contains("conversations"))
        #expect(tables.contains("conversation_messages"))

        // Existing v1 notebook and source must be 100% preserved with default v3 appearance fields
        var legacyNotebook = try #require(try await migratedStore.fetchNotebook(id: legacyNotebookID))
        #expect(legacyNotebook.title == "Legacy v1 Notebook")
        #expect(legacyNotebook.projectID == nil)
        #expect(legacyNotebook.summary == "")
        #expect(legacyNotebook.iconName == "folder")
        #expect(legacyNotebook.accentColorHex == "#3B82F6")
        #expect(try await migratedStore.fetchSource(id: legacySourceID)?.title == "Legacy v1 Source")

        // New v2/v3 features must work seamlessly on migrated rows
        let migratedProject = Project(
            slug: "upgraded-project",
            name: "Upgraded Project",
            iconName: "cpu",
            accentColorHex: "#3B82F6"
        )
        try await migratedStore.createProject(migratedProject)
        legacyNotebook.projectID = migratedProject.id
        try await migratedStore.updateNotebook(legacyNotebook)
        #expect(try await migratedStore.listNotebooks(projectID: migratedProject.id).map(\.id) == [legacyNotebookID])

        let conv = Conversation(
            notebookID: legacyNotebookID,
            projectID: migratedProject.id,
            title: "Post-Migration Thread"
        )
        try await migratedStore.createConversation(conv)
        try await migratedStore.appendConversationMessage(
            ConversationMessage(
                conversationID: conv.id,
                role: .user,
                contentMarkdown: "Testing persistence after v1 -> v3 migration."
            )
        )
        await migratedStore.close()

        // 3. Reopening a second time is strictly idempotent and retains migrated data
        let reopened = try SQLiteKnowledgeStore(databaseURL: dbURL)
        #expect(try await reopened.schemaVersion() == 3)
        #expect(try await reopened.fetchNotebook(id: legacyNotebookID)?.projectID == migratedProject.id)
        #expect(try await reopened.listConversationMessages(conversationID: conv.id).count == 1)
        await reopened.close()
    }

    @Test("Schema migration v2 -> v3 adds summary/icon_name/accent_color_hex, inherits legacy project appearance, and is idempotent")
    func schemaMigrationV2ToV3InheritsProjectAppearanceAndRoundTrips() async throws {
        let vaultURL = try makeTempVaultURL(prefix: "oln-migration-v2-v3")
        defer { try? FileManager.default.removeItem(at: vaultURL) }

        let dbURL = vaultURL.appendingPathComponent("state/knowledge.sqlite")
        let projectAID = ULID.generate()
        let projectBID = ULID.generate()
        let notebookAID = ULID.generate()
        let notebookBID = ULID.generate()
        let unassignedNotebookID = ULID.generate()
        let baseDate = Date(timeIntervalSince1970: 1_760_500_000)

        // 1. Construct a genuine v2 SQLite database on disk (user_version = 2, `notebooks` has project_id
        //    but NO summary / icon_name / accent_color_hex columns yet).
        do {
            let v2Conn = try SQLiteConnection(path: dbURL.path, configuration: .canonicalDefault)
            defer { v2Conn.close() }

            try v2Conn.inTransaction { conn in
                try conn.execute(
                    """
                    CREATE TABLE projects (
                        id TEXT PRIMARY KEY,
                        slug TEXT NOT NULL UNIQUE,
                        name TEXT NOT NULL,
                        summary TEXT NOT NULL DEFAULT '',
                        icon_name TEXT NOT NULL DEFAULT 'folder',
                        accent_color_hex TEXT NOT NULL DEFAULT '#3B82F6',
                        is_archived INTEGER NOT NULL DEFAULT 0,
                        sort_order INTEGER NOT NULL DEFAULT 0,
                        created_at REAL NOT NULL,
                        updated_at REAL NOT NULL
                    );
                    CREATE TABLE notebooks (
                        id TEXT PRIMARY KEY,
                        project_id TEXT REFERENCES projects(id) ON DELETE SET NULL,
                        slug TEXT NOT NULL UNIQUE,
                        title TEXT NOT NULL,
                        vault_rel_path TEXT NOT NULL,
                        default_target_retention REAL NOT NULL,
                        daily_new_card_limit INTEGER NOT NULL,
                        strict_grounding_mode TEXT NOT NULL,
                        include_user_notes_in_rag INTEGER NOT NULL DEFAULT 0,
                        created_at REAL NOT NULL,
                        updated_at REAL NOT NULL
                    );
                    """
                )

                try conn.run(
                    """
                    INSERT INTO projects (
                        id, slug, name, summary, icon_name, accent_color_hex,
                        is_archived, sort_order, created_at, updated_at
                    ) VALUES (?, ?, ?, ?, ?, ?, 0, 0, ?, ?);
                    """,
                    bindings: [
                        .ulid(projectAID),
                        .text("systems-engineering"),
                        .text("Systems Engineering"),
                        .text("Concurrency, WAL storage, and POSIX sandboxing."),
                        .text("cpu"),
                        .text("#3B82F6"),
                        .date(baseDate),
                        .date(baseDate)
                    ]
                )
                try conn.run(
                    """
                    INSERT INTO projects (
                        id, slug, name, summary, icon_name, accent_color_hex,
                        is_archived, sort_order, created_at, updated_at
                    ) VALUES (?, ?, ?, ?, ?, ?, 0, 1, ?, ?);
                    """,
                    bindings: [
                        .ulid(projectBID),
                        .text("ai-retrieval"),
                        .text("AI & Local Retrieval"),
                        .text("Hybrid FTS5 BM25 and SIMD vector search."),
                        .text("sparkles"),
                        .text("#10B981"),
                        .date(baseDate),
                        .date(baseDate)
                    ]
                )

                let insertNB = """
                INSERT INTO notebooks (
                    id, project_id, slug, title, vault_rel_path,
                    default_target_retention, daily_new_card_limit,
                    strict_grounding_mode, include_user_notes_in_rag,
                    created_at, updated_at
                ) VALUES (?, ?, ?, ?, ?, 0.90, 15, 'all_sources', 0, ?, ?);
                """
                try conn.run(insertNB, bindings: [
                    .ulid(notebookAID),
                    .ulid(projectAID),
                    .text("swift-concurrency"),
                    .text("Swift Concurrency"),
                    .text("notebooks/swift-concurrency"),
                    .date(baseDate),
                    .date(baseDate)
                ])
                try conn.run(insertNB, bindings: [
                    .ulid(notebookBID),
                    .ulid(projectBID),
                    .text("hybrid-rrf"),
                    .text("Hybrid RRF Notes"),
                    .text("notebooks/hybrid-rrf"),
                    .date(baseDate),
                    .date(baseDate)
                ])
                try conn.run(insertNB, bindings: [
                    .ulid(unassignedNotebookID),
                    .null,
                    .text("standalone-scratchpad"),
                    .text("Standalone Scratchpad"),
                    .text("notebooks/standalone-scratchpad"),
                    .date(baseDate),
                    .date(baseDate)
                ])
                try conn.setUserVersion(2)
            }
            #expect(try v2Conn.userVersion() == 2)
        }

        // 2. Open with SQLiteKnowledgeStore -> automatic v2 -> v3 migration!
        let migratedStore = try SQLiteKnowledgeStore(databaseURL: dbURL)
        #expect(try await migratedStore.schemaVersion() == 3)

        let nbA = try #require(try await migratedStore.fetchNotebook(id: notebookAID))
        #expect(nbA.iconName == "cpu")
        #expect(nbA.accentColorHex == "#3B82F6")
        #expect(nbA.summary == "Concurrency, WAL storage, and POSIX sandboxing.")

        let nbB = try #require(try await migratedStore.fetchNotebook(id: notebookBID))
        #expect(nbB.iconName == "sparkles")
        #expect(nbB.accentColorHex == "#10B981")
        #expect(nbB.summary == "Hybrid FTS5 BM25 and SIMD vector search.")

        let nbUnassigned = try #require(try await migratedStore.fetchNotebook(id: unassignedNotebookID))
        #expect(nbUnassigned.iconName == "folder")
        #expect(nbUnassigned.accentColorHex == "#3B82F6")
        #expect(nbUnassigned.summary == "")

        // 3. Verify full CRUD round-trip on newly created & updated v3 Notebook rows
        var customNB = Notebook(
            slug: "posix-sandboxing",
            title: "POSIX Sandboxing",
            summary: "Process-group teardown and Mode A lockdown.",
            iconName: "terminal",
            accentColorHex: "#8B5CF6",
            vaultRelPath: "notebooks/posix-sandboxing",
            createdAt: baseDate,
            updatedAt: baseDate
        )
        try await migratedStore.createNotebook(customNB)
        let fetchedCustom = try #require(try await migratedStore.fetchNotebook(id: customNB.id))
        #expect(fetchedCustom == customNB)
        #expect(fetchedCustom.summary == "Process-group teardown and Mode A lockdown.")
        #expect(fetchedCustom.iconName == "terminal")
        #expect(fetchedCustom.accentColorHex == "#8B5CF6")

        customNB.summary = "Updated POSIX summary."
        customNB.iconName = "shield"
        customNB.accentColorHex = "#F59E0B"
        customNB.updatedAt = baseDate.addingTimeInterval(120)
        try await migratedStore.updateNotebook(customNB)

        let listed = try await migratedStore.listNotebooks()
        let listedCustom = try #require(listed.first(where: { $0.id == customNB.id }))
        #expect(listedCustom.summary == "Updated POSIX summary.")
        #expect(listedCustom.iconName == "shield")
        #expect(listedCustom.accentColorHex == "#F59E0B")
        await migratedStore.close()

        // 4. Reopen a second time -> strictly idempotent and preserves customized values
        let reopened = try SQLiteKnowledgeStore(databaseURL: dbURL)
        #expect(try await reopened.schemaVersion() == 3)
        let persistedCustom = try #require(try await reopened.fetchNotebook(id: customNB.id))
        #expect(persistedCustom.iconName == "shield")
        #expect(persistedCustom.accentColorHex == "#F59E0B")
        #expect(persistedCustom.summary == "Updated POSIX summary.")
        await reopened.close()
    }
}
