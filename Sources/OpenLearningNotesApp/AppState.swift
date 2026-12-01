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
    var providerLabel: String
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
        providerLabel: String,
        startedAt: Date = Date(),
        groundingRail: [CitationChip] = [],
        retrievalLatencyMs: Double? = nil,
        answerText: String = "",
        verifiedChips: [CitationChip] = [],
        isBeyondSources: Bool? = nil,
        warnings: [String] = [],
        durationMs: Int? = nil,
        isStreaming: Bool = true
    ) {
        self.id = id
        self.question = question
        self.groundingMode = groundingMode
        self.providerLabel = providerLabel
        self.startedAt = startedAt
        self.groundingRail = groundingRail
        self.retrievalLatencyMs = retrievalLatencyMs
        self.thinkingText = ""
        self.answerText = answerText
        self.verifiedChips = verifiedChips
        self.isBeyondSources = isBeyondSources ?? (groundingMode == .augmented)
        self.warnings = warnings
        self.errorMessage = nil
        self.usage = nil
        self.durationMs = durationMs
        self.isStreaming = isStreaming
    }
}

enum GraphViewMode: String, CaseIterable, Identifiable {
    case prerequisiteDAG = "Prerequisite DAG"
    case egoView = "2-Hop Focus"

    var id: String { rawValue }
}

enum StudyHubTab: String, CaseIterable, Identifiable {
    case dailyReview = "Review"
    case stagingQueue = "Staging"
    case masteryDashboard = "Progress"

    var id: String { rawValue }
}

// MARK: - Modal Edit Targets

enum ProjectSheetMode: Identifiable, Equatable {
    case create
    case edit(Notebook)

    var id: String {
        switch self {
        case .create: return "create"
        case .edit(let project): return project.id.canonicalString
        }
    }
}

enum RenameTarget: Identifiable, Equatable {
    case project(Notebook)
    case conversation(Conversation)

    var id: String {
        switch self {
        case .project(let p): return "project-\(p.id.canonicalString)"
        case .conversation(let c): return "conv-\(c.id.canonicalString)"
        }
    }

    var sheetTitle: String {
        switch self {
        case .project: return "Rename Project"
        case .conversation: return "Rename Conversation"
        }
    }

    var initialName: String {
        switch self {
        case .project(let p): return p.title
        case .conversation(let c): return c.title
        }
    }
}

// MARK: - Main Application State (`@MainActor @Observable`)

@MainActor
@Observable
final class AppState {
    static let appearanceDefaultsKey = "oln.appearanceMode"
    static let providerKindDefaultsKey = "oln.selectedProviderKind"
    static let directAPIProviderDefaultsKey = "oln.selectedDirectAPIProvider"
    static let reasoningEffortDefaultsKey = "oln.selectedReasoningEffort"
    static let savedModelsByProviderDefaultsKey = "oln.savedModelsByProvider"
    static let voicePolishWithAgentDefaultsKey = "oln.voicePolishWithAgent"
    static let voiceTranslateToEnglishDefaultsKey = "oln.voiceTranslateToEnglish"

    // MARK: Theme & Appearance

    var appearanceMode: AppearanceMode {
        didSet {
            if !isThemeOverriddenByCLI {
                UserDefaults.standard.set(appearanceMode.rawValue, forKey: Self.appearanceDefaultsKey)
            }
            applyAppKitAppearance()
        }
    }
    private var isThemeOverriddenByCLI: Bool = false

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

    var selectedSection: WorkspaceSection = .qa {
        didSet {
            if selectedSection != oldValue {
                speechDictation.stop()
            }
        }
    }
    var selectedSourcesTab: SourcesHubTab = .library
    var selectedStudyTab: StudyHubTab = .dailyReview
    var showCommandPalette: Bool = false
    var showSettingsSheet: Bool = false
    var scrollToGitBackupInSettings: Bool = false
    var showPinSourceSheet: Bool = false
    var presentedProjectSheet: ProjectSheetMode?
    var activeRenameTarget: RenameTarget?
    var presentedCitationSheet: IdentifiableCitation?

    // MARK: Voice Dictation

    let speechDictation = SpeechDictationController()
    var voicePolishWithAgent: Bool {
        didSet {
            UserDefaults.standard.set(voicePolishWithAgent, forKey: Self.voicePolishWithAgentDefaultsKey)
        }
    }
    var voiceTranslateToEnglish: Bool {
        didSet {
            UserDefaults.standard.set(voiceTranslateToEnglish, forKey: Self.voiceTranslateToEnglishDefaultsKey)
        }
    }
    var voicePipelineStatus: VoicePipelineStatus?
    var isDownloadingWhisperModel: Bool = false

    // MARK: Private Git Auto-Sync

    var gitBackupConfig: GitBackupConfig = GitBackupConfig()
    var gitBackupStatus: GitBackupStatus = GitBackupStatus()
    var isSyncingGitBackup: Bool = false
    var isTestingGitRemote: Bool = false
    var isCreatingGitBackupRepo: Bool = false
    var gitBackupTestMessage: String?
    var gitBackupTestSucceeded: Bool?

    // MARK: Toast Feedback

    var toastMessage: String?
    var toastStyle: ToastBanner.Style = .info
    private var toastDismissTask: Task<Void, Never>?

    // MARK: Projects (Single-Level) & Corpus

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
    var savedModelsByProvider: [String: String] = [:]
    private var hasExplicitSavedProviderPreference: Bool = false

    // MARK: Persistent Conversations & Grounded Q&A

    var conversations: [Conversation] = []
    var selectedConversationID: ULID?
    var isDraftingNewChat: Bool = false
    var showConversationsRail: Bool = true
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

    var activeConversation: Conversation? {
        guard let id = selectedConversationID else { return nil }
        return conversations.first(where: { $0.id == id })
    }

    var pinnedConversations: [Conversation] {
        conversations.filter(\.isPinned)
    }

    var recentConversations: [Conversation] {
        conversations.filter { !$0.isPinned }
    }

    var isGitBackupRemoteConfigured: Bool {
        !gitBackupConfig.remoteURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var gitBackupStatusLabel: String {
        if isSyncingGitBackup || gitBackupStatus.state == .syncing {
            return "Syncing…"
        }
        switch gitBackupStatus.state {
        case .succeeded: return "Synced"
        case .idle: return "Idle"
        case .failed: return "Failed"
        case .unconfigured: return "Not configured"
        case .syncing: return "Syncing…"
        }
    }

    var gitBackupMenuBarSummary: String {
        if isSyncingGitBackup || gitBackupStatus.state == .syncing {
            return "Git Backup: Syncing…"
        }
        switch gitBackupStatus.state {
        case .succeeded:
            if let syncedAt = gitBackupStatus.lastSyncedAt {
                return "Git Backup: Synced \(OLNFormatters.relativeDate(syncedAt))"
            }
            return "Git Backup: Synced"
        case .idle:
            return gitBackupConfig.isEnabled
                ? "Git Backup: Ready (\(gitBackupConfig.cadence.displayName))"
                : "Git Backup: Idle"
        case .failed:
            return "Git Backup: Failed"
        case .unconfigured:
            return "Git Backup: Not configured"
        case .syncing:
            return "Git Backup: Syncing…"
        }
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

    var totalSourcesAttentionCount: Int {
        pendingTriageCount + totalStaleCount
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
            return "Deep Idle"
        }
        var parts: [String] = []
        if totalDueCards > 0 {
            parts.append("\(totalDueCards) due")
        }
        if totalStaleCount > 0 {
            parts.append("\(totalStaleCount) updates")
        }
        if pendingTriageCount > 0 {
            parts.append("\(pendingTriageCount) inbox")
        }
        return parts.isEmpty ? "Ready" : parts.joined(separator: " · ")
    }

    // MARK: Provider & Model Catalog Helpers

    func providerHealth(for kind: ProviderKind) -> ProviderHealth? {
        providerHealths.first(where: { $0.provider == kind })
    }

    var activeProviderHealth: ProviderHealth? {
        providerHealth(for: providerSelection.providerKind)
    }

    var availableModelsForCurrentProvider: [ModelOption] {
        ModelCatalog.models(
            for: providerSelection.providerKind,
            directAPIProvider: providerSelection.directAPIProvider,
            healths: providerHealths
        )
    }

    var activeModelOption: ModelOption {
        ModelCatalog.resolvedOption(for: providerSelection, healths: providerHealths)
    }

    var composerModelPillParts: (providerPrefix: String, modelLabel: String) {
        ModelCatalog.composerPillParts(for: providerSelection, healths: providerHealths)
    }

    // MARK: Init

    init(vaultURL: URL? = nil) {
        let defaults = UserDefaults.standard
        let savedRaw = defaults.string(forKey: Self.appearanceDefaultsKey)
        self.appearanceMode = savedRaw.flatMap(AppearanceMode.init(rawValue:)) ?? .system
        self.voicePolishWithAgent = (defaults.object(forKey: Self.voicePolishWithAgentDefaultsKey) as? Bool) ?? true
        self.voiceTranslateToEnglish = (defaults.object(forKey: Self.voiceTranslateToEnglishDefaultsKey) as? Bool) ?? false
        self.vaultURL = vaultURL ?? Self.resolveLaunchVaultURL()

        let storedModels = defaults.dictionary(forKey: Self.savedModelsByProviderDefaultsKey) as? [String: String] ?? [:]
        self.savedModelsByProvider = storedModels

        let savedProviderRaw = defaults.string(forKey: Self.providerKindDefaultsKey)
        let savedDirectRaw = defaults.string(forKey: Self.directAPIProviderDefaultsKey)
        let savedEffortRaw = defaults.string(forKey: Self.reasoningEffortDefaultsKey)
        let resolvedProvider = savedProviderRaw.flatMap(ProviderKind.init(rawValue:)) ?? .claudeCode
        let resolvedDirectAPI = savedDirectRaw.flatMap(DirectAPIProvider.init(rawValue:)) ?? .anthropic
        let resolvedEffort = savedEffortRaw.flatMap(ReasoningEffort.init(rawValue:)) ?? .low
        self.hasExplicitSavedProviderPreference = (savedProviderRaw != nil)

        let bucketKey = ModelCatalog.persistenceBucketKey(
            providerKind: resolvedProvider,
            directAPIProvider: resolvedDirectAPI
        )
        let resolvedModel: String?
        if let savedToken = storedModels[bucketKey] {
            resolvedModel = (savedToken == ModelOption.autoSelectionID)
                ? nil
                : ModelCatalog.normalizedModelID(savedToken, for: resolvedProvider)
        } else {
            resolvedModel = ModelCatalog.defaultModelID(
                for: resolvedProvider,
                directAPIProvider: resolvedDirectAPI,
                healths: []
            )
        }

        self.providerSelection = ProviderSelection(
            providerKind: resolvedProvider,
            modelID: resolvedModel,
            effort: resolvedEffort,
            directAPIProvider: resolvedDirectAPI
        )

        applyCLILaunchArguments()

        self.speechDictation.onStatusMessage = { [weak self] message, style in
            self?.showToast(message, style: style, durationSeconds: 4.5)
        }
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

        if let themeIdx = args.firstIndex(of: "--theme"), themeIdx + 1 < args.count,
           let mode = AppearanceMode.fromCLIArgument(args[themeIdx + 1]) {
            isThemeOverriddenByCLI = true
            appearanceMode = mode
        }

        if let idx = args.firstIndex(of: "--screenshot-tab"), idx + 1 < args.count {
            let tabArg = args[idx + 1].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            switch tabArg {
            case "settings":
                showSettingsSheet = true
            case "palette", "search":
                showCommandPalette = true
            case "triage", "crawl", "inbox":
                selectedSection = .sources
                selectedSourcesTab = .inbox
            case "diffs", "diff", "stale", "updates":
                selectedSection = .sources
                selectedSourcesTab = .updates
            case "sources", "source", "ping", "reader", "library":
                selectedSection = .sources
                selectedSourcesTab = .library
            case "staging":
                selectedSection = .study
                selectedStudyTab = .stagingQueue
            case "dashboard", "progress":
                selectedSection = .study
                selectedStudyTab = .masteryDashboard
            default:
                if let section = WorkspaceSection.fromCLIArgument(tabArg) {
                    selectedSection = section
                }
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

    func applyAppKitAppearance() {
        let target = appearanceMode.nsAppearance
        NSApp?.appearance = target
        for window in NSApp?.windows ?? [] {
            window.appearance = target
        }
    }

    func openSourcesTab(_ tab: SourcesHubTab) {
        selectedSection = .sources
        selectedSourcesTab = tab
    }

    // MARK: Boot & Shutdown

    func bootIfNeeded() async {
        applyAppKitAppearance()
        guard engine == nil else { return }
        await boot(vaultURL: vaultURL)
    }

    func boot(vaultURL targetURL: URL) async {
        isBooting = true
        bootError = nil
        vaultURL = targetURL
        applyAppKitAppearance()

        do {
            let opened = try OpenLearningCoreEngine.open(vaultURL: targetURL)
            self.engine = opened
            _ = try await opened.seedDemoVaultIfEmpty()
            await opened.setSelectedProvider(
                providerKind: providerSelection.providerKind,
                modelID: providerSelection.modelID,
                effort: providerSelection.effort,
                directAPIProvider: providerSelection.directAPIProvider
            )
            self.providerSelection = await opened.currentProviderSelection()

            try await reloadNotebooksAndWorkspace(preferredNotebookID: nil)

            // Load Private Git Auto-Sync configuration, start scheduler if enabled, and hydrate status
            self.gitBackupConfig = await opened.loadGitBackupConfig()
            await opened.startGitBackupSchedulerIfEnabled()
            self.gitBackupStatus = await opened.fetchGitBackupStatus()

            // Inspect Siri-free Voice-to-Text pipeline readiness (local Whisper + Direct API + Agent polish)
            self.voicePipelineStatus = await opened.voicePipelineStatus()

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
                startNewChat()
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
        applyAppKitAppearance()

        if waitForQA {
            let deadline = Date().addingTimeInterval(8.0)
            while isStreamingQA && Date() < deadline {
                try? await Task.sleep(for: .milliseconds(100))
            }
        }

        let delayMs = max(100, Int((screenshotDelaySeconds * 1000.0).rounded()))
        try? await Task.sleep(for: .milliseconds(delayMs))
        applyAppKitAppearance()

        do {
            try WindowSnapshotter.captureMainWindow(to: outputURL)
        } catch {
            let msg = "WindowSnapshotter error: \(error.localizedDescription)\n"
            FileHandle.standardError.write(Data(msg.utf8))
        }

        await shutdownEngine()
        // Dismiss any open modal sheet (Settings / Command Palette) so automated screenshot exits cleanly
        for window in NSApp.windows {
            if let sheet = window.attachedSheet {
                window.endSheet(sheet)
            }
        }
        NSApp.terminate(nil)
        Darwin.exit(0)
    }

    func shutdownEngine() async {
        speechDictation.stop()
        noteAutoSaveTask?.cancel()
        activeQATask?.cancel()
        activeCrawlTask?.cancel()
        if let engine {
            await engine.stopGitBackupScheduler()
            await engine.shutdown()
        }
    }

    // MARK: Voice Dictation

    func refreshVoicePipelineStatus() async {
        guard let engine else { return }
        voicePipelineStatus = await engine.voicePipelineStatus()
    }

    func downloadWhisperModel() async {
        guard let engine, !isDownloadingWhisperModel else { return }
        isDownloadingWhisperModel = true
        defer { isDownloadingWhisperModel = false }

        do {
            let modelURL = try await engine.downloadWhisperBaseModel()
            voicePipelineStatus = await engine.voicePipelineStatus()
            showToast("Downloaded \(modelURL.lastPathComponent) — local Whisper ready.", style: .success)
        } catch {
            voicePipelineStatus = await engine.voicePipelineStatus()
            showToast("Whisper model download failed: \(error.localizedDescription)", style: .error, durationSeconds: 5.0)
        }
    }

    func toggleChatDictation() {
        if speechDictation.phase == .recording && speechDictation.activeTarget == .chatComposer {
            speechDictation.finishRecording()
            return
        }
        guard let engine else {
            showToast("Workspace is still starting…", style: .info)
            return
        }

        let notebookID = selectedNotebookID
        let polish = voicePolishWithAgent
        let translate = voiceTranslateToEnglish
        let providerKind = providerSelection.providerKind

        speechDictation.toggle(
            target: .chatComposer,
            initialText: qaDraftQuestion,
            willPolishWithAgent: polish,
            transcribeAndRefine: { wavURL in
                try await engine.transcribeAndRefineVoice(
                    wavURL: wavURL,
                    notebookID: notebookID,
                    target: .chatPrompt,
                    polishWithAgent: polish,
                    translateToEnglish: translate,
                    providerKind: providerKind,
                    modelID: nil
                )
            },
            onComplete: { [weak self] result, composedText in
                guard let self else { return }
                self.qaDraftQuestion = composedText
                self.showToast(Self.formatVoiceResultToast(result), style: .success, durationSeconds: 3.8)
            }
        )
    }

    func toggleNotesDictation() {
        if speechDictation.phase == .recording && speechDictation.activeTarget == .notesEditor {
            speechDictation.finishRecording()
            return
        }
        guard activeNoteDocument != nil else {
            showToast("Select or create a note to dictate into.", style: .info)
            return
        }
        guard let engine else {
            showToast("Workspace is still starting…", style: .info)
            return
        }

        let notebookID = selectedNotebookID
        let polish = voicePolishWithAgent
        let translate = voiceTranslateToEnglish
        let providerKind = providerSelection.providerKind

        speechDictation.toggle(
            target: .notesEditor,
            initialText: activeNoteBodyDraft,
            willPolishWithAgent: polish,
            transcribeAndRefine: { wavURL in
                try await engine.transcribeAndRefineVoice(
                    wavURL: wavURL,
                    notebookID: notebookID,
                    target: .noteBody,
                    polishWithAgent: polish,
                    translateToEnglish: translate,
                    providerKind: providerKind,
                    modelID: nil
                )
            },
            onComplete: { [weak self] result, composedText in
                guard let self else { return }
                self.updateActiveNoteBody(composedText)
                self.showToast(Self.formatVoiceResultToast(result), style: .success, durationSeconds: 3.8)
            }
        )
    }

    func toggleVoiceDictationForActiveView() {
        if speechDictation.phase == .recording {
            speechDictation.finishRecording()
            return
        }
        if speechDictation.isProcessing {
            speechDictation.cancel()
            return
        }
        if selectedSection == .notes {
            toggleNotesDictation()
        } else {
            if selectedSection != .qa {
                selectedSection = .qa
            }
            toggleChatDictation()
        }
    }

    private static func formatVoiceResultToast(_ result: VoiceRefinementResult) -> String {
        let totalSeconds = Double(max(0, result.transcribeMs + result.polishMs)) / 1000.0
        let durationText = String(format: "%.1fs", totalSeconds)

        if let model = result.polishedByModel, !model.isEmpty {
            let modelName = ModelCatalog.humanizeModelName(model)
            return "Polished with \(modelName) · \(durationText)"
        }

        switch result.engineUsed {
        case .localWhisperCLI:
            return "Transcribed locally · \(durationText)"
        case .directAPIGemini:
            return "Transcribed via Gemini · \(durationText)"
        case .directAPIOpenAI:
            return "Transcribed via OpenAI · \(durationText)"
        case .appleSpeech, .unavailable:
            return "Transcribed · \(durationText)"
        }
    }

    // MARK: Toast Notifications

    func showToast(_ message: String, style: ToastBanner.Style = .info, durationSeconds: Double = 3.6) {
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

    // MARK: Projects CRUD (Single-Level Projects backed by Notebook)

    func createProject(
        title: String,
        summary: String,
        iconName: String,
        accentColorHex: String,
        groundingMode: StrictGroundingMode = .allSources,
        targetRetention: Double = 0.90,
        dailyNewLimit: Int = 15
    ) async {
        guard let engine else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let created = try await engine.createNotebook(
                CreateNotebookRequestDTO(
                    title: trimmed,
                    summary: summary,
                    iconName: iconName,
                    accentColorHex: accentColorHex,
                    defaultTargetRetention: targetRetention,
                    dailyNewCardLimit: dailyNewLimit,
                    strictGroundingMode: groundingMode
                )
            )
            isDraftingNewChat = false
            selectedConversationID = nil
            qaTurns = []
            try await reloadNotebooksAndWorkspace(preferredNotebookID: created.id)
            showToast("Created project \"\(created.title)\"", style: .success)
        } catch {
            showToast("Could not create project: \(error.localizedDescription)", style: .error)
        }
    }

    func updateProjectAppearance(
        notebookID: ULID,
        title: String,
        summary: String,
        iconName: String,
        accentColorHex: String
    ) async {
        guard let engine else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let saved = try await engine.updateProjectAppearance(
                notebookID: notebookID,
                title: trimmed,
                summary: summary,
                iconName: iconName,
                accentColorHex: accentColorHex
            )
            notebooks = try await engine.listNotebooks()
            notebookEntities = try await engine.listNotebookEntities()
            showToast("Updated project \"\(saved.title)\"", style: .success)
        } catch {
            showToast("Could not update project: \(error.localizedDescription)", style: .error)
        }
    }

    func renameProject(_ project: Notebook, to newTitle: String) async {
        guard let engine else { return }
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            _ = try await engine.updateProjectAppearance(
                notebookID: project.id,
                title: trimmed
            )
            notebooks = try await engine.listNotebooks()
            notebookEntities = try await engine.listNotebookEntities()
            showToast("Renamed project to \"\(trimmed)\"", style: .success)
        } catch {
            showToast("Could not rename project: \(error.localizedDescription)", style: .error)
        }
    }

    func deleteProject(_ notebookID: ULID) async {
        guard let engine else { return }
        guard notebookEntities.count > 1 else {
            showToast("At least one project must remain in the vault.", style: .warning)
            return
        }
        do {
            let name = notebookEntities.first(where: { $0.id == notebookID })?.title ?? "Project"
            try await engine.deleteNotebook(id: notebookID)
            let fallback = notebookEntities.first(where: { $0.id != notebookID })?.id
            try await reloadNotebooksAndWorkspace(preferredNotebookID: selectedNotebookID == notebookID ? fallback : selectedNotebookID)
            showToast("Deleted project \"\(name)\"", style: .info)
        } catch {
            showToast("Could not delete project: \(error.localizedDescription)", style: .error)
        }
    }

    func applyRename(target: RenameTarget, newName: String) async {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        switch target {
        case .project(let project):
            await renameProject(project, to: trimmed)
        case .conversation(let conversation):
            await renameConversation(conversation.id, to: trimmed)
        }
    }

    // MARK: Persistent Conversations CRUD

    func startNewChat() {
        speechDictation.stop()
        activeQATask?.cancel()
        isStreamingQA = false
        isDraftingNewChat = true
        selectedConversationID = nil
        qaTurns = []
        qaSessionID = nil
        activeCitationInspector = nil
    }

    func selectConversation(_ conversationID: ULID) async {
        guard let engine else { return }
        speechDictation.stop()
        activeQATask?.cancel()
        isStreamingQA = false
        isDraftingNewChat = false
        selectedConversationID = conversationID
        activeCitationInspector = nil

        if let conv = conversations.first(where: { $0.id == conversationID }) {
            let compatibleProvider = conv.providerKind == providerSelection.providerKind
            let compatibleModel = conv.modelID == providerSelection.modelID || providerSelection.modelID == nil
            qaSessionID = (compatibleProvider && compatibleModel) ? conv.providerSessionID : nil
        }

        do {
            let messages = try await engine.loadConversationMessages(conversationID: conversationID)
            self.qaTurns = Self.buildQATurns(from: messages)
        } catch {
            self.qaTurns = []
            showToast("Could not load conversation: \(error.localizedDescription)", style: .error)
        }
    }

    func renameConversation(_ conversationID: ULID, to title: String) async {
        guard let engine, let notebookID = selectedNotebookID else { return }
        do {
            _ = try await engine.renameConversation(conversationID: conversationID, title: title)
            conversations = try await engine.listConversations(notebookID: notebookID)
        } catch {
            showToast("Could not rename conversation: \(error.localizedDescription)", style: .error)
        }
    }

    func togglePinConversation(_ conversation: Conversation) async {
        guard let engine, let notebookID = selectedNotebookID else { return }
        do {
            _ = try await engine.setConversationPinned(
                conversationID: conversation.id,
                isPinned: !conversation.isPinned
            )
            conversations = try await engine.listConversations(notebookID: notebookID)
        } catch {
            showToast("Could not update pin state: \(error.localizedDescription)", style: .error)
        }
    }

    func deleteConversation(_ conversationID: ULID) async {
        guard let engine, let notebookID = selectedNotebookID else { return }
        do {
            try await engine.deleteConversation(conversationID: conversationID)
            conversations = try await engine.listConversations(notebookID: notebookID)
            if selectedConversationID == conversationID {
                if let next = conversations.first {
                    await selectConversation(next.id)
                } else {
                    startNewChat()
                }
            }
        } catch {
            showToast("Could not delete conversation: \(error.localizedDescription)", style: .error)
        }
    }

    private static func buildQATurns(from messages: [ConversationMessage]) -> [QAConversationTurn] {
        var turns: [QAConversationTurn] = []
        var pendingUser: ConversationMessage?

        for message in messages {
            switch message.role {
            case .user:
                if let orphan = pendingUser {
                    turns.append(
                        QAConversationTurn(
                            id: orphan.id,
                            question: orphan.contentMarkdown,
                            groundingMode: orphan.groundingMode,
                            providerLabel: "",
                            startedAt: orphan.createdAt,
                            isStreaming: false
                        )
                    )
                }
                pendingUser = message

            case .assistant:
                let question = pendingUser?.contentMarkdown ?? "Question"
                let startedAt = pendingUser?.createdAt ?? message.createdAt
                let turnID = pendingUser?.id ?? message.id
                let warnings = message.warningMessage
                    .map { $0.components(separatedBy: "\n").filter { !$0.isEmpty } } ?? []
                let hasAnswerText = !message.contentMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let isBeyondSources = message.groundingMode == .augmented || (hasAnswerText && message.verifiedCitations.isEmpty)

                turns.append(
                    QAConversationTurn(
                        id: turnID,
                        question: question,
                        groundingMode: message.groundingMode,
                        providerLabel: message.providerLabel,
                        startedAt: startedAt,
                        groundingRail: message.retrievedChips,
                        retrievalLatencyMs: message.railLatencyMs.map(Double.init),
                        answerText: message.contentMarkdown,
                        verifiedChips: message.verifiedCitations,
                        isBeyondSources: isBeyondSources,
                        warnings: warnings,
                        durationMs: message.totalLatencyMs,
                        isStreaming: false
                    )
                )
                pendingUser = nil
            }
        }

        if let trailing = pendingUser {
            turns.append(
                QAConversationTurn(
                    id: trailing.id,
                    question: trailing.contentMarkdown,
                    groundingMode: trailing.groundingMode,
                    providerLabel: "",
                    startedAt: trailing.createdAt,
                    isStreaming: false
                )
            )
        }

        return turns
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
        speechDictation.stop()
        activeQATask?.cancel()
        isStreamingQA = false
        selectedNotebookID = notebookID
        isDraftingNewChat = false
        selectedConversationID = nil
        qaSessionID = nil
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
            async let conversationsTask = engine.listConversations(notebookID: notebookID)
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
            self.conversations = try await conversationsTask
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

            // Hydrate persisted conversation on boot / project switch unless user is drafting a brand new chat
            if !isStreamingQA && !isDraftingNewChat {
                if let currentConvID = selectedConversationID,
                   conversations.contains(where: { $0.id == currentConvID }) {
                    if qaTurns.isEmpty {
                        await selectConversation(currentConvID)
                    }
                } else if let firstConv = conversations.first {
                    await selectConversation(firstConv.id)
                } else {
                    selectedConversationID = nil
                    qaTurns = []
                }
            }

            // Ensure a source is selected in Sources Library
            if let currentSourceID = selectedSourceID, sources.contains(where: { $0.id == currentSourceID }) {
                await loadSourceReader(sourceID: currentSourceID)
            } else if let firstSource = sources.first {
                await loadSourceReader(sourceID: firstSource.id)
            } else {
                selectedSourceID = nil
                selectedSourceMarkdown = ""
                selectedSourcePDFData = nil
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
            } else {
                selectedNoteID = nil
                activeNoteDocument = nil
                activeNoteBodyDraft = ""
                activeNoteBacklinks = []
            }

            await reloadGraphLayout()
        } catch {
            showToast("Failed to refresh project: \(error.localizedDescription)", style: .error)
        }
    }

    // MARK: Project Settings Updates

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
            showToast("Failed to update settings: \(error.localizedDescription)", style: .error)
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
            showToast("Could not load source: \(error.localizedDescription)", style: .error)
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
            showToast("Enter a valid http(s):// or file:// URL.", style: .warning)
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
            showToast("Pinned \"\(source.title)\"", style: .success)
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
            showToast("Added \"\(source.title)\"", style: .success)
            return true
        } catch {
            showToast("Import failed: \(error.localizedDescription)", style: .error)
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
                title: title.isEmpty ? "Pinned Note" : title,
                markdown: trimmedMD,
                canonicalURL: canonicalURL?.isEmpty == true ? nil : canonicalURL,
                sourceType: .localMarkdown,
                trustTier: trustTier,
                versionMode: versionMode,
                watchCadence: watchCadence
            )
            await reloadActiveNotebookData()
            await loadSourceReader(sourceID: source.id)
            showToast("Pinned \"\(source.title)\"", style: .success)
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
            showToast("No sources in this project to check.", style: .info)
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
            showToast("Checked \(checkedCount) sources: \(changedCount) updated, \(staleCount) needing review.", style: .warning)
        } else {
            showToast("Checked \(checkedCount) sources — all up to date.", style: .success)
        }
    }

    func simulateUpstreamDocEdit(sourceID: ULID? = nil) async {
        guard let engine else { return }
        guard let targetID = sourceID ?? selectedSourceID ?? sources.first?.id else {
            showToast("Add a source first to simulate an upstream update.", style: .warning)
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
                "Simulated upstream edit: \(mutated) section(s) changed, \(stale) citation(s) flagged.",
                style: stale > 0 ? .warning : .info,
                durationSeconds: 4.8
            )
        } catch {
            showToast("Simulation failed: \(error.localizedDescription)", style: .error)
        }
    }

    private static func makeSimulatedUpstreamRevision(from markdown: String) -> String {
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

    // MARK: Grounded Q&A & Citations (Persisted in SQLite)

    func submitQuestion(_ explicitQuestion: String? = nil) {
        speechDictation.stop()
        let prompt = (explicitQuestion ?? qaDraftQuestion).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, let engine, let notebookID = selectedNotebookID else { return }

        if explicitQuestion == nil {
            qaDraftQuestion = ""
        }
        activeQATask?.cancel()
        isDraftingNewChat = false

        let provider = providerSelection.providerKind
        let selectedModelID = providerSelection.modelID
        let effort = providerSelection.effort
        let directAPI = providerSelection.directAPIProvider
        let mode = qaGroundingMode
        let includeNotes = qaIncludeNotes
        let turn = QAConversationTurn(
            question: prompt,
            groundingMode: mode,
            providerLabel: ModelCatalog.turnProviderLabel(
                providerKind: provider,
                modelID: selectedModelID,
                directAPIProvider: directAPI
            )
        )
        qaTurns.append(turn)
        let turnID = turn.id
        isStreamingQA = true

        activeQATask = Task { @MainActor [weak self] in
            guard let self else { return }
            let startClock = ContinuousClock.now

            // Ensure a durable persisted Conversation exists before streaming
            let conversationID: ULID?
            if let existingID = self.selectedConversationID {
                conversationID = existingID
            } else {
                do {
                    let created = try await engine.createConversation(
                        notebookID: notebookID,
                        title: "New Conversation",
                        groundingMode: mode,
                        selectedSourceIDs: nil
                    )
                    self.selectedConversationID = created.id
                    self.conversations = (try? await engine.listConversations(notebookID: notebookID)) ?? self.conversations
                    conversationID = created.id
                } catch {
                    conversationID = nil
                }
            }

            let stream = engine.askGroundedQuestion(
                notebookID: notebookID,
                question: prompt,
                providerKind: provider,
                modelID: selectedModelID,
                effort: effort,
                groundingMode: mode,
                includeNotes: includeNotes,
                selectedSourceIDs: nil,
                sessionID: self.qaSessionID,
                conversationID: conversationID
            )

            var refreshedAutoTitle = false
            do {
                for try await event in stream {
                    guard !Task.isCancelled else { break }
                    self.applyQAEvent(event, toTurnID: turnID, startedAt: startClock)
                    if !refreshedAutoTitle {
                        refreshedAutoTitle = true
                        self.conversations = (try? await engine.listConversations(notebookID: notebookID)) ?? self.conversations
                    }
                }
            } catch is CancellationError {
                self.finishQATurn(turnID: turnID, error: nil)
            } catch {
                self.finishQATurn(turnID: turnID, error: error.localizedDescription)
            }

            self.isStreamingQA = false
            // Refresh conversation list, session ID & resolved persisted model label immediately
            if let updatedList = try? await engine.listConversations(notebookID: notebookID) {
                self.conversations = updatedList
                if let convID = conversationID {
                    if let refreshed = updatedList.first(where: { $0.id == convID }) {
                        self.qaSessionID = refreshed.providerSessionID
                    }
                    if let persistedMessages = try? await engine.loadConversationMessages(conversationID: convID),
                       let lastAssistant = persistedMessages.last(where: { $0.role == .assistant }),
                       !lastAssistant.providerLabel.isEmpty,
                       let idx = self.qaTurns.firstIndex(where: { $0.id == turnID }) {
                        self.qaTurns[idx].providerLabel = lastAssistant.providerLabel
                    }
                }
            }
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
        case .thinkingDelta(let delta):
            qaTurns[idx].thinkingText += delta
        case .textDelta(let delta):
            qaTurns[idx].answerText += delta
        case .citationsVerified(let chips):
            qaTurns[idx].verifiedChips = chips
        case .beyondSourcesWarning(let isBeyond):
            qaTurns[idx].isBeyondSources = isBeyond
        case .warning(let code, let message):
            if code == "offline_grounded_fallback" {
                qaTurns[idx].providerLabel = "Local Grounded Fallback"
            }
            if !qaTurns[idx].warnings.contains(message) {
                qaTurns[idx].warnings.append(message)
            }
        case .completed(let usage, let durationMs):
            qaTurns[idx].usage = usage
            qaTurns[idx].durationMs = durationMs
            qaTurns[idx].isStreaming = false
            let hasAnswerText = !qaTurns[idx].answerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if qaTurns[idx].errorMessage == nil,
               qaTurns[idx].groundingMode == .augmented || (hasAnswerText && qaTurns[idx].verifiedChips.isEmpty) {
                qaTurns[idx].isBeyondSources = true
            }
        case .failed(let message):
            qaTurns[idx].errorMessage = message
            qaTurns[idx].isStreaming = false
        }
    }

    private func finishQATurn(turnID: ULID, error: String?) {
        guard let idx = qaTurns.firstIndex(where: { $0.id == turnID }) else { return }
        if let error {
            qaTurns[idx].errorMessage = error
        } else {
            let hasAnswerText = !qaTurns[idx].answerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if qaTurns[idx].groundingMode == .augmented || (hasAnswerText && qaTurns[idx].verifiedChips.isEmpty) {
                qaTurns[idx].isBeyondSources = true
            }
        }
        qaTurns[idx].isStreaming = false
    }

    /// Resolves a `CitationChip` directly via `engine.resolveCitation(chip:)` so saved citations
    /// remain clickable across restarts even before a fresh retrieval run.
    func inspectCitation(chip: CitationChip, openInSheet: Bool = false) async {
        guard let engine else { return }
        do {
            let resolved = try await engine.resolveCitation(chip: chip)
            presentResolvedCitation(resolved, openInSheet: openInSheet)
        } catch {
            await inspectCitation(chunkID: chip.chunkID, openInSheet: openInSheet)
        }
    }

    func inspectCitation(chunkID: ULID, openInSheet: Bool = false) async {
        guard let engine else { return }
        do {
            let resolved = try await engine.resolveCitation(chunkID: chunkID)
            presentResolvedCitation(resolved, openInSheet: openInSheet)
        } catch {
            showToast("Could not resolve citation: \(error.localizedDescription)", style: .error)
        }
    }

    private func presentResolvedCitation(_ resolved: ResolvedCitation, openInSheet: Bool) {
        if openInSheet {
            presentedCitationSheet = IdentifiableCitation(citation: resolved)
        } else if selectedSection == .qa {
            withAnimation(.easeOut(duration: 0.18)) {
                activeCitationInspector = resolved
            }
        } else {
            selectedSection = .sources
            selectedSourcesTab = .library
            Task { await loadSourceReader(sourceID: resolved.sourceID, highlight: resolved) }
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
                selectedSourcesTab = .library
                await loadSourceReader(sourceID: resolved.sourceID, highlight: resolved)
            }
        } catch {
            showToast("Could not resolve citation: \(error.localizedDescription)", style: .error)
        }
    }

    func jumpToSourceReader(citation: ResolvedCitation) async {
        presentedCitationSheet = nil
        selectedSection = .sources
        selectedSourcesTab = .library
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
            showToast("Saved excerpt to \"\(result.note.title)\"", style: .success)
        } catch {
            showToast("Could not save to note: \(error.localizedDescription)", style: .error)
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
            showToast("Drafted \(report.stagedItems.count) card(s) into Study Staging.", style: .success)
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
            showToast("Enter a URL to start crawling.", style: .warning)
            return
        }

        activeCrawlTask?.cancel()
        isCrawling = true
        crawlCurrentURL = trimmed
        crawlPagesFetched = 0
        crawlPagesStaged = 0
        crawlPagesFiltered = 0
        crawlEventLog = ["Crawling \(trimmed) (depth ≤ \(maxDepth), max \(maxPages) pages)"]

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
                        self.crawlEventLog.insert("Found (\(OLNFormatters.percentage(candidate.relevanceScore))): \(candidate.title)", at: 0)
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
                        self.crawlEventLog.insert("Finished: \(job.pagesStaged) added to inbox, \(job.pagesFiltered) filtered.", at: 0)
                        await self.refreshTriageLists()
                        self.showToast("Crawl complete: \(job.pagesStaged) item(s) added to Inbox.", style: .success)
                    }
                    if self.crawlEventLog.count > 40 {
                        self.crawlEventLog = Array(self.crawlEventLog.prefix(40))
                    }
                }
            } catch is CancellationError {
                self.crawlEventLog.insert("Crawl cancelled.", at: 0)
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
            showToast("Captured \"\(captured.title)\" into Inbox.", style: .success)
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
            case .promoteSupplemental: verb = "Added to Library"
            case .promotePinned: verb = "Pinned to Library"
            case .saveLater: verb = "Saved for later"
            case .dismiss: verb = "Dismissed"
            case .muteDomain: verb = "Muted domain"
            }
            showToast("\(verb): \"\(result.title)\"", style: (action == .promoteSupplemental || action == .promotePinned) ? .success : .info)
        } catch {
            showToast("Action failed: \(error.localizedDescription)", style: .error)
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
        speechDictation.stop()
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
            showToast("Created \"\(doc.note.title)\"", style: .success)
        } catch {
            showToast("Could not create note: \(error.localizedDescription)", style: .error)
        }
    }

    func updateActiveNoteBody(_ newBody: String) {
        guard activeNoteBodyDraft != newBody else { return }
        activeNoteBodyDraft = newBody
        noteSaveStatus = "Editing"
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
        noteSaveStatus = "Saving…"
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
            noteSaveStatus = "Saved"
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
                noteSaveStatus = "Synced"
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
                showToast("Card flagged as tricky (≥ 4 lapses). Consider refining the prompt.", style: .warning)
            }
        } catch {
            showToast("Could not save review: \(error.localizedDescription)", style: .error)
        }
    }

    func approveStagedCard(_ itemID: ULID) async {
        guard let engine else { return }
        do {
            _ = try await engine.approveStagedCard(studyItemID: itemID)
            await reloadActiveNotebookData()
            showToast("Card added to Review queue.", style: .success)
        } catch {
            showToast("Could not approve card: \(error.localizedDescription)", style: .error)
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
            showToast("Card updated and added to Review queue.", style: .success)
        } catch {
            showToast("Could not save card: \(error.localizedDescription)", style: .error)
        }
    }

    func rejectStagedCard(_ itemID: ULID) async {
        guard let engine else { return }
        do {
            _ = try await engine.rejectStagedCard(studyItemID: itemID)
            await reloadActiveNotebookData()
            showToast("Card dismissed.", style: .info)
        } catch {
            showToast("Could not dismiss card: \(error.localizedDescription)", style: .error)
        }
    }

    func handleFrontierTap(_ item: StudyFrontierItem) async {
        switch item.reason {
        case .staleMasteredConcept:
            openSourcesTab(.updates)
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
            showToast("Drafted suggested update — review before applying.", style: .success)
        } catch {
            showToast("Draft failed: \(error.localizedDescription)", style: .error)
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
                ? "Updated card with soft reset (stability \(String(format: "%.1fd", updated.fsrs.stability)))."
                : "Updated card while preserving stability (\(String(format: "%.1fd", updated.fsrs.stability)))."
            showToast(detail, style: .success)
        } catch {
            showToast("Could not update card: \(error.localizedDescription)", style: .error)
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

        // Smart default provider selection on first boot (only if user has not explicitly saved a preference)
        if !hasExplicitSavedProviderPreference {
            let currentStatus = healths.first(where: { $0.provider == providerSelection.providerKind })?.status
            if currentStatus != .healthy,
               let healthyFallback = ModelCatalog.primaryProviders.first(where: { candidate in
                   healths.first(where: { $0.provider == candidate })?.status == .healthy
               })
            {
                let fallbackModel = resolveSavedOrDefaultModel(
                    for: healthyFallback,
                    directAPIProvider: providerSelection.directAPIProvider,
                    healths: healths
                )
                await applyProviderSelection(
                    kind: healthyFallback,
                    modelID: fallbackModel,
                    effort: providerSelection.effort,
                    directAPIProvider: providerSelection.directAPIProvider,
                    persistAsExplicitPreference: false,
                    refreshHealthAfterSwitch: false
                )
                return
            }
        }

        // If active provider is Antigravity with no concrete model yet, bind to its live default
        if providerSelection.providerKind == .antigravity, providerSelection.modelID == nil {
            let defaultModel = ModelCatalog.defaultModelID(
                for: .antigravity,
                directAPIProvider: providerSelection.directAPIProvider,
                healths: healths
            )
            await applyProviderSelection(
                kind: .antigravity,
                modelID: defaultModel,
                effort: providerSelection.effort,
                directAPIProvider: providerSelection.directAPIProvider,
                persistAsExplicitPreference: false,
                refreshHealthAfterSwitch: false
            )
        }
    }

    /// Switches provider (and/or Direct API vendor / reasoning effort), restoring the user's last-chosen
    /// model for that provider and safely resetting any pinned CLI session ID.
    func selectProvider(
        kind: ProviderKind,
        effort: ReasoningEffort? = nil,
        directAPIProvider: DirectAPIProvider? = nil
    ) async {
        let targetDirectAPI = directAPIProvider ?? providerSelection.directAPIProvider
        let targetEffort = effort ?? providerSelection.effort
        let directAPIChanged = targetDirectAPI != providerSelection.directAPIProvider
        let providerChanged = kind != providerSelection.providerKind

        let targetModel: String?
        if providerChanged || directAPIChanged {
            targetModel = resolveSavedOrDefaultModel(
                for: kind,
                directAPIProvider: targetDirectAPI,
                healths: providerHealths
            )
        } else {
            targetModel = providerSelection.modelID
        }

        await applyProviderSelection(
            kind: kind,
            modelID: targetModel,
            effort: targetEffort,
            directAPIProvider: targetDirectAPI,
            persistAsExplicitPreference: true,
            refreshHealthAfterSwitch: directAPIChanged
        )
    }

    /// Selects a specific model (including `nil` for `Auto (Default)` on Claude Code), remembering
    /// the choice per provider and clearing any active CLI session pinned to the previous model.
    func selectModel(
        _ modelID: String?,
        for kind: ProviderKind? = nil,
        directAPIProvider: DirectAPIProvider? = nil
    ) async {
        let targetKind = kind ?? providerSelection.providerKind
        let targetDirectAPI = directAPIProvider ?? providerSelection.directAPIProvider
        let normalized = ModelCatalog.normalizedModelID(modelID, for: targetKind)
        let directAPIChanged = targetDirectAPI != providerSelection.directAPIProvider

        await applyProviderSelection(
            kind: targetKind,
            modelID: normalized,
            effort: providerSelection.effort,
            directAPIProvider: targetDirectAPI,
            persistAsExplicitPreference: true,
            refreshHealthAfterSwitch: directAPIChanged
        )
    }

    func selectReasoningEffort(_ effort: ReasoningEffort) async {
        await applyProviderSelection(
            kind: providerSelection.providerKind,
            modelID: providerSelection.modelID,
            effort: effort,
            directAPIProvider: providerSelection.directAPIProvider,
            persistAsExplicitPreference: true,
            refreshHealthAfterSwitch: false
        )
    }

    func toggleFastDeepModel() async {
        let next = ModelCatalog.nextQuickToggleModel(for: providerSelection, healths: providerHealths)
        await selectModel(next.modelID)
        let parts = composerModelPillParts
        showToast("Model: \(parts.providerPrefix) · \(parts.modelLabel)", style: .info, durationSeconds: 2.0)
    }

    private func resolveSavedOrDefaultModel(
        for kind: ProviderKind,
        directAPIProvider: DirectAPIProvider,
        healths: [ProviderHealth]
    ) -> String? {
        let bucket = ModelCatalog.persistenceBucketKey(providerKind: kind, directAPIProvider: directAPIProvider)
        if let savedToken = savedModelsByProvider[bucket] {
            if savedToken == ModelOption.autoSelectionID {
                return nil
            }
            return ModelCatalog.normalizedModelID(savedToken, for: kind)
        }
        return ModelCatalog.defaultModelID(for: kind, directAPIProvider: directAPIProvider, healths: healths)
    }

    private func applyProviderSelection(
        kind: ProviderKind,
        modelID: String?,
        effort: ReasoningEffort,
        directAPIProvider: DirectAPIProvider,
        persistAsExplicitPreference: Bool,
        refreshHealthAfterSwitch: Bool
    ) async {
        let previous = providerSelection
        let normalizedModel = ModelCatalog.normalizedModelID(modelID, for: kind)
        let modelOrProviderChanged = previous.providerKind != kind
            || previous.modelID != normalizedModel
            || (kind == .directAPI && previous.directAPIProvider != directAPIProvider)

        // Session safety: never reuse a CLI session pinned to a different provider or model!
        if modelOrProviderChanged {
            qaSessionID = nil
        }

        if persistAsExplicitPreference {
            hasExplicitSavedProviderPreference = true
            let bucket = ModelCatalog.persistenceBucketKey(providerKind: kind, directAPIProvider: directAPIProvider)
            savedModelsByProvider[bucket] = normalizedModel ?? ModelOption.autoSelectionID
            persistProviderPreferences(
                kind: kind,
                directAPIProvider: directAPIProvider,
                effort: effort
            )
        }

        guard let engine else {
            self.providerSelection = ProviderSelection(
                providerKind: kind,
                modelID: normalizedModel,
                effort: effort,
                directAPIProvider: directAPIProvider
            )
            return
        }

        await engine.setSelectedProvider(
            providerKind: kind,
            modelID: normalizedModel,
            effort: effort,
            directAPIProvider: directAPIProvider
        )
        self.providerSelection = await engine.currentProviderSelection()

        if modelOrProviderChanged, let convID = selectedConversationID {
            if let updated = try? await engine.updateConversationModel(
                conversationID: convID,
                providerKind: kind,
                modelID: normalizedModel
            ), let idx = conversations.firstIndex(where: { $0.id == convID }) {
                conversations[idx] = updated
            }
        }

        if let sourceID = selectedSourceID {
            activeSourceTurnEstimate = try? await engine.estimateStudyPackTurns(
                sourceID: sourceID,
                targetCardCount: 6,
                provider: kind
            )
        }

        if refreshHealthAfterSwitch {
            await refreshProviderHealth()
        }
        await refreshVoicePipelineStatus()
    }

    private func persistProviderPreferences(
        kind: ProviderKind,
        directAPIProvider: DirectAPIProvider,
        effort: ReasoningEffort
    ) {
        let defaults = UserDefaults.standard
        defaults.set(kind.rawValue, forKey: Self.providerKindDefaultsKey)
        defaults.set(directAPIProvider.rawValue, forKey: Self.directAPIProviderDefaultsKey)
        defaults.set(effort.rawValue, forKey: Self.reasoningEffortDefaultsKey)
        defaults.set(savedModelsByProvider, forKey: Self.savedModelsByProviderDefaultsKey)
    }

    func saveDirectAPIKey(provider: DirectAPIProvider, apiKey: String) async -> Bool {
        guard let engine else { return false }
        do {
            try await engine.setDirectAPIKey(provider: provider, apiKey: apiKey)
            if providerSelection.providerKind == .directAPI {
                let targetModel = resolveSavedOrDefaultModel(
                    for: .directAPI,
                    directAPIProvider: provider,
                    healths: providerHealths
                )
                await applyProviderSelection(
                    kind: .directAPI,
                    modelID: targetModel,
                    effort: providerSelection.effort,
                    directAPIProvider: provider,
                    persistAsExplicitPreference: hasExplicitSavedProviderPreference,
                    refreshHealthAfterSwitch: false
                )
            } else {
                self.providerSelection = await engine.currentProviderSelection()
            }
            await refreshProviderHealth()
            await refreshVoicePipelineStatus()
            showToast("Saved \(provider.rawValue.uppercased()) key in Keychain.", style: .success)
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
            await refreshVoicePipelineStatus()
            showToast("Removed \(provider.rawValue.uppercased()) key from Keychain.", style: .info)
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
                "Rebuilt search index: \(report.indexedChunkCount) passages in \(report.durationMs) ms.",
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
                "Exported backup (+\(result.appendedReviewEventCount) reviews, +\(result.appendedStudyItemCount) cards).",
                style: .success
            )
        } catch {
            showToast("Backup export failed: \(error.localizedDescription)", style: .error)
        }
    }

    // MARK: Private Git Auto-Sync

    func refreshGitBackupStatus() async {
        guard let engine else { return }
        gitBackupConfig = await engine.loadGitBackupConfig()
        gitBackupStatus = await engine.fetchGitBackupStatus()
    }

    func saveGitBackupConfig(_ config: GitBackupConfig, showConfirmationToast: Bool = false) async {
        guard let engine else { return }
        var normalized = config
        normalized.remoteURL = config.remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBranch = config.branch.trimmingCharacters(in: .whitespacesAndNewlines)
        normalized.branch = trimmedBranch.isEmpty ? "main" : trimmedBranch

        let remoteChanged = normalized.remoteURL != gitBackupConfig.remoteURL || normalized.branch != gitBackupConfig.branch
        if remoteChanged {
            gitBackupTestMessage = nil
            gitBackupTestSucceeded = nil
        }

        do {
            let updatedStatus = try await engine.updateGitBackupConfig(normalized)
            gitBackupConfig = await engine.loadGitBackupConfig()
            gitBackupStatus = updatedStatus
            if showConfirmationToast {
                showToast("Saved Git backup settings.", style: .success)
            }
        } catch {
            gitBackupStatus = await engine.fetchGitBackupStatus()
            showToast("Could not save Git backup config: \(error.localizedDescription)", style: .error)
        }
    }

    func runGitBackupNow() async {
        guard let engine, !isSyncingGitBackup else { return }
        isSyncingGitBackup = true
        defer { isSyncingGitBackup = false }

        do {
            let result = try await engine.runGitBackupNow()
            gitBackupStatus = await engine.fetchGitBackupStatus()
            let style: ToastBanner.Style = result.didPush ? .success : .info
            showToast(result.summary, style: style)
        } catch {
            gitBackupStatus = await engine.fetchGitBackupStatus()
            showToast("Git backup failed: \(error.localizedDescription)", style: .error, durationSeconds: 5.0)
        }
    }

    func testGitBackupRemote(savingDraft draftConfig: GitBackupConfig? = nil) async {
        guard let engine, !isTestingGitRemote else { return }
        isTestingGitRemote = true
        gitBackupTestMessage = nil
        gitBackupTestSucceeded = nil
        defer { isTestingGitRemote = false }

        do {
            if let draftConfig {
                var normalized = draftConfig
                normalized.remoteURL = draftConfig.remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedBranch = draftConfig.branch.trimmingCharacters(in: .whitespacesAndNewlines)
                normalized.branch = trimmedBranch.isEmpty ? "main" : trimmedBranch
                _ = try await engine.updateGitBackupConfig(normalized)
                gitBackupConfig = await engine.loadGitBackupConfig()
            }
            let message = try await engine.testGitBackupRemote()
            gitBackupTestMessage = message
            gitBackupTestSucceeded = true
            gitBackupStatus = await engine.fetchGitBackupStatus()
            showToast(message, style: .success)
        } catch {
            gitBackupTestMessage = error.localizedDescription
            gitBackupTestSucceeded = false
            gitBackupStatus = await engine.fetchGitBackupStatus()
            showToast("Remote test failed: \(error.localizedDescription)", style: .error, durationSeconds: 5.0)
        }
    }

    func createPrivateGitHubBackupRepo(name: String) async -> Bool {
        guard let engine, !isCreatingGitBackupRepo else { return false }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            showToast("Enter a repository name first.", style: .warning)
            return false
        }

        isCreatingGitBackupRepo = true
        gitBackupTestMessage = nil
        gitBackupTestSucceeded = nil
        defer { isCreatingGitBackupRepo = false }

        do {
            let created = try await engine.createPrivateGitHubBackupRepo(name: trimmedName)
            var updated = await engine.loadGitBackupConfig()
            updated.remoteURL = created.remoteURL
            updated.lastKnownRepoWebURL = created.webURL
            updated.isEnabled = true
            let status = try await engine.updateGitBackupConfig(updated)
            gitBackupConfig = await engine.loadGitBackupConfig()
            gitBackupStatus = status
            gitBackupTestMessage = "Connected to private repo \(trimmedName)"
            gitBackupTestSucceeded = true
            showToast("Created private GitHub repo \"\(trimmedName)\" and enabled auto-sync.", style: .success, durationSeconds: 4.5)
            return true
        } catch {
            gitBackupTestMessage = error.localizedDescription
            gitBackupTestSucceeded = false
            gitBackupStatus = await engine.fetchGitBackupStatus()
            showToast("Could not create repo: \(error.localizedDescription)", style: .error, durationSeconds: 5.0)
            return false
        }
    }

    func enterDeepIdleMode(hideWindows: Bool = true) async {
        speechDictation.stop()
        guard let engine else { return }
        await engine.stopGitBackupScheduler()
        let report = await engine.enterDeepIdleWithReport()
        lastDeepIdleReport = report
        isDeepIdle = true

        if hideWindows {
            for window in NSApp.windows where window.canBecomeMain {
                window.orderOut(nil)
            }
            NSApp.setActivationPolicy(.accessory)
        }
        showToast("Entered low-memory idle mode.", style: .info)
    }

    func wakeFromDeepIdle() {
        isDeepIdle = false
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        applyAppKitAppearance()
        if let mainWindow = NSApp.windows.first(where: { $0.canBecomeMain }) {
            mainWindow.makeKeyAndOrderFront(nil)
        }
        Task { @MainActor [weak self] in
            guard let self, let engine = self.engine else { return }
            await engine.startGitBackupSchedulerIfEnabled()
            self.gitBackupStatus = await engine.fetchGitBackupStatus()
        }
    }
}
