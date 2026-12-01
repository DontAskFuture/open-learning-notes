import CoreModels
import Foundation
import IngestionEngine
import LLMBackends
import StorageEngine
import StudyGraphEngine

extension OpenLearningCoreEngine {
    // MARK: - Hybrid Search & Instant `<30 ms` Pre-Answer Grounding Rail (PRD FR-1.2)

    public func search(_ request: HybridSearchRequestDTO) async throws -> HybridSearchResponseDTO {
        let clock = ContinuousClock()
        let start = clock.now

        let notebook = try await requireNotebook(id: request.notebookID)
        let effectiveMode = request.groundingMode ?? notebook.strictGroundingMode
        let effectiveIncludeNotes = request.includeUserNotes ?? notebook.includeUserNotesInRAG

        let query = try await buildHybridSearchQuery(
            notebookID: request.notebookID,
            queryText: request.query,
            groundingMode: effectiveMode,
            includeUserNotes: effectiveIncludeNotes,
            explicitSelectedSourceIDs: request.selectedSourceIDs.map(Set.init),
            limit: max(1, request.limit)
        )

        let queryEmbedding = try await embedder.embed(text: request.query)
        let hits = try await searchIndex.hybridSearch(query, queryEmbedding: queryEmbedding)
        cacheSearchHits(hits)

        let latencyMs = Self.durationMillisecondsDouble(clock.now - start)
        return HybridSearchResponseDTO(hits: hits, latencyMs: latencyMs)
    }

    /// Instant local `<30 ms` Pre-Answer Grounding Rail returning deterministic `[C1]..[Cn]` `CitationChip`s
    /// using hybrid `FTS5` + `Accelerate`/`vDSP` SIMD RRF without invoking any LLM.
    public func instantGroundingRail(
        notebookID: ULID,
        query: String,
        includeNotes: Bool? = nil,
        pinnedOnly: Bool = false,
        selectedSourceIDs: Set<ULID>? = nil,
        limit: Int = 8
    ) async throws -> [CitationChip] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let notebook = try await requireNotebook(id: notebookID)
        let mode: StrictGroundingMode = pinnedOnly ? .pinnedOnly : notebook.strictGroundingMode
        let effectiveIncludeNotes = includeNotes ?? notebook.includeUserNotesInRAG

        let searchQuery = try await buildHybridSearchQuery(
            notebookID: notebookID,
            queryText: trimmed,
            groundingMode: mode,
            includeUserNotes: effectiveIncludeNotes,
            explicitSelectedSourceIDs: selectedSourceIDs,
            limit: max(1, limit)
        )

        let queryEmbedding = try await embedder.embed(text: trimmed)
        let hits = try await searchIndex.hybridSearch(searchQuery, queryEmbedding: queryEmbedding)
        cacheSearchHits(hits)
        return Self.buildCitationChips(from: hits)
    }

    // MARK: - Grounded Q&A Runs (`CoreEngineAPIProtocol` + `seq`-Resumable Stream)

    public func startGroundedRun(_ request: StartRunRequestDTO) async throws -> StartRunResponseDTO {
        try await startGroundedRunInternal(request, includeNotesOverride: nil)
    }

    public nonisolated func streamRunEvents(
        runID: ULID,
        afterSeq: Int
    ) -> AsyncThrowingStream<RunStreamEventDTO, Error> {
        runBroker.stream(runID: runID, afterSeq: afterSeq)
    }

    public func cancelRun(runID: ULID) async {
        let (turnID, providerKind) = await runBroker.cancel(runID: runID, reason: "Run cancelled by user")
        if let turnID, let providerKind, let adapter = await orchestrator.adapter(for: providerKind) {
            await adapter.cancel(turnID: turnID)
        }
        if var run = try? await knowledgeStore.fetchLLMRun(id: runID) {
            run.status = .cancelled
            run.lastSeq = await runBroker.lastSeq(for: runID)
            run.completedAt = Date()
            try? await knowledgeStore.upsertLLMRun(run)
        }
    }

    /// Convenience streaming entry point for `OpenLearningNotesApp`: starts a grounded run
    /// (with instant `<30 ms` Pre-Answer Grounding Rail, Mode A CLI/BYOK streaming, `[C#]` validation,
    /// graceful offline grounded fallback, and optional durable `Conversation` persistence)
    /// and streams `GroundedAnswerEvent` from `seq = 1`.
    public nonisolated func askGroundedQuestion(
        notebookID: ULID,
        question: String,
        providerKind: ProviderKind? = nil,
        modelID: String? = nil,
        effort: ReasoningEffort? = nil,
        groundingMode: StrictGroundingMode? = nil,
        includeNotes: Bool? = nil,
        selectedSourceIDs: [ULID]? = nil,
        sessionID: String? = nil,
        conversationID: ULID? = nil
    ) -> AsyncThrowingStream<GroundedAnswerEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let effectiveEffort: ReasoningEffort
                    if let effort {
                        effectiveEffort = effort
                    } else {
                        effectiveEffort = await self.currentProviderSelection().effort
                    }
                    let startResponse = try await self.startGroundedRunInternal(
                        StartRunRequestDTO(
                            notebookID: notebookID,
                            conversationID: conversationID,
                            prompt: question,
                            providerKind: providerKind,
                            modelID: modelID,
                            effort: effectiveEffort,
                            groundingMode: groundingMode,
                            selectedSourceIDs: selectedSourceIDs,
                            sessionID: sessionID
                        ),
                        includeNotesOverride: includeNotes
                    )
                    let eventStream = self.streamRunEvents(runID: startResponse.runID, afterSeq: 0)
                    for try await event in eventStream {
                        continuation.yield(event)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    // MARK: - Citation Resolution & Clip-to-Note (PRD FR-1.4 / FR-1.5)

    /// Resolves a `chunkID` (from Grounding Rail, Q&A `[C#]` chip, or search hit) — or fallback `anchorID` —
    /// to its `Source` + canonical Markdown snapshot + exact char offsets, heading path, and PDF page number.
    public func resolveCitation(chunkID: ULID) async throws -> ResolvedCitation {
        if let meta = chunkMetadataCache[chunkID] {
            if meta.trustTier == .userNote {
                let noteDoc = try await loadNoteContent(noteID: meta.sourceID)
                return ResolvedCitation(
                    chunkID: meta.chunkID,
                    sourceID: meta.sourceID,
                    snapshotID: meta.snapshotID,
                    sourceTitle: noteDoc.note.title,
                    canonicalURL: noteDoc.note.fileRelPath,
                    sourceType: .localMarkdown,
                    trustTier: .userNote,
                    headingPath: meta.headingPath,
                    charStart: meta.charStart,
                    charEnd: meta.charEnd,
                    pageNumber: meta.pageNumber,
                    excerpt: meta.text,
                    snapshotMarkdown: noteDoc.bodyMarkdown,
                    anchorStatus: .intact
                )
            }

            let source = try await requireSource(id: meta.sourceID)
            let markdown = try await loadSourceSnapshotMarkdown(
                sourceID: meta.sourceID,
                snapshotID: meta.snapshotID
            )
            return ResolvedCitation(
                chunkID: meta.chunkID,
                sourceID: source.id,
                snapshotID: meta.snapshotID,
                sourceTitle: source.title,
                canonicalURL: source.canonicalURL,
                sourceType: source.sourceType,
                trustTier: source.trustTier,
                headingPath: meta.headingPath,
                charStart: meta.charStart,
                charEnd: meta.charEnd,
                pageNumber: meta.pageNumber,
                excerpt: meta.text,
                snapshotMarkdown: markdown,
                anchorStatus: .intact
            )
        }

        // Fallback: allow resolving a durable `SourceAnchor` ID directly (e.g. clicking `[^cite_...]` in a note)
        if let anchor = try await knowledgeStore.fetchAnchor(id: chunkID) {
            return try await resolveAnchor(anchorID: anchor.id)
        }

        throw DomainError.entityNotFound(entity: "SourceChunk", id: chunkID.canonicalString)
    }

    /// Resolves a `CitationChip` directly (e.g. from persisted `ConversationMessage` history after app restart)
    /// without requiring an in-memory chunk cache entry.
    public func resolveCitation(chip: CitationChip) async throws -> ResolvedCitation {
        if chip.trustTier == .userNote {
            let noteDoc = try await loadNoteContent(noteID: chip.sourceID)
            return ResolvedCitation(
                chunkID: chip.chunkID,
                sourceID: chip.sourceID,
                snapshotID: chip.snapshotID,
                sourceTitle: noteDoc.note.title,
                canonicalURL: noteDoc.note.fileRelPath,
                sourceType: .localMarkdown,
                trustTier: .userNote,
                headingPath: chip.headingPath,
                charStart: chip.charStart,
                charEnd: chip.charEnd,
                pageNumber: chip.pageNumber,
                excerpt: chip.verbatimExcerpt,
                snapshotMarkdown: noteDoc.bodyMarkdown,
                anchorStatus: chip.anchorStatus
            )
        }

        let source = try await requireSource(id: chip.sourceID)
        let markdown = try await loadSourceSnapshotMarkdown(
            sourceID: chip.sourceID,
            snapshotID: chip.snapshotID
        )
        return ResolvedCitation(
            chunkID: chip.chunkID,
            sourceID: source.id,
            snapshotID: chip.snapshotID,
            sourceTitle: source.title,
            canonicalURL: source.canonicalURL,
            sourceType: source.sourceType,
            trustTier: source.trustTier,
            headingPath: chip.headingPath,
            charStart: chip.charStart,
            charEnd: chip.charEnd,
            pageNumber: chip.pageNumber,
            excerpt: chip.verbatimExcerpt,
            snapshotMarkdown: markdown,
            anchorStatus: chip.anchorStatus
        )
    }

    /// Resolves a durable W3C `SourceAnchor` ID to its full source snapshot and exact highlight offsets.
    public func resolveAnchor(anchorID: ULID) async throws -> ResolvedCitation {
        guard let anchor = try await knowledgeStore.fetchAnchor(id: anchorID) else {
            throw DomainError.entityNotFound(entity: "SourceAnchor", id: anchorID.canonicalString)
        }
        let source = try await requireSource(id: anchor.sourceID)
        let markdown = try await loadSourceSnapshotMarkdown(
            sourceID: anchor.sourceID,
            snapshotID: anchor.snapshotID
        )
        return ResolvedCitation(
            chunkID: anchor.id,
            sourceID: source.id,
            snapshotID: anchor.snapshotID,
            sourceTitle: source.title,
            canonicalURL: source.canonicalURL,
            sourceType: source.sourceType,
            trustTier: source.trustTier,
            headingPath: anchor.headingPath,
            charStart: anchor.charStart,
            charEnd: anchor.charEnd,
            pageNumber: anchor.pageNumber,
            excerpt: anchor.quoteExact,
            snapshotMarkdown: markdown,
            anchorStatus: anchor.anchorStatus
        )
    }

    /// Clips a selected passage from a `Source` into an existing or new Markdown note, creating a verified
    /// W3C `SourceAnchor`, inserting a `[^cite_<shortID>]` footnote, saving atomically, and syncing graph edges.
    @discardableResult
    public func clipSelectionToNote(
        notebookID: ULID,
        sourceID: ULID,
        quote: String,
        headingPath: String? = nil,
        targetNoteID: ULID? = nil,
        newNoteTitle: String? = nil
    ) async throws -> ClipToNoteResult {
        _ = try await requireNotebook(id: notebookID)
        let source = try await requireSource(id: sourceID)
        guard let snapshotID = source.currentSnapshotID else {
            throw DomainError.entityNotFound(entity: "SourceSnapshot", id: source.id.canonicalString)
        }

        let snapshotMarkdown = try await loadSourceSnapshotMarkdown(sourceID: sourceID, snapshotID: snapshotID)
        let chunks = ingestionService.chunkMarkdown(
            snapshotMarkdown,
            snapshotID: snapshotID,
            sourceID: source.id,
            notebookID: notebookID,
            trustTier: source.trustTier,
            maxTokens: MarkdownSectionProcessor.defaultMaxTokens,
            headingFilter: headingPath.map { [$0] }
        )

        let trimmedQuote = quote.trimmingCharacters(in: .whitespacesAndNewlines)
        let matchedChunk: SourceChunk
        if let exactChunk = chunks.first(where: { !trimmedQuote.isEmpty && $0.text.contains(trimmedQuote) }) {
            matchedChunk = exactChunk
        } else if let firstChunk = chunks.first {
            matchedChunk = firstChunk
        } else {
            matchedChunk = SourceChunk(
                snapshotID: snapshotID,
                sourceID: source.id,
                notebookID: notebookID,
                trustTier: source.trustTier,
                headingPath: headingPath ?? MarkdownSectionProcessor.rootHeadingPath,
                chunkIndex: 0,
                charStart: 0,
                charEnd: snapshotMarkdown.utf16.count,
                text: snapshotMarkdown,
                textSHA256: sectionProcessor.computeContentSHA256(snapshotMarkdown),
                tokenCount: min(MarkdownSectionProcessor.defaultMaxTokens, max(1, sectionProcessor.estimateTokenCount(snapshotMarkdown)))
            )
        }

        let anchor = studyEngine.verifyAndCreateAnchor(
            quote: trimmedQuote,
            in: matchedChunk,
            snapshotMarkdown: snapshotMarkdown
        )
        try await knowledgeStore.upsertAnchor(anchor)

        let citationKey = "cite_\(anchor.id.canonicalString.suffix(6).lowercased())"
        let snippetBlock = """
        > \(anchor.quoteExact) [^\(citationKey)]

        [^\(citationKey)]: \(source.title) — \(anchor.headingPath)
        """

        let noteDoc: NoteDocument
        if let targetNoteID {
            let existing = try await loadNoteContent(noteID: targetNoteID)
            let combinedBody = existing.bodyMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? snippetBlock
                : existing.bodyMarkdown.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n" + snippetBlock
            let updatedRaw: String
            if let fm = existing.frontmatter {
                var refreshedFM = fm
                refreshedFM.updated = Date()
                updatedRaw = MarkdownVaultManager.serializeNote(frontmatter: refreshedFM, body: combinedBody)
            } else {
                updatedRaw = combinedBody
            }
            noteDoc = try await saveNoteContent(
                noteID: targetNoteID,
                markdown: updatedRaw,
                additionalAnchorBindings: [NoteAnchor(noteID: targetNoteID, anchorID: anchor.id, citationKey: citationKey)]
            )
        } else {
            let noteTitle = (newNoteTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                ? newNoteTitle!.trimmingCharacters(in: .whitespacesAndNewlines)
                : "Clip: \(source.title)"
            noteDoc = try await createNote(
                notebookID: notebookID,
                title: noteTitle,
                noteType: .literature,
                markdownBody: snippetBlock,
                conceptIDs: [],
                initialAnchorBindings: [(citationKey: citationKey, anchorID: anchor.id)]
            )
        }

        // Record explicit `cited_in` edge from Note -> Source
        let citedEdge = GraphEdge(
            notebookID: notebookID,
            from: GraphNodeRef(kind: .note, id: noteDoc.note.id),
            to: GraphNodeRef(kind: .source, id: source.id),
            edgeType: .citedIn,
            provenance: .user,
            status: .verified,
            evidenceAnchorID: anchor.id
        )
        try await knowledgeStore.upsertGraphEdge(citedEdge)

        return ClipToNoteResult(
            note: noteDoc.note,
            anchor: anchor,
            citationKey: citationKey,
            updatedMarkdown: noteDoc.rawMarkdown
        )
    }

    // MARK: - Private Grounded Run Execution & Helpers

    private func startGroundedRunInternal(
        _ request: StartRunRequestDTO,
        includeNotesOverride: Bool?
    ) async throws -> StartRunResponseDTO {
        let clock = ContinuousClock()
        let start = clock.now

        let notebook = try await requireNotebook(id: request.notebookID)
        let effectiveMode = request.groundingMode ?? notebook.strictGroundingMode
        let effectiveIncludeNotes = includeNotesOverride ?? notebook.includeUserNotesInRAG

        let (providerKind, resolvedModelID) = await resolveProviderForTurn(
            requestedProvider: request.providerKind,
            requestedModelID: request.modelID
        )

        // Persist user prompt immediately & auto-title when bound to a durable Conversation
        var effectiveSessionID = request.sessionID
        let userTimestamp: Date
        if let conversationID = request.conversationID {
            let recorded = try await recordConversationUserTurn(
                conversationID: conversationID,
                prompt: request.prompt,
                groundingMode: effectiveMode,
                providerKind: providerKind,
                modelID: resolvedModelID,
                selectedSourceIDs: request.selectedSourceIDs
            )
            if effectiveSessionID == nil {
                effectiveSessionID = recorded.conversation.providerSessionID
            }
            userTimestamp = recorded.userTimestamp
        } else {
            userTimestamp = Date()
        }

        // 1. Instant local retrieval (<30 ms) for Pre-Answer Grounding Rail
        let searchQuery = try await buildHybridSearchQuery(
            notebookID: request.notebookID,
            queryText: request.prompt,
            groundingMode: effectiveMode,
            includeUserNotes: effectiveIncludeNotes,
            explicitSelectedSourceIDs: request.selectedSourceIDs.map(Set.init),
            limit: 8
        )
        let queryEmbedding = try await embedder.embed(text: request.prompt)
        let hits = try await searchIndex.hybridSearch(searchQuery, queryEmbedding: queryEmbedding)
        cacheSearchHits(hits)

        let retrievalLatencyMs = Self.durationMillisecondsDouble(clock.now - start)
        let railLatencyMsInt = max(0, Int(retrievalLatencyMs.rounded()))
        let builtPrompt = ModeAPromptBuilder.buildGroundedPrompt(
            question: request.prompt,
            hits: hits,
            groundingMode: effectiveMode
        )
        let initialRail = builtPrompt.orderedCitationKeys.compactMap { builtPrompt.citationMap[$0] }

        // 2. Persist initial `LLMRun` and seed server-buffered `RunEventBroker`
        let runID = ULID.generate()
        let turnID = UUID()

        let initialRun = LLMRun(
            id: runID,
            notebookID: request.notebookID,
            providerKind: providerKind,
            modelID: resolvedModelID ?? "default",
            status: .running,
            lastSeq: 1,
            promptSummary: String(request.prompt.prefix(160))
        )
        try await knowledgeStore.upsertLLMRun(initialRun)

        await runBroker.createRun(runID: runID, turnID: turnID, providerKind: providerKind)
        await runBroker.append(runID: runID, payload: .groundingRail(initialRail))

        // 3. Launch detached execution task streaming Mode A CLI/BYOK tokens -> broker -> SQLite telemetry
        let task = Task { [weak self] in
            guard let self else { return }
            await self.executeGroundedRunBackground(
                runID: runID,
                turnID: turnID,
                request: request,
                effectiveSessionID: effectiveSessionID,
                providerKind: providerKind,
                modelID: resolvedModelID,
                groundingMode: effectiveMode,
                hits: hits,
                builtPrompt: builtPrompt,
                initialRail: initialRail,
                railLatencyMs: railLatencyMsInt,
                userTimestamp: userTimestamp,
                initialRun: initialRun
            )
        }
        await runBroker.attachTask(runID: runID, task: task, turnID: turnID, providerKind: providerKind)

        return StartRunResponseDTO(
            runID: runID,
            initialGroundingRail: initialRail,
            retrievalLatencyMs: retrievalLatencyMs
        )
    }

    private func executeGroundedRunBackground(
        runID: ULID,
        turnID: UUID,
        request: StartRunRequestDTO,
        effectiveSessionID: String?,
        providerKind: ProviderKind,
        modelID: String?,
        groundingMode: StrictGroundingMode,
        hits: [HybridSearchHit],
        builtPrompt: BuiltGroundedPrompt,
        initialRail: [CitationChip],
        railLatencyMs: Int,
        userTimestamp: Date,
        initialRun: LLMRun
    ) async {
        let clock = ContinuousClock()
        let start = clock.now
        var runRecord = initialRun

        // Always invoke the active LLM provider in Mode A — even when 0 source chunks match —
        // so uncovered topics seamlessly fall back to general model knowledge instead of a dead-end refusal.
        let turnRequest = TurnRequest(
            turnID: turnID,
            notebookID: request.notebookID,
            sessionID: effectiveSessionID,
            modelID: modelID,
            effort: request.effort,
            trustMode: .closedWorldNoTools,
            systemPrompt: builtPrompt.systemPrompt,
            userPrompt: builtPrompt.userPrompt
        )

        var accumulatedText = ""
        var finalUsage: TokenUsage?
        var completedDurationMs: Int?
        var capturedSessionID = effectiveSessionID
        var resolvedActiveModel = modelID
        var warningMessages: [String] = []

        do {
            let stream = try await orchestrator.executeInteractiveTurn(
                provider: providerKind,
                request: turnRequest
            )

            for try await event in stream {
                try Task.checkCancellation()
                switch event {
                case .sessionInitialized(let sid, let activeModel):
                    if !sid.isEmpty {
                        capturedSessionID = sid
                    }
                    if let activeModel, !activeModel.isEmpty {
                        runRecord.modelID = activeModel
                        resolvedActiveModel = activeModel
                    }
                case .thinkingDelta(let delta):
                    await runBroker.append(runID: runID, payload: .thinkingDelta(delta))
                case .textDelta(let delta):
                    accumulatedText += delta
                    await runBroker.append(runID: runID, payload: .textDelta(delta))
                case .toolActivity(let name, _, let allowed):
                    if !allowed {
                        let msg = "Blocked unauthorized tool attempt '\(name)' under Mode A lockdown."
                        warningMessages.append(msg)
                        await runBroker.append(
                            runID: runID,
                            payload: .warning(
                                code: "blocked_tool_call",
                                message: msg
                            )
                        )
                    }
                case .warning(let code, let message):
                    warningMessages.append(message)
                    await runBroker.append(runID: runID, payload: .warning(code: code, message: message))
                case .structuredOutput:
                    break
                case .completed(let sid, let usage, let durationMs):
                    if let sid, !sid.isEmpty {
                        capturedSessionID = sid
                    }
                    finalUsage = usage
                    completedDurationMs = durationMs
                }
            }

            // Deterministic post-stream `[C#]` citation validation (0 dead citation links, FR-1.4)
            let validation = CitationValidator.validate(
                text: accumulatedText,
                validCitationMap: builtPrompt.citationMap
            )

            if !validation.strippedInvalidKeys.isEmpty {
                let msg = "Removed unverified citation tags: \(validation.strippedInvalidKeys.joined(separator: ", "))"
                warningMessages.append(msg)
                await runBroker.append(
                    runID: runID,
                    payload: .warning(
                        code: "stripped_invalid_citations",
                        message: msg
                    )
                )
            }

            await runBroker.append(runID: runID, payload: .citationsVerified(validation.verifiedChips))

            let usedModelKnowledgeFallback = hits.isEmpty
                || validation.verifiedChips.isEmpty
                || (groundingMode == .augmented && accumulatedText.localizedCaseInsensitiveContains("beyond sources"))

            if usedModelKnowledgeFallback {
                await runBroker.append(runID: runID, payload: .beyondSourcesWarning(isBeyondSources: true))
            } else if groundingMode == .augmented {
                await runBroker.append(runID: runID, payload: .beyondSourcesWarning(isBeyondSources: false))
            }

            let elapsedMs = completedDurationMs ?? Self.durationMilliseconds(clock.now - start)

            if let conversationID = request.conversationID {
                // Persist `.augmented` on the assistant message whenever the answer fell back to
                // general model knowledge (0 verified `[C#]` citations or 0 matching chunks) so the
                // UI badge renders accurately after restart while preserving the user's configured
                // conversation & notebook grounding setting untouched.
                let persistedMessageMode: StrictGroundingMode = usedModelKnowledgeFallback
                    ? .augmented
                    : groundingMode

                await recordConversationAssistantTurn(
                    conversationID: conversationID,
                    contentMarkdown: validation.sanitizedText,
                    groundingMode: persistedMessageMode,
                    providerKind: providerKind,
                    modelID: resolvedActiveModel,
                    providerLabel: Self.providerDisplayLabel(
                        providerKind: providerKind,
                        modelID: resolvedActiveModel,
                        directAPIProvider: providerSelection.directAPIProvider
                    ),
                    railLatencyMs: railLatencyMs,
                    totalLatencyMs: elapsedMs,
                    retrievedChips: initialRail,
                    verifiedCitations: validation.verifiedChips,
                    warningMessage: warningMessages.isEmpty ? nil : warningMessages.joined(separator: "\n"),
                    providerSessionID: capturedSessionID,
                    userTimestamp: userTimestamp
                )

                if persistedMessageMode != groundingMode,
                   var conversation = try? await knowledgeStore.fetchConversation(id: conversationID)
                {
                    conversation.groundingMode = groundingMode
                    try? await knowledgeStore.updateConversation(conversation)
                }
            }

            await runBroker.append(runID: runID, payload: .completed(usage: finalUsage, durationMs: elapsedMs))
            await runBroker.finish(runID: runID)

            runRecord.status = .completed
            runRecord.usage = finalUsage
            runRecord.lastSeq = await runBroker.lastSeq(for: runID)
            runRecord.completedAt = Date()
            try? await knowledgeStore.upsertLLMRun(runRecord)
        } catch is CancellationError {
            runRecord.status = .cancelled
            runRecord.lastSeq = await runBroker.lastSeq(for: runID)
            runRecord.completedAt = Date()
            try? await knowledgeStore.upsertLLMRun(runRecord)
        } catch {
            // Graceful offline grounded synthesis fallback when no CLI/API provider is configured or authenticated
            if accumulatedText.isEmpty && Self.isProviderUnconfiguredError(error) {
                await emitOfflineGroundedFallback(
                    runID: runID,
                    conversationID: request.conversationID,
                    question: request.prompt,
                    builtPrompt: builtPrompt,
                    initialRail: initialRail,
                    railLatencyMs: railLatencyMs,
                    providerKind: providerKind,
                    modelID: resolvedActiveModel,
                    groundingMode: groundingMode,
                    reason: error.localizedDescription,
                    start: start,
                    clock: clock,
                    userTimestamp: userTimestamp,
                    runRecord: runRecord
                )
                return
            }

            if let conversationID = request.conversationID {
                let elapsedMs = Self.durationMilliseconds(clock.now - start)
                let fallbackContent = accumulatedText.isEmpty
                    ? "Unable to complete grounded answer: \(error.localizedDescription)"
                    : accumulatedText
                await recordConversationAssistantTurn(
                    conversationID: conversationID,
                    contentMarkdown: fallbackContent,
                    groundingMode: groundingMode,
                    providerKind: providerKind,
                    modelID: resolvedActiveModel,
                    providerLabel: Self.providerDisplayLabel(
                        providerKind: providerKind,
                        modelID: resolvedActiveModel,
                        directAPIProvider: providerSelection.directAPIProvider
                    ),
                    railLatencyMs: railLatencyMs,
                    totalLatencyMs: elapsedMs,
                    retrievedChips: initialRail,
                    verifiedCitations: [],
                    warningMessage: error.localizedDescription,
                    providerSessionID: capturedSessionID,
                    userTimestamp: userTimestamp
                )
            }

            await runBroker.append(runID: runID, payload: .failed(message: error.localizedDescription))
            await runBroker.finish(runID: runID)

            runRecord.status = .failed
            runRecord.errorMessage = error.localizedDescription
            runRecord.lastSeq = await runBroker.lastSeq(for: runID)
            runRecord.completedAt = Date()
            try? await knowledgeStore.upsertLLMRun(runRecord)
        }
    }

    private func emitOfflineGroundedFallback(
        runID: ULID,
        conversationID: ULID?,
        question: String,
        builtPrompt: BuiltGroundedPrompt,
        initialRail: [CitationChip],
        railLatencyMs: Int,
        providerKind: ProviderKind,
        modelID: String?,
        groundingMode: StrictGroundingMode,
        reason: String,
        start: ContinuousClock.Instant,
        clock: ContinuousClock,
        userTimestamp: Date,
        runRecord initialRecord: LLMRun
    ) async {
        var runRecord = initialRecord
        let topKeys = Array(builtPrompt.orderedCitationKeys.prefix(4))
        let topChips = topKeys.compactMap { builtPrompt.citationMap[$0] }

        let fallbackWarning: String
        if topChips.isEmpty {
            fallbackWarning = "No authenticated LLM provider is active (\(reason)). Connect Claude Code, Antigravity, or a Direct API key in Settings to answer topics outside your selected sources."
        } else {
            fallbackWarning = "No authenticated LLM provider is active (\(reason)). Showing local grounded excerpts from your sources. Configure Claude Code, Antigravity, or a Direct API key in Settings for AI synthesis."
        }
        await runBroker.append(
            runID: runID,
            payload: .warning(
                code: "offline_grounded_fallback",
                message: fallbackWarning
            )
        )

        let synthesisText: String
        if topChips.isEmpty {
            synthesisText = """
            No matching passages were found in your selected sources for *"\(question)"*, and no authenticated LLM provider is currently connected for general-knowledge fallback.

            To get an answer:
            - **Connect an AI provider** (`Claude Code`, `Antigravity`, or an Anthropic / OpenAI / Gemini API key) in **Settings** so uncovered topics seamlessly fall back to your LLM.
            - Or **pin a source** covering this topic to this project for local grounded retrieval.
            """
        } else {
            var lines: [String] = [
                "**Local Grounded Summary** for *\"\(question)\"* (offline retrieval mode):",
                ""
            ]
            for chip in topChips {
                lines.append("- **\(chip.sourceTitle)** (*\(chip.headingPath)*): \(chip.verbatimExcerpt) [\(chip.citationKey)]")
            }
            lines.append("")
            lines.append("_Tip: Connect `claude`, `agy`, or an Anthropic/OpenAI/Gemini API key in Settings for full Mode A streaming synthesis._")
            synthesisText = lines.joined(separator: "\n")
        }

        await runBroker.append(runID: runID, payload: .textDelta(synthesisText))
        await runBroker.append(runID: runID, payload: .citationsVerified(topChips))
        if groundingMode == .augmented && topChips.isEmpty {
            await runBroker.append(runID: runID, payload: .beyondSourcesWarning(isBeyondSources: true))
        }
        let elapsedMs = Self.durationMilliseconds(clock.now - start)

        if let conversationID {
            await recordConversationAssistantTurn(
                conversationID: conversationID,
                contentMarkdown: synthesisText,
                groundingMode: groundingMode,
                providerKind: providerKind,
                modelID: modelID,
                providerLabel: Self.providerDisplayLabel(
                    providerKind: providerKind,
                    modelID: modelID,
                    directAPIProvider: providerSelection.directAPIProvider,
                    isOfflineFallback: true
                ),
                railLatencyMs: railLatencyMs,
                totalLatencyMs: elapsedMs,
                retrievedChips: initialRail,
                verifiedCitations: topChips,
                warningMessage: fallbackWarning,
                providerSessionID: nil,
                userTimestamp: userTimestamp
            )
        }

        await runBroker.append(runID: runID, payload: .completed(usage: nil, durationMs: elapsedMs))
        await runBroker.finish(runID: runID)

        runRecord.status = .completed
        runRecord.modelID = "offline-local-retrieval"
        runRecord.lastSeq = await runBroker.lastSeq(for: runID)
        runRecord.completedAt = Date()
        try? await knowledgeStore.upsertLLMRun(runRecord)
    }

    private func buildHybridSearchQuery(
        notebookID: ULID,
        queryText: String,
        groundingMode: StrictGroundingMode,
        includeUserNotes: Bool,
        explicitSelectedSourceIDs: Set<ULID>?,
        limit: Int
    ) async throws -> HybridSearchQuery {
        let allowedTiers: Set<CorpusTrustTier>
        switch groundingMode {
        case .pinnedOnly:
            allowedTiers = [.pinnedAuthoritative]
        case .allSources, .augmented:
            allowedTiers = [.pinnedAuthoritative, .supplementalReading]
        }

        let sources = try await knowledgeStore.listSources(notebookID: notebookID)
        let activeSelectedIDs: Set<ULID>
        if let explicitSelectedSourceIDs {
            activeSelectedIDs = explicitSelectedSourceIDs
        } else {
            activeSelectedIDs = Set(
                sources
                    .filter { $0.isSelectedForQA && $0.status != .archived }
                    .map(\.id)
            )
        }

        // Critical: `SQLiteSearchIndex` applies `source_id IN allowedSourceIDs` to all rows including `.userNote`.
        // Include note IDs in `allowedSourceIDs` whenever `includeUserNotes` is enabled!
        var combinedAllowedIDs = activeSelectedIDs
        if includeUserNotes {
            let notes = try await knowledgeStore.listNotes(notebookID: notebookID)
            for note in notes {
                combinedAllowedIDs.insert(note.id)
            }
        }

        return HybridSearchQuery(
            notebookID: notebookID,
            queryText: queryText,
            allowedSourceIDs: combinedAllowedIDs,
            allowedTrustTiers: allowedTiers,
            includeUserNotes: includeUserNotes,
            limit: limit,
            rrfK: 60.0
        )
    }

    static func buildCitationChips(from hits: [HybridSearchHit]) -> [CitationChip] {
        hits.enumerated().map { idx, hit in
            CitationChip(
                citationKey: "C\(idx + 1)",
                chunkID: hit.chunkID,
                sourceID: hit.sourceID,
                snapshotID: hit.snapshotID,
                sourceTitle: hit.sourceTitle,
                headingPath: hit.headingPath,
                trustTier: hit.trustTier,
                charStart: hit.charStart,
                charEnd: hit.charEnd,
                pageNumber: hit.pageNumber,
                verbatimExcerpt: hit.snippet.isEmpty ? String(hit.fullChunkText.prefix(240)) : hit.snippet,
                anchorStatus: .intact
            )
        }
    }
}
