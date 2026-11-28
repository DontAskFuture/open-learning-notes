import AppKit
import CoreEngine
import CoreModels
import Foundation
import LLMBackends
import Observation
import StorageEngine
import StudyGraphEngine
import SwiftUI

// MARK: - UI View-Model Structs

struct QAConversationTurn: Identifiable, Sendable {
    let id: ULID
    let question: String
    let groundingMode: StrictGroundingMode
    let providerKind: ProviderKind
    let startedAt: Date
    var groundingRail: [CitationChip]
    var retrievalLatencyMs: Double?
    var thinkingText: String
    var answerText: String
    var verifiedChips: [CitationChip]
    var isBeyondSources: Bool
    var warnings: [String]
    var errorMessage: String?
    var usage: TokenUsage?
    var durationMs: Int?
    var isStreaming: Bool

    init(
        id: ULID = .generate(),
        question: String,
        groundingMode: StrictGroundingMode,
        providerKind: ProviderKind,
        startedAt: Date = Date()
    ) {
        self.id = id
        self.question = question
        self.groundingMode = groundingMode
        self.providerKind = providerKind
        self.startedAt = startedAt
        self.groundingRail = []
        self.retrievalLatencyMs = nil
        self.thinkingText = ""
        self.answerText = ""
        self.verifiedChips = []
        self.isBeyondSources = (groundingMode == .augmented)
        self.warnings = []
        self.errorMessage = nil
        self.usage = nil
        self.durationMs = nil
        self.isStreaming = true
    }
}

enum GraphViewMode: String, CaseIterable, Identifiable {
    case prerequisiteDAG = "Prerequisite DAG"
    case egoView = "2-Hop Ego View"

    var id: String { rawValue }
}

enum StudyHubTab: String, CaseIterable, Identifiable {
    case dailyReview = "Daily Review"
    case stagingQueue = "Card Staging"
    case masteryDashboard = "Mastery Dashboard"

    var id: String { rawValue }
}

// MARK: - Main Application State (`@MainActor @Observable`)

@MainActor
@Observable
final class AppState {
    // MARK: Core Engine & Lifecycle

    private(set) var engine: OpenLearningCoreEngine?
    private(set) var vaultURL: URL
    var isBooting: Bool = true
    var bootError: String?
    var isDeepIdle: Bool = false
    var lastDeepIdleReport: DeepIdleReport?
    var lastRebuildReport: SearchRebuildReport?
    var lastBackupResult: VaultBackupResult?

    // MARK: Navigation & Modals

    var selectedSection: WorkspaceSection = .qa
    var selectedStudyTab: StudyHubTab = .dailyReview
    var showCommandPalette: Bool = false
    var showSettingsSheet: Bool = false
    var showNewNotebookSheet: Bool = false
    var showPinSourceSheet: Bool = false
    var presentedCitationSheet: IdentifiableCitation?

    // MARK: Toast Feedback

    var toastMessage: String?
    var toastStyle: ToastBanner.Style = .info
    private var toastDismissTask: Task<Void, Never>?

    // MARK: Notebooks & Corpus

    var notebooks: [NotebookDTO] = []
    var notebookEntities: [Notebook] = []
    var selectedNotebookID: ULID?

    var sources: [SourceDTO] = []
    var sourceEntities: [Source] = []
    var notes: [Note] = []
    var concepts: [Concept] = []
    var graphEdges: [GraphEdge] = []
    var masterySummary: NotebookMasterySummary?
    var dailyQueue: [DailyReviewQueueCard] = []
    var stagedCards: [StudyItem] = []
    var triageCandidates: [CrawlCandidate] = []
    var allTriageCandidates: [CrawlCandidate] = []
    var staleArtifacts: [StaleArtifactDiff] = []
    var staleNotes: [StaleNoteDiff] = []

    // MARK: Providers

    var providerHealths: [ProviderHealth] = []
    var isCheckingProviders: Bool = false
    var providerSelection: ProviderSelection = ProviderSelection(
        providerKind: .claudeCode,
        modelID: nil,
        effort: .low,
        directAPIProvider: .anthropic
    )

    // MARK: Grounded Q&A Studio

    var qaTurns: [QAConversationTurn] = []
    var qaDraftQuestion: String = ""
    var qaGroundingMode: StrictGroundingMode = .allSources
    var qaIncludeNotes: Bool = false
    var isStreamingQA: Bool = false
    var activeCitationInspector: ResolvedCitation?
    var qaSessionID: String?
    private var activeQATask: Task<Void, Never>?

    // MARK: Sources & Reader

    var selectedSourceID: ULID?
    var selectedSourceMarkdown: String = ""
    var selectedSourcePDFData: Data?
    var activeReaderHighlight: ResolvedCitation?
    var activeSourceTurnEstimate: TurnCostEstimate?
    var isPingingSources: Bool = false
    var isDraftingCards: Bool = false
    var lastPingReport: PingDiffReport?

    // MARK: Auto-Crawl

    var isCrawling: Bool = false
    var crawlCurrentURL: String?
    var crawlPagesFetched: Int = 0
    var crawlPagesStaged: Int = 0
    var crawlPagesFiltered: Int = 0
    var crawlEventLog: [String] = []
    private var activeCrawlTask: Task<Void, Never>?

    // MARK: Notes Workspace

    var selectedNoteID: ULID?
    var activeNoteDocument: NoteDocument?
    var activeNoteBodyDraft: String = ""
    var activeNoteBacklinks: [NoteBacklink] = []
    var noteSaveStatus: String = "Saved"
    var pendingEditorInsertion: String?
    private var noteAutoSaveTask: Task<Void, Never>?

    // MARK: Knowledge Graph

    var graphViewMode: GraphViewMode = .prerequisiteDAG
    var graphLayout: GraphLayoutResult = GraphLayoutResult()
    var selectedGraphNodeID: ULID?
    var selectedGraphNodeKind: GraphNodeKind?
    var bottleneckGoalConceptID: ULID?
    var bottleneckConceptIDs: [ULID] = []
    var egoCenterRef: GraphNodeRef?

    // MARK: Stale Patches

    var stalePatchDrafts: [ULID: StalePatchDraft] = [:]
    var draftingPatchItemIDs: Set<ULID> = []

    // MARK: Study Session Stats

    var completedReviewsToday: Int = 0

    // MARK: Automated Screenshot CLI Configuration

    private var screenshotOutputURL: URL?
    private var screenshotDelaySeconds: Double = 1.5
    private var hasScheduledScreenshotCapture: Bool = false

    // MARK: Computed Helpers

    var activeNotebook: Notebook? {
        guard let id = selectedNotebookID else { return notebookEntities.first }
        return notebookEntities.first(where: { $0.id == id })
    }

    var activeNotebookDTO: NotebookDTO? {
        guard let id = selectedNotebookID else { return notebooks.first }
        return notebooks.first(where: { $0.id == id })
    }

    var totalDueCards: Int {
        dailyQueue.count
    }

    var totalStaleCount: Int {
        staleArtifacts.count + staleNotes.count
    }

    var pendingTriageCount: Int {
        triageCandidates.count
    }

    var selectedSourcesCount: Int {
        sources.filter(\.isSelectedForQA).count
    }

    var pinnedSourcesCount: Int {
        sources.filter { $0.trustTier == .pinnedAuthoritative }.count
    }

    var selectedSource: SourceDTO? {
        guard let id = selectedSourceID else { return sources.first }
        return sources.first(where: { $0.id == id })
    }

    var menuBarStatusLine: String {
        if isDeepIdle {
            return "Deep Idle (≤ 80 MB)"
        }
        var parts: [String] = []
        if totalDueCards > 0 {
            parts.append("\(totalDueCards) due")
        }
        if totalStaleCount > 0 {
            parts.append("\(totalStaleCount) stale")
        }
        if pendingTriageCount > 0 {
            parts.append("\(pendingTriageCount) triage")
        }
        return parts.isEmpty ? "Ready" : parts.joined(separator: " · ")
    }

    // MARK: Init

    init(vaultURL: URL? = nil) {
        self.vaultURL = vaultURL ?? Self.resolveLaunchVaultURL()
        applyCLILaunchArguments()
    }

    static func defaultVaultURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents", isDirectory: true)
            .appendingPathComponent("OpenLearningVault", isDirectory: true)
    }

    private static func resolveLaunchVaultURL() -> URL {
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "--vault"), idx + 1 < args.count {
            let path = (args[idx + 1] as NSString).expandingTildeInPath
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return defaultVaultURL()
    }

    private func applyCLILaunchArguments() {
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "--screenshot-tab"), idx + 1 < args.count {
            let tabArg = args[idx + 1].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if tabArg == "settings" {
                showSettingsSheet = true
            } else if tabArg == "palette" || tabArg == "search" {
                showCommandPalette = true
            } else if tabArg == "staging" {
                selectedSection = .study
                selectedStudyTab = .stagingQueue
            } else if tabArg == "dashboard" {
                selectedSection = .study
                selectedStudyTab = .masteryDashboard
            } else if let section = WorkspaceSection.fromCLIArgument(tabArg) {
                selectedSection = section
            }
        }
        if let outIdx = args.firstIndex(of: "--screenshot-out"), outIdx + 1 < args.count {
            let expanded = (args[outIdx + 1] as NSString).expandingTildeInPath
            screenshotOutputURL = URL(fileURLWithPath: expanded)
        }
        if let delayIdx = args.firstIndex(of: "--screenshot-delay"), delayIdx + 1 < args.count,
           let parsedDelay = Double(args[delayIdx + 1]), parsedDelay >= 0 {
            screenshotDelaySeconds = parsedDelay
        }
    }

    // MARK: Boot & Shutdown

    func bootIfNeeded() async {
        guard engine == nil else { return }
        await boot(vaultURL: vaultURL)
    }

    func boot(vaultURL targetURL: URL) async {
        isBooting = true
        bootError = nil
        vaultURL = targetURL

        do {
            let opened = try OpenLearningCoreEngine.open(vaultURL: targetURL)
            self.engine = opened
            _ = try await opened.seedDemoVaultIfEmpty()
            self.providerSelection = await opened.currentProviderSelection()

            try await reloadNotebooksAndWorkspace(preferredNotebookID: nil)
            isDeepIdle = false
            isBooting = false

            // Start FSEvents external vault watcher (Obsidian / VS Code live reconciliation)
            try? await opened.startExternalVaultWatcher { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.handleExternalVaultChange()
                }
            }

            // Probe provider health asynchronously without blocking initial interactive render
            Task { @MainActor [weak self] in
                await self?.refreshProviderHealth()
            }

            // Optional CLI demo query trigger for screenshots
            let args = ProcessInfo.processInfo.arguments
            let hasDemoQuestion: Bool
            if let qIdx = args.firstIndex(of: "--demo-question"), qIdx + 1 < args.count {
                qaDraftQuestion = args[qIdx + 1]
                submitQuestion()
                hasDemoQuestion = true
            } else {
                hasDemoQuestion = false
            }

            // Optional CLI automated NSWindow screenshot capture (`--screenshot-out <path>`)
            if let outURL = screenshotOutputURL, !hasScheduledScreenshotCapture {
                hasScheduledScreenshotCapture = true
                Task { @MainActor [weak self] in
                    await self?.runAutomatedScreenshotAndExit(outputURL: outURL, waitForQA: hasDemoQuestion)
                }
            }
        } catch {
            bootError = error.localizedDescription
            isBooting = false
        }
    }

    private func runAutomatedScreenshotAndExit(outputURL: URL, waitForQA: Bool) async {
        // When --demo-question is active, wait for streaming Q&A to complete (capped at 8.0s max)
        if waitForQA {
            let deadline = Date().addingTimeInterval(8.0)
            while isStreamingQA && Date() < deadline {
                try? await Task.sleep(for: .milliseconds(100))
            }
        }

        // Wait for settle delay so NavigationSplitView, Canvas, and TextKit 2 finish rendering
        let delayMs = max(100, Int((screenshotDelaySeconds * 1000.0).rounded()))
        try? await Task.sleep(for: .milliseconds(delayMs))

        do {
            try WindowSnapshotter.captureMainWindow(to: outputURL)
        } catch {
            let msg = "WindowSnapshotter error: \(error.localizedDescription)\n"
            FileHandle.standardError.write(Data(msg.utf8))
        }

        await shutdownEngine()
        NSApp.terminate(nil)
    }

    func shutdownEngine() async {
        noteAutoSaveTask?.cancel()
        activeQATask?.cancel()
        activeCrawlTask?.cancel()
        if let engine {
            await engine.shutdown()
        }
    }

    // MARK: Toast Notifications

    func showToast(_ message: String, style: ToastBanner.Style = .info, durationSeconds: Double = 3.8) {
        toastDismissTask?.cancel()
        toastMessage = message
        toastStyle = style
        toastDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(durationSeconds))
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
        }
    }

    func dismissToast() {
        toastDismissTask?.cancel()
        toastMessage = nil
    }

    // MARK: Workspace Loading & Refresh

    func reloadNotebooksAndWorkspace(preferredNotebookID: ULID?) async throws {
        guard let engine else { return }
        let dtos = try await engine.listNotebooks()
        let entities = try await engine.listNotebookEntities()
        self.notebooks = dtos
        self.notebookEntities = entities

        let resolvedID: ULID?
        if let preferredNotebookID, entities.contains(where: { $0.id == preferredNotebookID }) {
            resolvedID = preferredNotebookID
        } else if let current = selectedNotebookID, entities.contains(where: { $0.id == current }) {
            resolvedID = current
        } else {
            resolvedID = entities.first?.id
        }
        self.selectedNotebookID = resolvedID

        if let notebook = entities.first(where: { $0.id == resolvedID }) {
            self.qaGroundingMode = notebook.strictGroundingMode
            self.qaIncludeNotes = notebook.includeUserNotesInRAG
        }

        await reloadActiveNotebookData()
    }

    func selectNotebook(_ notebookID: ULID) async {
        guard selectedNotebookID != notebookID else { return }
        selectedNotebookID = notebookID
        qaTurns = []
        activeCitationInspector = nil
        selectedSourceID = nil
        selectedSourceMarkdown = ""
        selectedSourcePDFData = nil
        selectedNoteID = nil
        activeNoteDocument = nil
        activeNoteBodyDraft = ""
        selectedGraphNodeID = nil
        bottleneckGoalConceptID = nil
        bottleneckConceptIDs = []
        egoCenterRef = nil

        if let nb = notebookEntities.first(where: { $0.id == notebookID }) {
            qaGroundingMode = nb.strictGroundingMode
            qaIncludeNotes = nb.includeUserNotesInRAG
        }
        await reloadActiveNotebookData()
    }

    func reloadActiveNotebookData() async {
        guard let engine, let notebookID = selectedNotebookID else { return }

        do {
            async let nbDTOsTask = engine.listNotebooks()
            async let nbEntitiesTask = engine.listNotebookEntities()
            async let sourcesTask = engine.listSources(notebookID: notebookID)
            async let sourceEntitiesTask = engine.listSourceEntities(notebookID: notebookID)
            async let notesTask = engine.listNotes(notebookID: notebookID)
            async let conceptsTask = engine.listConcepts(notebookID: notebookID)
            async let edgesTask = engine.listGraphEdges(notebookID: notebookID, includeSuggested: true, includeRejected: false)
            async let summaryTask = engine.fetchMasterySummary(notebookID: notebookID)
            async let queueTask = engine.fetchScheduledDailyQueue(notebookID: notebookID, limit: 100)
            async let stagedTask = engine.listStagedCards(notebookID: notebookID)
            async let pendingTriageTask = engine.listTriageCandidateEntities(notebookID: notebookID, status: .pendingTriage)
            async let allTriageTask = engine.listTriageCandidateEntities(notebookID: notebookID, status: nil)
            async let staleCardsTask = engine.listStaleArtifacts(notebookID: notebookID)
            async let staleNotesTask = engine.listStaleNotes(notebookID: notebookID)

            self.notebooks = try await nbDTOsTask
            self.notebookEntities = try await nbEntitiesTask
            self.sources = try await sourcesTask
            self.sourceEntities = try await sourceEntitiesTask
            self.notes = try await notesTask
            self.concepts = try await conceptsTask
            self.graphEdges = try await edgesTask
            self.masterySummary = try await summaryTask
            self.dailyQueue = try await queueTask
            self.stagedCards = try await stagedTask
            self.triageCandidates = try await pendingTriageTask
            self.allTriageCandidates = try await allTriageTask
            self.staleArtifacts = try await staleCardsTask
            self.staleNotes = try await staleNotesTask

            // Ensure a source is selected in Sources & Reader
            if let currentSourceID = selectedSourceID, sources.contains(where: { $0.id == currentSourceID }) {
                await loadSourceReader(sourceID: currentSourceID)
            } else if let firstSource = sources.first {
                await loadSourceReader(sourceID: firstSource.id)
            }

            // Ensure a note is selected in Notes workspace
            if let currentNoteID = selectedNoteID, notes.contains(where: { $0.id == currentNoteID }) {
                if activeNoteDocument == nil {
                    await selectNote(currentNoteID)
                } else {
                    activeNoteBacklinks = (try? await engine.fetchNoteBacklinks(noteID: currentNoteID)) ?? []
                }
            } else if let firstNote = notes.first {
                await selectNote(firstNote.id)
            }

            await reloadGraphLayout()
        } catch {
            showToast("Failed to refresh notebook: \(error.localizedDescription)", style: .error)
        }
    }

    // MARK: Notebook Creation & Settings Updates

    func createNotebook(
        title: String,
        targetRetention: Double,
        dailyNewLimit: Int,
        groundingMode: StrictGroundingMode
    ) async {
        guard let engine else { return }
        do {
            let created = try await engine.createNotebook(
                CreateNotebookRequestDTO(
                    title: title,
                    defaultTargetRetention: targetRetention,
                    dailyNewCardLimit: dailyNewLimit,
                    strictGroundingMode: groundingMode
                )
            )
            try await reloadNotebooksAndWorkspace(preferredNotebookID: created.id)
            showToast("Created notebook \"\(created.title)\"", style: .success)
        } catch {
            showToast("Could not create notebook: \(error.localizedDescription)", style: .error)
        }
    }

    func updateActiveNotebookSettings(
        groundingMode: StrictGroundingMode? = nil,
        includeNotes: Bool? = nil,
        targetRetention: Double? = nil,
        dailyNewLimit: Int? = nil
    ) async {
        guard let engine, var notebook = activeNotebook else { return }
        if let groundingMode {
            notebook.strictGroundingMode = groundingMode
            self.qaGroundingMode = groundingMode
        }
        if let includeNotes {
            notebook.includeUserNotesInRAG = includeNotes
            self.qaIncludeNotes = includeNotes
        }
        if let targetRetention {
            notebook.defaultTargetRetention = min(max(targetRetention, 0.80), 0.95)
        }
        if let dailyNewLimit {
            notebook.dailyNewCardLimit = max(1, dailyNewLimit)
        }

        do {
            let saved = try await engine.updateNotebook(notebook)
            if let idx = notebookEntities.firstIndex(where: { $0.id == saved.id }) {
                notebookEntities[idx] = saved
            }
            if let nbID = selectedNotebookID {
                self.masterySummary = try await engine.fetchMasterySummary(notebookID: nbID)
                self.dailyQueue = try await engine.fetchScheduledDailyQueue(notebookID: nbID, limit: 100)
            }
        } catch {
            showToast("Failed to update notebook settings: \(error.localizedDescription)", style: .error)
        }
    }

    // MARK: Sources, Pin & Ping

    func toggleSourceSelection(sourceID: ULID, isSelected: Bool) async {
        guard let engine else { return }
        do {
            try await engine.setSourceSelected(sourceID: sourceID, isSelected: isSelected)
            if let nbID = selectedNotebookID {
                sources = try await engine.listSources(notebookID: nbID)
                sourceEntities = try await engine.listSourceEntities(notebookID: nbID)
            }
        } catch {
            showToast("Could not toggle source: \(error.localizedDescription)", style: .error)
        }
    }

    func loadSourceReader(sourceID: ULID, highlight: ResolvedCitation? = nil) async {
        guard let engine else { return }
        selectedSourceID = sourceID
        activeReaderHighlight = highlight

        do {
            let markdown = try await engine.loadSourceSnapshotMarkdown(sourceID: sourceID, snapshotID: highlight?.snapshotID)
            let pdfData = try await engine.loadSourcePDFData(sourceID: sourceID, snapshotID: highlight?.snapshotID)
            let estimate = try? await engine.estimateStudyPackTurns(
                sourceID: sourceID,
                targetCardCount: 6,
                provider: providerSelection.providerKind
            )
            selectedSourceMarkdown = markdown
            selectedSourcePDFData = pdfData
            activeSourceTurnEstimate = estimate
        } catch {
            selectedSourceMarkdown = ""
            selectedSourcePDFData = nil
            showToast("Could not load source snapshot: \(error.localizedDescription)", style: .error)
        }
    }

    func pinURLSource(
        urlString: String,
        title: String?,
        trustTier: CorpusTrustTier,
        versionMode: VersionMode,
        watchCadence: WatchCadence
    ) async -> Bool {
        guard let engine, let notebookID = selectedNotebookID else { return false }
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme != nil else {
            showToast("Please enter a valid http(s):// or file:// URL.", style: .warning)
            return false
        }
        do {
            let source = try await engine.pinURLSource(
                notebookID: notebookID,
                url: url,
                title: title?.isEmpty == true ? nil : title,
                trustTier: trustTier,
                versionMode: versionMode,
                watchCadence: watchCadence
            )
            await reloadActiveNotebookData()
            await loadSourceReader(sourceID: source.id)
            showToast("Pinned \"\(source.title)\" (\(OLNTheme.label(for: source.sourceType)))", style: .success)
            return true
        } catch {
            showToast("Pin failed: \(error.localizedDescription)", style: .error)
            return false
        }
    }

    func pinLocalFileSource(
        fileURL: URL,
        title: String?,
        trustTier: CorpusTrustTier,
        watchCadence: WatchCadence
    ) async -> Bool {
        guard let engine, let notebookID = selectedNotebookID else { return false }
        do {
            let source = try await engine.pinLocalFileSource(
                notebookID: notebookID,
                fileURL: fileURL,
                title: title?.isEmpty == true ? nil : title,
                trustTier: trustTier,
                watchCadence: watchCadence
            )
            await reloadActiveNotebookData()
            await loadSourceReader(sourceID: source.id)
            showToast("Pinned local file \"\(source.title)\"", style: .success)
            return true
        } catch {
            showToast("Local import failed: \(error.localizedDescription)", style: .error)
            return false
        }
    }

    func pinPastedMarkdownSource(
        title: String,
        markdown: String,
        canonicalURL: String?,
        trustTier: CorpusTrustTier,
        versionMode: VersionMode,
        watchCadence: WatchCadence
    ) async -> Bool {
        guard let engine, let notebookID = selectedNotebookID else { return false }
        let trimmedMD = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedMD.isEmpty else {
            showToast("Markdown content cannot be empty.", style: .warning)
            return false
        }
        do {
            let source = try await engine.pinMarkdownSource(
                notebookID: notebookID,
                title: title.isEmpty ? "Pinned Markdown Note" : title,
                markdown: trimmedMD,
                canonicalURL: canonicalURL?.isEmpty == true ? nil : canonicalURL,
                sourceType: .localMarkdown,
                trustTier: trustTier,
                versionMode: versionMode,
                watchCadence: watchCadence
            )
            await reloadActiveNotebookData()
            await loadSourceReader(sourceID: source.id)
            showToast("Pinned \"\(source.title)\" and indexed chunks", style: .success)
            return true
        } catch {
            showToast("Could not pin Markdown: \(error.localizedDescription)", style: .error)
            return false
        }
    }

    func pingSource(_ sourceID: ULID) async {
        guard let engine else { return }
        isPingingSources = true
        defer { isPingingSources = false }

        do {
            let report = try await engine.pingSourceWithDiff(sourceID: sourceID)
            lastPingReport = report
            await reloadActiveNotebookData()
            let msg = report.response.message ?? (report.response.changed ? "Source updated" : "Up to date")
            showToast(msg, style: report.response.changed ? .warning : .success)
        } catch {
            showToast("Ping failed: \(error.localizedDescription)", style: .error)
        }
    }

    func pingAllSources() async {
        guard let engine else { return }
        guard !sources.isEmpty else {
            showToast("No sources in this notebook to ping.", style: .info)
            return
        }
        isPingingSources = true
        defer { isPingingSources = false }

        var changedCount = 0
        var staleCount = 0
        var checkedCount = 0
        for source in sources where source.versionMode == .rollingLatest && source.status != .archived {
            checkedCount += 1
            if let report = try? await engine.pingSourceWithDiff(sourceID: source.id) {
                lastPingReport = report
                if report.response.changed {
                    changedCount += 1
                    staleCount += report.response.staleAnchorCount
                }
            }
        }
        await reloadActiveNotebookData()
        if changedCount > 0 {
            showToast("Pinged \(checkedCount) docs: \(changedCount) updated, \(staleCount) stale anchor(s) flagged.", style: .warning)
        } else {
            showToast("Pinged \(checkedCount) docs — all up to date (0 LLM calls).", style: .success)
        }
    }

    /// Runs `simulateDocUpdateForDemo` on the selected (or first) source so users can watch live
    /// per-heading SHA-256 diffing + W3C 3-tier fuzzy re-anchoring flag stale cards/notes in real time.
    func simulateUpstreamDocEdit(sourceID: ULID? = nil) async {
        guard let engine else { return }
        guard let targetID = sourceID ?? selectedSourceID ?? sources.first?.id else {
            showToast("Pin a source first to simulate an upstream update.", style: .warning)
            return
        }

        isPingingSources = true
        defer { isPingingSources = false }

        do {
            let currentMD = try await engine.loadSourceSnapshotMarkdown(sourceID: targetID)
            let updatedMD = Self.makeSimulatedUpstreamRevision(from: currentMD)
            let report = try await engine.simulateDocUpdateForDemo(sourceID: targetID, updatedMarkdown: updatedMD)
            lastPingReport = report
            await reloadActiveNotebookData()
            await loadSourceReader(sourceID: targetID)

            let mutated = report.response.mutatedHeadingCount
            let stale = report.response.staleAnchorCount
            showToast(
                "Simulated upstream doc edit: \(mutated) heading(s) mutated, \(stale) W3C anchor(s) flagged for review.",
                style: stale > 0 ? .warning : .info,
                durationSeconds: 5.5
            )
        } catch {
            showToast("Simulation failed: \(error.localizedDescription)", style: .error)
        }
    }

    private static func makeSimulatedUpstreamRevision(from markdown: String) -> String {
        // Mutate a concrete cited paragraph cleanly so W3C fuzzy re-anchoring triggers `< 0.85` staleness
        if markdown.contains("Every await keyword marks a potential suspension point") {
            return markdown.replacingOccurrences(
                of: "Every await keyword marks a potential suspension point where the task yields its thread back to Swift's cooperative thread pool without blocking an OS thread.",
                with: "Under Swift 6.2 executor-affinity rules, an await suspension point yields the cooperative thread unless the callee inherits the caller's custom actor executor via `@isolated(any)` inline fast-path execution."
            )
        }
        if markdown.contains("In Write-Ahead Logging (WAL) mode, writers append modified database pages sequentially") {
            return markdown.replacingOccurrences(
                of: "In Write-Ahead Logging (WAL) mode, writers append modified database pages sequentially to a -wal file while concurrent readers continue reading consistent snapshots without blocking.",
                with: "In SQLite WAL2 dual-log mode, writers alternate between twin append-only log files once checkpoint thresholds exceed 4,000 frames, eliminating checkpoint starvation during long analytical snapshots."
            )
        }
        if markdown.contains("A TaskGroup guarantees structured lifetimes") {
            return markdown.replacingOccurrences(
                of: "A TaskGroup guarantees structured lifetimes: the parent scope cannot return until every child task finishes or responds to cooperative cancellation.",
                with: "A DiscardingTaskGroup releases child task allocations immediately upon completion while still enforcing structured cancellation before the parent scope returns."
            )
        }
        let timestamp = ISO8601DateFormatter().string(from: Date())
        return markdown + "\n\n## Upstream Revision Notice (\(timestamp))\n\nBreaking specification update: default concurrency behavior and memory safety invariants changed in this release."
    }

    // MARK: Grounded Q&A & Citations

    func submitQuestion(_ explicitQuestion: String? = nil) {
        let prompt = (explicitQuestion ?? qaDraftQuestion).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, let engine, let notebookID = selectedNotebookID else { return }

        if explicitQuestion == nil {
            qaDraftQuestion = ""
        }
        activeQATask?.cancel()

        let provider = providerSelection.providerKind
        let effort = providerSelection.effort
        let mode = qaGroundingMode
        let includeNotes = qaIncludeNotes
        let turn = QAConversationTurn(
            question: prompt,
            groundingMode: mode,
            providerKind: provider
        )
        qaTurns.append(turn)
        let turnID = turn.id
        isStreamingQA = true

        activeQATask = Task { @MainActor [weak self] in
            guard let self else { return }
            let startClock = ContinuousClock.now
            let stream = engine.askGroundedQuestion(
                notebookID: notebookID,
                question: prompt,
                providerKind: provider,
                modelID: self.providerSelection.modelID,
                effort: effort,
                groundingMode: mode,
                includeNotes: includeNotes,
                selectedSourceIDs: nil,
                sessionID: self.qaSessionID
            )

            do {
                for try await event in stream {
                    guard !Task.isCancelled else { break }
                    self.applyQAEvent(event, toTurnID: turnID, startedAt: startClock)
                }
            } catch is CancellationError {
                self.finishQATurn(turnID: turnID, error: nil)
            } catch {
                self.finishQATurn(turnID: turnID, error: error.localizedDescription)
            }
            self.isStreamingQA = false
        }
    }

    func cancelActiveQA() {
        activeQATask?.cancel()
        activeQATask = nil
        if let lastIdx = qaTurns.indices.last {
            qaTurns[lastIdx].isStreaming = false
        }
        isStreamingQA = false
    }

    private func applyQAEvent(
        _ event: GroundedAnswerEvent,
        toTurnID turnID: ULID,
        startedAt: ContinuousClock.Instant
    ) {
        guard let idx = qaTurns.firstIndex(where: { $0.id == turnID }) else { return }
        switch event.payload {
        case .groundingRail(let chips):
            qaTurns[idx].groundingRail = chips
            let elapsed = ContinuousClock.now - startedAt
            let ms = Double(elapsed.components.seconds) * 1000.0 + Double(elapsed.components.attoseconds) / 1e15
            qaTurns[idx].retrievalLatencyMs = max(0.1, ms)
            // Pre-open first citation metadata cache transparently without shifting focus
        case .thinkingDelta(let delta):
            qaTurns[idx].thinkingText += delta
        case .textDelta(let delta):
            qaTurns[idx].answerText += delta
        case .citationsVerified(let chips):
            qaTurns[idx].verifiedChips = chips
        case .beyondSourcesWarning(let isBeyond):
            qaTurns[idx].isBeyondSources = isBeyond
        case .warning(_, let message):
            if !qaTurns[idx].warnings.contains(message) {
                qaTurns[idx].warnings.append(message)
            }
        case .completed(let usage, let durationMs):
            qaTurns[idx].usage = usage
            qaTurns[idx].durationMs = durationMs
            qaTurns[idx].isStreaming = false
        case .failed(let message):
            qaTurns[idx].errorMessage = message
            qaTurns[idx].isStreaming = false
        }
    }

    private func finishQATurn(turnID: ULID, error: String?) {
        guard let idx = qaTurns.firstIndex(where: { $0.id == turnID }) else { return }
        if let error {
            qaTurns[idx].errorMessage = error
        }
        qaTurns[idx].isStreaming = false
    }

    func inspectCitation(chunkID: ULID, openInSheet: Bool = false) async {
        guard let engine else { return }
        do {
            let resolved = try await engine.resolveCitation(chunkID: chunkID)
            if openInSheet {
                presentedCitationSheet = IdentifiableCitation(citation: resolved)
            } else if selectedSection == .qa {
                activeCitationInspector = resolved
            } else {
                selectedSection = .sources
                await loadSourceReader(sourceID: resolved.sourceID, highlight: resolved)
            }
        } catch {
            showToast("Could not resolve citation: \(error.localizedDescription)", style: .error)
        }
    }

    func inspectAnchor(anchorID: ULID, openInSheet: Bool = true) async {
        guard let engine else { return }
        do {
            let resolved = try await engine.resolveAnchor(anchorID: anchorID)
            if openInSheet {
                presentedCitationSheet = IdentifiableCitation(citation: resolved)
            } else {
                selectedSection = .sources
                await loadSourceReader(sourceID: resolved.sourceID, highlight: resolved)
            }
        } catch {
            showToast("Could not resolve source anchor: \(error.localizedDescription)", style: .error)
        }
    }

    func jumpToSourceReader(citation: ResolvedCitation) async {
        presentedCitationSheet = nil
        selectedSection = .sources
        await loadSourceReader(sourceID: citation.sourceID, highlight: citation)
    }

    func clipToNote(
        sourceID: ULID,
        quote: String,
        headingPath: String?,
        targetNoteID: ULID? = nil,
        newNoteTitle: String? = nil
    ) async {
        guard let engine, let notebookID = selectedNotebookID else { return }
        do {
            let result = try await engine.clipSelectionToNote(
                notebookID: notebookID,
                sourceID: sourceID,
                quote: quote,
                headingPath: headingPath,
                targetNoteID: targetNoteID,
                newNoteTitle: newNoteTitle
            )
            await reloadActiveNotebookData()
            await selectNote(result.note.id)
            showToast("Clipped with verified W3C anchor [^\(result.citationKey)] into \"\(result.note.title)\"", style: .success)
        } catch {
            showToast("Clip to note failed: \(error.localizedDescription)", style: .error)
        }
    }

    func draftFlashcards(sourceID: ULID, targetCardCount: Int = 5, conceptID: ULID? = nil) async {
        guard let engine else { return }
        isDraftingCards = true
        defer { isDraftingCards = false }

        do {
            let report = try await engine.draftFlashcardsForSource(
                sourceID: sourceID,
                targetCardCount: targetCardCount,
                conceptID: conceptID,
                providerKind: providerSelection.providerKind,
                modelID: providerSelection.modelID,
                effort: providerSelection.effort
            )
            await reloadActiveNotebookData()
            let fallbackTag = report.usedOfflineFallback ? " (offline local draft)" : ""
            let cacheTag = report.cacheHit ? " (cache hit · 0 turns)" : ""
            showToast(
                "Staged \(report.stagedItems.count) flashcard candidate(s) in Card Staging Queue\(fallbackTag)\(cacheTag).",
                style: .success
            )
            selectedSection = .study
            selectedStudyTab = .stagingQueue
        } catch {
            showToast("Card drafting failed: \(error.localizedDescription)", style: .error)
        }
    }

    // MARK: Reading Triage & Bounded Auto-Crawl

    func startAutoCrawl(
        seedURL: String,
        mode: CrawlMode,
        maxDepth: Int,
        maxPages: Int,
        relevanceThreshold: Double
    ) {
        guard let engine, let notebookID = selectedNotebookID else { return }
        let trimmed = seedURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            showToast("Enter a seed URL to start a bounded crawl.", style: .warning)
            return
        }

        activeCrawlTask?.cancel()
        isCrawling = true
        crawlCurrentURL = trimmed
        crawlPagesFetched = 0
        crawlPagesStaged = 0
        crawlPagesFiltered = 0
        crawlEventLog = ["Starting bounded crawl (\(mode.rawValue), depth ≤ \(maxDepth), max \(maxPages) pages, τ = \(String(format: "%.2f", relevanceThreshold)))"]

        activeCrawlTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let stream = engine.startAutoCrawl(
                notebookID: notebookID,
                seedURL: trimmed,
                mode: mode,
                maxDepth: min(max(1, maxDepth), CrawlJob.hardCapMaxDepth),
                maxPages: min(max(1, maxPages), CrawlJob.hardCapMaxPages),
                relevanceThreshold: relevanceThreshold
            )
            do {
                for try await event in stream {
                    guard !Task.isCancelled else { break }
                    switch event {
                    case .progress(_, let fetched, let staged, let filtered, let currentURL):
                        self.crawlPagesFetched = fetched
                        self.crawlPagesStaged = staged
                        self.crawlPagesFiltered = filtered
                        self.crawlCurrentURL = currentURL
                    case .candidateDiscovered(let candidate):
                        self.crawlEventLog.insert("Staged (\(OLNFormatters.percentage(candidate.relevanceScore))): \(candidate.title)", at: 0)
                        await self.refreshTriageLists()
                    case .pageSkipped(let url, let reason):
                        self.crawlEventLog.insert("Skipped \(url): \(reason)", at: 0)
                    case .manualCaptureRequired(let url, let reason):
                        self.crawlEventLog.insert("Manual capture needed (\(url)): \(reason)", at: 0)
                        await self.refreshTriageLists()
                    case .completed(let job):
                        self.crawlPagesFetched = job.pagesFetched
                        self.crawlPagesStaged = job.pagesStaged
                        self.crawlPagesFiltered = job.pagesFiltered
                        self.crawlEventLog.insert("Crawl completed: \(job.pagesStaged) staged, \(job.pagesFiltered) filtered (0 LLM calls).", at: 0)
                        await self.refreshTriageLists()
                        self.showToast("Auto-crawl finished: \(job.pagesStaged) candidate(s) quarantined for triage.", style: .success)
                    }
                    if self.crawlEventLog.count > 40 {
                        self.crawlEventLog = Array(self.crawlEventLog.prefix(40))
                    }
                }
            } catch is CancellationError {
                self.crawlEventLog.insert("Crawl cancelled by user.", at: 0)
            } catch {
                self.crawlEventLog.insert("Crawl error: \(error.localizedDescription)", at: 0)
                self.showToast("Crawl failed: \(error.localizedDescription)", style: .error)
            }
            self.isCrawling = false
        }
    }

    func cancelAutoCrawl() {
        activeCrawlTask?.cancel()
        activeCrawlTask = nil
        isCrawling = false
    }

    func captureInboxURL(urlString: String, title: String? = nil) async {
        guard let engine, let notebookID = selectedNotebookID else { return }
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let captured = try await engine.captureInboxURL(
                InboxCaptureRequestDTO(url: trimmed, title: title, note: nil, targetNotebookID: notebookID)
            )
            await refreshTriageLists()
            showToast("Captured \"\(captured.title)\" into quarantined Reading Triage Inbox.", style: .success)
        } catch {
            showToast("Capture failed: \(error.localizedDescription)", style: .error)
        }
    }

    func triageCandidate(_ candidateID: ULID, action: TriageActionDTO) async {
        guard let engine else { return }
        do {
            let result = try await engine.triageCandidate(candidateID: candidateID, action: action)
            await reloadActiveNotebookData()
            let verb: String
            switch action {
            case .promoteSupplemental: verb = "Promoted to Tier 2 Supplemental & indexed"
            case .promotePinned: verb = "Promoted to Tier 1 Pinned & indexed"
            case .saveLater: verb = "Saved for later"
            case .dismiss: verb = "Dismissed"
            case .muteDomain: verb = "Muted domain"
            }
            showToast("\(verb): \"\(result.title)\"", style: (action == .promoteSupplemental || action == .promotePinned) ? .success : .info)
        } catch {
            showToast("Triage failed: \(error.localizedDescription)", style: .error)
        }
    }

    private func refreshTriageLists() async {
        guard let engine, let notebookID = selectedNotebookID else { return }
        triageCandidates = (try? await engine.listTriageCandidateEntities(notebookID: notebookID, status: .pendingTriage)) ?? triageCandidates
        allTriageCandidates = (try? await engine.listTriageCandidateEntities(notebookID: notebookID, status: nil)) ?? allTriageCandidates
    }

    // MARK: Notes Workspace & External Sync

    func selectNote(_ noteID: ULID) async {
        guard let engine else { return }
        noteAutoSaveTask?.cancel()
        selectedNoteID = noteID
        do {
            let doc = try await engine.loadNoteContent(noteID: noteID)
            let backlinks = try await engine.fetchNoteBacklinks(noteID: noteID)
            activeNoteDocument = doc
            activeNoteBodyDraft = doc.bodyMarkdown
            activeNoteBacklinks = backlinks
            noteSaveStatus = "Saved"
        } catch {
            showToast("Could not open note: \(error.localizedDescription)", style: .error)
        }
    }

    func createNewNote(title: String = "Untitled Note", noteType: NoteType = .concept) async {
        guard let engine, let notebookID = selectedNotebookID else { return }
        do {
            let initialBody = "# \(title)\n\n"
            let doc = try await engine.createNote(
                notebookID: notebookID,
                title: title,
                noteType: noteType,
                markdownBody: initialBody
            )
            await reloadActiveNotebookData()
            selectedSection = .notes
            await selectNote(doc.note.id)
            showToast("Created note \"\(doc.note.title)\"", style: .success)
        } catch {
            showToast("Could not create note: \(error.localizedDescription)", style: .error)
        }
    }

    func updateActiveNoteBody(_ newBody: String) {
        guard activeNoteBodyDraft != newBody else { return }
        activeNoteBodyDraft = newBody
        noteSaveStatus = "Editing..."
        noteAutoSaveTask?.cancel()

        guard let noteID = selectedNoteID else { return }
        noteAutoSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await self?.saveActiveNoteNow(noteID: noteID, body: newBody)
        }
    }

    func saveActiveNoteNow(noteID: ULID? = nil, body: String? = nil) async {
        guard let engine, let targetID = noteID ?? selectedNoteID else { return }
        let contentToSave = body ?? activeNoteBodyDraft
        noteSaveStatus = "Saving..."
        do {
            let savedDoc = try await engine.saveNoteContent(noteID: targetID, markdown: contentToSave)
            if selectedNoteID == targetID {
                activeNoteDocument = savedDoc
                activeNoteBacklinks = (try? await engine.fetchNoteBacklinks(noteID: targetID)) ?? []
            }
            if let nbID = selectedNotebookID {
                notes = (try? await engine.listNotes(notebookID: nbID)) ?? notes
                graphEdges = (try? await engine.listGraphEdges(notebookID: nbID, includeSuggested: true, includeRejected: false)) ?? graphEdges
            }
            noteSaveStatus = "Saved to .md"
        } catch {
            noteSaveStatus = "Save failed"
            showToast("Failed to save note: \(error.localizedDescription)", style: .error)
        }
    }

    func insertTextIntoActiveNote(_ snippet: String) {
        pendingEditorInsertion = snippet
    }

    private func handleExternalVaultChange() async {
        guard let engine, let nbID = selectedNotebookID else { return }
        notes = (try? await engine.listNotes(notebookID: nbID)) ?? notes
        if let currentID = selectedNoteID {
            if let refreshed = try? await engine.loadNoteContent(noteID: currentID),
               refreshed.bodyMarkdown != activeNoteBodyDraft {
                activeNoteDocument = refreshed
                activeNoteBodyDraft = refreshed.bodyMarkdown
                activeNoteBacklinks = (try? await engine.fetchNoteBacklinks(noteID: currentID)) ?? []
                noteSaveStatus = "Synced external edit"
            }
        }
    }

    // MARK: Study Hub (FSRS-6 & Card Staging)

    func commitCardReview(
        studyItemID: ULID,
        rating: ReviewRating,
        preConfidence: Double?,
        durationMs: Int
    ) async {
        guard let engine, let notebookID = selectedNotebookID else { return }
        do {
            let result = try await engine.commitReview(
                studyItemID: studyItemID,
                rating: rating,
                preConfidence: preConfidence,
                durationMs: durationMs,
                origin: .macDailyQueue
            )
            completedReviewsToday += 1
            self.masterySummary = result.masterySummary
            self.dailyQueue = try await engine.fetchScheduledDailyQueue(notebookID: notebookID, limit: 100)
            self.concepts = try await engine.listConcepts(notebookID: notebookID)
            self.notebooks = try await engine.listNotebooks()
            await reloadGraphLayout()

            if result.updatedItem.enrollmentStatus == .leech {
                showToast("Card auto-flagged as Leech (≥ 4 lapses). Inspect concept or rewrite prompt.", style: .warning)
            }
        } catch {
            showToast("Review commit failed: \(error.localizedDescription)", style: .error)
        }
    }

    func approveStagedCard(_ itemID: ULID) async {
        guard let engine else { return }
        do {
            _ = try await engine.approveStagedCard(studyItemID: itemID)
            await reloadActiveNotebookData()
            showToast("Activated card into FSRS-6 daily queue.", style: .success)
        } catch {
            showToast("Could not activate card: \(error.localizedDescription)", style: .error)
        }
    }

    func editAndApproveStagedCard(_ itemID: ULID, prompt: String, answer: String) async {
        guard let engine else { return }
        do {
            _ = try await engine.editAndApproveStagedCard(
                studyItemID: itemID,
                promptMarkdown: prompt,
                answerMarkdown: answer
            )
            await reloadActiveNotebookData()
            showToast("Edited, re-linted, and activated card.", style: .success)
        } catch {
            showToast("Could not save & activate card: \(error.localizedDescription)", style: .error)
        }
    }

    func rejectStagedCard(_ itemID: ULID) async {
        guard let engine else { return }
        do {
            _ = try await engine.rejectStagedCard(studyItemID: itemID)
            await reloadActiveNotebookData()
            showToast("Rejected staged candidate.", style: .info)
        } catch {
            showToast("Could not reject card: \(error.localizedDescription)", style: .error)
        }
    }

    func handleFrontierTap(_ item: StudyFrontierItem) async {
        switch item.reason {
        case .staleMasteredConcept:
            selectedSection = .diffs
        case .weakPrerequisite:
            selectedSection = .graph
            graphViewMode = .prerequisiteDAG
            selectedGraphNodeID = item.conceptID
            selectedGraphNodeKind = .concept
            await highlightBottlenecks(for: item.conceptID)
        case .dueHighValueReview:
            selectedSection = .study
            selectedStudyTab = .dailyReview
        }
    }

    // MARK: Pedagogical Knowledge Graph

    func reloadGraphLayout() async {
        guard let engine, let notebookID = selectedNotebookID else { return }
        do {
            switch graphViewMode {
            case .prerequisiteDAG:
                graphLayout = try await engine.fetchPrerequisiteGraph(
                    notebookID: notebookID,
                    goalConceptID: bottleneckGoalConceptID
                )
            case .egoView:
                let center: GraphNodeRef
                if let explicit = egoCenterRef {
                    center = explicit
                } else if let selectedID = selectedGraphNodeID, let kind = selectedGraphNodeKind, kind != .studyItem {
                    center = GraphNodeRef(kind: kind, id: selectedID)
                } else if let firstConcept = concepts.first {
                    center = GraphNodeRef(kind: .concept, id: firstConcept.id)
                } else if let firstNote = notes.first {
                    center = GraphNodeRef(kind: .note, id: firstNote.id)
                } else {
                    graphLayout = GraphLayoutResult()
                    return
                }
                egoCenterRef = center
                graphLayout = try await engine.fetchEgoGraph(
                    notebookID: notebookID,
                    center: center,
                    maxHops: 2
                )
            }
        } catch {
            showToast("Graph layout error: \(error.localizedDescription)", style: .error)
        }
    }

    func setGraphMode(_ mode: GraphViewMode) async {
        graphViewMode = mode
        if mode == .egoView, egoCenterRef == nil {
            if let id = selectedGraphNodeID, let kind = selectedGraphNodeKind, kind != .studyItem {
                egoCenterRef = GraphNodeRef(kind: kind, id: id)
            } else if let first = concepts.first {
                egoCenterRef = GraphNodeRef(kind: .concept, id: first.id)
            }
        }
        await reloadGraphLayout()
    }

    func focusEgoGraph(on ref: GraphNodeRef) async {
        selectedSection = .graph
        graphViewMode = .egoView
        egoCenterRef = ref
        selectedGraphNodeID = ref.id
        selectedGraphNodeKind = ref.kind
        await reloadGraphLayout()
    }

    func highlightBottlenecks(for goalConceptID: ULID?) async {
        guard let engine, let notebookID = selectedNotebookID else { return }
        if bottleneckGoalConceptID == goalConceptID {
            bottleneckGoalConceptID = nil
            bottleneckConceptIDs = []
        } else {
            bottleneckGoalConceptID = goalConceptID
            if let goalConceptID {
                bottleneckConceptIDs = (try? await engine.findPrerequisiteBottlenecks(
                    notebookID: notebookID,
                    goalConceptID: goalConceptID
                )) ?? []
            } else {
                bottleneckConceptIDs = []
            }
        }
        await reloadGraphLayout()
    }

    // MARK: Upstream Diffs & Stale Resolution

    func draftStaleCardPatch(studyItemID: ULID) async {
        guard let engine else { return }
        draftingPatchItemIDs.insert(studyItemID)
        defer { draftingPatchItemIDs.remove(studyItemID) }

        do {
            let draft = try await engine.draftStaleCardPatch(
                studyItemID: studyItemID,
                providerKind: providerSelection.providerKind,
                modelID: providerSelection.modelID
            )
            stalePatchDrafts[studyItemID] = draft
            let note = draft.usedOfflineFallback ? " (offline draft)" : ""
            showToast("Drafted updated card patch\(note) — review before approving.", style: .success)
        } catch {
            showToast("Draft patch failed: \(error.localizedDescription)", style: .error)
        }
    }

    func approveStaleCardUpdate(
        studyItemID: ULID,
        updatedPrompt: String,
        updatedAnswer: String,
        isSubstantive: Bool
    ) async {
        guard let engine else { return }
        do {
            let updated = try await engine.approveStaleCardUpdate(
                studyItemID: studyItemID,
                updatedPrompt: updatedPrompt,
                updatedAnswer: updatedAnswer,
                isSubstantive: isSubstantive
            )
            stalePatchDrafts.removeValue(forKey: studyItemID)
            await reloadActiveNotebookData()
            let detail = isSubstantive
                ? "Soft FSRS reset applied (S = \(String(format: "%.1fd", updated.fsrs.stability)) ≤ 3d); history preserved."
                : "Minor fix approved; existing FSRS stability (\(String(format: "%.1fd", updated.fsrs.stability))) preserved."
            showToast(detail, style: .success)
        } catch {
            showToast("Failed to resolve stale card: \(error.localizedDescription)", style: .error)
        }
    }

    // MARK: Command Palette Hybrid Search

    func performCommandPaletteSearch(query: String) async -> HybridSearchResponseDTO? {
        guard let engine, let notebookID = selectedNotebookID else { return nil }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return try? await engine.search(
            HybridSearchRequestDTO(
                notebookID: notebookID,
                query: trimmed,
                groundingMode: .allSources,
                includeUserNotes: true,
                limit: 12
            )
        )
    }

    // MARK: Providers, Storage & Deep Idle

    func refreshProviderHealth() async {
        guard let engine else { return }
        isCheckingProviders = true
        defer { isCheckingProviders = false }
        let healths = await engine.healthCheckProviders()
        self.providerHealths = healths
    }

    func selectProvider(
        kind: ProviderKind,
        modelID: String? = nil,
        effort: ReasoningEffort? = nil,
        directAPIProvider: DirectAPIProvider? = nil
    ) async {
        guard let engine else { return }
        let resolvedEffort = effort ?? providerSelection.effort
        await engine.setSelectedProvider(
            providerKind: kind,
            modelID: modelID ?? providerSelection.modelID,
            effort: resolvedEffort,
            directAPIProvider: directAPIProvider
        )
        self.providerSelection = await engine.currentProviderSelection()
        if let sourceID = selectedSourceID {
            activeSourceTurnEstimate = try? await engine.estimateStudyPackTurns(
                sourceID: sourceID,
                targetCardCount: 6,
                provider: kind
            )
        }
    }

    func saveDirectAPIKey(provider: DirectAPIProvider, apiKey: String) async -> Bool {
        guard let engine else { return false }
        do {
            try await engine.setDirectAPIKey(provider: provider, apiKey: apiKey)
            self.providerSelection = await engine.currentProviderSelection()
            await refreshProviderHealth()
            showToast("Saved \(provider.rawValue.uppercased()) API key securely in macOS Keychain.", style: .success)
            return true
        } catch {
            showToast("Keychain save failed: \(error.localizedDescription)", style: .error)
            return false
        }
    }

    func deleteDirectAPIKey(provider: DirectAPIProvider) async {
        guard let engine else { return }
        do {
            try await engine.deleteDirectAPIKey(provider: provider)
            await refreshProviderHealth()
            showToast("Removed \(provider.rawValue.uppercased()) API key from Keychain.", style: .info)
        } catch {
            showToast("Keychain delete failed: \(error.localizedDescription)", style: .error)
        }
    }

    func rebuildSearchIndex() async {
        guard let engine else { return }
        do {
            let report = try await engine.rebuildSearchIndex()
            lastRebuildReport = report
            showToast(
                "Rebuilt disposable .cache/search-index.sqlite: \(report.indexedChunkCount) chunks across \(report.indexedSourceCount) sources & \(report.indexedNoteCount) notes in \(report.durationMs) ms.",
                style: .success
            )
        } catch {
            showToast("Index rebuild failed: \(error.localizedDescription)", style: .error)
        }
    }

    func exportJSONLBackup() async {
        guard let engine else { return }
        do {
            let result = try await engine.exportJSONLBackup()
            lastBackupResult = result
            showToast(
                "Exported append-only JSONL backup (+\(result.appendedReviewEventCount) reviews, +\(result.appendedStudyItemCount) study items).",
                style: .success
            )
        } catch {
            showToast("Backup export failed: \(error.localizedDescription)", style: .error)
        }
    }

    func enterDeepIdleMode(hideWindows: Bool = true) async {
        guard let engine else { return }
        let report = await engine.enterDeepIdleWithReport()
        lastDeepIdleReport = report
        isDeepIdle = true

        if hideWindows {
            for window in NSApp.windows where window.canBecomeMain {
                window.orderOut(nil)
            }
            NSApp.setActivationPolicy(.accessory)
        }
        showToast(
            "Entered State 1 Deep Idle (reaped \(report.reapedWarmWorkersBefore) worker(s), unloaded embedder, shrunk SQLite).",
            style: .info
        )
    }

    func wakeFromDeepIdle() {
        isDeepIdle = false
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if let mainWindow = NSApp.windows.first(where: { $0.canBecomeMain }) {
            mainWindow.makeKeyAndOrderFront(nil)
        }
    }
}
