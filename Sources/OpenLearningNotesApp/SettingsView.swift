import AppKit
import CoreEngine
import CoreModels
import LLMBackends
import StorageEngine
import SwiftUI

struct SettingsView: View {
    @Bindable var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var selectedAPIProvider: DirectAPIProvider = .anthropic
    @State private var apiKeyDraft: String = ""
    @State private var isRebuildingIndex: Bool = false
    @State private var isExportingBackup: Bool = false

    // Private Git Auto-Sync local form state
    @State private var remoteURLDraft: String = ""
    @State private var branchDraft: String = "main"
    @State private var showCreateGitHubRepoRow: Bool = false
    @State private var newGitHubRepoName: String = "open-learning-vault-backup"

    private static let cadenceOrder: [GitBackupCadence] = [
        .every15Minutes,
        .hourly,
        .every6Hours,
        .manual
    ]

    private var hasUnsavedGitRemoteEdits: Bool {
        let trimmedURL = remoteURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBranch = branchDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedBranch = trimmedBranch.isEmpty ? "main" : trimmedBranch
        return trimmedURL != appState.gitBackupConfig.remoteURL
            || normalizedBranch != appState.gitBackupConfig.branch
    }

    private var effectiveRemoteConfigured: Bool {
        !remoteURLDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        let theme = ThemePalette.resolve(colorScheme)

        VStack(spacing: 0) {
            HStack {
                HStack(spacing: 8) {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(theme.accent)
                    Text("Settings")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(theme.inkPrimary)
                }
                Spacer()
                Button("Done") {
                    commitGitRemoteDraftIfNeeded()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 13)
            .background(theme.card)

            Divider()
                .overlay(theme.border)

            ScrollViewReader { scrollProxy in
                ScrollView {
                    HStack(alignment: .top, spacing: 16) {
                        // Left Column: Appearance, Providers & API Keys
                        VStack(alignment: .leading, spacing: 14) {
                            appearanceSection(theme: theme)
                            providersSection(theme: theme)
                            byokAPIKeySection(theme: theme)
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)

                        // Right Column: Private Git Auto-Sync, Voice-to-Text & Local Vault
                        VStack(alignment: .leading, spacing: 14) {
                            privateGitAutoSyncSection(theme: theme)
                                .id("private-git-backup-card")
                            voiceToTextSection(theme: theme)
                            vaultAndStorageSection(theme: theme)
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                    .padding(18)
                }
                .onAppear {
                    if appState.scrollToGitBackupInSettings {
                        scrollProxy.scrollTo("private-git-backup-card", anchor: .top)
                        appState.scrollToGitBackupInSettings = false
                    }
                }
            }
        }
        .frame(width: 920, height: 684)
        .background(theme.canvas)
        .onAppear {
            selectedAPIProvider = appState.providerSelection.directAPIProvider
            syncGitDraftFromState()
            if appState.providerHealths.isEmpty {
                Task { await appState.refreshProviderHealth() }
            }
            Task { await appState.refreshGitBackupStatus() }
            Task { await appState.refreshVoicePipelineStatus() }
        }
        .onChange(of: appState.providerSelection.directAPIProvider) { _, newValue in
            selectedAPIProvider = newValue
        }
        .onChange(of: appState.gitBackupConfig) { _, _ in
            syncGitDraftFromState()
        }
    }

    // MARK: - Appearance

    private func appearanceSection(theme: ThemePalette) -> some View {
        SurfaceCard(padding: 15, cornerRadius: 12) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Appearance")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(theme.inkPrimary)
                    Text("Match macOS automatically or force Light / Dark.")
                        .font(.system(size: 11))
                        .foregroundStyle(theme.inkSecondary)
                }
                Spacer(minLength: 8)
                Picker("Appearance", selection: $appState.appearanceMode) {
                    ForEach(AppearanceMode.allCases) { mode in
                        Label(mode.label, systemImage: mode.systemImage).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 196)
                .controlSize(.small)
            }
        }
    }

    // MARK: - Model Providers & Health

    private func providersSection(theme: ThemePalette) -> some View {
        SurfaceCard(padding: 15, cornerRadius: 12) {
            VStack(alignment: .leading, spacing: 11) {
                HStack {
                    Text("Model Providers")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(theme.inkPrimary)
                    Spacer()
                    Button {
                        Task { await appState.refreshProviderHealth() }
                    } label: {
                        if appState.isCheckingProviders {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Label("Refresh", systemImage: "arrow.clockwise")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(appState.isCheckingProviders)
                }

                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 10) {
                        Picker("Provider", selection: Binding(
                            get: { appState.providerSelection.providerKind },
                            set: { kind in
                                Task { await appState.selectProvider(kind: kind) }
                            }
                        )) {
                            Text("Claude Code").tag(ProviderKind.claudeCode)
                            Text("Antigravity").tag(ProviderKind.antigravity)
                            Text("Direct API").tag(ProviderKind.directAPI)
                        }
                        .frame(maxWidth: .infinity)

                        Picker("Reasoning", selection: Binding(
                            get: { appState.providerSelection.effort },
                            set: { effort in
                                Task { await appState.selectReasoningEffort(effort) }
                            }
                        )) {
                            ForEach(ReasoningEffort.allCases, id: \.self) { effort in
                                Text(effort.rawValue.capitalized).tag(effort)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }

                    if appState.providerSelection.providerKind == .directAPI {
                        Picker("Vendor", selection: Binding(
                            get: { appState.providerSelection.directAPIProvider },
                            set: { sub in
                                Task {
                                    await appState.selectProvider(kind: .directAPI, directAPIProvider: sub)
                                }
                            }
                        )) {
                            ForEach(DirectAPIProvider.allCases, id: \.self) { sub in
                                Text(ModelCatalog.directAPILabel(for: sub)).tag(sub)
                            }
                        }
                    }

                    let models = appState.availableModelsForCurrentProvider
                    let activeOption = appState.activeModelOption
                    let selectableOptions = models.contains(where: { $0.id == activeOption.id })
                        ? models
                        : ([activeOption] + models)

                    Picker("Model", selection: Binding(
                        get: { activeOption.id },
                        set: { newID in
                            let picked = selectableOptions.first(where: { $0.id == newID })
                            Task { await appState.selectModel(picked?.modelID) }
                        }
                    )) {
                        ForEach(selectableOptions) { option in
                            Text("\(option.displayName) (\(ModelCatalog.tierLabel(for: option.tier)))")
                                .tag(option.id)
                        }
                    }
                }
                .controlSize(.small)

                VStack(spacing: 7) {
                    ForEach([ProviderKind.claudeCode, .antigravity, .directAPI], id: \.self) { kind in
                        let health = appState.providerHealths.first(where: { $0.provider == kind })
                        providerHealthRow(kind: kind, health: health, theme: theme)
                    }
                }
            }
        }
    }

    private func providerHealthRow(kind: ProviderKind, health: ProviderHealth?, theme: ThemePalette) -> some View {
        let status = health?.status ?? .unavailable
        let colors = theme.healthColors(for: status)
        let isSelected = appState.providerSelection.providerKind == kind

        return HStack(alignment: .top, spacing: 9) {
            Circle()
                .fill(colors.dot)
                .frame(width: 7.5, height: 7.5)
                .padding(.top, 5)

            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 6) {
                    Text(OLNTheme.label(for: kind))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(theme.inkPrimary)
                    SoftBadge(text: OLNTheme.label(for: status), ink: colors.ink, background: colors.bg)
                    if isSelected {
                        SoftBadge(text: "Active", ink: theme.blueInk, background: theme.blueBg)
                    }
                    Spacer()
                    if let version = health?.cliVersion, !version.isEmpty {
                        Text(version)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(theme.inkTertiary)
                            .lineLimit(1)
                    }
                }

                if let account = health?.loggedInAccount {
                    Text("Signed in as \(account)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(theme.emeraldInk)
                        .lineLimit(1)
                }
                if let msg = health?.diagnosticMessage, !msg.isEmpty {
                    Text(msg)
                        .font(.system(size: 10.5))
                        .foregroundStyle(theme.inkSecondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(9.5)
        .background(
            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                .fill(theme.cardMuted.opacity(0.6))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                .strokeBorder(isSelected ? theme.accent.opacity(0.45) : theme.border, lineWidth: isSelected ? 1 : 0.75)
        )
    }

    // MARK: - Direct API Keys (macOS Keychain)

    private func byokAPIKeySection(theme: ThemePalette) -> some View {
        SurfaceCard(padding: 15, cornerRadius: 12) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Direct API Keys")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(theme.inkPrimary)

                Text("Stored securely in your macOS Keychain for direct HTTPS requests.")
                    .font(.system(size: 11))
                    .foregroundStyle(theme.inkSecondary)

                HStack(spacing: 7) {
                    Picker("API Provider", selection: $selectedAPIProvider) {
                        Text("Anthropic").tag(DirectAPIProvider.anthropic)
                        Text("OpenAI").tag(DirectAPIProvider.openAI)
                        Text("Gemini").tag(DirectAPIProvider.gemini)
                    }
                    .labelsHidden()
                    .frame(width: 106)
                    .controlSize(.small)

                    SecureField("Paste API key…", text: $apiKeyDraft)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)

                    Button("Save") {
                        let key = apiKeyDraft
                        Task {
                            if await appState.saveDirectAPIKey(provider: selectedAPIProvider, apiKey: key) {
                                apiKeyDraft = ""
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button("Remove") {
                        Task { await appState.deleteDirectAPIKey(provider: selectedAPIProvider) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }

    // MARK: - Private Git Auto-Sync Card

    private func privateGitAutoSyncSection(theme: ThemePalette) -> some View {
        let status = appState.gitBackupStatus
        let statusStyle = gitStatusBadgeColors(for: status.state, isSyncing: appState.isSyncingGitBackup, theme: theme)

        return SurfaceCard(padding: 15, cornerRadius: 12) {
            VStack(alignment: .leading, spacing: 12) {
                // Header + Live Status Badge
                HStack(alignment: .center, spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                            .fill(theme.accentSoft)
                            .frame(width: 24, height: 24)
                        Image(systemName: "lock.shield")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(theme.accent)
                    }

                    VStack(alignment: .leading, spacing: 1) {
                        Text("Private Git Auto-Sync")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(theme.inkPrimary)
                        Text("Versioned backup to your private Git repo.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(theme.inkSecondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 6)

                    SoftBadge(
                        text: appState.gitBackupStatusLabel,
                        systemImage: statusStyle.icon,
                        ink: statusStyle.ink,
                        background: statusStyle.bg
                    )
                }

                Divider()
                    .overlay(theme.border)

                // Periodic Auto-Sync Toggle + Schedule Picker
                HStack(spacing: 12) {
                    Toggle("Periodic Git Auto-Sync", isOn: Binding(
                        get: { appState.gitBackupConfig.isEnabled },
                        set: { enabled in
                            var updated = draftGitConfig()
                            updated.isEnabled = enabled
                            Task { await appState.saveGitBackupConfig(updated) }
                        }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(theme.inkPrimary)

                    Spacer(minLength: 8)

                    Picker("Schedule", selection: Binding(
                        get: { appState.gitBackupConfig.cadence },
                        set: { cadence in
                            var updated = draftGitConfig()
                            updated.cadence = cadence
                            Task { await appState.saveGitBackupConfig(updated) }
                        }
                    )) {
                        ForEach(Self.cadenceOrder, id: \.self) { cadence in
                            Text(cadenceShortLabel(cadence)).tag(cadence)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 130)
                }

                // Private Remote URL + Branch Fields
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("PRIVATE REMOTE URL")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(theme.inkTertiary)
                                .tracking(0.5)
                            TextField("git@github.com:you/open-learning-vault-backup.git", text: $remoteURLDraft)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11.5, design: .monospaced))
                                .controlSize(.small)
                                .onSubmit { commitGitRemoteDraftIfNeeded() }
                        }
                        .frame(maxWidth: .infinity)

                        VStack(alignment: .leading, spacing: 4) {
                            Text("BRANCH")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(theme.inkTertiary)
                                .tracking(0.5)
                            TextField("main", text: $branchDraft)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11.5, design: .monospaced))
                                .controlSize(.small)
                                .frame(width: 82)
                                .onSubmit { commitGitRemoteDraftIfNeeded() }
                        }
                    }

                    // 1-Click Create Private GitHub Repo Row + Save indicator
                    HStack(spacing: 8) {
                        Button {
                            withAnimation(.easeOut(duration: 0.16)) {
                                showCreateGitHubRepoRow.toggle()
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "plus.rectangle.on.folder")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text("Create Private GitHub Repo")
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            .foregroundStyle(theme.accent)
                        }
                        .buttonStyle(.plain)
                        .disabled(appState.isCreatingGitBackupRepo)

                        if let webURLString = appState.gitBackupConfig.lastKnownRepoWebURL,
                           let webURL = URL(string: webURLString) {
                            Text("·")
                                .foregroundStyle(theme.inkTertiary)
                            Button {
                                NSWorkspace.shared.open(webURL)
                            } label: {
                                HStack(spacing: 3) {
                                    Text("Open on GitHub")
                                        .font(.system(size: 11, weight: .medium))
                                    Image(systemName: "arrow.up.right")
                                        .font(.system(size: 9.5, weight: .semibold))
                                }
                                .foregroundStyle(theme.inkSecondary)
                            }
                            .buttonStyle(.plain)
                        }

                        Spacer()

                        if hasUnsavedGitRemoteEdits {
                            Button("Save Remote") {
                                Task {
                                    await appState.saveGitBackupConfig(draftGitConfig(), showConfirmationToast: true)
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }

                    if showCreateGitHubRepoRow {
                        HStack(spacing: 8) {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 10.5))
                                .foregroundStyle(theme.emeraldInk)
                            TextField("open-learning-vault-backup", text: $newGitHubRepoName)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11.5, design: .monospaced))
                                .controlSize(.small)
                                .onSubmit { triggerCreatePrivateRepo() }

                            Button {
                                triggerCreatePrivateRepo()
                            } label: {
                                if appState.isCreatingGitBackupRepo {
                                    ProgressView()
                                        .controlSize(.mini)
                                        .frame(width: 48)
                                } else {
                                    Text("Create")
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(
                                appState.isCreatingGitBackupRepo
                                || newGitHubRepoName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            )

                            Button {
                                withAnimation(.easeOut(duration: 0.14)) {
                                    showCreateGitHubRepoRow = false
                                }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(theme.inkTertiary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(8)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(theme.cardMuted.opacity(0.8))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(theme.border, lineWidth: 0.75)
                        )
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }

                // Include SQLite Dump Toggle + Concise Caption
                VStack(alignment: .leading, spacing: 3) {
                    Toggle("Include clean SQLite dump (knowledge.sql)", isOn: Binding(
                        get: { appState.gitBackupConfig.includeSQLDump },
                        set: { includeSQL in
                            var updated = draftGitConfig()
                            updated.includeSQLDump = includeSQL
                            Task { await appState.saveGitBackupConfig(updated) }
                        }
                    ))
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(theme.inkPrimary)

                    Text("Commits Markdown notes, JSONL logs, and WAL-safe SQL dump. Excludes .cache/ and live WAL files.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                // Sync Now + Test Connection Actions
                HStack(spacing: 8) {
                    Button {
                        Task {
                            if hasUnsavedGitRemoteEdits {
                                await appState.saveGitBackupConfig(draftGitConfig())
                            }
                            await appState.runGitBackupNow()
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if appState.isSyncingGitBackup {
                                ProgressView()
                                    .controlSize(.mini)
                                Text("Syncing…")
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("Sync Now")
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(appState.isSyncingGitBackup || !effectiveRemoteConfigured)

                    Button {
                        Task {
                            await appState.testGitBackupRemote(
                                savingDraft: hasUnsavedGitRemoteEdits ? draftGitConfig() : nil
                            )
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if appState.isTestingGitRemote {
                                ProgressView()
                                    .controlSize(.mini)
                                Text("Testing…")
                            } else {
                                Image(systemName: "network")
                                    .font(.system(size: 11, weight: .medium))
                                Text("Test Connection")
                            }
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(appState.isTestingGitRemote || !effectiveRemoteConfigured)

                    Spacer()
                }

                // Compact Live Telemetry Strip
                gitTelemetryStrip(status: status, theme: theme)

                // Optional Test Result / Last Error Callout
                if let testMsg = appState.gitBackupTestMessage, !testMsg.isEmpty {
                    let ok = appState.gitBackupTestSucceeded == true
                    HStack(spacing: 6) {
                        Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(ok ? theme.emeraldInk : theme.coralInk)
                        Text(testMsg)
                            .font(.system(size: 11))
                            .foregroundStyle(ok ? theme.emeraldInk : theme.coralInk)
                            .lineLimit(2)
                    }
                } else if let lastError = status.lastError, !lastError.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(theme.coralInk)
                        Text(lastError)
                            .font(.system(size: 11))
                            .foregroundStyle(theme.coralInk)
                            .lineLimit(2)
                    }
                }
            }
        }
    }

    private func gitTelemetryStrip(status: GitBackupStatus, theme: ThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                if let sha = status.lastCommitSHA, !sha.isEmpty {
                    Text(String(sha.prefix(7)))
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(theme.inkPrimary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                .fill(theme.card)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                .strokeBorder(theme.border, lineWidth: 0.6)
                        )
                }

                if let syncedAt = status.lastSyncedAt {
                    Text("Synced \(OLNFormatters.relativeDate(syncedAt))")
                        .font(.system(size: 11))
                        .foregroundStyle(theme.inkSecondary)
                } else {
                    Text(effectiveRemoteConfigured ? "Not synced yet" : "Add a private remote or create a GitHub repo")
                        .font(.system(size: 11))
                        .foregroundStyle(theme.inkSecondary)
                        .lineLimit(1)
                }

                if status.lastChangedFileCount > 0 {
                    Text("·")
                        .foregroundStyle(theme.inkTertiary)
                    Text("\(status.lastChangedFileCount) file\(status.lastChangedFileCount == 1 ? "" : "s")")
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(theme.inkSecondary)
                }

                Spacer()
            }

            if appState.gitBackupConfig.isEnabled,
               let nextSync = status.nextScheduledSyncAt,
               appState.gitBackupConfig.cadence != .manual {
                HStack(spacing: 5) {
                    Image(systemName: "clock")
                        .font(.system(size: 10))
                        .foregroundStyle(theme.inkTertiary)
                    Text("Next scheduled sync \(OLNFormatters.relativeDate(nextSync))")
                        .font(.system(size: 10.5))
                        .foregroundStyle(theme.inkTertiary)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(theme.cardMuted.opacity(0.65))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(theme.border, lineWidth: 0.6)
        )
    }

    private func cadenceShortLabel(_ cadence: GitBackupCadence) -> String {
        switch cadence {
        case .every15Minutes: return "Every 15 min"
        case .hourly: return "Hourly"
        case .every6Hours: return "Every 6 hours"
        case .manual: return "Manual only"
        }
    }

    private func gitStatusBadgeColors(
        for state: GitBackupRunState,
        isSyncing: Bool,
        theme: ThemePalette
    ) -> (ink: Color, bg: Color, icon: String) {
        if isSyncing || state == .syncing {
            return (theme.blueInk, theme.blueBg, "arrow.triangle.2.circlepath")
        }
        switch state {
        case .succeeded:
            return (theme.emeraldInk, theme.emeraldBg, "checkmark.circle.fill")
        case .idle:
            return (theme.amberInk, theme.amberBg, "clock")
        case .failed:
            return (theme.coralInk, theme.coralBg, "exclamationmark.triangle.fill")
        case .unconfigured:
            return (theme.slateInk, theme.slateBg, "minus.circle")
        case .syncing:
            return (theme.blueInk, theme.blueBg, "arrow.triangle.2.circlepath")
        }
    }

    private func syncGitDraftFromState() {
        remoteURLDraft = appState.gitBackupConfig.remoteURL
        branchDraft = appState.gitBackupConfig.branch.isEmpty ? "main" : appState.gitBackupConfig.branch
    }

    private func draftGitConfig() -> GitBackupConfig {
        var copy = appState.gitBackupConfig
        copy.remoteURL = remoteURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBranch = branchDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.branch = trimmedBranch.isEmpty ? "main" : trimmedBranch
        return copy
    }

    private func commitGitRemoteDraftIfNeeded() {
        guard hasUnsavedGitRemoteEdits else { return }
        let updated = draftGitConfig()
        Task { await appState.saveGitBackupConfig(updated) }
    }

    private func triggerCreatePrivateRepo() {
        let repoName = newGitHubRepoName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !repoName.isEmpty else { return }
        Task {
            let created = await appState.createPrivateGitHubBackupRepo(name: repoName)
            if created {
                syncGitDraftFromState()
                withAnimation(.easeOut(duration: 0.16)) {
                    showCreateGitHubRepoRow = false
                }
            }
        }
    }

    // MARK: - Voice-to-Text (Siri-Free Local Whisper + Coding-Agent Polish)

    private func voiceToTextSection(theme: ThemePalette) -> some View {
        let status = appState.voicePipelineStatus
        let badge = voiceEngineBadge(for: status, theme: theme)
        let needsWhisperModel = (status?.whisperModelPath == nil)
        let missingWhisperCLI = (status != nil && status?.whisperBinaryPath == nil)

        return SurfaceCard(padding: 14, cornerRadius: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                            .fill(theme.accentSoft)
                            .frame(width: 24, height: 24)
                        Image(systemName: "waveform")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(theme.accent)
                    }

                    VStack(alignment: .leading, spacing: 1) {
                        Text("Voice-to-Text")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(theme.inkPrimary)
                        Text("Siri-free dictation (⇧⌘D)")
                            .font(.system(size: 10.5))
                            .foregroundStyle(theme.inkSecondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 6)

                    SoftBadge(
                        text: badge.label,
                        systemImage: badge.icon,
                        ink: badge.ink,
                        background: badge.bg
                    )
                }

                if let status, !status.isWhisperReady {
                    HStack(spacing: 8) {
                        if missingWhisperCLI {
                            Text("Run `brew install whisper-cpp` for offline Metal speech.")
                                .font(.system(size: 10.5))
                                .foregroundStyle(theme.inkSecondary)
                                .lineLimit(2)
                        } else if needsWhisperModel {
                            Text("Download `ggml-base.en` (~141 MB) for offline transcription.")
                                .font(.system(size: 10.5))
                                .foregroundStyle(theme.inkSecondary)
                                .lineLimit(2)
                        }

                        Spacer(minLength: 6)

                        if needsWhisperModel {
                            Button {
                                Task { await appState.downloadWhisperModel() }
                            } label: {
                                HStack(spacing: 5) {
                                    if appState.isDownloadingWhisperModel {
                                        ProgressView()
                                            .controlSize(.mini)
                                        Text("Downloading…")
                                    } else {
                                        Image(systemName: "arrow.down.circle")
                                            .font(.system(size: 10.5, weight: .semibold))
                                        Text("Download Model")
                                    }
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(appState.isDownloadingWhisperModel)
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(theme.cardMuted.opacity(0.65))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(theme.border, lineWidth: 0.6)
                    )
                }

                Divider()
                    .overlay(theme.border)

                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text("Polish with coding agent")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(theme.inkPrimary)
                        Text("Grammar correction & Project context")
                            .font(.system(size: 10.5))
                            .foregroundStyle(theme.inkSecondary)
                    }
                    Spacer(minLength: 8)
                    Toggle("Polish with coding agent", isOn: $appState.voicePolishWithAgent)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }

                HStack(alignment: .center, spacing: 10) {
                    Text("Translate to English")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(theme.inkPrimary)
                    Spacer(minLength: 8)
                    Toggle("Translate to English", isOn: $appState.voiceTranslateToEnglish)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
            }
        }
    }

    private func voiceEngineBadge(
        for status: VoicePipelineStatus?,
        theme: ThemePalette
    ) -> (label: String, icon: String, ink: Color, bg: Color) {
        guard let status else {
            return ("Checking…", "waveform", theme.slateInk, theme.slateBg)
        }
        if status.isWhisperReady {
            return ("Local Whisper · Metal Ready", "checkmark.circle.fill", theme.emeraldInk, theme.emeraldBg)
        }
        if status.isDirectAPIAudioReady {
            return ("Direct API Audio", "cloud", theme.blueInk, theme.blueBg)
        }
        if status.whisperBinaryPath != nil && status.whisperModelPath == nil {
            return ("Model Needed", "arrow.down.circle", theme.amberInk, theme.amberBg)
        }
        return ("Install whisper-cpp", "exclamationmark.triangle", theme.amberInk, theme.amberBg)
    }

    // MARK: - Vault & Storage

    private func vaultAndStorageSection(theme: ThemePalette) -> some View {
        SurfaceCard(padding: 15, cornerRadius: 12) {
            VStack(alignment: .leading, spacing: 11) {
                Text("Vault & Local Storage")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(theme.inkPrimary)

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("LOCATION")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(theme.inkTertiary)
                            .tracking(0.5)
                        Text(appState.vaultURL.path)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(theme.inkPrimary)
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Button("Reveal") {
                        NSWorkspace.shared.open(appState.vaultURL)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(9)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(theme.cardMuted.opacity(0.65))
                )

                HStack(spacing: 8) {
                    Button {
                        isRebuildingIndex = true
                        Task {
                            await appState.rebuildSearchIndex()
                            isRebuildingIndex = false
                        }
                    } label: {
                        if isRebuildingIndex {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Rebuild Index", systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isRebuildingIndex)

                    Button {
                        isExportingBackup = true
                        Task {
                            await appState.exportJSONLBackup()
                            isExportingBackup = false
                        }
                    } label: {
                        if isExportingBackup {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Export JSONL", systemImage: "square.and.arrow.up")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isExportingBackup)

                    Spacer()

                    Button {
                        dismiss()
                        Task { await appState.enterDeepIdleMode(hideWindows: true) }
                    } label: {
                        Label("Idle", systemImage: "moon.zzz")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Enter Low-Memory Idle Mode")
                }

                if let rebuild = appState.lastRebuildReport {
                    Text("Rebuilt \(rebuild.indexedChunkCount) passages in \(rebuild.durationMs) ms.")
                        .font(.system(size: 11))
                        .foregroundStyle(theme.emeraldInk)
                }
                if let backup = appState.lastBackupResult {
                    Text("Backup exported (+\(backup.appendedReviewEventCount) reviews, +\(backup.appendedStudyItemCount) cards).")
                        .font(.system(size: 11))
                        .foregroundStyle(theme.blueInk)
                }
            }
        }
    }
}
