import CoreEngine
import CoreModels
import StorageEngine
import SwiftUI

struct MainWorkspaceView: View {
    @Bindable var appState: AppState
    @Environment(\.colorScheme) private var colorScheme
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var hoveredProjectID: ULID?
    @State private var hoveredViewTab: WorkspaceSection?

    var body: some View {
        let theme = ThemePalette.resolve(colorScheme)

        ZStack(alignment: .bottom) {
            if appState.isBooting {
                bootingView(theme: theme)
            } else if let bootError = appState.bootError {
                bootErrorView(bootError, theme: theme)
            } else {
                workspaceShell(theme: theme)
            }

            if let toast = appState.toastMessage {
                ToastBanner(message: toast, style: appState.toastStyle) {
                    appState.dismissToast()
                }
                .padding(.bottom, 18)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.26, dampingFraction: 0.86), value: appState.toastMessage)
        .sheet(isPresented: $appState.showCommandPalette) {
            CommandPaletteSheet(appState: appState)
                .preferredColorScheme(appState.appearanceMode.preferredColorScheme)
        }
        .sheet(isPresented: $appState.showSettingsSheet) {
            SettingsView(appState: appState)
                .preferredColorScheme(appState.appearanceMode.preferredColorScheme)
        }
        .sheet(isPresented: $appState.showPinSourceSheet) {
            PinSourceSheet(appState: appState)
                .preferredColorScheme(appState.appearanceMode.preferredColorScheme)
        }
        .sheet(item: $appState.presentedProjectSheet) { mode in
            ProjectEditorSheet(appState: appState, mode: mode)
                .preferredColorScheme(appState.appearanceMode.preferredColorScheme)
        }
        .sheet(item: $appState.activeRenameTarget) { target in
            RenameEntitySheet(appState: appState, target: target)
                .preferredColorScheme(appState.appearanceMode.preferredColorScheme)
        }
        .sheet(item: $appState.presentedCitationSheet) { wrapped in
            SourceInspectorSheet(citation: wrapped.citation, appState: appState)
                .preferredColorScheme(appState.appearanceMode.preferredColorScheme)
        }
    }

    // MARK: - Primary NavigationSplitView Shell

    private func workspaceShell(theme: ThemePalette) -> some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebarContent(theme: theme)
                .navigationSplitViewColumnWidth(min: 236, ideal: 248, max: 288)
        } detail: {
            detailContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme.canvas)
                .toolbar {
                    ToolbarItem(placement: .navigation) {
                        activeProjectToolbarIdentity(theme: theme)
                    }

                    ToolbarItem(placement: .principal) {
                        projectViewsSegmentedBar(theme: theme)
                    }

                    ToolbarItem(placement: .primaryAction) {
                        searchToolbarButton(theme: theme)
                    }
                }
        }
        .navigationSplitViewStyle(.balanced)
        .navigationTitle("")
    }

    // MARK: - Top Toolbar (Active Project Identity + Centered 5 Views + Search ⌘K)

    private func activeProjectToolbarIdentity(theme: ThemePalette) -> some View {
        let project = appState.activeNotebookDTO
        let tint = Color(hexString: project?.accentColorHex ?? "#3B82F6", fallback: theme.accent)
        let icon = project?.iconName ?? "folder"
        let title = project?.title ?? "Open Learning Notes"
        let summary = project?.summary ?? ""

        return HStack(spacing: 7) {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(tint.opacity(theme.isDark ? 0.20 : 0.13))
                    .frame(width: 22, height: 22)
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(tint)
            }

            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(theme.inkPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 265, alignment: .leading)
        }
        .fixedSize(horizontal: true, vertical: false)
        .help(summary.isEmpty ? title : "\(title) — \(summary)")
    }

    private func projectViewsSegmentedBar(theme: ThemePalette) -> some View {
        HStack(spacing: 2) {
            ForEach(WorkspaceSection.allCases) { section in
                topViewTabButton(section, theme: theme)
            }
        }
        .padding(2.5)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(theme.cardMuted)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(theme.border, lineWidth: 0.75)
        )
        .fixedSize()
    }

    private func topViewTabButton(_ section: WorkspaceSection, theme: ThemePalette) -> some View {
        let isSelected = appState.selectedSection == section
        let isHovered = hoveredViewTab == section
        let badge = viewTabBadge(for: section, theme: theme)

        return Button {
            withAnimation(.easeOut(duration: 0.14)) {
                appState.selectedSection = section
            }
        } label: {
            HStack(spacing: 5.5) {
                Image(systemName: section.systemImage)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? theme.accent : theme.inkSecondary)

                Text(section.title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? theme.inkPrimary : theme.inkSecondary)
                    .lineLimit(1)

                if section == .qa && appState.isStreamingQA {
                    Circle()
                        .fill(OLNTheme.masteredEmerald)
                        .frame(width: 5.5, height: 5.5)
                } else if let badge {
                    Text(badge.text)
                        .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .foregroundStyle(badge.ink)
                        .background(
                            Capsule(style: .continuous)
                                .fill(badge.bg)
                        )
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4.5)
            .background(
                RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                    .fill(isSelected ? theme.card : (isHovered ? theme.hoverRow : Color.clear))
                    .shadow(color: isSelected ? theme.cardShadow : Color.clear, radius: 2, y: 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                    .strokeBorder(isSelected ? theme.border : Color.clear, lineWidth: 0.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredViewTab = hovering ? section : (hoveredViewTab == section ? nil : hoveredViewTab)
        }
        .help("\(section.title) (⌘\(section.shortcutIndex))")
    }

    private func viewTabBadge(for section: WorkspaceSection, theme: ThemePalette) -> (text: String, ink: Color, bg: Color)? {
        switch section {
        case .sources:
            let attention = appState.totalSourcesAttentionCount
            return attention > 0 ? ("\(attention)", theme.indigoInk, theme.indigoBg) : nil
        case .study:
            return appState.totalDueCards > 0 ? ("\(appState.totalDueCards)", theme.emeraldInk, theme.emeraldBg) : nil
        case .qa, .notes, .graph:
            return nil
        }
    }

    private func searchToolbarButton(theme: ThemePalette) -> some View {
        Button {
            appState.showCommandPalette = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(theme.inkSecondary)
                Text("Search")
                    .font(.system(size: 12))
                    .foregroundStyle(theme.inkSecondary)
                KeycapBadge("⌘K")
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(theme.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(theme.border, lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help("Search vault (⌘K)")
    }

    // MARK: - Streamlined 248pt Sidebar (Scope & Switching Only)

    private func sidebarContent(theme: ThemePalette) -> some View {
        VStack(spacing: 0) {
            // Clean Brand Header + New Project (+)
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(theme.accentSoft)
                        .frame(width: 24, height: 24)
                    Image(systemName: "brain.head.profile")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(theme.accent)
                }

                Text("Open Learning")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(theme.inkPrimary)
                    .tracking(-0.2)

                Spacer()

                Button {
                    appState.presentedProjectSheet = .create
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(theme.inkSecondary)
                        .frame(width: 24, height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(theme.cardMuted.opacity(0.7))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(theme.border, lineWidth: 0.6)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("New Project (⇧⌘N)")
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 10)

            Divider()
                .overlay(theme.border)

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    // 1. Flat Single-Level Projects List
                    projectsSection(theme: theme)

                    // 2. Selected Project's Sources Toggle Strip
                    sourcesToggleSection(theme: theme)
                }
                .padding(.vertical, 12)
            }

            Divider()
                .overlay(theme.border)

            // Calm Footer: Theme Switcher + Git Backup Indicator + Settings
            sidebarFooter(theme: theme)
        }
        .background(theme.sidebar)
    }

    // MARK: - Flat Single-Level Projects Section

    private func projectsSection(theme: ThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("PROJECTS")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(theme.inkTertiary)
                    .tracking(0.6)
                Spacer()
                Text("\(appState.notebooks.count)")
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(theme.inkTertiary)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 2)

            ForEach(appState.notebooks) { project in
                projectRow(project, theme: theme)
            }
        }
    }

    private func projectRow(_ project: NotebookDTO, theme: ThemePalette) -> some View {
        let isSelected = appState.selectedNotebookID == project.id
        let isHovered = hoveredProjectID == project.id
        let projectTint = Color(hexString: project.accentColorHex, fallback: theme.accent)
        let badgeInfo: (count: Int, ink: Color, bg: Color)? = {
            if project.dueCardCount > 0 {
                return (project.dueCardCount, theme.emeraldInk, theme.emeraldBg)
            } else if project.staleSourceCount > 0 {
                return (project.staleSourceCount, theme.indigoInk, theme.indigoBg)
            }
            return nil
        }()

        return Button {
            Task { await appState.selectNotebook(project.id) }
        } label: {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(projectTint.opacity(isSelected ? (theme.isDark ? 0.24 : 0.16) : (theme.isDark ? 0.14 : 0.10)))
                        .frame(width: 22, height: 22)
                    Image(systemName: project.iconName)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(projectTint)
                }

                Text(project.title)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? theme.inkPrimary : theme.inkPrimary.opacity(0.84))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                if let badge = badgeInfo {
                    Text("\(badge.count)")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .foregroundStyle(isSelected ? badge.ink : theme.inkSecondary)
                        .background(
                            Capsule(style: .continuous)
                                .fill(isSelected ? badge.bg : theme.cardMuted)
                        )
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? theme.selectedRow : (isHovered ? theme.hoverRow : Color.clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .help(project.summary.isEmpty ? project.title : project.summary)
        .onHover { hovering in
            hoveredProjectID = hovering ? project.id : (hoveredProjectID == project.id ? nil : hoveredProjectID)
        }
        .contextMenu {
            if let entity = appState.notebookEntities.first(where: { $0.id == project.id }) {
                Button {
                    appState.presentedProjectSheet = .edit(entity)
                } label: {
                    Label("Edit Project…", systemImage: "paintbrush")
                }

                Button {
                    appState.activeRenameTarget = .project(entity)
                } label: {
                    Label("Rename…", systemImage: "pencil")
                }
            }

            if appState.notebookEntities.count > 1 {
                Divider()
                Button(role: .destructive) {
                    Task { await appState.deleteProject(project.id) }
                } label: {
                    Label("Delete Project", systemImage: "trash")
                }
            }
        }
    }

    // MARK: - Selected Project's Sources Strip

    private func sourcesToggleSection(theme: ThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("PROJECT SOURCES")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(theme.inkTertiary)
                    .tracking(0.6)

                Spacer()

                Text("\(appState.selectedSourcesCount)/\(appState.sources.count)")
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .foregroundStyle(theme.inkTertiary)

                Button {
                    appState.showPinSourceSheet = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(theme.inkSecondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Pin source to this project (⌥⌘P)")
            }
            .padding(.horizontal, 14)

            if appState.sources.isEmpty {
                Button {
                    appState.showPinSourceSheet = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus.circle")
                            .font(.system(size: 11.5))
                        Text("Add a source")
                            .font(.system(size: 12))
                    }
                    .foregroundStyle(theme.inkSecondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
            } else {
                VStack(spacing: 2) {
                    ForEach(appState.sources) { source in
                        sidebarSourceToggleRow(source, theme: theme)
                    }
                }
                .padding(.horizontal, 8)
            }
        }
    }

    private func sidebarSourceToggleRow(_ source: SourceDTO, theme: ThemePalette) -> some View {
        HStack(spacing: 7) {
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
                appState.openSourcesTab(.library)
                Task { await appState.loadSourceReader(sourceID: source.id) }
            } label: {
                HStack(spacing: 5) {
                    Text(source.title)
                        .font(.system(size: 11.5))
                        .foregroundStyle(source.isSelectedForQA ? theme.inkPrimary : theme.inkTertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    if source.trustTier == .pinnedAuthoritative {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(theme.inkTertiary)
                            .help("Pinned authoritative source")
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3.5)
    }

    // MARK: - Calm Footer (3-Icon Theme Switcher + Git Backup Dot + Settings)

    private func sidebarFooter(theme: ThemePalette) -> some View {
        HStack(spacing: 6) {
            // Compact 3-icon Theme Switcher (Auto / Light / Dark)
            HStack(spacing: 2) {
                ForEach(AppearanceMode.allCases) { mode in
                    let isActive = appState.appearanceMode == mode
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) {
                            appState.appearanceMode = mode
                        }
                    } label: {
                        Image(systemName: mode.systemImage)
                            .font(.system(size: 11, weight: isActive ? .semibold : .regular))
                            .foregroundStyle(isActive ? theme.inkPrimary : theme.inkTertiary)
                            .frame(width: 24, height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                    .fill(isActive ? theme.card : Color.clear)
                                    .shadow(color: isActive ? theme.cardShadow : Color.clear, radius: 2, y: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("Appearance: \(mode.label)")
                }
            }
            .padding(2.5)
            .background(
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .fill(theme.cardMuted)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .strokeBorder(theme.border, lineWidth: 0.75)
            )

            Spacer(minLength: 4)

            // Subtle Git Backup Indicator Dot (opens Settings -> Backup)
            Button {
                appState.scrollToGitBackupInSettings = true
                appState.showSettingsSheet = true
            } label: {
                HStack(spacing: 4) {
                    Circle()
                        .fill(gitBackupStatusDotColor)
                        .frame(width: 6.5, height: 6.5)
                    if appState.isSyncingGitBackup {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(theme.inkSecondary)
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 5.5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(theme.cardMuted.opacity(0.65))
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(appState.gitBackupMenuBarSummary)

            // Settings button with subtle provider status dot
            Button {
                appState.scrollToGitBackupInSettings = false
                appState.showSettingsSheet = true
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(activeProviderStatusColor)
                        .frame(width: 6.5, height: 6.5)
                    Text("Settings")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(theme.inkSecondary)
                    Image(systemName: "gearshape")
                        .font(.system(size: 11))
                        .foregroundStyle(theme.inkSecondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(theme.cardMuted.opacity(0.65))
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Settings & Providers (⌘,)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
    }

    private var activeProviderStatusColor: Color {
        if let health = appState.providerHealths.first(where: { $0.provider == appState.providerSelection.providerKind }) {
            return OLNTheme.color(for: health.status)
        }
        return OLNTheme.unexploredSlate
    }

    private var gitBackupStatusDotColor: Color {
        if appState.isSyncingGitBackup || appState.gitBackupStatus.state == .syncing {
            return OLNTheme.pinnedTierBlue
        }
        switch appState.gitBackupStatus.state {
        case .succeeded: return OLNTheme.masteredEmerald
        case .idle: return OLNTheme.consolidatingAmber
        case .failed: return OLNTheme.fragileCoral
        case .unconfigured: return OLNTheme.unexploredSlate
        case .syncing: return OLNTheme.pinnedTierBlue
        }
    }

    // MARK: - Detail Section Router (5 Views Inside Active Project)

    @ViewBuilder
    private var detailContent: some View {
        switch appState.selectedSection {
        case .qa:
            GroundedQAView(appState: appState)
        case .sources:
            SourcesWorkspaceView(appState: appState)
        case .notes:
            NotesWorkspaceView(appState: appState)
        case .study:
            StudyHubView(appState: appState)
        case .graph:
            MasteryGraphView(appState: appState)
        }
    }

    // MARK: - Boot States

    private func bootingView(theme: ThemePalette) -> some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.regular)
            Text("Opening vault…")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(theme.inkPrimary)
            Text(appState.vaultURL.path)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(theme.inkTertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.canvas)
    }

    private func bootErrorView(_ message: String, theme: ThemePalette) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.octagon.fill")
                .font(.system(size: 34))
                .foregroundStyle(theme.coralInk)
            Text("Unable to Open Vault")
                .font(.title3.bold())
                .foregroundStyle(theme.inkPrimary)
            Text(message)
                .font(.callout)
                .foregroundStyle(theme.inkSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
            Button("Retry") {
                Task { await appState.boot(vaultURL: appState.vaultURL) }
            }
            .buttonStyle(.borderedProminent)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.canvas)
    }
}

// MARK: - Unified Single-Level Project Create / Edit Sheet

struct ProjectEditorSheet: View {
    @Bindable var appState: AppState
    let mode: ProjectSheetMode
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var name: String = ""
    @State private var summary: String = ""
    @State private var iconName: String = "folder"
    @State private var accentColorHex: String = "#3B82F6"
    @State private var groundingMode: StrictGroundingMode = .allSources

    private var isEditing: Bool {
        if case .edit = mode { return true }
        return false
    }

    var body: some View {
        let theme = ThemePalette.resolve(colorScheme)
        let selectedAccent = Color(hexString: accentColorHex, fallback: theme.accent)

        VStack(alignment: .leading, spacing: 18) {
            HStack {
                HStack(spacing: 9) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(selectedAccent.opacity(0.14))
                            .frame(width: 30, height: 30)
                        Image(systemName: iconName)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(selectedAccent)
                    }
                    Text(isEditing ? "Edit Project" : "New Project")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(theme.inkPrimary)
                }
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.inkSecondary)
                }
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Name")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(theme.inkSecondary)
                    TextField("e.g., Distributed Systems", text: $name)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("Summary (optional)")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(theme.inkSecondary)
                    TextField("Short focus or scope note", text: $summary)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Accent Color")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(theme.inkSecondary)
                    HStack(spacing: 10) {
                        ForEach(OLNTheme.projectAccentSwatches, id: \.self) { hex in
                            let swatch = Color(hexString: hex)
                            let isChosen = accentColorHex.caseInsensitiveCompare(hex) == .orderedSame
                            Button {
                                accentColorHex = hex
                            } label: {
                                Circle()
                                    .fill(swatch)
                                    .frame(width: 22, height: 22)
                                    .overlay(
                                        Circle()
                                            .strokeBorder(theme.inkPrimary, lineWidth: isChosen ? 2 : 0)
                                            .padding(-3)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Icon")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(theme.inkSecondary)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6), spacing: 8) {
                        ForEach(OLNTheme.projectIconChoices, id: \.self) { sym in
                            let isChosen = iconName == sym
                            Button {
                                iconName = sym
                            } label: {
                                Image(systemName: sym)
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(isChosen ? selectedAccent : theme.inkSecondary)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 32)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(isChosen ? selectedAccent.opacity(0.14) : theme.cardMuted)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .strokeBorder(isChosen ? selectedAccent.opacity(0.5) : theme.border, lineWidth: 0.8)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if !isEditing {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Default Grounding Mode")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(theme.inkSecondary)
                        Picker("Default Grounding Mode", selection: $groundingMode) {
                            Text("Pinned only").tag(StrictGroundingMode.pinnedOnly)
                            Text("All selected").tag(StrictGroundingMode.allSources)
                            Text("Open knowledge").tag(StrictGroundingMode.augmented)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .controlSize(.small)
                    }
                }
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isEditing ? "Save Changes" : "Create Project") {
                    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    Task {
                        switch mode {
                        case .create:
                            await appState.createProject(
                                title: trimmed,
                                summary: summary,
                                iconName: iconName,
                                accentColorHex: accentColorHex,
                                groundingMode: groundingMode
                            )
                        case .edit(let existing):
                            await appState.updateProjectAppearance(
                                notebookID: existing.id,
                                title: trimmed,
                                summary: summary,
                                iconName: iconName,
                                accentColorHex: accentColorHex
                            )
                        }
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 430)
        .background(theme.card)
        .onAppear {
            if case .edit(let project) = mode {
                name = project.title
                summary = project.summary
                iconName = project.iconName
                accentColorHex = project.accentColorHex
                groundingMode = project.strictGroundingMode
            }
        }
    }
}

// MARK: - Lightweight Rename Sheet (Projects & Conversations)

struct RenameEntitySheet: View {
    @Bindable var appState: AppState
    let target: RenameTarget
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var draftName: String = ""

    var body: some View {
        let theme = ThemePalette.resolve(colorScheme)

        VStack(alignment: .leading, spacing: 16) {
            Text(target.sheetTitle)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(theme.inkPrimary)

            TextField("Name", text: $draftName)
                .textFieldStyle(.roundedBorder)
                .onSubmit { save() }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .buttonStyle(.borderedProminent)
                    .disabled(draftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 360)
        .background(theme.card)
        .onAppear {
            draftName = target.initialName
        }
    }

    private func save() {
        let trimmed = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        Task {
            await appState.applyRename(target: target, newName: trimmed)
            dismiss()
        }
    }
}
