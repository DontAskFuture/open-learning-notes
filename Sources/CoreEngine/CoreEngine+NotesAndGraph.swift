import CoreModels
import Foundation
import IngestionEngine
import StorageEngine
import StudyGraphEngine

extension OpenLearningCoreEngine {
    // MARK: - Notes CRUD, YAML/Wikilink/Citation Sync & FTS5/Vector Indexing (PRD FR-5.1)

    public func listNotes(notebookID: ULID) async throws -> [Note] {
        try await knowledgeStore.listNotes(notebookID: notebookID)
    }

    public func loadNoteContent(noteID: ULID) async throws -> NoteDocument {
        let note = try await requireNote(id: noteID)
        let url = absoluteVaultURL(forRelativePath: note.fileRelPath)

        let rawMarkdown: String
        do {
            rawMarkdown = try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw StorageError.vaultIOError(
                path: url.path,
                message: "Failed to read note file: \(error.localizedDescription)"
            )
        }

        let parsed = MarkdownVaultManager.parseMarkdownNote(rawMarkdown)
        let noteAnchors = try await knowledgeStore.listNoteAnchors(noteID: note.id)
        var resolvedAnchors: [SourceAnchor] = []
        for link in noteAnchors {
            if let anchor = try await knowledgeStore.fetchAnchor(id: link.anchorID) {
                resolvedAnchors.append(anchor)
            }
        }

        return NoteDocument(
            note: note,
            rawMarkdown: rawMarkdown,
            bodyMarkdown: parsed.body,
            frontmatter: parsed.frontmatter,
            wikilinks: parsed.wikilinks,
            citations: parsed.citations,
            anchors: resolvedAnchors
        )
    }

    /// Creates a new canonical Markdown note on disk with YAML frontmatter, indexes `[[wikilinks]]`
    /// and `[^cite_...]` bindings in `state/knowledge.sqlite`, and indexes `.userNote` chunks in `.cache/search-index.sqlite`.
    @discardableResult
    public func createNote(
        notebookID: ULID,
        title: String,
        noteType: NoteType = .concept,
        markdownBody: String = "",
        conceptIDs: [ULID] = [],
        initialAnchorBindings: [(citationKey: String, anchorID: ULID)] = []
    ) async throws -> NoteDocument {
        let notebook = try await requireNotebook(id: notebookID)
        let resolvedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Untitled Note"
            : title.trimmingCharacters(in: .whitespacesAndNewlines)

        let now = Date()
        let noteID = ULID.generate(at: now)
        let concepts = try await knowledgeStore.listConcepts(notebookID: notebookID)
        let conceptSlugByID = Dictionary(uniqueKeysWithValues: concepts.map { ($0.id, $0.slug) })
        let conceptSlugs = conceptIDs.compactMap { conceptSlugByID[$0] }

        let existingNotes = try await knowledgeStore.listNotes(notebookID: notebookID)
        let existingPaths = Set(existingNotes.map(\.fileRelPath))
        let baseSlug = Self.slugify(resolvedTitle)
        var candidateFilename = "\(baseSlug).md"
        var suffix = 2
        while existingPaths.contains("notebooks/\(notebook.slug)/notes/\(candidateFilename)") {
            candidateFilename = "\(baseSlug)-\(suffix).md"
            suffix += 1
        }

        let frontmatter = NoteFrontmatter(
            id: noteID,
            title: resolvedTitle,
            type: noteType,
            concepts: conceptSlugs,
            created: now,
            updated: now
        )
        let saved = try vaultManager.saveNote(
            notebookSlug: notebook.slug,
            filename: candidateFilename,
            frontmatter: frontmatter,
            body: markdownBody
        )

        let renderedRaw = MarkdownVaultManager.serializeNote(frontmatter: frontmatter, body: markdownBody)
        let parsed = MarkdownVaultManager.parseMarkdownNote(renderedRaw)

        let note = Note(
            id: noteID,
            notebookID: notebookID,
            fileRelPath: saved.relPath,
            title: resolvedTitle,
            noteType: noteType,
            conceptIDs: conceptIDs,
            bodySHA256: parsed.bodySHA256,
            stalenessStatus: .fresh,
            isStarred: false,
            createdAt: now,
            updatedAt: now
        )
        try await knowledgeStore.upsertNote(note)

        let noteAnchors = initialAnchorBindings.map {
            NoteAnchor(noteID: noteID, anchorID: $0.anchorID, citationKey: $0.citationKey)
        }
        if !noteAnchors.isEmpty {
            try await knowledgeStore.replaceNoteAnchors(noteID: noteID, anchors: noteAnchors)
        }

        try await syncWikilinkGraphEdges(for: note, wikilinks: parsed.wikilinks)
        try await indexNoteBody(note: note, body: parsed.body)

        return try await loadNoteContent(noteID: noteID)
    }

    /// Atomically saves updated Markdown to disk, reconciles YAML frontmatter / `[[wikilinks]]` /
    /// `[^cite_...]` anchors in `state/knowledge.sqlite`, and re-indexes `.userNote` chunks in `.cache/search-index.sqlite`.
    @discardableResult
    public func saveNoteContent(
        noteID: ULID,
        markdown: String,
        additionalAnchorBindings: [NoteAnchor] = []
    ) async throws -> NoteDocument {
        var note = try await requireNote(id: noteID)
        let fileURL = absoluteVaultURL(forRelativePath: note.fileRelPath)
        let now = Date()

        let parsedInput = MarkdownVaultManager.parseMarkdownNote(markdown)
        let finalRawMarkdown: String
        let finalTitle: String
        let finalType: NoteType

        if var fm = parsedInput.frontmatter {
            fm.updated = now
            finalTitle = fm.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? note.title : fm.title
            finalType = fm.type
            finalRawMarkdown = MarkdownVaultManager.serializeNote(frontmatter: fm, body: parsedInput.body)
        } else {
            // Preserve canonical YAML frontmatter when UI editor supplies body-only markdown
            let concepts = try await knowledgeStore.listConcepts(notebookID: note.notebookID)
            let slugByID = Dictionary(uniqueKeysWithValues: concepts.map { ($0.id, $0.slug) })
            let fm = NoteFrontmatter(
                id: note.id,
                title: note.title,
                type: note.noteType,
                concepts: note.conceptIDs.compactMap { slugByID[$0] },
                created: note.createdAt,
                updated: now
            )
            finalTitle = note.title
            finalType = note.noteType
            finalRawMarkdown = MarkdownVaultManager.serializeNote(frontmatter: fm, body: markdown)
        }

        _ = try vaultManager.atomicWrite(data: Data(finalRawMarkdown.utf8), to: fileURL)
        let parsedFinal = MarkdownVaultManager.parseMarkdownNote(finalRawMarkdown)

        // Resolve frontmatter concept slugs back to Concept ULIDs if provided
        var resolvedConceptIDs = note.conceptIDs
        if let fmConcepts = parsedFinal.frontmatter?.concepts, !fmConcepts.isEmpty {
            let notebookConcepts = try await knowledgeStore.listConcepts(notebookID: note.notebookID)
            let idBySlug = Dictionary(uniqueKeysWithValues: notebookConcepts.map { ($0.slug.lowercased(), $0.id) })
            let matched = fmConcepts.compactMap { idBySlug[$0.lowercased()] }
            if !matched.isEmpty {
                resolvedConceptIDs = matched
            }
        }

        note.title = finalTitle
        note.noteType = finalType
        note.conceptIDs = resolvedConceptIDs
        note.bodySHA256 = parsedFinal.bodySHA256
        note.updatedAt = now
        try await knowledgeStore.upsertNote(note)

        // Reconcile NoteAnchors: keep existing + additional bindings whose citation key still exists in markdown
        let existingBindings = try await knowledgeStore.listNoteAnchors(noteID: note.id)
        var byKey: [String: NoteAnchor] = [:]
        for binding in existingBindings {
            byKey[binding.citationKey] = binding
        }
        for binding in additionalAnchorBindings {
            byKey[binding.citationKey] = binding
        }
        let activeCitationKeys = Set(parsedFinal.citations.map(\.citationKey))
        let retainedBindings = activeCitationKeys.isEmpty
            ? additionalAnchorBindings
            : byKey.values.filter { activeCitationKeys.contains($0.citationKey) }
        try await knowledgeStore.replaceNoteAnchors(noteID: note.id, anchors: Array(retainedBindings))

        // Sync `[[wikilink]]` graph edges and `.userNote` search index chunks
        try await syncWikilinkGraphEdges(for: note, wikilinks: parsedFinal.wikilinks)
        try await indexNoteBody(note: note, body: parsedFinal.body)

        return try await loadNoteContent(noteID: note.id)
    }

    /// Returns all incoming `[[wikilink]]` backlinks referencing `noteID`.
    public func fetchNoteBacklinks(noteID: ULID) async throws -> [NoteBacklink] {
        let targetNote = try await requireNote(id: noteID)
        let edges = try await knowledgeStore.listGraphEdges(
            notebookID: targetNote.notebookID,
            includeSuggested: false,
            includeRejected: false
        )
        let notes = try await knowledgeStore.listNotes(notebookID: targetNote.notebookID)
        let noteByID = Dictionary(uniqueKeysWithValues: notes.map { ($0.id, $0) })

        let targetRef = GraphNodeRef(kind: .note, id: noteID)
        var backlinks: [NoteBacklink] = []
        for edge in edges where edge.to == targetRef && edge.from.kind == .note && edge.from.id != noteID {
            guard let sourceNote = noteByID[edge.from.id] else { continue }
            let snippet = extractBacklinkSnippet(sourceNote: sourceNote, targetTitle: targetNote.title)
            backlinks.append(
                NoteBacklink(
                    edgeID: edge.id,
                    sourceNote: sourceNote,
                    edgeType: edge.edgeType,
                    contextSnippet: snippet
                )
            )
        }
        return backlinks
    }

    // MARK: - Pedagogical Knowledge Graph & Bottleneck Analysis (PRD FR-5.2..FR-5.4)

    public func listConcepts(notebookID: ULID) async throws -> [Concept] {
        try await knowledgeStore.listConcepts(notebookID: notebookID)
    }

    public func listGraphEdges(
        notebookID: ULID,
        includeSuggested: Bool = true,
        includeRejected: Bool = false
    ) async throws -> [GraphEdge] {
        try await knowledgeStore.listGraphEdges(
            notebookID: notebookID,
            includeSuggested: includeSuggested,
            includeRejected: includeRejected
        )
    }

    @discardableResult
    public func addConcept(
        notebookID: ULID,
        canonicalName: String,
        slug: String? = nil,
        aliases: [String] = [],
        summary: String = "",
        primaryNoteID: ULID? = nil,
        status: ConceptStatus = .verified
    ) async throws -> Concept {
        _ = try await requireNotebook(id: notebookID)
        let trimmedName = canonicalName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw DomainError.invalidInput(field: "canonicalName", reason: "Concept name cannot be empty")
        }

        let baseSlug = Self.slugify(
            (slug?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) ? slug! : trimmedName
        )
        let existing = try await knowledgeStore.listConcepts(notebookID: notebookID)
        let existingSlugs = Set(existing.map(\.slug))
        var uniqueSlug = baseSlug
        var counter = 2
        while existingSlugs.contains(uniqueSlug) {
            uniqueSlug = "\(baseSlug)-\(counter)"
            counter += 1
        }

        let concept = Concept(
            notebookID: notebookID,
            slug: uniqueSlug,
            canonicalName: trimmedName,
            aliases: aliases,
            summary: summary,
            primaryNoteID: primaryNoteID,
            status: status
        )
        try await knowledgeStore.upsertConcept(concept)
        try await upsertConceptEmbedding(concept)
        return concept
    }

    @discardableResult
    public func addGraphEdge(
        notebookID: ULID,
        from: GraphNodeRef,
        to: GraphNodeRef,
        edgeType: GraphEdgeType,
        weight: Double = 1.0,
        provenance: EdgeProvenance = .user,
        status: SuggestionStatus = .verified,
        rationale: String? = nil
    ) async throws -> GraphEdge {
        _ = try await requireNotebook(id: notebookID)
        guard from != to else {
            throw DomainError.invalidInput(field: "edge", reason: "Self-loop graph edges are not allowed")
        }
        guard from.kind != .studyItem && to.kind != .studyItem else {
            throw DomainError.invalidInput(
                field: "edge",
                reason: "StudyItems stay collapsed inside parent Concept badges per the 4-node ontology"
            )
        }

        let edge = GraphEdge(
            notebookID: notebookID,
            from: from,
            to: to,
            edgeType: edgeType,
            weight: weight,
            provenance: provenance,
            status: status,
            rationale: rationale
        )
        try await knowledgeStore.upsertGraphEdge(edge)
        return edge
    }

    public func fetchPrerequisiteGraph(
        notebookID: ULID,
        goalConceptID: ULID? = nil
    ) async throws -> GraphLayoutResult {
        let concepts = try await knowledgeStore.listConcepts(notebookID: notebookID)
        let edges = try await knowledgeStore.listGraphEdges(
            notebookID: notebookID,
            includeSuggested: true,
            includeRejected: false
        )
        return graphLayout.layoutPrerequisiteDAG(
            concepts: concepts,
            edges: edges,
            highlightedGoalID: goalConceptID
        )
    }

    public func fetchEgoGraph(
        notebookID: ULID,
        center: GraphNodeRef,
        maxHops: Int = 2
    ) async throws -> GraphLayoutResult {
        let concepts = try await knowledgeStore.listConcepts(notebookID: notebookID)
        let notes = try await knowledgeStore.listNotes(notebookID: notebookID)
        let sources = try await knowledgeStore.listSources(notebookID: notebookID)
        let edges = try await knowledgeStore.listGraphEdges(
            notebookID: notebookID,
            includeSuggested: true,
            includeRejected: false
        )
        return graphLayout.layoutEgoView(
            center: center,
            concepts: concepts,
            notes: notes,
            sources: sources,
            edges: edges,
            maxHops: maxHops
        )
    }

    public func findPrerequisiteBottlenecks(
        notebookID: ULID,
        goalConceptID: ULID
    ) async throws -> [ULID] {
        let concepts = try await knowledgeStore.listConcepts(notebookID: notebookID)
        let edges = try await knowledgeStore.listGraphEdges(
            notebookID: notebookID,
            includeSuggested: false,
            includeRejected: false
        )
        return graphLayout.findPrerequisiteBottlenecks(
            goalConceptID: goalConceptID,
            concepts: concepts,
            edges: edges
        )
    }

    // MARK: - External Vault Watcher (`FSEvents` 150 ms Debounced, Self-Write Suppressed)

    /// Starts observing external filesystem edits to `<vault>/notebooks/` (e.g. Obsidian or VS Code),
    /// automatically reconciling changed Markdown notes into SQLite + search index before invoking `onExternalChange`.
    public func startExternalVaultWatcher(
        onExternalChange: (@Sendable (VaultFileChangeEvent) async -> Void)? = nil
    ) throws {
        stopExternalVaultWatcher()
        let stream = try vaultManager.watchExternalEdits()
        externalWatcherTask = Task { [weak self] in
            for await event in stream {
                guard let self else { break }
                await self.reconcileExternalVaultChange(event)
                if let onExternalChange {
                    await onExternalChange(event)
                }
            }
        }
    }

    /// Stops the external `FSEvents` watcher cleanly.
    public func stopExternalVaultWatcher() {
        externalWatcherTask?.cancel()
        externalWatcherTask = nil
        vaultManager.stopWatching()
    }

    // MARK: - Private Wikilink, Note Indexing & External Reconciliation Helpers

    func syncWikilinkGraphEdges(for note: Note, wikilinks: [ExtractedWikilink]) async throws {
        let notes = try await knowledgeStore.listNotes(notebookID: note.notebookID)
        let concepts = try await knowledgeStore.listConcepts(notebookID: note.notebookID)

        var noteByNormalizedKey: [String: Note] = [:]
        for candidate in notes {
            noteByNormalizedKey[candidate.title.lowercased()] = candidate
            let stem = URL(fileURLWithPath: candidate.fileRelPath).deletingPathExtension().lastPathComponent.lowercased()
            noteByNormalizedKey[stem] = candidate
            noteByNormalizedKey[Self.slugify(candidate.title)] = candidate
        }

        var conceptByNormalizedKey: [String: Concept] = [:]
        for concept in concepts where concept.status != .rejected {
            conceptByNormalizedKey[concept.canonicalName.lowercased()] = concept
            conceptByNormalizedKey[concept.slug.lowercased()] = concept
            for alias in concept.aliases {
                conceptByNormalizedKey[alias.lowercased()] = concept
            }
        }

        var edges: [GraphEdge] = []
        var seenKeys = Set<String>()
        let fromRef = GraphNodeRef(kind: .note, id: note.id)

        for link in wikilinks {
            let trimmed = link.target.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let lower = trimmed.lowercased()
            let slug = Self.slugify(trimmed)

            let targetRef: GraphNodeRef?
            if let matchedNote = noteByNormalizedKey[lower] ?? noteByNormalizedKey[slug],
               matchedNote.id != note.id {
                targetRef = GraphNodeRef(kind: .note, id: matchedNote.id)
            } else if let matchedConcept = conceptByNormalizedKey[lower] ?? conceptByNormalizedKey[slug] {
                targetRef = GraphNodeRef(kind: .concept, id: matchedConcept.id)
            } else {
                targetRef = nil
            }

            guard let toRef = targetRef else { continue }
            let dedupeKey = "\(toRef.kind.rawValue):\(toRef.id.canonicalString):\(link.edgeType.rawValue)"
            guard seenKeys.insert(dedupeKey).inserted else { continue }

            edges.append(
                GraphEdge(
                    notebookID: note.notebookID,
                    from: fromRef,
                    to: toRef,
                    edgeType: link.edgeType,
                    weight: 1.0,
                    provenance: .markdownWikilink,
                    status: .verified
                )
            )
        }

        try await knowledgeStore.replaceWikilinkEdges(
            notebookID: note.notebookID,
            fromNoteID: note.id,
            edges: edges
        )
    }

    func indexNoteBody(note: Note, body: String) async throws {
        try await searchIndex.deleteChunks(sourceID: note.id)
        chunkMetadataCache = chunkMetadataCache.filter { $0.value.sourceID != note.id }

        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let chunks = ingestionService.chunkMarkdown(
            body,
            snapshotID: note.id,
            sourceID: note.id,
            notebookID: note.notebookID,
            trustTier: .userNote,
            maxTokens: MarkdownSectionProcessor.defaultMaxTokens,
            headingFilter: nil
        )
        guard !chunks.isEmpty else { return }

        let embeddings = try await embedder.embedBatch(chunks.map(\.text))
        var records: [IndexedChunkRecord] = []
        records.reserveCapacity(chunks.count)

        let modelID = embedder.modelID
        for (chunk, vector) in zip(chunks, embeddings) {
            var tagged = chunk
            tagged.embeddingModelID = modelID
            records.append(
                IndexedChunkRecord(
                    chunk: tagged,
                    sourceTitle: note.title,
                    embedding: vector
                )
            )
            cacheChunk(tagged, sourceTitle: note.title)
        }

        try await searchIndex.indexChunks(records)
    }

    private func extractBacklinkSnippet(sourceNote: Note, targetTitle: String) -> String? {
        let url = absoluteVaultURL(forRelativePath: sourceNote.fileRelPath)
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let parsed = MarkdownVaultManager.parseMarkdownNote(raw)
        let needle = targetTitle.lowercased()
        let stem = Self.slugify(targetTitle)
        for line in parsed.body.components(separatedBy: "\n") {
            let lower = line.lowercased()
            if lower.contains("[[\(needle)") || lower.contains("[[\(stem)") {
                return line.trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    private func reconcileExternalVaultChange(_ event: VaultFileChangeEvent) async {
        switch event {
        case .created(_, let relPath, _, let parsedNote),
             .modified(_, let relPath, _, let parsedNote):
            guard let parsedNote, relPath.contains("/notes/") else { return }
            let components = relPath.split(separator: "/").map(String.init)
            guard components.count >= 4, components[0] == "notebooks" else { return }
            let slug = components[1]

            guard let notebooks = try? await knowledgeStore.listNotebooks(),
                  let notebook = notebooks.first(where: { $0.slug == slug })
            else { return }

            let existingNotes = (try? await knowledgeStore.listNotes(notebookID: notebook.id)) ?? []
            let matchedNote: Note?
            if let fmID = parsedNote.frontmatter?.id {
                matchedNote = existingNotes.first(where: { $0.id == fmID })
                    ?? existingNotes.first(where: { $0.fileRelPath == relPath })
            } else {
                matchedNote = existingNotes.first(where: { $0.fileRelPath == relPath })
            }

            let now = Date()
            let title = parsedNote.frontmatter?.title
                ?? URL(fileURLWithPath: relPath).deletingPathExtension().lastPathComponent
            let noteType = parsedNote.frontmatter?.type ?? matchedNote?.noteType ?? .concept

            let reconciled = Note(
                id: matchedNote?.id ?? parsedNote.frontmatter?.id ?? ULID.generate(at: now),
                notebookID: notebook.id,
                fileRelPath: relPath,
                title: title,
                noteType: noteType,
                conceptIDs: matchedNote?.conceptIDs ?? [],
                bodySHA256: parsedNote.bodySHA256,
                stalenessStatus: matchedNote?.stalenessStatus ?? .fresh,
                isStarred: matchedNote?.isStarred ?? false,
                createdAt: matchedNote?.createdAt ?? parsedNote.frontmatter?.created ?? now,
                updatedAt: now
            )

            try? await knowledgeStore.upsertNote(reconciled)
            try? await syncWikilinkGraphEdges(for: reconciled, wikilinks: parsedNote.wikilinks)
            try? await indexNoteBody(note: reconciled, body: parsedNote.body)

        case .deleted(_, let relPath):
            guard relPath.contains("/notes/") else { return }
            let notebooks = (try? await knowledgeStore.listNotebooks()) ?? []
            for notebook in notebooks {
                let notes = (try? await knowledgeStore.listNotes(notebookID: notebook.id)) ?? []
                if let match = notes.first(where: { $0.fileRelPath == relPath }) {
                    try? await searchIndex.deleteChunks(sourceID: match.id)
                    if let sqliteStore = knowledgeStore as? SQLiteKnowledgeStore {
                        try? await sqliteStore.deleteNote(id: match.id)
                    }
                    break
                }
            }
        }
    }
}
