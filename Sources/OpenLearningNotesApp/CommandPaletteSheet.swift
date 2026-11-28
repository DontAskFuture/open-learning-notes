import CoreEngine
import CoreModels
import SwiftUI

struct CommandPaletteSheet: View {
    @Bindable var appState: AppState
    @Environment(\.dismiss) private var dismiss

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
        VStack(spacing: 0) {
            // Spotlight Search Input Bar
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.accentColor)

                TextField("Search chunks, notes, concepts, or jump to a command...", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16))
                    .focused($queryFocused)
                    .onSubmit {
                        openTopResult()
                    }

                if let latency = searchLatencyMs {
                    PillBadge(
                        text: String(format: "%.1f ms · RRF", latency),
                        systemImage: "bolt.fill",
                        tint: OLNTheme.masteredEmerald
                    )
                }

                Button { dismiss() } label: {
                    KeycapBadge("Esc")
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .background(OLNTheme.cardBackground)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // 1. Hybrid Chunk Search Hits (<15 ms FTS5 + vDSP RRF)
                    if !searchHits.isEmpty {
                        sectionHeader("HYBRID SOURCE & NOTE PASSAGES (\(searchHits.count))")
                        VStack(spacing: 6) {
                            ForEach(searchHits, id: \.chunkID) { hit in
                                Button {
                                    dismiss()
                                    Task { await appState.inspectCitation(chunkID: hit.chunkID, openInSheet: true) }
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 6) {
                                            PillBadge(
                                                text: OLNTheme.shortBadgeTitle(for: hit.trustTier),
                                                tint: OLNTheme.color(for: hit.trustTier)
                                            )
                                            Text(hit.sourceTitle)
                                                .font(.system(size: 12.5, weight: .semibold))
                                                .foregroundStyle(.primary)
                                            Text("§ \(hit.headingPath)")
                                                .font(.system(size: 11, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                            Spacer()
                                            Text(String(format: "RRF %.3f", hit.rrfScore))
                                                .font(.system(size: 10, design: .monospaced))
                                                .foregroundStyle(.tertiary)
                                        }
                                        Text(hit.snippet.isEmpty ? hit.fullChunkText : hit.snippet)
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)
                                    }
                                    .padding(10)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(OLNTheme.cardBackground)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .strokeBorder(OLNTheme.subtleBorder, lineWidth: 0.75)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    // 2. Matching Concepts (Jump to Mastery Graph)
                    if !matchingConcepts.isEmpty {
                        sectionHeader("CONCEPTS")
                        VStack(spacing: 5) {
                            ForEach(matchingConcepts) { concept in
                                Button {
                                    dismiss()
                                    appState.selectedSection = .graph
                                    appState.selectedGraphNodeID = concept.id
                                    appState.selectedGraphNodeKind = .concept
                                } label: {
                                    HStack(spacing: 8) {
                                        Circle()
                                            .fill(OLNTheme.color(for: concept.cachedMasteryState))
                                            .frame(width: 9, height: 9)
                                        Text(concept.canonicalName)
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(.primary)
                                        Spacer()
                                        PillBadge(
                                            text: OLNTheme.label(for: concept.cachedMasteryState),
                                            tint: OLNTheme.color(for: concept.cachedMasteryState)
                                        )
                                        Text("\(concept.activeItemCount) cards")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(OLNTheme.cardBackground)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    // 3. Matching Notes (Open in TextKit 2 Editor)
                    if !matchingNotes.isEmpty {
                        sectionHeader("MARKDOWN NOTES")
                        VStack(spacing: 5) {
                            ForEach(matchingNotes) { note in
                                Button {
                                    dismiss()
                                    appState.selectedSection = .notes
                                    Task { await appState.selectNote(note.id) }
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "doc.text.fill")
                                            .foregroundStyle(OLNTheme.userNotePurple)
                                        Text(note.title)
                                            .font(.system(size: 13, weight: .medium))
                                            .foregroundStyle(.primary)
                                        Spacer()
                                        Text(note.noteType.rawValue.capitalized)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(OLNTheme.cardBackground)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    // 4. Quick Commands
                    sectionHeader("QUICK COMMANDS")
                    VStack(spacing: 5) {
                        commandRow("Ask Grounded Question: \"\(query.isEmpty ? "..." : query)\"", icon: "sparkles.rectangle.stack", shortcut: "⌘1") {
                            let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
                            dismiss()
                            appState.selectedSection = .qa
                            if !q.isEmpty {
                                appState.submitQuestion(q)
                            }
                        }
                        commandRow("Create New Markdown Note", icon: "square.and.pencil", shortcut: "⌘N") {
                            dismiss()
                            Task { await appState.createNewNote() }
                        }
                        commandRow("Ping All Rolling Documentation", icon: "antenna.radiowaves.left.and.right", shortcut: "⇧⌘P") {
                            dismiss()
                            Task { await appState.pingAllSources() }
                        }
                        commandRow("Open Settings & LLM Backends", icon: "gearshape", shortcut: "⌘,") {
                            dismiss()
                            appState.showSettingsSheet = true
                        }
                    }
                }
                .padding(14)
            }
        }
        .frame(width: 660, height: 500)
        .background(OLNTheme.windowBackground)
        .onAppear {
            queryFocused = true
        }
        .onChange(of: query) { _, newValue in
            runHybridSearch(newValue)
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 4)
    }

    private func commandRow(
        _ title: String,
        icon: String,
        shortcut: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary)
                Spacer()
                KeycapBadge(shortcut)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(OLNTheme.cardBackground)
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
