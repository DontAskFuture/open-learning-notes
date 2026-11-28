import CoreEngine
import CoreModels
import SwiftUI

struct MainWorkspaceView: View {
    @Bindable var appState: AppState
    @Environment(\.colorScheme) private var colorScheme
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var hoveredProjectID: ULID?
    @State private var hoveredNotebookID: ULID?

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
        .sheet(isPresented: $appState.showNewNotebookSheet) {
            NewNotebookSheet(
                appState: appState,
                initialProjectID: appState.newNotebookPreferredProjectID ?? appState.activeNotebook?.projectID
            )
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
                .navigationSplitViewColumnWidth(min: 236, ideal: 250, max: 290)
        } detail: {
            detailContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme.canvas)
        }
        .navigationSplitViewStyle(.balanced)
        .navigationTitle(appState.activeNotebook?.title ?? "Open Learning Notes")
        .navigationSubtitle(appState.activeProject?.name ?? "")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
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
                .help("Search vault (⌘K)")
            }
        }
    }

    // MARK: - Streamlined 250pt Sidebar

    private func sidebarContent(theme: ThemePalette) -> some View {
        VStack(spacing: 0) {
            // Minimal Brand Header (No noisy "Local" pill)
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
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 10)

            Divider()
                .overlay(theme.border)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // 1. Projects & Nested Notebooks
                    projectsSection(theme: theme)

                    // 2. Five Concise Workspaces
                    workspacesSection(theme: theme)

                    // 3. Compact Active Sources Toggle Strip
                    sourcesToggleSection(theme: theme)
                }
                .padding(.vertical, 12)
            }

            Divider()
                .overlay(theme.border)

            // Calm Footer: 3-Icon Theme Switcher + Settings
            sidebarFooter(theme: theme)
        }
        .background(theme.sidebar)
    }

    // MARK: - Projects & Nested Notebooks Section

    private func projectsSection(theme: ThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("PROJECTS")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(theme.inkTertiary)
                    .tracking(0.6)
                Spacer()
                Menu {
                    Button {
                        appState.presentedProjectSheet = .create
                    } label: {
                        Label("New Project…", systemImage: "folder.badge.plus")
                    }
                    Button {
                        appState.newNotebookPreferredProjectID = appState.activeNotebook?.projectID
                        appState.showNewNotebookSheet = true
                    } label: {
                        Label("New Notebook…", systemImage: "book.closed")
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.inkSecondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("New Project or Notebook")
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 2)

            ForEach(appState.projects) { project in
                projectGroup(project, theme: theme)
            }

            // Show unassigned notebooks cleanly only if any exist
            if !appState.unassignedNotebooks.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("UNASSIGNED")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(theme.inkTertiary)
                        .tracking(0.5)
                        .padding(.horizontal, 14)
                        .padding(.top, 6)

                    ForEach(appState.unassignedNotebooks) { notebook in
                        notebookRow(notebook, indented: false, theme: theme)
                    }
                }
            }
        }
    }

    private func projectGroup(_ project: Project, theme: ThemePalette) -> some View {
        let isExpanded = appState.expandedProjectIDs.contains(project.id)
        let nestedNotebooks = appState.notebooks(inProject: project.id)
        let projectTint = Color(hexString: project.accentColorHex, fallback: theme.accent)
        let isHovered = hoveredProjectID == project.id

        return VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        appState.toggleProjectExpanded(project.id)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(theme.inkTertiary)
                            .frame(width: 10)

                        Image(systemName: project.iconName)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(projectTint)
                            .frame(width: 16)

                        Text(project.name)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(theme.inkPrimary)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if isHovered {
                    Button {
                        appState.newNotebookPreferredProjectID = project.id
                        appState.showNewNotebookSheet = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(theme.inkSecondary)
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain)
                    .help("New Notebook in \(project.name)")
                } else if !nestedNotebooks.isEmpty {
                    Text("\(nestedNotebooks.count)")
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(theme.inkTertiary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5.5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isHovered ? theme.hoverRow : Color.clear)
            )
            .padding(.horizontal, 6)
            .onHover { hovering in
                hoveredProjectID = hovering ? project.id : (hoveredProjectID == project.id ? nil : hoveredProjectID)
            }
            .contextMenu {
                Button {
                    appState.newNotebookPreferredProjectID = project.id
                    appState.showNewNotebookSheet = true
                } label: {
                    Label("New Notebook…", systemImage: "plus")
                }

                Divider()

                Button {
                    appState.activeRenameTarget = .project(project)
                } label: {
                    Label("Rename Project…", systemImage: "pencil")
                }

                Button {
                    appState.presentedProjectSheet = .edit(project)
                } label: {
                    Label("Edit Icon & Color…", systemImage: "paintbrush")
                }

                Divider()

                Button {
                    Task { await appState.archiveProject(project) }
                } label: {
                    Label("Archive Project", systemImage: "archivebox")
                }

                Button(role: .destructive) {
                    Task { await appState.deleteProject(project) }
                } label: {
                    Label("Delete Project", systemImage: "trash")
                }
            }

            if isExpanded {
                ForEach(nestedNotebooks) { notebook in
                    notebookRow(notebook, indented: true, theme: theme)
                }
            }
        }
    }

    private func notebookRow(_ notebook: NotebookDTO, indented: Bool, theme: ThemePalette) -> some View {
        let isSelected = appState.selectedNotebookID == notebook.id
        let isHovered = hoveredNotebookID == notebook.id

        return Button {
            Task { await appState.selectNotebook(notebook.id) }
        } label: {
            HStack(spacing: 7) {
                Circle()
                    .fill(isSelected ? theme.accent : theme.inkTertiary.opacity(0.45))
                    .frame(width: 5, height: 5)

                Text(notebook.title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? theme.inkPrimary : theme.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                if notebook.dueCardCount > 0 {
                    Text("\(notebook.dueCardCount)")
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(isSelected ? theme.accent : theme.inkTertiary)
                }
            }
            .padding(.leading, indented ? 26 : 12)
            .padding(.trailing, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? theme.selectedRow : (isHovered ? theme.hoverRow : Color.clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .onHover { hovering in
            hoveredNotebookID = hovering ? notebook.id : (hoveredNotebookID == notebook.id ? nil : hoveredNotebookID)
        }
        .contextMenu {
            if let entity = appState.notebookEntities.first(where: { $0.id == notebook.id }) {
                Button {
                    appState.activeRenameTarget = .notebook(entity)
                } label: {
                    Label("Rename Notebook…", systemImage: "pencil")
                }
            }

            Menu("Move to Project") {
                ForEach(appState.projects) { project in
                    Button {
                        Task { await appState.moveNotebook(notebook.id, toProjectID: project.id) }
                    } label: {
                        HStack {
                            Text(project.name)
                            if notebook.projectID == project.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
                if notebook.projectID != nil {
                    Divider()
                    Button("Remove from Project") {
                        Task { await appState.moveNotebook(notebook.id, toProjectID: nil) }
                    }
                }
            }

            if appState.notebookEntities.count > 1 {
                Divider()
                Button(role: .destructive) {
                    Task { await appState.deleteNotebook(notebook.id) }
                } label: {
                    Label("Delete Notebook", systemImage: "trash")
                }
            }
        }
    }

    // MARK: - 5 Concise Workspaces

    private func workspacesSection(theme: ThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("WORKSPACE")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(theme.inkTertiary)
                .tracking(0.6)
                .padding(.horizontal, 14)
                .padding(.bottom, 2)

            ForEach(WorkspaceSection.allCases) { section in
                sidebarNavRow(section, theme: theme)
            }
        }
    }

    private func sidebarNavRow(_ section: WorkspaceSection, theme: ThemePalette) -> some View {
        let isSelected = appState.selectedSection == section
        let badge = sidebarBadge(for: section, theme: theme)

        return Button {
            appState.selectedSection = section
        } label: {
            HStack(spacing: 9) {
                Image(systemName: section.systemImage)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? theme.accent : theme.inkSecondary)
                    .frame(width: 17)

                Text(section.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? theme.inkPrimary : theme.inkPrimary.opacity(0.82))
                    .lineLimit(1)

                Spacer()

                if let badge {
                    Text(badge.text)
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 1.5)
                        .foregroundStyle(badge.ink)
                        .background(
                            Capsule(style: .continuous)
                                .fill(badge.bg)
                        )
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6.5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? theme.selectedRow : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
    }

    private func sidebarBadge(for section: WorkspaceSection, theme: ThemePalette) -> (text: String, ink: Color, bg: Color)? {
        switch section {
        case .qa:
            return appState.isStreamingQA ? ("Live", theme.emeraldInk, theme.emeraldBg) : nil
        case .sources:
            let attention = appState.totalSourcesAttentionCount
            if attention > 0 {
                return ("\(attention)", theme.indigoInk, theme.indigoBg)
            }
            return nil
        case .notes:
            return nil
        case .study:
            if appState.totalDueCards > 0 {
                return ("\(appState.totalDueCards)", theme.emeraldInk, theme.emeraldBg)
            }
            return nil
        case .graph:
            return nil
        }
    }

    // MARK: - Compact Sources Toggle Strip

    private func sourcesToggleSection(theme: ThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("SOURCES")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(theme.inkTertiary)
                    .tracking(0.6)
                Spacer()
                Text("\(appState.selectedSourcesCount)/\(appState.sources.count)")
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .foregroundStyle(theme.inkTertiary)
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

    // MARK: - Calm Footer (3-Icon Theme Switcher + Settings)

    private func sidebarFooter(theme: ThemePalette) -> some View {
        HStack(spacing: 8) {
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
                            .frame(width: 26, height: 22)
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

            Spacer()

            // Settings button with subtle provider status dot
            Button {
                appState.showSettingsSheet = true
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(activeProviderStatusColor)
                        .frame(width: 6.5, height: 6.5)
                    Text("Settings")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(theme.inkSecondary)
                    Image(systemName: "gearshape")
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.inkSecondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(theme.cardMuted.opacity(0.6))
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Settings & Providers (⌘,)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var activeProviderStatusColor: Color {
        if let health = appState.providerHealths.first(where: { $0.provider == appState.providerSelection.providerKind }) {
            return OLNTheme.color(for: health.status)
        }
        return OLNTheme.unexploredSlate
    }

    // MARK: - Detail Section Router (5 Workspaces)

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

// MARK: - Project Create / Edit Sheet

struct ProjectEditorSheet: View {
    @Bindable var appState: AppState
    let mode: ProjectSheetMode
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var name: String = ""
    @State private var summary: String = ""
    @State private var iconName: String = "folder"
    @State private var accentColorHex: String = "#3B82F6"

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
                    Text("Description (optional)")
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
                                name: trimmed,
                                summary: summary,
                                iconName: iconName,
                                accentColorHex: accentColorHex
                            )
                        case .edit(var existing):
                            existing.name = trimmed
                            existing.summary = summary
                            existing.iconName = iconName
                            existing.accentColorHex = accentColorHex
                            await appState.updateProject(existing)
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
        .frame(width: 420)
        .background(theme.card)
        .onAppear {
            if case .edit(let project) = mode {
                name = project.name
                summary = project.summary
                iconName = project.iconName
                accentColorHex = project.accentColorHex
            }
        }
    }
}

// MARK: - New Notebook Sheet

struct NewNotebookSheet: View {
    @Bindable var appState: AppState
    let initialProjectID: ULID?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var title: String = ""
    @State private var selectedProjectID: ULID?
    @State private var targetRetention: Double = 0.90
    @State private var dailyNewLimit: Int = 15
    @State private var groundingMode: StrictGroundingMode = .allSources

    var body: some View {
        let theme = ThemePalette.resolve(colorScheme)

        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("New Notebook")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(theme.inkPrimary)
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
                    Text("Title")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(theme.inkSecondary)
                    TextField("e.g., Rust Async & Tokio Internals", text: $title)
                        .textFieldStyle(.roundedBorder)
                }

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Project")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(theme.inkSecondary)
                        Picker("Project", selection: $selectedProjectID) {
                            Text("No Project").tag(ULID?.none)
                            ForEach(appState.projects) { project in
                                Text(project.name).tag(ULID?.some(project.id))
                            }
                        }
                        .labelsHidden()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: .leading, spacing: 5) {
                        Text("Answer Scope")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(theme.inkSecondary)
                        Picker("Scope", selection: $groundingMode) {
                            Text("Pinned only").tag(StrictGroundingMode.pinnedOnly)
                            Text("All selected").tag(StrictGroundingMode.allSources)
                            Text("Open knowledge").tag(StrictGroundingMode.augmented)
                        }
                        .labelsHidden()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                Divider()
                    .overlay(theme.border)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Target Retention")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(theme.inkSecondary)
                        Spacer()
                        Text(OLNFormatters.percentage(targetRetention))
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(theme.inkPrimary)
                    }
                    Slider(value: $targetRetention, in: 0.80...0.95, step: 0.01)
                }

                Stepper(
                    "Daily new cards: \(dailyNewLimit)",
                    value: $dailyNewLimit,
                    in: 1...50
                )
                .font(.system(size: 12.5))
                .foregroundStyle(theme.inkPrimary)
            }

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
                            projectID: selectedProjectID,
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
        .padding(22)
        .frame(width: 440)
        .background(theme.card)
        .onAppear {
            selectedProjectID = initialProjectID
        }
    }
}

// MARK: - Lightweight Rename Sheet (Projects, Notebooks, Conversations)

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
