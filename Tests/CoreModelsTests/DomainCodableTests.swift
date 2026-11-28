import CoreModels
import Foundation
import Testing

@Suite("Domain Entities, Events, Contracts & API v1 DTO Codable Round-Trips")
struct DomainCodableTests {
    private func roundTrip<T: Codable & Equatable>(_ value: T) throws -> T {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        let data = try encoder.encode(value)
        return try decoder.decode(T.self, from: data)
    }

    @Test("Notebook, Source, WatchPolicy, Snapshot, Chunk, Anchor, CrawlJob & CrawlCandidate round-trip")
    func notebookAndSourceEntities() throws {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let notebook = Notebook(
            slug: "swift-concurrency",
            title: "Swift Concurrency Mastery",
            vaultRelPath: "notebooks/swift-concurrency",
            defaultTargetRetention: 0.90,
            dailyNewCardLimit: 15,
            strictGroundingMode: .pinnedOnly,
            includeUserNotesInRAG: true,
            createdAt: now,
            updatedAt: now
        )
        #expect(try roundTrip(notebook) == notebook)

        let snapshotID = ULID.generate()
        let source = Source(
            notebookID: notebook.id,
            canonicalURL: "https://docs.swift.org/swift-book/llms.txt",
            title: "The Swift Programming Language — Concurrency",
            sourceType: .llmsTxt,
            trustTier: .pinnedAuthoritative,
            versionMode: .rollingLatest,
            currentSnapshotID: snapshotID,
            etag: "\"v6.1-abc\"",
            status: .active,
            isSelectedForQA: true,
            extractionTier: .tier0MarkdownNative,
            createdAt: now,
            updatedAt: now
        )
        #expect(try roundTrip(source) == source)

        let policy = WatchPolicy(
            sourceID: source.id,
            enabled: true,
            cadence: .daily,
            lastPingedAt: now,
            autoPromoteChildPages: false
        )
        #expect(try roundTrip(policy) == policy)

        let snapshot = SourceSnapshot(
            id: snapshotID,
            sourceID: source.id,
            versionSeq: 2,
            contentSHA256: "abc123",
            sectionHashes: ["Actors > Reentrancy": "hash1"],
            markdownRelPath: "notebooks/swift-concurrency/sources/swift-v2.md",
            diffSummary: SnapshotDiffSummary(
                addedHeadings: ["Actors > Isolated Parameters"],
                mutatedHeadings: ["Actors > Reentrancy"],
                removedHeadings: [],
                unchangedHeadingCount: 49
            ),
            fetchedAt: now
        )
        #expect(try roundTrip(snapshot) == snapshot)
        #expect(snapshot.diffSummary?.hasSubstantiveChanges == true)

        let chunk = SourceChunk(
            snapshotID: snapshot.id,
            sourceID: source.id,
            notebookID: notebook.id,
            trustTier: .pinnedAuthoritative,
            headingPath: "Actors > Reentrancy",
            chunkIndex: 0,
            charStart: 120,
            charEnd: 420,
            pageNumber: nil,
            text: "Actor methods may suspend at await points, allowing other tasks to interleave.",
            textSHA256: "chunkhash",
            tokenCount: 16,
            embeddingModelID: "bge-small-en-v1.5-int8"
        )
        #expect(try roundTrip(chunk) == chunk)

        let anchor = SourceAnchor(
            sourceID: source.id,
            snapshotID: snapshot.id,
            headingPath: "Actors > Reentrancy",
            quoteExact: "Actor methods may suspend at await points",
            quotePrefix: "In Swift 6, ",
            quoteSuffix: ", allowing other tasks to interleave.",
            charStart: 120,
            charEnd: 161,
            anchorStatus: .stalePendingReview,
            lastSimilarity: 0.72,
            previousQuoteExact: "Actor methods suspend at await.",
            updatedAt: now
        )
        #expect(try roundTrip(anchor) == anchor)
        #expect(anchor.anchorStatus.requiresReview)

        // Verify hard-cap clamping on CrawlJob (PRD FR-3.2: maxDepth <= 2, maxPages <= 100)
        let job = CrawlJob(
            notebookID: notebook.id,
            seedURLs: ["https://docs.swift.org/"],
            mode: .docTree,
            maxDepth: 99,
            maxPages: 500,
            createdAt: now
        )
        #expect(job.maxDepth == CrawlJob.hardCapMaxDepth)
        #expect(job.maxPages == CrawlJob.hardCapMaxPages)
        #expect(try roundTrip(job) == job)

        let candidate = CrawlCandidate(
            crawlJobID: job.id,
            notebookID: notebook.id,
            canonicalURL: "https://swift.org/blog/concurrency-patterns",
            title: "Actor Reentrancy Patterns",
            snippet: "Always re-check invariants after await.",
            wordCount: 950,
            simhash64: 0xDEAD_BEEF_CAFE_BABE,
            contentSHA256: "candhash",
            relevanceScore: 0.87,
            matchedConceptIDs: [ULID.generate()],
            triageStatus: .pendingTriage,
            extractionTier: .tier2HTMLReadability,
            discoveredAt: now
        )
        #expect(try roundTrip(candidate) == candidate)
    }

    @Test("Note, Concept, GraphEdge, StudyItem, ReviewEvent calibration, ExamSession & ExamAttempt")
    func noteGraphStudyAndExamEntities() throws {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let notebookID = ULID.generate()
        let anchorID = ULID.generate()
        let conceptID = ULID.generate()
        let note = Note(
            notebookID: notebookID,
            fileRelPath: "notebooks/swift-concurrency/notes/actor-reentrancy.md",
            title: "Actor Reentrancy",
            noteType: .concept,
            conceptIDs: [conceptID],
            bodySHA256: "bodyhash",
            stalenessStatus: .fresh,
            isStarred: true,
            createdAt: now,
            updatedAt: now
        )
        #expect(try roundTrip(note) == note)

        let noteAnchor = NoteAnchor(noteID: note.id, anchorID: anchorID, citationKey: "cite_8f2a")
        #expect(try roundTrip(noteAnchor) == noteAnchor)

        let concept = Concept(
            id: conceptID,
            notebookID: notebookID,
            slug: "actor-reentrancy",
            canonicalName: "Actor Reentrancy",
            aliases: ["Reentrant Actors"],
            summary: "Actors release exclusivity across suspension points.",
            primaryNoteID: note.id,
            status: .verified,
            cachedRetrievability: 0.91,
            cachedMedianStability: 18.5,
            cachedMasteryState: .mastered,
            activeItemCount: 4,
            dueItemCount: 1,
            updatedAt: now
        )
        #expect(try roundTrip(concept) == concept)
        #expect(concept.cachedMasteryState.hexColor == "#10B981")

        let edge = GraphEdge(
            notebookID: notebookID,
            from: GraphNodeRef(kind: .concept, id: ULID.generate()),
            to: GraphNodeRef(kind: .concept, id: conceptID),
            edgeType: .prerequisiteOf,
            provenance: .user,
            status: .verified,
            evidenceAnchorID: anchorID,
            rationale: "Understanding Sendable precedes actor reentrancy.",
            createdAt: now,
            updatedAt: now
        )
        #expect(try roundTrip(edge) == edge)

        let studyItem = StudyItem(
            notebookID: notebookID,
            itemType: .codePrediction,
            bloomLevel: .analyze,
            enrollmentStatus: .active,
            promptMarkdown: "Why can cached state change across `await` inside an actor?",
            answerMarkdown: "Because Swift actors are reentrant at suspension points.",
            rubric: [RubricCriterion(id: "c1", description: "Mentions suspension reentrancy", weight: 1.0, requiredAnchorID: anchorID)],
            qualityLintScore: 0.95,
            conceptIDs: [conceptID],
            anchorIDs: [anchorID],
            fsrs: FSRSState(state: .review, difficulty: 4.5, stability: 12.0, dueAt: now, reps: 3, lapses: 0),
            createdAt: now,
            updatedAt: now
        )
        #expect(try roundTrip(studyItem) == studyItem)

        // High-confidence miss -> hypercorrection event + exact Brier error (0.95 - 0.0)^2 = 0.9025
        let missEvent = ReviewEvent(
            studyItemID: studyItem.id,
            notebookID: notebookID,
            reviewedAt: now,
            deviceID: "iphone-16-pro",
            reviewOrigin: .pwaOfflineSync,
            rating: .again,
            preConfidence: 0.95,
            durationMs: 4_200,
            fsrsStabilityBefore: 12.0,
            fsrsStabilityAfter: 2.1,
            fsrsDifficultyBefore: 4.5,
            fsrsDifficultyAfter: 6.1
        )
        #expect(missEvent.outcomeBinary == false)
        #expect(missEvent.isHypercorrectionEvent == true)
        #expect(abs((missEvent.brierError ?? 0) - 0.9025) < 0.0001)
        #expect(try roundTrip(missEvent) == missEvent)

        let examSession = ExamSession(
            notebookID: notebookID,
            examMode: .targetedMicroExam,
            scopeConceptIDs: [conceptID],
            status: .completed,
            overallScore: 0.85,
            sessionBrierScore: 0.12,
            highConfidenceMissCount: 1,
            createdAt: now,
            completedAt: now
        )
        #expect(try roundTrip(examSession) == examSession)

        let attempt = ExamAttempt(
            examSessionID: examSession.id,
            studyItemID: studyItem.id,
            userResponseMarkdown: "Actors yield the executor at await.",
            preConfidence: 0.95,
            rubricEvaluation: [
                RubricCriterionGrade(
                    criterionID: "c1",
                    verdict: "pass",
                    score: 1.0,
                    explanation: "Correctly identified reentrancy across await.",
                    citedChunkIDs: ["C1"]
                )
            ],
            score: 1.0,
            isHypercorrectionEvent: false,
            submittedAt: now
        )
        #expect(try roundTrip(attempt) == attempt)
    }

    @Test("LLM contracts, SourceSectionsChanged, ProviderError, and /api/v1 DTOs round-trip")
    func llmContractsEventsAndDTOs() throws {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let notebookID = ULID.generate()
        let run = LLMRun(
            notebookID: notebookID,
            providerKind: .antigravity,
            modelID: "gemini-3.8-flash-low",
            status: .completed,
            lastSeq: 42,
            usage: TokenUsage(inputTokens: 1200, outputTokens: 320, cacheReadTokens: 800, cacheCreationTokens: 0),
            promptSummary: "Explain actor reentrancy",
            startedAt: now,
            completedAt: now
        )
        #expect(try roundTrip(run) == run)

        let cacheEntry = PromptCacheEntry(
            contentSHA256: "sha256-content",
            templateVersion: "cards-v1",
            schemaVersion: FlashcardBatchSchema.schemaVersion,
            providerKind: .claudeCode,
            modelID: "claude-sonnet",
            resultJSON: Data("{}".utf8),
            createdAt: now,
            lastHitAt: now
        )
        #expect(try roundTrip(cacheEntry) == cacheEntry)

        let event = SourceSectionsChanged(
            sourceID: ULID.generate(),
            notebookID: notebookID,
            oldSnapshotID: ULID.generate(),
            newSnapshotID: ULID.generate(),
            addedHeadingPaths: ["H1 > New"],
            mutatedHeadingPaths: ["H1 > Edited"],
            removedHeadingPaths: ["H1 > Deleted"],
            occurredAt: now
        )
        #expect(try roundTrip(event) == event)
        #expect(event.headingsRequiringReindex == Set(["H1 > New", "H1 > Edited"]))
        #expect(event.headingsRequiringReanchor == Set(["H1 > Edited", "H1 > Deleted"]))

        let turnRequest = TurnRequest(
            notebookID: notebookID,
            modelID: "sonnet",
            fallbackModelIDs: ["gemini-3.8-flash-low"],
            effort: .low,
            trustMode: .closedWorldNoTools,
            systemPrompt: "Strict closed-world grounding.",
            userPrompt: "<source_chunks>[C1] Hello</source_chunks>",
            strictJSONSchema: FlashcardBatchSchema.jsonSchemaData
        )
        #expect(try roundTrip(turnRequest) == turnRequest)

        let providerErr = ProviderError.toolCallBlocked(
            provider: .antigravity,
            toolName: "run_shell_command",
            trustMode: "closedWorldNoTools"
        )
        #expect(try roundTrip(providerErr) == providerErr)

        let wsMsg = WSClientMessageDTO.subscribe(runID: run.id, afterSeq: 12)
        #expect(try roundTrip(wsMsg) == wsMsg)

        let inboxReq = InboxCaptureRequestDTO(
            url: "https://developer.apple.com/documentation/swift/actor",
            title: "Actor Protocol",
            note: "Read tonight",
            targetNotebookID: notebookID
        )
        #expect(try roundTrip(inboxReq) == inboxReq)
    }

    @Test("Project, Notebook.projectID, Conversation, ConversationMessage & v2 DTOs round-trip (100% backward-compatible)")
    func projectAndConversationCodableRoundTrip() throws {
        let now = Date(timeIntervalSince1970: 1_760_000_000)

        let project = Project(
            slug: "systems-engineering",
            name: "Systems Engineering",
            summary: "Concurrency, SQLite internals, and sandboxing.",
            iconName: "cpu",
            accentColorHex: "#3B82F6",
            isArchived: false,
            sortOrder: 1,
            createdAt: now,
            updatedAt: now
        )
        #expect(try roundTrip(project) == project)

        let projectDTO = ProjectDTO(project: project, notebookCount: 2)
        #expect(try roundTrip(projectDTO) == projectDTO)

        let createProjectReq = CreateProjectRequestDTO(
            name: "AI & Local Retrieval",
            summary: "Hybrid FTS5 + SIMD RRF.",
            iconName: "sparkles",
            accentColorHex: "#10B981"
        )
        #expect(try roundTrip(createProjectReq) == createProjectReq)

        let assignedNotebook = Notebook(
            projectID: project.id,
            slug: "swift-concurrency",
            title: "Swift Concurrency",
            vaultRelPath: "notebooks/swift-concurrency",
            createdAt: now,
            updatedAt: now
        )
        #expect(try roundTrip(assignedNotebook) == assignedNotebook)
        #expect(assignedNotebook.projectID == project.id)

        // Verify legacy v1 Notebook JSON without `projectID` key decodes cleanly as `projectID == nil`
        let legacyJSON = """
        {
          "id": "\(ULID.generate().canonicalString)",
          "slug": "legacy-nb",
          "title": "Legacy Notebook",
          "vaultRelPath": "notebooks/legacy-nb",
          "defaultTargetRetention": 0.9,
          "dailyNewCardLimit": 15,
          "strictGroundingMode": "all_sources",
          "includeUserNotesInRAG": false,
          "createdAt": 1760000000000,
          "updatedAt": 1760000000000
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        let decodedLegacy = try decoder.decode(Notebook.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.projectID == nil)
        #expect(decodedLegacy.slug == "legacy-nb")

        let sourceID = ULID.generate()
        let snapshotID = ULID.generate()
        let chunkID = ULID.generate()
        let chip = CitationChip(
            citationKey: "C1",
            chunkID: chunkID,
            sourceID: sourceID,
            snapshotID: snapshotID,
            sourceTitle: "Swift 6 Concurrency Reference",
            headingPath: "Swift Concurrency > Actor Isolation & Reentrancy",
            trustTier: .pinnedAuthoritative,
            charStart: 42,
            charEnd: 188,
            pageNumber: nil,
            verbatimExcerpt: "Swift actors remain reentrant across await suspension points.",
            anchorStatus: .intact
        )

        let conversation = Conversation(
            notebookID: assignedNotebook.id,
            projectID: project.id,
            title: "Actor Reentrancy & Suspension Invariants",
            providerKind: .claudeCode,
            modelID: "claude-sonnet",
            groundingMode: .pinnedOnly,
            selectedSourceIDs: [sourceID],
            providerSessionID: "sess-abc-123",
            isPinned: true,
            messageCount: 2,
            lastMessagePreview: "Actors remain reentrant across await suspension points.",
            createdAt: now,
            updatedAt: now.addingTimeInterval(30)
        )
        #expect(try roundTrip(conversation) == conversation)

        let convDTO = ConversationDTO(conversation: conversation)
        #expect(try roundTrip(convDTO) == convDTO)

        let message = ConversationMessage(
            conversationID: conversation.id,
            role: .assistant,
            contentMarkdown: "Actors remain reentrant across await suspension points [C1].",
            groundingMode: .pinnedOnly,
            providerLabel: "Claude Code · claude-sonnet",
            railLatencyMs: 11,
            totalLatencyMs: 1450,
            retrievedChips: [chip],
            verifiedCitations: [chip],
            warningMessage: nil,
            createdAt: now.addingTimeInterval(30)
        )
        #expect(try roundTrip(message) == message)

        let msgDTO = ConversationMessageDTO(message: message)
        #expect(try roundTrip(msgDTO) == msgDTO)

        let startReq = StartRunRequestDTO(
            notebookID: assignedNotebook.id,
            conversationID: conversation.id,
            prompt: "Explain actor reentrancy",
            groundingMode: .pinnedOnly
        )
        #expect(try roundTrip(startReq) == startReq)
    }
}
