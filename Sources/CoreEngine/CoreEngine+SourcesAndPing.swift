import CoreModels
import Foundation
import IngestionEngine
import StorageEngine
import StudyGraphEngine

extension OpenLearningCoreEngine {
    // MARK: - Listing & Source Selection

    public func listSources(notebookID: ULID) async throws -> [SourceDTO] {
        let sources = try await knowledgeStore.listSources(notebookID: notebookID)
        var dtos: [SourceDTO] = []
        dtos.reserveCapacity(sources.count)
        for source in sources {
            let policy = try await knowledgeStore.fetchWatchPolicy(sourceID: source.id)
            dtos.append(SourceDTO(source: source, lastPingedAt: policy?.lastPingedAt))
        }
        return dtos
    }

    public func listSourceEntities(notebookID: ULID) async throws -> [Source] {
        try await knowledgeStore.listSources(notebookID: notebookID)
    }

    public func fetchSource(id: ULID) async throws -> Source? {
        try await knowledgeStore.fetchSource(id: id)
    }

    public func setSourceSelected(sourceID: ULID, isSelected: Bool) async throws {
        try await knowledgeStore.setSourceSelected(sourceID: sourceID, isSelected: isSelected)
    }

    // MARK: - Pinning Sources (APIv1 + Desktop Typed Overloads)

    /// Implements `CoreEngineAPIProtocol.pinSource(_:)` for HTTP(S) URLs and `file://` URLs.
    public func pinSource(_ request: PinSourceRequestDTO) async throws -> SourceDTO {
        let trimmedURL = request.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsedURL = URL(string: trimmedURL) else {
            throw IngestionError.invalidURL(trimmedURL)
        }

        let source: Source
        if parsedURL.isFileURL {
            source = try await pinLocalFileSource(
                notebookID: request.notebookID,
                fileURL: parsedURL,
                title: request.title,
                trustTier: request.trustTier,
                watchCadence: request.watchCadence
            )
        } else {
            source = try await pinURLSource(
                notebookID: request.notebookID,
                url: parsedURL,
                title: request.title,
                trustTier: request.trustTier,
                versionMode: request.versionMode,
                watchCadence: request.watchCadence
            )
        }
        let policy = try await knowledgeStore.fetchWatchPolicy(sourceID: source.id)
        return SourceDTO(source: source, lastPingedAt: policy?.lastPingedAt)
    }

    /// Pins canonical Markdown directly (ideal for local docs, manual capture paste, and demo seeding).
    @discardableResult
    public func pinMarkdownSource(
        notebookID: ULID,
        title: String,
        markdown: String,
        canonicalURL: String? = nil,
        sourceType: SourceType = .localMarkdown,
        trustTier: CorpusTrustTier = .pinnedAuthoritative,
        versionMode: VersionMode = .rollingLatest,
        watchCadence: WatchCadence = .manual,
        extractionTier: ExtractionTier = .tier0MarkdownNative,
        etag: String? = nil,
        lastModified: String? = nil,
        rawArtifactData: Data? = nil,
        rawArtifactExtension: String? = nil
    ) async throws -> Source {
        let notebook = try await requireNotebook(id: notebookID)
        let normalizedMarkdown = sectionProcessor.normalize(markdown)
        let contentSHA = sectionProcessor.computeContentSHA256(normalizedMarkdown, alreadyNormalized: true)
        let sectionHashes = ingestionService.computeSectionHashes(markdown: normalizedMarkdown)
        let resolvedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Untitled Source"
            : title.trimmingCharacters(in: .whitespacesAndNewlines)

        let now = Date()
        let sourceID = ULID.generate(at: now)
        let snapshotID = ULID.generate(at: now)
        let slug = Self.slugify(resolvedTitle)
        let urlString = canonicalURL ?? "oln://\(notebook.slug)/sources/\(slug)"

        let savedMarkdown = try vaultManager.saveSourceSnapshot(
            notebookSlug: notebook.slug,
            filename: "\(slug)-\(sourceID.canonicalString.prefix(6).lowercased())-v1.md",
            markdown: normalizedMarkdown
        )

        let rawRelPath: String?
        if let rawArtifactData, !rawArtifactData.isEmpty {
            let ext = rawArtifactExtension ?? (sourceType == .pdf ? "pdf" : "bin")
            let rawDest = vaultManager.sourcesDirectoryURL(slug: notebook.slug)
                .appendingPathComponent("\(slug)-\(sourceID.canonicalString.prefix(6).lowercased())-v1.\(ext)")
            _ = try vaultManager.atomicWrite(data: rawArtifactData, to: rawDest)
            rawRelPath = "notebooks/\(notebook.slug)/sources/\(rawDest.lastPathComponent)"
        } else {
            rawRelPath = nil
        }

        // Insert source first without currentSnapshotID so FK on source_snapshots -> sources succeeds cleanly
        var source = Source(
            id: sourceID,
            notebookID: notebookID,
            canonicalURL: urlString,
            title: resolvedTitle,
            sourceType: sourceType,
            trustTier: trustTier,
            versionMode: versionMode,
            currentSnapshotID: nil,
            etag: etag,
            lastModified: lastModified,
            status: .active,
            isSelectedForQA: true,
            extractionTier: extractionTier,
            createdAt: now,
            updatedAt: now
        )
        try await knowledgeStore.upsertSource(source)

        let snapshot = SourceSnapshot(
            id: snapshotID,
            sourceID: sourceID,
            versionSeq: 1,
            contentSHA256: contentSHA,
            sectionHashes: sectionHashes,
            markdownRelPath: savedMarkdown.relPath,
            rawArtifactRelPath: rawRelPath,
            diffSummary: nil,
            fetchedAt: now
        )
        try await knowledgeStore.saveSnapshot(snapshot)

        source.currentSnapshotID = snapshotID
        try await knowledgeStore.upsertSource(source)

        let policy = WatchPolicy(
            sourceID: sourceID,
            enabled: watchCadence != .manual,
            cadence: watchCadence,
            lastPingedAt: now,
            lastChangedAt: now
        )
        try await knowledgeStore.upsertWatchPolicy(policy)

        try await indexSnapshotMarkdown(
            normalizedMarkdown,
            snapshotID: snapshotID,
            source: source,
            headingFilter: nil
        )
        try await refreshNotebookCentroid(notebookID: notebookID)

        return source
    }

    /// Fetches a remote URL through the 5-tier deterministic extraction waterfall, snapshots it on disk,
    /// saves canonical rows in `state/knowledge.sqlite`, and indexes chunks into `.cache/search-index.sqlite`.
    @discardableResult
    public func pinURLSource(
        notebookID: ULID,
        url: URL,
        title: String? = nil,
        trustTier: CorpusTrustTier = .pinnedAuthoritative,
        versionMode: VersionMode = .rollingLatest,
        watchCadence: WatchCadence = .manual
    ) async throws -> Source {
        _ = try await requireNotebook(id: notebookID)
        let fetched = try await ingestionService.ingestURL(
            url,
            notebookID: notebookID,
            trustTier: trustTier,
            versionMode: versionMode
        )

        let resolvedTitle = (title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? title!.trimmingCharacters(in: .whitespacesAndNewlines)
            : fetched.title

        return try await pinMarkdownSource(
            notebookID: notebookID,
            title: resolvedTitle,
            markdown: fetched.markdown,
            canonicalURL: fetched.canonicalURL,
            sourceType: fetched.sourceType,
            trustTier: trustTier,
            versionMode: versionMode,
            watchCadence: watchCadence,
            extractionTier: fetched.extractionTier,
            etag: fetched.etag,
            lastModified: fetched.lastModified,
            rawArtifactData: fetched.rawArtifactData,
            rawArtifactExtension: fetched.sourceType == .pdf ? "pdf" : nil
        )
    }

    /// Ingests a local file (`.pdf`, `.md`, `.html`, `.txt`) via `IngestionService`, preserving raw PDF bytes
    /// alongside the extracted canonical Markdown snapshot.
    @discardableResult
    public func pinLocalFileSource(
        notebookID: ULID,
        fileURL: URL,
        title: String? = nil,
        trustTier: CorpusTrustTier = .pinnedAuthoritative,
        watchCadence: WatchCadence = .manual
    ) async throws -> Source {
        _ = try await requireNotebook(id: notebookID)
        let fetched = try await ingestionService.ingestLocalFile(
            fileURL,
            notebookID: notebookID,
            trustTier: trustTier
        )

        let resolvedTitle = (title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? title!.trimmingCharacters(in: .whitespacesAndNewlines)
            : fetched.title

        return try await pinMarkdownSource(
            notebookID: notebookID,
            title: resolvedTitle,
            markdown: fetched.markdown,
            canonicalURL: fetched.canonicalURL,
            sourceType: fetched.sourceType,
            trustTier: trustTier,
            versionMode: .rollingLatest,
            watchCadence: watchCadence,
            extractionTier: fetched.extractionTier,
            etag: fetched.etag,
            lastModified: fetched.lastModified,
            rawArtifactData: fetched.rawArtifactData,
            rawArtifactExtension: fetched.sourceType == .pdf ? "pdf" : nil
        )
    }

    // MARK: - Snapshot Readers

    /// Loads canonical Markdown text for a source's current (or specified) snapshot.
    public func loadSourceSnapshotMarkdown(
        sourceID: ULID,
        snapshotID: ULID? = nil
    ) async throws -> String {
        let source = try await requireSource(id: sourceID)
        guard let targetSnapshotID = snapshotID ?? source.currentSnapshotID,
              let snapshot = try await knowledgeStore.fetchSnapshot(id: targetSnapshotID)
        else {
            throw DomainError.entityNotFound(entity: "SourceSnapshot", id: (snapshotID ?? source.id).canonicalString)
        }
        let fileURL = absoluteVaultURL(forRelativePath: snapshot.markdownRelPath)
        do {
            return try String(contentsOf: fileURL, encoding: .utf8)
        } catch {
            throw StorageError.vaultIOError(
                path: fileURL.path,
                message: "Failed to load source snapshot Markdown: \(error.localizedDescription)"
            )
        }
    }

    /// Loads raw PDF bytes for a PDF source snapshot so `PDFView` can display the original document.
    public func loadSourcePDFData(
        sourceID: ULID,
        snapshotID: ULID? = nil
    ) async throws -> Data? {
        let source = try await requireSource(id: sourceID)
        guard let targetSnapshotID = snapshotID ?? source.currentSnapshotID,
              let snapshot = try await knowledgeStore.fetchSnapshot(id: targetSnapshotID)
        else {
            return nil
        }
        guard let rawRelPath = snapshot.rawArtifactRelPath else {
            return nil
        }
        let fileURL = absoluteVaultURL(forRelativePath: rawRelPath)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return nil
        }
        do {
            return try Data(contentsOf: fileURL)
        } catch {
            throw StorageError.vaultIOError(
                path: fileURL.path,
                message: "Failed to load raw PDF artifact: \(error.localizedDescription)"
            )
        }
    }

    // MARK: - Living Documentation Ping, Diff & W3C Fuzzy Re-Anchoring (PRD Epic 2)

    public func pingSource(sourceID: ULID) async throws -> PingResponseDTO {
        let report = try await pingSourceWithDiff(sourceID: sourceID)
        return report.response
    }

    /// Executes a cheap-first conditional Ping check (`HEAD`/`If-None-Match` -> `304`),
    /// performs targeted section re-indexing and 3-tier W3C fuzzy re-anchoring on change,
    /// propagates staleness to Notes/StudyItems/Concepts, and returns a full `PingDiffReport`.
    public func pingSourceWithDiff(sourceID: ULID) async throws -> PingDiffReport {
        var source = try await requireSource(id: sourceID)
        let currentSnapshot: SourceSnapshot?
        let currentMarkdown: String?

        if let snapID = source.currentSnapshotID {
            currentSnapshot = try await knowledgeStore.fetchSnapshot(id: snapID)
            if let relPath = currentSnapshot?.markdownRelPath {
                currentMarkdown = try? String(contentsOf: absoluteVaultURL(forRelativePath: relPath), encoding: .utf8)
            } else {
                currentMarkdown = nil
            }
        } else {
            currentSnapshot = nil
            currentMarkdown = nil
        }

        let check = try await ingestionService.pingSource(
            source,
            currentSnapshot: currentSnapshot,
            currentMarkdown: currentMarkdown
        )

        let now = Date()
        var policy = try await knowledgeStore.fetchWatchPolicy(sourceID: source.id)
            ?? WatchPolicy(sourceID: source.id)
        policy.lastPingedAt = now

        switch check.outcome {
        case .notModified304:
            policy.consecutiveErrors = 0
            try await knowledgeStore.upsertWatchPolicy(policy)
            let response = PingResponseDTO(
                sourceID: source.id,
                changed: false,
                httpNotModified: true,
                newSnapshotID: nil,
                mutatedHeadingCount: 0,
                staleAnchorCount: 0,
                latencyMs: check.latencyMs,
                message: "Up to date (HTTP 304 Not Modified)"
            )
            return PingDiffReport(
                response: response,
                source: source,
                previousSnapshot: currentSnapshot,
                currentSnapshot: currentSnapshot
            )

        case .unchangedContentHash(let newETag, let newLastModified):
            policy.consecutiveErrors = 0
            try await knowledgeStore.upsertWatchPolicy(policy)
            if source.etag != newETag || source.lastModified != newLastModified {
                source.etag = newETag
                source.lastModified = newLastModified
                source.updatedAt = now
                try await knowledgeStore.upsertSource(source)
            }
            let response = PingResponseDTO(
                sourceID: source.id,
                changed: false,
                httpNotModified: false,
                newSnapshotID: nil,
                mutatedHeadingCount: 0,
                staleAnchorCount: 0,
                latencyMs: check.latencyMs,
                message: "No substantive content changes detected"
            )
            return PingDiffReport(
                response: response,
                source: source,
                previousSnapshot: currentSnapshot,
                currentSnapshot: currentSnapshot
            )

        case .unreachable(let reason):
            policy.consecutiveErrors += 1
            try await knowledgeStore.upsertWatchPolicy(policy)
            source.status = .unreachable
            source.updatedAt = now
            try await knowledgeStore.upsertSource(source)

            // Mark anchors .sourceRemoved if upstream returned 404/410
            var staleCount = 0
            var reanchorResults: [ReAnchorResult] = []
            if reason.contains("404") || reason.contains("410") {
                let anchors = try await knowledgeStore.listAnchors(sourceID: source.id)
                let allHeadings = Set(anchors.map(\.headingPath))
                if !allHeadings.isEmpty, let oldSnapID = currentSnapshot?.id {
                    let event = SourceSectionsChanged(
                        sourceID: source.id,
                        notebookID: source.notebookID,
                        oldSnapshotID: oldSnapID,
                        newSnapshotID: oldSnapID,
                        removedHeadingPaths: Array(allHeadings),
                        occurredAt: now
                    )
                    reanchorResults = try await runReanchorAndPropagateStaleness(
                        source: source,
                        event: event,
                        oldSnapshotMarkdown: currentMarkdown ?? "",
                        newSnapshotMarkdown: "",
                        now: now
                    )
                    staleCount = reanchorResults.filter { $0.newStatus.requiresReview }.count
                }
            }

            let response = PingResponseDTO(
                sourceID: source.id,
                changed: false,
                httpNotModified: false,
                newSnapshotID: nil,
                mutatedHeadingCount: 0,
                staleAnchorCount: staleCount,
                latencyMs: check.latencyMs,
                message: "Source unreachable: \(reason)"
            )
            return PingDiffReport(
                response: response,
                source: source,
                previousSnapshot: currentSnapshot,
                currentSnapshot: currentSnapshot,
                reanchorResults: reanchorResults
            )

        case .needsManualCapture(let reason):
            policy.consecutiveErrors += 1
            try await knowledgeStore.upsertWatchPolicy(policy)
            source.status = .needsManualCapture
            source.updatedAt = now
            try await knowledgeStore.upsertSource(source)
            let response = PingResponseDTO(
                sourceID: source.id,
                changed: false,
                httpNotModified: false,
                newSnapshotID: nil,
                mutatedHeadingCount: 0,
                staleAnchorCount: 0,
                latencyMs: check.latencyMs,
                message: "Manual capture required: \(reason)"
            )
            return PingDiffReport(
                response: response,
                source: source,
                previousSnapshot: currentSnapshot,
                currentSnapshot: currentSnapshot
            )

        case .updated(let event, let fetched):
            policy.consecutiveErrors = 0
            policy.lastChangedAt = now
            try await knowledgeStore.upsertWatchPolicy(policy)
            return try await applySourceUpdate(
                source: source,
                currentSnapshot: currentSnapshot,
                currentMarkdown: currentMarkdown ?? "",
                event: event,
                fetched: fetched,
                latencyMs: check.latencyMs,
                now: now
            )
        }
    }

    /// Simulates an upstream documentation update locally for live Pin+Ping diff & W3C re-anchoring demos
    /// (and deterministic offline tests) without requiring a network round-trip.
    @discardableResult
    public func simulateDocUpdateForDemo(
        sourceID: ULID,
        updatedMarkdown: String
    ) async throws -> PingDiffReport {
        let clock = ContinuousClock()
        let start = clock.now

        let source = try await requireSource(id: sourceID)
        let currentSnapshot: SourceSnapshot?
        let oldMarkdown: String
        if let snapID = source.currentSnapshotID {
            currentSnapshot = try await knowledgeStore.fetchSnapshot(id: snapID)
            if let relPath = currentSnapshot?.markdownRelPath {
                oldMarkdown = (try? String(contentsOf: absoluteVaultURL(forRelativePath: relPath), encoding: .utf8)) ?? ""
            } else {
                oldMarkdown = ""
            }
        } else {
            currentSnapshot = nil
            oldMarkdown = ""
        }

        let normalizedNew = sectionProcessor.normalize(updatedMarkdown)
        let newContentSHA = sectionProcessor.computeContentSHA256(normalizedNew, alreadyNormalized: true)
        let newSectionHashes = ingestionService.computeSectionHashes(markdown: normalizedNew)

        let oldSectionHashes = currentSnapshot?.sectionHashes ?? ingestionService.computeSectionHashes(markdown: oldMarkdown)
        let diff = sectionProcessor.computeDiff(
            oldSectionHashes: oldSectionHashes,
            newSectionHashes: newSectionHashes
        )

        let now = Date()
        var policy = try await knowledgeStore.fetchWatchPolicy(sourceID: source.id)
            ?? WatchPolicy(sourceID: source.id)
        policy.lastPingedAt = now

        if currentSnapshot?.contentSHA256 == newContentSHA || (!diff.hasSubstantiveChanges && currentSnapshot != nil) {
            try await knowledgeStore.upsertWatchPolicy(policy)
            let response = PingResponseDTO(
                sourceID: source.id,
                changed: false,
                httpNotModified: false,
                newSnapshotID: nil,
                mutatedHeadingCount: 0,
                staleAnchorCount: 0,
                latencyMs: Self.durationMilliseconds(clock.now - start),
                message: "Simulated doc matches current snapshot"
            )
            return PingDiffReport(
                response: response,
                source: source,
                previousSnapshot: currentSnapshot,
                currentSnapshot: currentSnapshot,
                diffSummary: diff
            )
        }

        let event = SourceSectionsChanged(
            sourceID: source.id,
            notebookID: source.notebookID,
            oldSnapshotID: currentSnapshot?.id,
            newSnapshotID: ULID.generate(at: now),
            addedHeadingPaths: diff.addedHeadings,
            mutatedHeadingPaths: diff.mutatedHeadings,
            removedHeadingPaths: diff.removedHeadings,
            occurredAt: now
        )

        let fetched = FetchedSourceResult(
            canonicalURL: source.canonicalURL,
            title: source.title,
            sourceType: source.sourceType,
            extractionTier: source.extractionTier ?? .tier0MarkdownNative,
            markdown: normalizedNew,
            sectionHashes: newSectionHashes,
            contentSHA256: newContentSHA,
            etag: source.etag,
            lastModified: source.lastModified
        )

        policy.lastChangedAt = now
        policy.consecutiveErrors = 0
        try await knowledgeStore.upsertWatchPolicy(policy)

        return try await applySourceUpdate(
            source: source,
            currentSnapshot: currentSnapshot,
            currentMarkdown: oldMarkdown,
            event: event,
            fetched: fetched,
            latencyMs: Self.durationMilliseconds(clock.now - start),
            now: now
        )
    }

    // MARK: - Private Update, Targeted Re-Indexing & Staleness Propagation

    private func applySourceUpdate(
        source initialSource: Source,
        currentSnapshot: SourceSnapshot?,
        currentMarkdown: String,
        event: SourceSectionsChanged,
        fetched: FetchedSourceResult,
        latencyMs: Int,
        now: Date
    ) async throws -> PingDiffReport {
        var source = initialSource
        let notebook = try await requireNotebook(id: source.notebookID)
        let priorSnapshots = try await knowledgeStore.listSnapshots(sourceID: source.id)
        let nextSeq = (priorSnapshots.map(\.versionSeq).max() ?? currentSnapshot?.versionSeq ?? 0) + 1

        let normalizedMarkdown = sectionProcessor.normalize(fetched.markdown)
        let slug = Self.slugify(source.title)
        let savedMarkdown = try vaultManager.saveSourceSnapshot(
            notebookSlug: notebook.slug,
            filename: "\(slug)-\(source.id.canonicalString.prefix(6).lowercased())-v\(nextSeq).md",
            markdown: normalizedMarkdown
        )

        let oldHashes = currentSnapshot?.sectionHashes ?? [:]
        let diffSummary = sectionProcessor.computeDiff(
            oldSectionHashes: oldHashes,
            newSectionHashes: fetched.sectionHashes
        )

        let newSnapshot = SourceSnapshot(
            id: event.newSnapshotID,
            sourceID: source.id,
            versionSeq: nextSeq,
            contentSHA256: fetched.contentSHA256,
            sectionHashes: fetched.sectionHashes,
            markdownRelPath: savedMarkdown.relPath,
            rawArtifactRelPath: currentSnapshot?.rawArtifactRelPath,
            diffSummary: diffSummary,
            fetchedAt: now
        )
        try await knowledgeStore.saveSnapshot(newSnapshot)

        source.currentSnapshotID = newSnapshot.id
        source.etag = fetched.etag ?? source.etag
        source.lastModified = fetched.lastModified ?? source.lastModified
        source.status = .active
        source.updatedAt = now
        try await knowledgeStore.upsertSource(source)

        // 1. Targeted section-level re-indexing in disposable `.cache/search-index.sqlite`
        let headingsToDelete = Array(Set(event.mutatedHeadingPaths).union(event.removedHeadingPaths))
        if !headingsToDelete.isEmpty {
            let snapshotsToClean = priorSnapshots.isEmpty
                ? (currentSnapshot.map { [$0] } ?? [])
                : priorSnapshots
            for oldSnap in snapshotsToClean {
                try await searchIndex.deleteChunks(
                    snapshotID: oldSnap.id,
                    headingPaths: headingsToDelete
                )
            }
            chunkMetadataCache = chunkMetadataCache.filter { _, meta in
                !(meta.sourceID == source.id && headingsToDelete.contains(meta.headingPath))
            }
        }

        let headingsToIndex = event.headingsRequiringReindex
        if !headingsToIndex.isEmpty {
            try await indexSnapshotMarkdown(
                normalizedMarkdown,
                snapshotID: newSnapshot.id,
                source: source,
                headingFilter: headingsToIndex
            )
        } else if currentSnapshot == nil {
            try await indexSnapshotMarkdown(
                normalizedMarkdown,
                snapshotID: newSnapshot.id,
                source: source,
                headingFilter: nil
            )
        }

        // 2. 3-Tier W3C Fuzzy Re-Anchoring & Downstream Staleness Propagation
        let reanchorResults = try await runReanchorAndPropagateStaleness(
            source: source,
            event: event,
            oldSnapshotMarkdown: currentMarkdown,
            newSnapshotMarkdown: normalizedMarkdown,
            now: now
        )

        // 3. Refresh notebook centroid
        try await refreshNotebookCentroid(notebookID: source.notebookID)

        // 4. Build section text map for side-by-side diff display
        let parsedNewSections = sectionProcessor.parseSections(normalizedMarkdown)
        var mutatedSectionText: [String: String] = [:]
        let changedHeadingsSet = Set(event.addedHeadingPaths).union(event.mutatedHeadingPaths)
        for section in parsedNewSections where changedHeadingsSet.contains(section.headingPath) {
            mutatedSectionText[section.headingPath] = section.content
        }

        let staleAnchorCount = reanchorResults.filter { $0.newStatus.requiresReview }.count
        let mutatedCount = event.addedHeadingPaths.count + event.mutatedHeadingPaths.count + event.removedHeadingPaths.count

        let response = PingResponseDTO(
            sourceID: source.id,
            changed: true,
            httpNotModified: false,
            newSnapshotID: newSnapshot.id,
            mutatedHeadingCount: mutatedCount,
            staleAnchorCount: staleAnchorCount,
            latencyMs: latencyMs,
            message: "Updated to v\(nextSeq): \(mutatedCount) section(s) changed, \(staleAnchorCount) anchor(s) need review"
        )

        return PingDiffReport(
            response: response,
            source: source,
            previousSnapshot: currentSnapshot,
            currentSnapshot: newSnapshot,
            diffSummary: diffSummary,
            reanchorResults: reanchorResults,
            mutatedSectionMarkdownByHeading: mutatedSectionText
        )
    }

    private func runReanchorAndPropagateStaleness(
        source: Source,
        event: SourceSectionsChanged,
        oldSnapshotMarkdown: String,
        newSnapshotMarkdown: String,
        now: Date
    ) async throws -> [ReAnchorResult] {
        let anchors = try await knowledgeStore.listAnchors(sourceID: source.id)
        guard !anchors.isEmpty else { return [] }

        // Build downstream impact lookup maps (Notes, StudyItems, Concepts)
        let notes = try await knowledgeStore.listNotes(notebookID: source.notebookID)
        var noteIDsByAnchorID: [ULID: [ULID]] = [:]
        var noteAnchorsByNoteID: [ULID: [NoteAnchor]] = [:]
        for note in notes {
            let linked = try await knowledgeStore.listNoteAnchors(noteID: note.id)
            noteAnchorsByNoteID[note.id] = linked
            for na in linked {
                noteIDsByAnchorID[na.anchorID, default: []].append(note.id)
            }
        }

        let studyItems = try await knowledgeStore.listStudyItems(notebookID: source.notebookID, status: nil)
        var studyItemIDsByAnchorID: [ULID: [ULID]] = [:]
        var conceptIDsByAnchorID: [ULID: [ULID]] = [:]
        for item in studyItems {
            for anchorID in item.anchorIDs {
                studyItemIDsByAnchorID[anchorID, default: []].append(item.id)
                conceptIDsByAnchorID[anchorID, default: []].append(contentsOf: item.conceptIDs)
            }
        }

        let results = studyEngine.anchorEngine.reanchor(
            anchors: anchors,
            event: event,
            oldSnapshotMarkdown: oldSnapshotMarkdown,
            newSnapshotMarkdown: newSnapshotMarkdown,
            noteIDsByAnchorID: noteIDsByAnchorID,
            studyItemIDsByAnchorID: studyItemIDsByAnchorID,
            conceptIDsByAnchorID: conceptIDsByAnchorID,
            now: now
        )
        guard !results.isEmpty else { return [] }

        var anchorByID = Dictionary(uniqueKeysWithValues: anchors.map { ($0.id, $0) })
        var impactedNoteIDs = Set<ULID>()
        var impactedStudyItemIDs = Set<ULID>()
        var impactedConceptIDs = Set<ULID>()

        for result in results {
            try await knowledgeStore.upsertAnchor(result.updatedAnchor)
            anchorByID[result.anchorID] = result.updatedAnchor
            impactedNoteIDs.formUnion(result.impactedNoteIDs)
            impactedStudyItemIDs.formUnion(result.impactedStudyItemIDs)
            impactedConceptIDs.formUnion(result.impactedConceptIDs)
        }

        // Propagate rolled-up staleness to impacted StudyItems
        for item in studyItems where impactedStudyItemIDs.contains(item.id) {
            var updatedItem = item
            updatedItem.stalenessStatus = Self.rollupStaleness(
                anchorIDs: item.anchorIDs,
                anchorsByID: anchorByID
            )
            updatedItem.updatedAt = now
            try await knowledgeStore.upsertStudyItem(updatedItem)
            impactedConceptIDs.formUnion(item.conceptIDs)
        }

        // Propagate rolled-up staleness to impacted Notes
        for note in notes where impactedNoteIDs.contains(note.id) {
            var updatedNote = note
            let linkedAnchorIDs = (noteAnchorsByNoteID[note.id] ?? []).map(\.anchorID)
            updatedNote.stalenessStatus = Self.rollupStaleness(
                anchorIDs: linkedAnchorIDs,
                anchorsByID: anchorByID
            )
            updatedNote.updatedAt = now
            try await knowledgeStore.upsertNote(updatedNote)
        }

        // Recompute affected Concept mastery rollups synchronously
        if !impactedConceptIDs.isEmpty {
            _ = try await recomputeConceptMastery(
                notebookID: source.notebookID,
                onlyConceptIDs: impactedConceptIDs,
                now: now
            )
        }

        return results
    }

    func indexSnapshotMarkdown(
        _ markdown: String,
        snapshotID: ULID,
        source: Source,
        headingFilter: Set<String>?
    ) async throws {
        let chunks = ingestionService.chunkMarkdown(
            markdown,
            snapshotID: snapshotID,
            sourceID: source.id,
            notebookID: source.notebookID,
            trustTier: source.trustTier,
            maxTokens: MarkdownSectionProcessor.defaultMaxTokens,
            headingFilter: headingFilter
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
                    sourceTitle: source.title,
                    embedding: vector
                )
            )
            cacheChunk(tagged, sourceTitle: source.title)
        }

        try await searchIndex.indexChunks(records)
    }

    static func rollupStaleness(
        anchorIDs: [ULID],
        anchorsByID: [ULID: SourceAnchor]
    ) -> StalenessStatus {
        var worst: StalenessStatus = .fresh
        for id in anchorIDs {
            guard let status = anchorsByID[id]?.anchorStatus else { continue }
            switch status {
            case .sourceRemoved:
                return .sourceRemoved
            case .stalePendingReview:
                worst = .stalePendingReview
            case .minorEdit:
                if worst == .fresh {
                    worst = .minorEdit
                }
            case .intact:
                break
            }
        }
        return worst
    }
}
