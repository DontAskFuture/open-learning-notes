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

    var body: some View {
        let theme = ThemePalette.resolve(colorScheme)

        VStack(spacing: 0) {
            HStack {
                Text("Settings")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(theme.inkPrimary)
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .background(theme.card)

            Divider()
                .overlay(theme.border)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    appearanceSection(theme: theme)
                    providersSection(theme: theme)
                    byokAPIKeySection(theme: theme)
                    vaultAndStorageSection(theme: theme)
                }
                .padding(20)
            }
        }
        .frame(width: 660, height: 620)
        .background(theme.canvas)
        .onAppear {
            selectedAPIProvider = appState.providerSelection.directAPIProvider
            if appState.providerHealths.isEmpty {
                Task { await appState.refreshProviderHealth() }
            }
        }
        .onChange(of: appState.providerSelection.directAPIProvider) { _, newValue in
            selectedAPIProvider = newValue
        }
    }

    // MARK: - Appearance

    private func appearanceSection(theme: ThemePalette) -> some View {
        SurfaceCard(padding: 16, cornerRadius: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Appearance")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(theme.inkPrimary)
                    Text("Switch between automatic system appearance, Light, or Dark mode.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.inkSecondary)
                }
                Spacer()
                Picker("Appearance", selection: $appState.appearanceMode) {
                    ForEach(AppearanceMode.allCases) { mode in
                        Label(mode.label, systemImage: mode.systemImage).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 220)
                .controlSize(.small)
            }
        }
    }

    // MARK: - Model Providers & Health

    private func providersSection(theme: ThemePalette) -> some View {
        SurfaceCard(padding: 16, cornerRadius: 12) {
            VStack(alignment: .leading, spacing: 12) {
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

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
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
                        .frame(width: 210)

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
                            .frame(width: 165)
                        }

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
                        .frame(width: 175)
                        Spacer()
                    }

                    let models = appState.availableModelsForCurrentProvider
                    let activeOption = appState.activeModelOption
                    let selectableOptions = models.contains(where: { $0.id == activeOption.id })
                        ? models
                        : ([activeOption] + models)

                    HStack(spacing: 12) {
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
                        .frame(maxWidth: 360)
                        Spacer()
                    }
                }
                .controlSize(.small)

                VStack(spacing: 8) {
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

        return HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(colors.dot)
                .frame(width: 8, height: 8)
                .padding(.top, 5)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(OLNTheme.label(for: kind))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(theme.inkPrimary)
                    SoftBadge(text: OLNTheme.label(for: status), ink: colors.ink, background: colors.bg)
                    if isSelected {
                        SoftBadge(text: "Active", ink: theme.blueInk, background: theme.blueBg)
                    }
                    Spacer()
                    let catalogCount = ModelCatalog.models(
                        for: kind,
                        directAPIProvider: appState.providerSelection.directAPIProvider,
                        healths: appState.providerHealths
                    ).count
                    if let health, !health.availableModels.isEmpty {
                        Text("\(catalogCount) models")
                            .font(.system(size: 10.5))
                            .foregroundStyle(theme.inkTertiary)
                    }
                    if let version = health?.cliVersion, !version.isEmpty {
                        Text(version)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(theme.inkTertiary)
                    }
                }

                if let account = health?.loggedInAccount {
                    Text("Signed in as \(account)")
                        .font(.system(size: 11))
                        .foregroundStyle(theme.emeraldInk)
                }
                if let msg = health?.diagnosticMessage, !msg.isEmpty {
                    Text(msg)
                        .font(.system(size: 11))
                        .foregroundStyle(theme.inkSecondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(theme.cardMuted.opacity(0.6))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(isSelected ? theme.accent.opacity(0.45) : theme.border, lineWidth: isSelected ? 1 : 0.75)
        )
    }

    // MARK: - Direct API Keys (macOS Keychain)

    private func byokAPIKeySection(theme: ThemePalette) -> some View {
        SurfaceCard(padding: 16, cornerRadius: 12) {
            VStack(alignment: .leading, spacing: 11) {
                Text("Direct API Keys")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(theme.inkPrimary)

                Text("Stored securely in your macOS Keychain for direct HTTPS requests.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.inkSecondary)

                HStack(spacing: 8) {
                    Picker("API Provider", selection: $selectedAPIProvider) {
                        Text("Anthropic").tag(DirectAPIProvider.anthropic)
                        Text("OpenAI").tag(DirectAPIProvider.openAI)
                        Text("Gemini").tag(DirectAPIProvider.gemini)
                    }
                    .labelsHidden()
                    .frame(width: 120)

                    SecureField("Paste API key…", text: $apiKeyDraft)
                        .textFieldStyle(.roundedBorder)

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

    // MARK: - Vault & Storage

    private func vaultAndStorageSection(theme: ThemePalette) -> some View {
        SurfaceCard(padding: 16, cornerRadius: 12) {
            VStack(alignment: .leading, spacing: 13) {
                Text("Vault & Storage")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(theme.inkPrimary)

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("LOCATION")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(theme.inkTertiary)
                            .tracking(0.5)
                        Text(appState.vaultURL.path)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(theme.inkPrimary)
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.open(appState.vaultURL)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(theme.cardMuted.opacity(0.65))
                )

                HStack(spacing: 10) {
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
                            Label("Rebuild Search Index", systemImage: "arrow.triangle.2.circlepath")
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
                            Label("Export Backup", systemImage: "square.and.arrow.up")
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
                        Label("Low-Memory Idle", systemImage: "moon.zzz")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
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
