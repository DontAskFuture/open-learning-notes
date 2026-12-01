import CoreEngine
import CoreModels
import SwiftUI

struct CommandPaletteSheet: View {
    @Bindable var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var query: String = ""
    @State private var searchHits: [HybridSearchHit] = []
    @State private var searchLatencyMs: Double?
    @State private var searchTask: Task<Void, Never>?
    @FocusState private var queryFocused: Bool

    private var matchingNotes: [Note] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return Array(appState.notes.prefix(4)) }
        return appState.notes.filter { $0.title.lowercased().contains(q) }
    }

    private var matchingConcepts: [Concept] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return Array(appState.concepts.prefix(4)) }
        return appState.concepts.filter {
            $0.canonicalName.lowercased().contains(q)
            || $0.slug.lowercased().contains(q)
            || $0.aliases.contains(where: { $0.lowercased().contains(q) })
        }
    }

    var body: some View {
        let theme = ThemePalette.resolve(colorScheme)

        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(theme.inkSecondary)

                TextField("Search sources, notes, concepts, or commands…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .foregroundStyle(theme.inkPrimary)
                    .focused($queryFocused)
                    .onSubmit {
                        openTopResult()
                    }

                if let latency = searchLatencyMs {
                    Text("\(Int(latency.rounded())) ms")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(theme.inkTertiary)
                }

                Button { dismiss() } label: {
                    KeycapBadge("Esc")
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .background(theme.card)

            Divider()
                .overlay(theme.border)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !searchHits.isEmpty {
                        sectionHeader("PASSAGES", theme: theme)
                        VStack(spacing: 6) {
                            ForEach(searchHits, id: \.chunkID) { hit in
                                Button {
                                    dismiss()
                                    Task { await appState.inspectCitation(chunkID: hit.chunkID, openInSheet: true) }
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 6) {
                                            Text(hit.sourceTitle)
                                                .font(.system(size: 12.5, weight: .semibold))
                                                .foregroundStyle(theme.inkPrimary)
                                                .lineLimit(1)
                                            Text("·")
                                                .foregroundStyle(theme.inkTertiary)
                                            Text(hit.headingPath.components(separatedBy: " > ").last ?? hit.headingPath)
                                                .font(.system(size: 11.5))
                                                .foregroundStyle(theme.inkSecondary)
                                                .lineLimit(1)
                                            Spacer()
                                        }
                                        Text(hit.snippet.isEmpty ? hit.fullChunkText : hit.snippet)
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(theme.inkSecondary)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)
                                    }
                                    .padding(10)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(theme.card)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .strokeBorder(theme.border, lineWidth: 0.75)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if !matchingConcepts.isEmpty {
                        sectionHeader("CONCEPTS", theme: theme)
                        VStack(spacing: 4) {
                            ForEach(matchingConcepts) { concept in
                                let mastery = theme.masteryColors(for: concept.cachedMasteryState)
                                Button {
                                    dismiss()
                                    appState.selectedSection = .graph
                                    appState.selectedGraphNodeID = concept.id
                                    appState.selectedGraphNodeKind = .concept
                                } label: {
                                    HStack(spacing: 8) {
                                        Circle()
                                            .fill(mastery.dot)
                                            .frame(width: 7.5, height: 7.5)
                                        Text(concept.canonicalName)
                                            .font(.system(size: 13, weight: .medium))
                                            .foregroundStyle(theme.inkPrimary)
                                        Spacer()
                                        SoftBadge(text: OLNTheme.label(for: concept.cachedMasteryState), ink: mastery.ink, background: mastery.bg)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(theme.card)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if !matchingNotes.isEmpty {
                        sectionHeader("NOTES", theme: theme)
                        VStack(spacing: 4) {
                            ForEach(matchingNotes) { note in
                                Button {
                                    dismiss()
                                    appState.selectedSection = .notes
                                    Task { await appState.selectNote(note.id) }
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "doc.text")
                                            .font(.system(size: 12))
                                            .foregroundStyle(theme.purpleInk)
                                        Text(note.title)
                                            .font(.system(size: 13, weight: .medium))
                                            .foregroundStyle(theme.inkPrimary)
                                        Spacer()
                                        Text(note.noteType.rawValue.capitalized)
                                            .font(.system(size: 11))
                                            .foregroundStyle(theme.inkTertiary)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(theme.card)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    sectionHeader("COMMANDS", theme: theme)
                    VStack(spacing: 4) {
                        commandRow(
                            query.isEmpty ? "New Conversation" : "Ask: \"\(query)\"",
                            icon: "bubble.left.and.text.bubble.right",
                            shortcut: "⌘1",
                            theme: theme
                        ) {
                            let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
                            dismiss()
                            appState.selectedSection = .qa
                            if !q.isEmpty {
                                appState.submitQuestion(q)
                            } else {
                                appState.startNewChat()
                            }
                        }
                        commandRow("New Note", icon: "square.and.pencil", shortcut: "⌘N", theme: theme) {
                            dismiss()
                            Task { await appState.createNewNote() }
                        }
                        commandRow("New Project…", icon: "folder.badge.plus", shortcut: "⇧⌘N", theme: theme) {
                            dismiss()
                            appState.presentedProjectSheet = .create
                        }
                        if appState.isGitBackupRemoteConfigured {
                            commandRow("Sync Vault to Git Now", icon: "arrow.triangle.2.circlepath", shortcut: "Git", theme: theme) {
                                dismiss()
                                Task { await appState.runGitBackupNow() }
                            }
                        }
                        commandRow("Check Sources for Updates", icon: "arrow.clockwise", shortcut: "⇧⌘P", theme: theme) {
                            dismiss()
                            Task { await appState.pingAllSources() }
                        }
                        commandRow("Settings", icon: "gearshape", shortcut: "⌘,", theme: theme) {
                            dismiss()
                            appState.showSettingsSheet = true
                        }
                    }
                }
                .padding(16)
            }
        }
        .frame(width: 620, height: 480)
        .background(theme.canvas)
        .onAppear {
            queryFocused = true
        }
        .onChange(of: query) { _, newValue in
            runHybridSearch(newValue)
        }
    }

    private func sectionHeader(_ title: String, theme: ThemePalette) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(theme.inkTertiary)
            .tracking(0.6)
            .padding(.horizontal, 4)
    }

    private func commandRow(
        _ title: String,
        icon: String,
        shortcut: String,
        theme: ThemePalette,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 12))
                    .foregroundStyle(theme.accent)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(theme.inkPrimary)
                    .lineLimit(1)
                Spacer()
                KeycapBadge(shortcut)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7.5)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(theme.card)
            )
        }
        .buttonStyle(.plain)
    }

    private func runHybridSearch(_ text: String) {
        searchTask?.cancel()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchHits = []
            searchLatencyMs = nil
            return
        }
        searchTask = Task { @MainActor in
            if let response = await appState.performCommandPaletteSearch(query: trimmed) {
                guard !Task.isCancelled else { return }
                searchHits = response.hits
                searchLatencyMs = response.latencyMs
            }
        }
    }

    private func openTopResult() {
        if let topHit = searchHits.first {
            dismiss()
            Task { await appState.inspectCitation(chunkID: topHit.chunkID, openInSheet: true) }
        } else if let topConcept = matchingConcepts.first {
            dismiss()
            appState.selectedSection = .graph
            appState.selectedGraphNodeID = topConcept.id
            appState.selectedGraphNodeKind = .concept
        } else if let topNote = matchingNotes.first {
            dismiss()
            appState.selectedSection = .notes
            Task { await appState.selectNote(topNote.id) }
        }
    }
}
