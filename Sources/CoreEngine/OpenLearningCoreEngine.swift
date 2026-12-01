import CoreModels
import Foundation
import IngestionEngine
import LLMBackends
import StorageEngine
import StudyGraphEngine

/// Headless integration facade implementing `CoreEngineAPIProtocol` and typed macOS desktop UI APIs.
///
/// Architectural guarantees:
/// - **Zero `SwiftUI` / `AppKit` imports** (strict headless invariant for FR-6.1 & V1.5 Hummingbird 2).
/// - **Two-DB split (Binding #1)**: durable `<vault>/state/knowledge.sqlite` + append-only JSONL backups
///   vs. truly disposable `<vault>/.cache/search-index.sqlite`.
/// - **Mode A lockdown (Binding #2)**: all LLM turns run under `.closedWorldNoTools` with deterministic
///   `<source_chunks>` `[C1]..[Cn]` injection and post-stream Swift `[C#]` citation validation.
/// - **Zero RAG leakage**: `CrawlCandidate`s stay quarantined in `.pendingTriage` until explicitly promoted.
/// - **Human-gated Card Staging**: AI-drafted flashcards enter `.stagedCandidate` and never bypass into active FSRS-6.
public actor OpenLearningCoreEngine: CoreEngineAPIProtocol {
    // MARK: - Internal Chunk Resolution Cache

    struct CachedChunkMetadata: Sendable {
        let chunkID: ULID
        let sourceID: ULID
        let snapshotID: ULID
        let notebookID: ULID
        let sourceTitle: String
        let headingPath: String
        let trustTier: CorpusTrustTier
        let charStart: Int
        let charEnd: Int
        let pageNumber: Int?
        let text: String
    }

    // MARK: - Dependencies

    public nonisolated let vaultURL: URL
    public nonisolated let vaultManager: MarkdownVaultManager
    public nonisolated let knowledgeStore: any KnowledgeStoreProtocol
    public nonisolated let searchIndex: any SearchIndexProtocol
    public nonisolated let embedder: any LocalEmbedderProtocol
    public nonisolated let orchestrator: ProviderOrchestrator
    public nonisolated let ingestionService: any IngestionServiceProtocol
    public nonisolated let studyEngine: StudyEngine
    public nonisolated let graphLayout: any GraphLayoutProtocol
    public nonisolated let runBroker: RunEventBroker
    public nonisolated let deviceID: String

    let apiKeyStore: any APIKeyStore
    let directAPIHTTPClient: any DirectAPIHTTPClient
    let sectionProcessor: MarkdownSectionProcessor

    // MARK: - Mutable Actor State

    var providerSelection: ProviderSelection
    var chunkMetadataCache: [ULID: CachedChunkMetadata] = [:]
    var crawlCandidatePreviewCache: [ULID: String] = [:]
    var externalWatcherTask: Task<Void, Never>?

    // MARK: - Factory & Dependency-Injected Initializer

    /// Opens (or initializes) a complete local vault at `vaultURL` with production Wave 2 engines:
    /// `SQLiteKnowledgeStore`, `SQLiteSearchIndex`, `LocalAppleEmbedder`, `MarkdownVaultManager`,
    /// `ProviderOrchestrator` (`ClaudeCodeAdapter`, `AntigravityAdapter`, `DirectAPIAdapter`),
    /// `IngestionService`, `StudyEngine`, and `PedagogicalGraphLayout`.
    public static func open(
        vaultURL: URL,
        apiKeyStore: any APIKeyStore = KeychainAPIKeyStore(),
        directAPIHTTPClient: any DirectAPIHTTPClient = URLSessionHTTPClient(),
        enableMemoryPressureMonitor: Bool = true,
        deviceID: String? = nil
    ) throws -> OpenLearningCoreEngine {
        let resolvedVaultURL = vaultURL.resolvingSymlinksInPath().standardizedFileURL
        let vaultManager = MarkdownVaultManager(vaultRootURL: resolvedVaultURL)
        try vaultManager.ensureVaultStructure()

        let knowledgeStore = try SQLiteKnowledgeStore(vaultRootURL: resolvedVaultURL)
        let embedder = LocalAppleEmbedder()
        let searchIndex = try SQLiteSearchIndex(
            vaultRootURL: resolvedVaultURL,
            embeddingModelID: LocalAppleEmbedder.defaultModelID,
            embeddingDimension: LocalAppleEmbedder.defaultDimension
        )

        let claudeAdapter = ClaudeCodeAdapter()
        let antigravityAdapter = AntigravityAdapter()
        let directAdapter = DirectAPIAdapter(
            configuration: DirectAPIAdapter.Configuration(apiProvider: .anthropic),
            httpClient: directAPIHTTPClient,
            apiKeyStore: apiKeyStore
        )

        let promptCache = PromptCacheService(backingStore: knowledgeStore)
        let orchestrator = ProviderOrchestrator(
            adapters: [
                .claudeCode: claudeAdapter,
                .antigravity: antigravityAdapter,
                .directAPI: directAdapter
            ],
            poolPolicy: WarmWorkerPoolPolicy(),
            promptCache: promptCache,
            enableMemoryPressureMonitor: enableMemoryPressureMonitor
        )

        let ingestionService = IngestionService()
        let studyEngine = StudyEngine()
        let graphLayout = PedagogicalGraphLayout()

        let resolvedDeviceID = deviceID ?? Self.defaultDeviceIdentifier()

        return OpenLearningCoreEngine(
            vaultURL: resolvedVaultURL,
            vaultManager: vaultManager,
            knowledgeStore: knowledgeStore,
            searchIndex: searchIndex,
            embedder: embedder,
            orchestrator: orchestrator,
            ingestionService: ingestionService,
            studyEngine: studyEngine,
            graphLayout: graphLayout,
            apiKeyStore: apiKeyStore,
            directAPIHTTPClient: directAPIHTTPClient,
            deviceID: resolvedDeviceID
        )
    }

    /// Dependency-injected initializer for deterministic offline tests and custom runtime topologies.
    public init(
        vaultURL: URL,
        vaultManager: MarkdownVaultManager,
        knowledgeStore: any KnowledgeStoreProtocol,
        searchIndex: any SearchIndexProtocol,
        embedder: any LocalEmbedderProtocol,
        orchestrator: ProviderOrchestrator,
        ingestionService: any IngestionServiceProtocol,
        studyEngine: StudyEngine = StudyEngine(),
        graphLayout: any GraphLayoutProtocol = PedagogicalGraphLayout(),
        apiKeyStore: any APIKeyStore = InMemoryAPIKeyStore(),
        directAPIHTTPClient: any DirectAPIHTTPClient = URLSessionHTTPClient(),
        providerSelection: ProviderSelection = ProviderSelection(),
        deviceID: String = "mac-local"
    ) {
        self.vaultURL = vaultURL.resolvingSymlinksInPath().standardizedFileURL
        self.vaultManager = vaultManager
        self.knowledgeStore = knowledgeStore
        self.searchIndex = searchIndex
        self.embedder = embedder
        self.orchestrator = orchestrator
        self.ingestionService = ingestionService
        self.studyEngine = studyEngine
        self.graphLayout = graphLayout
        self.runBroker = RunEventBroker()
        self.apiKeyStore = apiKeyStore
        self.directAPIHTTPClient = directAPIHTTPClient
        self.sectionProcessor = MarkdownSectionProcessor()
        self.providerSelection = providerSelection
        self.deviceID = deviceID
    }

    // MARK: - Demo Seeding

    /// Seeds a realistic multi-project starter workspace (*"Systems Engineering"* & *"AI & Local Retrieval"*)
    /// with 3 notebooks and persisted grounded conversations whenever the vault has zero notebooks.
    /// Idempotent: returns the first existing notebook immediately when the vault is already populated.
    @discardableResult
    public func seedDemoVaultIfEmpty() async throws -> Notebook {
        let existing = try await knowledgeStore.listNotebooks()
        if let first = existing.first {
            return first
        }
        return try await DemoVaultSeeder.seedDemoVaultIfEmpty(into: self)
    }

    // MARK: - Notebooks (CoreEngineAPIProtocol + Desktop Helpers)

    public func listNotebooks() async throws -> [NotebookDTO] {
        try await listNotebooks(projectID: nil)
    }

    public func listNotebooks(projectID: ULID?) async throws -> [NotebookDTO] {
        let notebooks = try await knowledgeStore.listNotebooks(projectID: projectID)
        var dtos: [NotebookDTO] = []
        dtos.reserveCapacity(notebooks.count)
        for notebook in notebooks {
            dtos.append(try await makeNotebookDTO(for: notebook))
        }
        return dtos
    }

    public func listNotebookEntities(projectID: ULID? = nil) async throws -> [Notebook] {
        try await knowledgeStore.listNotebooks(projectID: projectID)
    }

    public func fetchNotebook(id: ULID) async throws -> Notebook? {
        try await knowledgeStore.fetchNotebook(id: id)
    }

    public func createNotebook(_ request: CreateNotebookRequestDTO) async throws -> NotebookDTO {
        let trimmedTitle = request.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            throw DomainError.invalidInput(field: "title", reason: "Notebook title cannot be empty")
        }

        if let projectID = request.projectID {
            _ = try await requireProject(id: projectID)
        }

        let baseSlug = Self.slugify(request.slug?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? request.slug! : trimmedTitle)
        let existing = try await knowledgeStore.listNotebooks()
        let existingSlugs = Set(existing.map(\.slug))
        var uniqueSlug = baseSlug
        var suffix = 2
        while existingSlugs.contains(uniqueSlug) {
            uniqueSlug = "\(baseSlug)-\(suffix)"
            suffix += 1
        }

        let now = Date()
        let resolvedSummary = request.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedIcon = request.iconName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedIcon = trimmedIcon.isEmpty ? "folder" : trimmedIcon
        let trimmedColor = request.accentColorHex.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedColor = trimmedColor.isEmpty ? "#3B82F6" : trimmedColor

        let notebook = Notebook(
            id: .generate(at: now),
            projectID: request.projectID,
            slug: uniqueSlug,
            title: trimmedTitle,
            summary: resolvedSummary,
            iconName: resolvedIcon,
            accentColorHex: resolvedColor,
            vaultRelPath: "notebooks/\(uniqueSlug)",
            defaultTargetRetention: min(max(request.defaultTargetRetention ?? 0.90, 0.70), 0.99),
            dailyNewCardLimit: max(1, request.dailyNewCardLimit ?? 15),
            strictGroundingMode: request.strictGroundingMode ?? .allSources,
            includeUserNotesInRAG: false,
            createdAt: now,
            updatedAt: now
        )

        try vaultManager.ensureVaultStructure()
        _ = try vaultManager.writeNotebookConfig(for: notebook)
        try await knowledgeStore.createNotebook(notebook)
        return try await makeNotebookDTO(for: notebook)
    }

    public func updateNotebook(_ notebook: Notebook) async throws -> Notebook {
        var updated = notebook
        updated.summary = notebook.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedIcon = notebook.iconName.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.iconName = trimmedIcon.isEmpty ? "folder" : trimmedIcon
        let trimmedColor = notebook.accentColorHex.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.accentColorHex = trimmedColor.isEmpty ? "#3B82F6" : trimmedColor
        updated.updatedAt = Date()
        try await knowledgeStore.updateNotebook(updated)
        _ = try vaultManager.writeNotebookConfig(for: updated)
        return updated
    }

    /// Updates a single-level Project (`Notebook`)'s display metadata (title, summary, SF Symbol icon,
    /// and accent hex color) in one atomic call. Any `nil` argument leaves that field unchanged.
    @discardableResult
    public func updateProjectAppearance(
        notebookID: ULID,
        title: String? = nil,
        summary: String? = nil,
        iconName: String? = nil,
        accentColorHex: String? = nil
    ) async throws -> Notebook {
        var notebook = try await requireNotebook(id: notebookID)
        if let title {
            let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedTitle.isEmpty else {
                throw DomainError.invalidInput(field: "title", reason: "Project title cannot be empty")
            }
            notebook.title = trimmedTitle
        }
        if let summary {
            notebook.summary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let iconName {
            let trimmedIcon = iconName.trimmingCharacters(in: .whitespacesAndNewlines)
            notebook.iconName = trimmedIcon.isEmpty ? "folder" : trimmedIcon
        }
        if let accentColorHex {
            let trimmedColor = accentColorHex.trimmingCharacters(in: .whitespacesAndNewlines)
            notebook.accentColorHex = trimmedColor.isEmpty ? "#3B82F6" : trimmedColor
        }
        return try await updateNotebook(notebook)
    }

    public func deleteNotebook(id: ULID) async throws {
        let sources = try await knowledgeStore.listSources(notebookID: id)
        for source in sources {
            try await searchIndex.deleteChunks(sourceID: source.id)
        }
        let notes = try await knowledgeStore.listNotes(notebookID: id)
        for note in notes {
            try await searchIndex.deleteChunks(sourceID: note.id)
        }
        chunkMetadataCache = chunkMetadataCache.filter { $0.value.notebookID != id }
        try await knowledgeStore.deleteNotebook(id: id)
    }

    // MARK: - Providers & Configuration

    public func healthCheckProviders() async -> [ProviderHealth] {
        await orchestrator.healthCheckAll()
    }

    public func setDirectAPIKey(provider: DirectAPIProvider, apiKey: String) async throws {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw DomainError.invalidInput(field: "apiKey", reason: "API key cannot be empty")
        }
        try await apiKeyStore.setAPIKey(trimmed, for: provider)
        providerSelection.directAPIProvider = provider

        let adapter = DirectAPIAdapter(
            configuration: DirectAPIAdapter.Configuration(apiProvider: provider),
            httpClient: directAPIHTTPClient,
            apiKeyStore: apiKeyStore
        )
        await orchestrator.register(adapter: adapter, for: .directAPI)
    }

    public func deleteDirectAPIKey(provider: DirectAPIProvider) async throws {
        try await apiKeyStore.deleteAPIKey(for: provider)
    }

    public func setSelectedProvider(
        providerKind: ProviderKind,
        modelID: String? = nil,
        effort: ReasoningEffort = .low,
        directAPIProvider: DirectAPIProvider? = nil
    ) async {
        providerSelection.providerKind = providerKind
        providerSelection.modelID = modelID
        providerSelection.effort = effort
        if let directAPIProvider {
            providerSelection.directAPIProvider = directAPIProvider
            let adapter = DirectAPIAdapter(
                configuration: DirectAPIAdapter.Configuration(apiProvider: directAPIProvider),
                httpClient: directAPIHTTPClient,
                apiKeyStore: apiKeyStore
            )
            await orchestrator.register(adapter: adapter, for: .directAPI)
        }
    }

    public func currentProviderSelection() -> ProviderSelection {
        providerSelection
    }

    // MARK: - Durability, Backup & Memory Lifecycle

    /// Idempotent append-only JSONL backup of all `ReviewEvent` and `StudyItem` rows to `<vault>/state/backups/`.
    @discardableResult
    public func exportJSONLBackup() async throws -> VaultBackupResult {
        try vaultManager.ensureVaultStructure()
        let backupsDir = vaultManager.backupsRootURL
        if let sqliteStore = knowledgeStore as? SQLiteKnowledgeStore {
            return try await sqliteStore.exportJSONLBackupWithSummary(to: backupsDir)
        }
        try await knowledgeStore.exportJSONLBackup(to: backupsDir)
        return VaultBackupResult(
            reviewEventsURL: backupsDir.appendingPathComponent(VaultBackupExporter.reviewEventsFilename),
            studyItemsURL: backupsDir.appendingPathComponent(VaultBackupExporter.studyItemsFilename),
            appendedReviewEventCount: 0,
            appendedStudyItemCount: 0
        )
    }

    /// Transitions the engine into State 1 Deep Idle (`<= 80 MB` RAM target, PRD §3.5):
    /// reaps 100% of warm CLI workers, unloads embedder model/caches, clears transient caches,
    /// and shrinks both SQLite databases.
    public func enterDeepIdle() async {
        _ = await enterDeepIdleWithReport()
    }

    /// Performs State 1 Deep Idle cleanup and returns diagnostic counts.
    @discardableResult
    public func enterDeepIdleWithReport() async -> DeepIdleReport {
        let warmBefore = await orchestrator.totalActiveWarmWorkers()
        await orchestrator.reapAllWarmWorkers()
        await orchestrator.promptCache.clearInMemoryCache()
        await embedder.unloadResources()
        await searchIndex.shrinkMemory()
        await knowledgeStore.shrinkMemory()
        chunkMetadataCache.removeAll(keepingCapacity: false)
        let warmAfter = await orchestrator.totalActiveWarmWorkers()

        return DeepIdleReport(
            reapedWarmWorkersBefore: warmBefore,
            activeWarmWorkersAfter: warmAfter,
            embedderUnloaded: true,
            databasesShrunk: true
        )
    }

    /// Completely wipes and rebuilds disposable `<vault>/.cache/search-index.sqlite` from canonical
    /// disk snapshots + Markdown notes + `state/knowledge.sqlite` without touching durable user data
    /// (proves Two-DB durability, Binding #1).
    @discardableResult
    public func rebuildSearchIndex() async throws -> SearchRebuildReport {
        let clock = ContinuousClock()
        let start = clock.now

        try vaultManager.ensureVaultStructure()
        let notebooks = try await knowledgeStore.listNotebooks()
        let modelID = embedder.modelID
        let dimension = embedder.dimension

        var allRecords: [IndexedChunkRecord] = []
        var notebookSourceVectors: [ULID: [[Float]]] = [:]
        var conceptEmbeddingsToStore: [(conceptID: ULID, notebookID: ULID, vector: [Float])] = []
        var indexedSourceCount = 0
        var indexedNoteCount = 0

        chunkMetadataCache.removeAll(keepingCapacity: false)

        for notebook in notebooks {
            // 1. Rebuild source chunks from canonical snapshot Markdown files on disk
            let sources = try await knowledgeStore.listSources(notebookID: notebook.id)
            for source in sources where source.status != .archived {
                guard let snapshotID = source.currentSnapshotID,
                      let snapshot = try await knowledgeStore.fetchSnapshot(id: snapshotID)
                else { continue }

                let snapshotURL = absoluteVaultURL(forRelativePath: snapshot.markdownRelPath)
                guard FileManager.default.fileExists(atPath: snapshotURL.path),
                      let markdown = try? String(contentsOf: snapshotURL, encoding: .utf8),
                      !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else { continue }

                let chunks = ingestionService.chunkMarkdown(
                    markdown,
                    snapshotID: snapshot.id,
                    sourceID: source.id,
                    notebookID: notebook.id,
                    trustTier: source.trustTier,
                    maxTokens: MarkdownSectionProcessor.defaultMaxTokens,
                    headingFilter: nil
                )
                guard !chunks.isEmpty else { continue }

                let embeddings = try await embedder.embedBatch(chunks.map(\.text))
                for (chunk, vector) in zip(chunks, embeddings) {
                    var taggedChunk = chunk
                    taggedChunk.embeddingModelID = modelID
                    allRecords.append(
                        IndexedChunkRecord(
                            chunk: taggedChunk,
                            sourceTitle: source.title,
                            embedding: vector
                        )
                    )
                    cacheChunk(taggedChunk, sourceTitle: source.title)
                    notebookSourceVectors[notebook.id, default: []].append(vector)
                }
                indexedSourceCount += 1
            }

            // 2. Rebuild user note chunks from canonical Markdown notes on disk
            let notes = try await knowledgeStore.listNotes(notebookID: notebook.id)
            for note in notes {
                let noteURL = absoluteVaultURL(forRelativePath: note.fileRelPath)
                guard FileManager.default.fileExists(atPath: noteURL.path),
                      let raw = try? String(contentsOf: noteURL, encoding: .utf8)
                else { continue }

                let parsed = MarkdownVaultManager.parseMarkdownNote(raw)
                let body = parsed.body.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !body.isEmpty else { continue }

                let chunks = ingestionService.chunkMarkdown(
                    parsed.body,
                    snapshotID: note.id,
                    sourceID: note.id,
                    notebookID: notebook.id,
                    trustTier: .userNote,
                    maxTokens: MarkdownSectionProcessor.defaultMaxTokens,
                    headingFilter: nil
                )
                guard !chunks.isEmpty else { continue }

                let embeddings = try await embedder.embedBatch(chunks.map(\.text))
                for (chunk, vector) in zip(chunks, embeddings) {
                    var taggedChunk = chunk
                    taggedChunk.embeddingModelID = modelID
                    allRecords.append(
                        IndexedChunkRecord(
                            chunk: taggedChunk,
                            sourceTitle: note.title,
                            embedding: vector
                        )
                    )
                    cacheChunk(taggedChunk, sourceTitle: note.title)
                }
                indexedNoteCount += 1
            }

            // 3. Recompute concept embeddings
            let concepts = try await knowledgeStore.listConcepts(notebookID: notebook.id)
            for concept in concepts where concept.status != .rejected {
                let text = conceptEmbeddingText(for: concept)
                let vector = try await embedder.embed(text: text)
                conceptEmbeddingsToStore.append((concept.id, notebook.id, vector))
            }
        }

        // Wipe physical `.cache/search-index.sqlite` and rebuild atomically
        if let sqliteIndex = searchIndex as? SQLiteSearchIndex {
            try await sqliteIndex.wipeAndRebuild(
                embeddingModelID: modelID,
                dimension: dimension,
                records: allRecords
            )
        } else {
            try await searchIndex.resetIndex(embeddingModelID: modelID, dimension: dimension)
            if !allRecords.isEmpty {
                try await searchIndex.indexChunks(allRecords)
            }
        }

        for entry in conceptEmbeddingsToStore {
            try await searchIndex.upsertConceptEmbedding(
                conceptID: entry.conceptID,
                notebookID: entry.notebookID,
                embedding: entry.vector,
                modelID: modelID
            )
        }

        for (notebookID, vectors) in notebookSourceVectors {
            if let centroid = Self.meanNormalizedVector(vectors, dimension: dimension) {
                try await searchIndex.updateNotebookCentroid(
                    notebookID: notebookID,
                    centroid: centroid,
                    modelID: modelID
                )
            }
        }

        let elapsed = clock.now - start
        let durationMs = Self.durationMilliseconds(elapsed)

        return SearchRebuildReport(
            indexedSourceCount: indexedSourceCount,
            indexedNoteCount: indexedNoteCount,
            indexedChunkCount: allRecords.count,
            updatedConceptEmbeddings: conceptEmbeddingsToStore.count,
            durationMs: durationMs
        )
    }

    /// Graceful teardown cancelling background vault watchers and reaping all warm CLI workers.
    public func shutdown() async {
        stopExternalVaultWatcher()
        await orchestrator.shutdownAll()
        await embedder.unloadResources()
        await searchIndex.shrinkMemory()
        await knowledgeStore.shrinkMemory()
    }

    // MARK: - Internal Shared Helpers

    func requireProject(id: ULID) async throws -> Project {
        guard let project = try await knowledgeStore.fetchProject(id: id) else {
            throw DomainError.entityNotFound(entity: "Project", id: id.canonicalString)
        }
        return project
    }

    func requireNotebook(id: ULID) async throws -> Notebook {
        guard let notebook = try await knowledgeStore.fetchNotebook(id: id) else {
            throw DomainError.entityNotFound(entity: "Notebook", id: id.canonicalString)
        }
        return notebook
    }

    func requireConversation(id: ULID) async throws -> Conversation {
        guard let conversation = try await knowledgeStore.fetchConversation(id: id) else {
            throw DomainError.entityNotFound(entity: "Conversation", id: id.canonicalString)
        }
        return conversation
    }

    func requireSource(id: ULID) async throws -> Source {
        guard let source = try await knowledgeStore.fetchSource(id: id) else {
            throw DomainError.entityNotFound(entity: "Source", id: id.canonicalString)
        }
        return source
    }

    func requireNote(id: ULID) async throws -> Note {
        guard let note = try await knowledgeStore.fetchNote(id: id) else {
            throw DomainError.entityNotFound(entity: "Note", id: id.canonicalString)
        }
        return note
    }

    func requireStudyItem(id: ULID) async throws -> StudyItem {
        guard let item = try await knowledgeStore.fetchStudyItem(id: id) else {
            throw DomainError.entityNotFound(entity: "StudyItem", id: id.canonicalString)
        }
        return item
    }

    func makeNotebookDTO(for notebook: Notebook) async throws -> NotebookDTO {
        let sources = try await knowledgeStore.listSources(notebookID: notebook.id)
        let notes = try await knowledgeStore.listNotes(notebookID: notebook.id)
        let activeItems = try await knowledgeStore.listStudyItems(notebookID: notebook.id, status: .active)
        let staleAnchors = try await knowledgeStore.listStaleAnchors(notebookID: notebook.id)

        let now = Date()
        let dueCount = activeItems.filter { $0.fsrs.state == .new || $0.fsrs.dueAt <= now }.count
        let staleSourceIDs = Set(staleAnchors.map(\.sourceID))

        return NotebookDTO(
            id: notebook.id,
            projectID: notebook.projectID,
            slug: notebook.slug,
            title: notebook.title,
            summary: notebook.summary,
            iconName: notebook.iconName,
            accentColorHex: notebook.accentColorHex,
            defaultTargetRetention: notebook.defaultTargetRetention,
            dailyNewCardLimit: notebook.dailyNewCardLimit,
            strictGroundingMode: notebook.strictGroundingMode,
            includeUserNotesInRAG: notebook.includeUserNotesInRAG,
            sourceCount: sources.filter { $0.status != .archived }.count,
            noteCount: notes.count,
            dueCardCount: dueCount,
            staleSourceCount: staleSourceIDs.count,
            updatedAt: notebook.updatedAt
        )
    }

    func absoluteVaultURL(forRelativePath relPath: String) -> URL {
        if relPath.hasPrefix("/") {
            return URL(fileURLWithPath: relPath)
        }
        return vaultURL.appendingPathComponent(relPath, isDirectory: false)
    }

    func cacheChunk(_ chunk: SourceChunk, sourceTitle: String) {
        chunkMetadataCache[chunk.id] = CachedChunkMetadata(
            chunkID: chunk.id,
            sourceID: chunk.sourceID,
            snapshotID: chunk.snapshotID,
            notebookID: chunk.notebookID,
            sourceTitle: sourceTitle,
            headingPath: chunk.headingPath,
            trustTier: chunk.trustTier,
            charStart: chunk.charStart,
            charEnd: chunk.charEnd,
            pageNumber: chunk.pageNumber,
            text: chunk.text
        )
    }

    func cacheSearchHits(_ hits: [HybridSearchHit]) {
        for hit in hits {
            chunkMetadataCache[hit.chunkID] = CachedChunkMetadata(
                chunkID: hit.chunkID,
                sourceID: hit.sourceID,
                snapshotID: hit.snapshotID,
                notebookID: hit.notebookID,
                sourceTitle: hit.sourceTitle,
                headingPath: hit.headingPath,
                trustTier: hit.trustTier,
                charStart: hit.charStart,
                charEnd: hit.charEnd,
                pageNumber: hit.pageNumber,
                text: hit.fullChunkText
            )
        }
    }

    func conceptEmbeddingText(for concept: Concept) -> String {
        var parts = [concept.canonicalName]
        if !concept.aliases.isEmpty {
            parts.append(concept.aliases.joined(separator: ", "))
        }
        if !concept.summary.isEmpty {
            parts.append(concept.summary)
        }
        return parts.joined(separator: "\n")
    }

    func upsertConceptEmbedding(_ concept: Concept) async throws {
        let vector = try await embedder.embed(text: conceptEmbeddingText(for: concept))
        try await searchIndex.upsertConceptEmbedding(
            conceptID: concept.id,
            notebookID: concept.notebookID,
            embedding: vector,
            modelID: embedder.modelID
        )
    }

    /// Recomputes and stores the notebook centroid vector in `.cache/search-index.sqlite`
    /// from active sources (plus concepts if no sources exist yet).
    func refreshNotebookCentroid(notebookID: ULID) async throws {
        let sources = try await knowledgeStore.listSources(notebookID: notebookID)
        var sampleTexts: [String] = []

        for source in sources where source.status != .archived {
            guard let snapID = source.currentSnapshotID,
                  let snap = try await knowledgeStore.fetchSnapshot(id: snapID)
            else { continue }
            let url = absoluteVaultURL(forRelativePath: snap.markdownRelPath)
            if let md = try? String(contentsOf: url, encoding: .utf8) {
                let prefix = String(md.prefix(2_000))
                sampleTexts.append("\(source.title)\n\n\(prefix)")
            } else {
                sampleTexts.append(source.title)
            }
        }

        if sampleTexts.isEmpty {
            let concepts = try await knowledgeStore.listConcepts(notebookID: notebookID)
            sampleTexts = concepts
                .filter { $0.status != .rejected }
                .map { conceptEmbeddingText(for: $0) }
        }

        guard !sampleTexts.isEmpty else { return }
        let vectors = try await embedder.embedBatch(sampleTexts)
        if let centroid = Self.meanNormalizedVector(vectors, dimension: embedder.dimension) {
            try await searchIndex.updateNotebookCentroid(
                notebookID: notebookID,
                centroid: centroid,
                modelID: embedder.modelID
            )
        }
    }

    /// Synchronously recomputes mastery rollups for every non-rejected `Concept` in `notebookID`
    /// and persists updated counts/states/staleness flags to `state/knowledge.sqlite`.
    @discardableResult
    func recomputeConceptMastery(
        notebookID: ULID,
        onlyConceptIDs: Set<ULID>? = nil,
        now: Date = Date()
    ) async throws -> [Concept] {
        let concepts = try await knowledgeStore.listConcepts(notebookID: notebookID)
        guard !concepts.isEmpty else { return [] }

        let allItems = try await knowledgeStore.listStudyItems(notebookID: notebookID, status: nil)
        let recentEvents = try await knowledgeStore.listReviewEvents(notebookID: notebookID, since: nil)
        let staleAnchors = try await knowledgeStore.listStaleAnchors(notebookID: notebookID)

        var updatedConcepts: [Concept] = []
        for concept in concepts where concept.status != .rejected {
            if let onlyConceptIDs, !onlyConceptIDs.contains(concept.id) {
                continue
            }
            let recomputed = studyEngine.computeConceptMastery(
                concept: concept,
                items: allItems,
                anchors: staleAnchors,
                recentEvents: recentEvents,
                now: now
            )
            try await knowledgeStore.upsertConcept(recomputed)
            updatedConcepts.append(recomputed)
        }
        return updatedConcepts
    }

    /// Selects the active provider to run an LLM turn, honoring explicit override or `providerSelection`.
    func resolveProviderForTurn(
        requestedProvider: ProviderKind?,
        requestedModelID: String?
    ) async -> (provider: ProviderKind, modelID: String?) {
        let preferred = requestedProvider ?? providerSelection.providerKind
        let effectiveModel: String?
        if let requestedModelID, !requestedModelID.isEmpty {
            effectiveModel = requestedModelID
        } else if requestedProvider == nil || requestedProvider == providerSelection.providerKind {
            effectiveModel = providerSelection.modelID
        } else {
            effectiveModel = nil
        }

        if await orchestrator.adapter(for: preferred) != nil {
            return (preferred, effectiveModel)
        }
        // Fallback to any registered adapter in deterministic priority order
        for candidate in [ProviderKind.claudeCode, .antigravity, .directAPI, .codex, .acpGeneric, .localMLX] {
            if await orchestrator.adapter(for: candidate) != nil {
                return (candidate, requestedModelID)
            }
        }
        return (preferred, effectiveModel)
    }

    static func isProviderUnconfiguredError(_ error: Error) -> Bool {
        guard let providerError = error as? ProviderError else { return false }
        switch providerError {
        case .binaryNotFound, .notAuthenticated, .unsupportedCapability:
            return true
        default:
            return false
        }
    }

    static func meanNormalizedVector(_ vectors: [[Float]], dimension: Int) -> [Float]? {
        let valid = vectors.filter { $0.count == dimension }
        guard !valid.isEmpty, dimension > 0 else { return nil }
        var sum = [Float](repeating: 0, count: dimension)
        for vec in valid {
            for i in 0..<dimension {
                sum[i] += vec[i]
            }
        }
        let inv = 1.0 / Float(valid.count)
        for i in 0..<dimension {
            sum[i] *= inv
        }
        return VectorCodec.l2Normalize(sum)
    }

    static func slugify(_ raw: String) -> String {
        let lowered = raw.lowercased()
        var result = ""
        var prevHyphen = false
        for scalar in lowered.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                result.unicodeScalars.append(scalar)
                prevHyphen = false
            } else if !prevHyphen && !result.isEmpty {
                result.append("-")
                prevHyphen = true
            }
        }
        while result.hasSuffix("-") {
            result.removeLast()
        }
        if result.isEmpty {
            return "item-\(ULID.generate().canonicalString.prefix(8).lowercased())"
        }
        return String(result.prefix(64))
    }

    static func durationMilliseconds(_ duration: Duration) -> Int {
        let seconds = Double(duration.components.seconds)
        let atto = Double(duration.components.attoseconds) / 1e18
        return max(0, Int(((seconds + atto) * 1000.0).rounded()))
    }

    static func durationMillisecondsDouble(_ duration: Duration) -> Double {
        let seconds = Double(duration.components.seconds)
        let atto = Double(duration.components.attoseconds) / 1e18
        return max(0.0, (seconds + atto) * 1000.0)
    }

    private static func defaultDeviceIdentifier() -> String {
        let host = ProcessInfo.processInfo.hostName
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return host.isEmpty ? "mac-desktop" : "mac-\(slugify(host))"
    }
}
