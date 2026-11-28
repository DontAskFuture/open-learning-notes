import AppKit
import CoreEngine
import CoreModels
import LLMBackends
import StorageEngine
import SwiftUI

struct SettingsView: View {
    @Bindable var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var selectedAPIProvider: DirectAPIProvider = .anthropic
    @State private var apiKeyDraft: String = ""
    @State private var isRebuildingIndex: Bool = false
    @State private var isExportingBackup: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Label("Settings, Backends & Two-DB Vault Diagnostics", systemImage: "gearshape.2.fill")
                    .font(.title3.bold())
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(16)
            .background(OLNTheme.cardBackground)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // 1. Live Provider Health & Default Selection
                    providersSection

                    // 2. BYOK Direct API Keys (Keychain)
                    byokAPIKeySection

                    // 3. Vault Location, Two-DB Durability Proof & Deep Idle
                    vaultAndStorageSection
                }
                .padding(20)
            }
        }
        .frame(width: 720, height: 640)
        .background(OLNTheme.windowBackground)
        .onAppear {
            selectedAPIProvider = appState.providerSelection.directAPIProvider
            if appState.providerHealths.isEmpty {
                Task { await appState.refreshProviderHealth() }
            }
        }
    }

    // MARK: - 1. LLM Backends & Live Health

    private var providersSection: some View {
        SurfaceCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("BYO Coding CLIs & Direct API Health (Mode A Zero-Tool)", systemImage: "cpu.fill")
                        .font(.system(size: 14, weight: .bold))
                    Spacer()
                    Button {
                        Task { await appState.refreshProviderHealth() }
                    } label: {
                        if appState.isCheckingProviders {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Label("Re-Check Health", systemImage: "arrow.clockwise")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(appState.isCheckingProviders)
                }

                // Default Provider & Reasoning Effort Selector
                HStack(spacing: 12) {
                    Picker("Active Provider", selection: Binding(
                        get: { appState.providerSelection.providerKind },
                        set: { kind in
                            Task { await appState.selectProvider(kind: kind) }
                        }
                    )) {
                        Text("Claude Code (claude)").tag(ProviderKind.claudeCode)
                        Text("Antigravity (agy acp)").tag(ProviderKind.antigravity)
                        Text("BYOK Direct API").tag(ProviderKind.directAPI)
                    }
                    .frame(width: 300)

                    Picker("Reasoning Effort", selection: Binding(
                        get: { appState.providerSelection.effort },
                        set: { effort in
                            Task {
                                await appState.selectProvider(
                                    kind: appState.providerSelection.providerKind,
                                    effort: effort
                                )
                            }
                        }
                    )) {
                        ForEach(ReasoningEffort.allCases, id: \.self) { effort in
                            Text(effort.rawValue.capitalized).tag(effort)
                        }
                    }
                    .frame(width: 200)
                    Spacer()
                }
                .controlSize(.small)

                // Live ProviderHealth Cards
                VStack(spacing: 8) {
                    let orderedKinds: [ProviderKind] = [.claudeCode, .antigravity, .directAPI]
                    ForEach(orderedKinds, id: \.self) { kind in
                        let health = appState.providerHealths.first(where: { $0.provider == kind })
                        providerHealthCard(kind: kind, health: health)
                    }
                }
            }
        }
    }

    private func providerHealthCard(kind: ProviderKind, health: ProviderHealth?) -> some View {
        let status = health?.status ?? .unavailable
        let statusColor = OLNTheme.color(for: status)
        let isSelected = appState.providerSelection.providerKind == kind

        return HStack(alignment: .top, spacing: 12) {
            Circle()
                .fill(statusColor)
                .frame(width: 10, height: 10)
                .padding(.top, 4)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(OLNTheme.label(for: kind))
                        .font(.system(size: 13, weight: .bold))
                    PillBadge(text: OLNTheme.label(for: status), tint: statusColor)
                    if isSelected {
                        PillBadge(text: "Active", tint: OLNTheme.pinnedTierBlue, filled: true)
                    }
                    if let version = health?.cliVersion, !version.isEmpty {
                        Text(version)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let latency = health?.latencyMs, latency > 0 {
                        Text("\(latency) ms")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                }

                if let binaryPath = health?.binaryPath {
                    Text("Binary: \(binaryPath)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                if let account = health?.loggedInAccount {
                    Text("Signed in: \(account)")
                        .font(.system(size: 11))
                        .foregroundStyle(OLNTheme.masteredEmerald)
                }
                if let msg = health?.diagnosticMessage, !msg.isEmpty {
                    Text(msg)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(OLNTheme.editorBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor.opacity(0.45) : OLNTheme.subtleBorder, lineWidth: isSelected ? 1.2 : 0.75)
        )
    }

    // MARK: - 2. BYOK Direct API Keys

    private var byokAPIKeySection: some View {
        SurfaceCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("BYOK Direct HTTPS API Keys (macOS Keychain)", systemImage: "key.fill")
                        .font(.system(size: 14, weight: .bold))
                    Spacer()
                    PillBadge(text: "Zero OAuth Scraping", systemImage: "lock.shield", tint: OLNTheme.modeAShieldGreen)
                }

                Text("Keys are stored exclusively in your macOS Keychain for DirectAPIAdapter. Open Learning Notes never reads or proxies vendor CLI OAuth tokens.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    Picker("API Provider", selection: $selectedAPIProvider) {
                        Text("Anthropic").tag(DirectAPIProvider.anthropic)
                        Text("OpenAI").tag(DirectAPIProvider.openAI)
                        Text("Google Gemini").tag(DirectAPIProvider.gemini)
                    }
                    .labelsHidden()
                    .frame(width: 140)

                    SecureField("Paste your \(selectedAPIProvider.rawValue.capitalized) API key...", text: $apiKeyDraft)
                        .textFieldStyle(.roundedBorder)

                    Button("Save Key") {
                        let key = apiKeyDraft
                        Task {
                            if await appState.saveDirectAPIKey(provider: selectedAPIProvider, apiKey: key) {
                                apiKeyDraft = ""
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button("Remove") {
                        Task { await appState.deleteDirectAPIKey(provider: selectedAPIProvider) }
                    }
                    .buttonStyle(.bordered)
                    .tint(OLNTheme.fragileCoral)
                }
            }
        }
    }

    // MARK: - 3. Vault, Two-DB Durability & Memory Lifecycle

    private var vaultAndStorageSection: some View {
        SurfaceCard(padding: 16) {
            VStack(alignment: .leading, spacing: 14) {
                Label("Vault, Two-Database Durability & 4-State RAM Lifecycle", systemImage: "externaldrive.fill.badge.checkmark")
                    .font(.system(size: 14, weight: .bold))

                // Vault Location
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("VAULT DIRECTORY")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.tertiary)
                        Text(appState.vaultURL.path)
                            .font(.system(size: 12, design: .monospaced))
                            .textSelection(.enabled)
                    }
                    Spacer()
                    Button {
                        NSWorkspace.shared.open(appState.vaultURL)
                    } label: {
                        Label("Reveal in Finder", systemImage: "folder")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(OLNTheme.editorBackground))

                // Two-DB Contract Explanation
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        PillBadge(text: "Canonical Durable", tint: OLNTheme.masteredEmerald)
                        Text("state/knowledge.sqlite + notes/*.md")
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        Text("Never wiped. Owns FSRS-6 logs, study items, W3C source anchors, curated graph edges, and append-only JSONL backups.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(OLNTheme.masteredEmerald.opacity(0.07)))

                    VStack(alignment: .leading, spacing: 4) {
                        PillBadge(text: "Truly Disposable", tint: OLNTheme.pinnedTierBlue)
                        Text(".cache/search-index.sqlite")
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        Text("Derived FTS5 BM25 + ARM64 vDSP SIMD vectors & notebook centroids. Safe to wipe and rebuild deterministically anytime.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(OLNTheme.pinnedTierBlue.opacity(0.07)))
                }

                // Action Row: Rebuild Search Index + Export JSONL Backup + Enter Deep Idle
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
                            Label("Export JSONL Backup", systemImage: "square.and.arrow.up")
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(isExportingBackup)

                    Spacer()

                    Button {
                        dismiss()
                        Task { await appState.enterDeepIdleMode(hideWindows: true) }
                    } label: {
                        Label("Enter Deep Idle (≤ 80 MB)", systemImage: "moon.zzz.fill")
                    }
                    .buttonStyle(.bordered)
                    .tint(OLNTheme.staleIndigo)
                }

                // Live Diagnostic Results
                if let rebuild = appState.lastRebuildReport {
                    Text("Last Search Index Rebuild: \(rebuild.indexedChunkCount) chunks (\(rebuild.indexedSourceCount) sources, \(rebuild.indexedNoteCount) notes, \(rebuild.updatedConceptEmbeddings) concepts) in \(rebuild.durationMs) ms.")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(OLNTheme.masteredEmerald)
                }
                if let backup = appState.lastBackupResult {
                    Text("Last JSONL Backup: +\(backup.appendedReviewEventCount) review event(s), +\(backup.appendedStudyItemCount) study item(s) -> \(backup.reviewEventsURL.deletingLastPathComponent().lastPathComponent)/")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(OLNTheme.pinnedTierBlue)
                }
                if let idle = appState.lastDeepIdleReport {
                    Text("Last Deep Idle: reaped \(idle.reapedWarmWorkersBefore) worker(s), active workers \(idle.activeWarmWorkersAfter), embedder unloaded: \(idle.embedderUnloaded), SQLite shrunk: \(idle.databasesShrunk).")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(OLNTheme.staleIndigo)
                }
            }
        }
    }
}
