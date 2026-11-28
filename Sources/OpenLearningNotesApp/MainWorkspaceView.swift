import CoreEngine
import CoreModels
import SwiftUI

struct MainWorkspaceView: View {
    @Bindable var appState: AppState
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        ZStack(alignment: .bottom) {
            if appState.isBooting {
                bootingView
            } else if let bootError = appState.bootError {
                bootErrorView(bootError)
            } else {
                workspaceShell
            }

            if let toast = appState.toastMessage {
                ToastBanner(message: toast, style: appState.toastStyle) {
                    appState.dismissToast()
                }
                .padding(.bottom, 18)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.85), value: appState.toastMessage)
        .sheet(isPresented: $appState.showCommandPalette) {
            CommandPaletteSheet(appState: appState)
        }
        .sheet(isPresented: $appState.showSettingsSheet) {
            SettingsView(appState: appState)
        }
        .sheet(isPresented: $appState.showNewNotebookSheet) {
            NewNotebookSheet(appState: appState)
        }
        .sheet(isPresented: $appState.showPinSourceSheet) {
            PinSourceSheet(appState: appState)
        }
        .sheet(item: $appState.presentedCitationSheet) { wrapped in
            SourceInspectorSheet(citation: wrapped.citation, appState: appState)
        }
    }

    // MARK: - Primary NavigationSplitView Shell

    private var workspaceShell: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebarContent
                .navigationSplitViewColumnWidth(min: 252, ideal: 274, max: 320)
        } detail: {
            detailContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(OLNTheme.windowBackground)
        }
        .navigationSplitViewStyle(.balanced)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                HStack(spacing: 8) {
                    Text(appState.selectedSection.title)
                        .font(.headline)
                    if let nb = appState.activeNotebook {
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Text(nb.title)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    appState.showCommandPalette = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11, weight: .semibold))
                        Text("Search Vault...")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        KeycapBadge("⌘K")
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color(nsColor: .controlBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(OLNTheme.subtleBorder, lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
                .help("Instant Hybrid Search & Command Palette (⌘K)")

                Button {
                    Task { await appState.pingAllSources() }
                } label: {
                    if appState.isPingingSources {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Label("Ping Docs", systemImage: "antenna.radiowaves.left.and.right")
                    }
                }
                .help("Run zero-LLM conditional HTTP Ping across rolling docs (⇧⌘P)")
                .disabled(appState.isPingingSources)

                Button {
                    appState.showPinSourceSheet = true
                } label: {
                    Label("Pin Source", systemImage: "pin")
                }
                .help("Pin URL, llms.txt, GitHub /docs, PDF, or Markdown")

                Button {
                    appState.showSettingsSheet = true
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
                .help("Backends, API Keys, Vault & Two-DB Diagnostics (⌘,)")
            }
        }
    }

    // MARK: - Sidebar

    private var sidebarContent: some View {
        VStack(spacing: 0) {
            // Brand + Notebook Picker Header
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "brain.head.profile")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(OLNTheme.pinnedTierBlue)
                    Text("open-learning-notes")
                        .font(.system(size: 13, weight: .bold))
                        .tracking(-0.2)
                    Spacer()
                    PillBadge(text: "Local", tint: OLNTheme.masteredEmerald)
                }

                HStack(spacing: 6) {
                    Menu {
                        ForEach(appState.notebooks) { nb in
                            Button {
                                Task { await appState.selectNotebook(nb.id) }
                            } label: {
                                HStack {
                                    Text(nb.title)
                                    if nb.id == appState.selectedNotebookID {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                        Divider()
                        Button {
                            appState.showNewNotebookSheet = true
                        } label: {
                            Label("New Notebook...", systemImage: "plus")
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "books.vertical.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Text(appState.activeNotebook?.title ?? "Select Notebook")
                                .font(.system(size: 12.5, weight: .semibold))
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer()
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color(nsColor: .controlBackgroundColor))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(OLNTheme.subtleBorder, lineWidth: 0.75)
                        )
                    }
                    .menuStyle(.borderlessButton)

                    Button {
                        appState.showNewNotebookSheet = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 12, weight: .semibold))
                            .frame(width: 26, height: 26)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Color(nsColor: .controlBackgroundColor))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(OLNTheme.subtleBorder, lineWidth: 0.75)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("Create New Notebook")
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 10)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // 7 Workspace Tabs
                    VStack(alignment: .leading, spacing: 2) {
                        Text("WORKSPACE")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 10)
                            .padding(.bottom, 2)

                        ForEach(WorkspaceSection.allCases) { section in
                            sidebarNavRow(section)
                        }
                    }

                    Divider()
                        .padding(.horizontal, 10)

                    // Inline Notebook Source Toggles & Grounding Scope
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("NOTEBOOK SOURCES")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.tertiary)
                            Spacer()
                            Text("\(appState.selectedSourcesCount)/\(appState.sources.count)")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10)

                        if appState.sources.isEmpty {
                            Text("No sources pinned yet.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 10)
                        } else {
                            VStack(spacing: 4) {
                                ForEach(appState.sources) { source in
                                    sidebarSourceToggleRow(source)
                                }
                            }
                            .padding(.horizontal, 6)
                        }

                        // Pinned Docs Only & Include My Notes switches
                        VStack(spacing: 6) {
                            Toggle(isOn: Binding(
                                get: { appState.qaGroundingMode == .pinnedOnly },
                                set: { pinnedOnly in
                                    let nextMode: StrictGroundingMode = pinnedOnly ? .pinnedOnly : .allSources
                                    Task { await appState.updateActiveNotebookSettings(groundingMode: nextMode) }
                                }
                            )) {
                                HStack(spacing: 5) {
                                    Image(systemName: "pin.fill")
                                        .font(.system(size: 10))
                                        .foregroundStyle(OLNTheme.pinnedTierBlue)
                                    Text("Pinned Docs Only")
                                        .font(.system(size: 11.5, weight: .medium))
                                }
                            }
                            .toggleStyle(.switch)
                            .controlSize(.mini)

                            Toggle(isOn: Binding(
                                get: { appState.qaIncludeNotes },
                                set: { include in
                                    Task { await appState.updateActiveNotebookSettings(includeNotes: include) }
                                }
                            )) {
                                HStack(spacing: 5) {
                                    Image(systemName: "note.text")
                                        .font(.system(size: 10))
                                        .foregroundStyle(OLNTheme.userNotePurple)
                                    Text("Include My Notes")
                                        .font(.system(size: 11.5, weight: .medium))
                                }
                            }
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                        }
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.65))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(OLNTheme.subtleBorder.opacity(0.6), lineWidth: 0.75)
                        )
                        .padding(.horizontal, 8)
                    }
                }
                .padding(.vertical, 10)
            }

            Divider()

            // Footer: Settings & Backends + Active Provider Status
            Button {
                appState.showSettingsSheet = true
            } label: {
                HStack(spacing: 8) {
                    Circle()
                        .fill(activeProviderStatusColor)
                        .frame(width: 8, height: 8)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Settings & Backends")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text(OLNTheme.shortLabel(for: appState.providerSelection.providerKind))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func sidebarNavRow(_ section: WorkspaceSection) -> some View {
        let isSelected = appState.selectedSection == section
        let badge = sidebarBadge(for: section)

        return Button {
            appState.selectedSection = section
        } label: {
            HStack(spacing: 9) {
                Image(systemName: section.systemImage)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    .frame(width: 18)

                Text(section.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.85))
                    .lineLimit(1)

                Spacer()

                if let badge {
                    Text(badge.text)
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .foregroundStyle(badge.filled ? Color.white : badge.tint)
                        .background(
                            Capsule(style: .continuous)
                                .fill(badge.filled ? badge.tint : badge.tint.opacity(0.15))
                        )
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6.5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
    }

    private func sidebarBadge(for section: WorkspaceSection) -> (text: String, tint: Color, filled: Bool)? {
        switch section {
        case .qa:
            return appState.isStreamingQA ? ("Live", OLNTheme.modeAShieldGreen, true) : nil
        case .sources:
            return appState.sources.isEmpty ? nil : ("\(appState.sources.count)", OLNTheme.pinnedTierBlue, false)
        case .triage:
            return appState.pendingTriageCount > 0 ? ("\(appState.pendingTriageCount)", OLNTheme.consolidatingAmber, true) : nil
        case .notes:
            return appState.notes.isEmpty ? nil : ("\(appState.notes.count)", OLNTheme.userNotePurple, false)
        case .study:
            if appState.totalDueCards > 0 {
                return ("\(appState.totalDueCards) due", OLNTheme.masteredEmerald, true)
            } else if !appState.stagedCards.isEmpty {
                return ("\(appState.stagedCards.count) staged", OLNTheme.consolidatingAmber, false)
            }
            return nil
        case .graph:
            return appState.concepts.isEmpty ? nil : ("\(appState.concepts.count)", OLNTheme.unexploredSlate, false)
        case .diffs:
            return appState.totalStaleCount > 0 ? ("\(appState.totalStaleCount)", OLNTheme.staleIndigo, true) : nil
        }
    }

    private func sidebarSourceToggleRow(_ source: SourceDTO) -> some View {
        let tierColor = OLNTheme.color(for: source.trustTier)
        return HStack(spacing: 6) {
            Toggle("", isOn: Binding(
                get: { source.isSelectedForQA },
                set: { checked in
                    Task { await appState.toggleSourceSelection(sourceID: source.id, isSelected: checked) }
                }
            ))
            .labelsHidden()
            .toggleStyle(.checkbox)
            .controlSize(.small)

            Button {
                appState.selectedSection = .sources
                Task { await appState.loadSourceReader(sourceID: source.id) }
            } label: {
                HStack(spacing: 5) {
                    Text(source.title)
                        .font(.system(size: 11.5))
                        .foregroundStyle(source.isSelectedForQA ? .primary : .secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    Text(OLNTheme.shortBadgeTitle(for: source.trustTier))
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(tierColor)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1.5)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(tierColor.opacity(0.14))
                        )
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .help("\(source.title) — \(OLNTheme.badgeTitle(for: source.trustTier))")
    }

    private var activeProviderStatusColor: Color {
        if let health = appState.providerHealths.first(where: { $0.provider == appState.providerSelection.providerKind }) {
            return OLNTheme.color(for: health.status)
        }
        return OLNTheme.unexploredSlate
    }

    // MARK: - Detail Section Router

    @ViewBuilder
    private var detailContent: some View {
        switch appState.selectedSection {
        case .qa:
            GroundedQAView(appState: appState)
        case .sources:
            SourcesAndReaderView(appState: appState)
        case .triage:
            ReadingTriageView(appState: appState)
        case .notes:
            NotesWorkspaceView(appState: appState)
        case .study:
            StudyHubView(appState: appState)
        case .graph:
            MasteryGraphView(appState: appState)
        case .diffs:
            UpstreamDiffsView(appState: appState)
        }
    }

    // MARK: - Boot States

    private var bootingView: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
            Text("Opening OpenLearningVault...")
                .font(.headline)
            Text(appState.vaultURL.path)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func bootErrorView(_ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.octagon.fill")
                .font(.system(size: 36))
                .foregroundStyle(OLNTheme.fragileCoral)
            Text("Unable to Open Vault")
                .font(.title2.bold())
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            Button("Retry Opening Vault") {
                Task { await appState.boot(vaultURL: appState.vaultURL) }
            }
            .buttonStyle(.borderedProminent)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - New Notebook Sheet

struct NewNotebookSheet: View {
    @Bindable var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var title: String = ""
    @State private var targetRetention: Double = 0.90
    @State private var dailyNewLimit: Int = 15
    @State private var groundingMode: StrictGroundingMode = .allSources

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("Create Learning Notebook", systemImage: "books.vertical.fill")
                    .font(.title3.bold())
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            Form {
                TextField("Notebook Title", text: $title, prompt: Text("e.g., Rust Async & Tokio Internals"))

                Picker("Default Grounding Mode", selection: $groundingMode) {
                    Text("Pinned Authoritative Docs Only").tag(StrictGroundingMode.pinnedOnly)
                    Text("All Selected Sources (Closed-World)").tag(StrictGroundingMode.allSources)
                    Text("Augmented (Beyond Sources Badged)").tag(StrictGroundingMode.augmented)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("FSRS-6 Target Retention")
                        Spacer()
                        Text(OLNFormatters.percentage(targetRetention))
                            .font(.callout.monospacedDigit().bold())
                    }
                    Slider(value: $targetRetention, in: 0.80...0.95, step: 0.01)
                }

                Stepper("Daily New Card Cap: \(dailyNewLimit)/day", value: $dailyNewLimit, in: 1...50)
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create Notebook") {
                    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    Task {
                        await appState.createNotebook(
                            title: trimmed,
                            targetRetention: targetRetention,
                            dailyNewLimit: dailyNewLimit,
                            groundingMode: groundingMode
                        )
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}
