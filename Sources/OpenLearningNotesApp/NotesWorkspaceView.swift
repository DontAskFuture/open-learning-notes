import AppKit
import CoreEngine
import CoreModels
import StorageEngine
import SwiftUI

struct NotesWorkspaceView: View {
    @Bindable var appState: AppState
    @Environment(\.colorScheme) private var colorScheme

    @State private var noteSearchFilter: String = ""
    @State private var showNewNotePopover: Bool = false
    @State private var newNoteTitle: String = ""
    @State private var newNoteType: NoteType = .concept
    @State private var showWikilinkPopover: Bool = false
    @State private var wikilinkQuery: String = ""
    @State private var hoveredAnchorID: ULID?
    @State private var showRightInspector: Bool = true
    @State private var isHoveringNotesMic: Bool = false

    private var filteredNotes: [Note] {
        let q = noteSearchFilter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return appState.notes }
        return appState.notes.filter { $0.title.lowercased().contains(q) }
    }

    var body: some View {
        let theme = ThemePalette.resolve(colorScheme)

        HSplitView {
            notesListColumn(theme: theme)
                .frame(minWidth: 224, idealWidth: 248, maxWidth: 300)

            noteEditorColumn(theme: theme)
                .frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)

            if showRightInspector {
                backlinksInspectorColumn(theme: theme)
                    .frame(minWidth: 230, idealWidth: 260, maxWidth: 320)
            }
        }
        .background(theme.canvas)
    }

    // MARK: - Left Notes List

    private func notesListColumn(theme: ThemePalette) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Notes")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(theme.inkPrimary)
                Spacer()
                Button {
                    newNoteTitle = ""
                    showNewNotePopover = true
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(theme.inkSecondary)
                        .frame(width: 24, height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(theme.card)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(theme.border, lineWidth: 0.75)
                        )
                }
                .buttonStyle(.plain)
                .help("New Note (⌘N)")
                .popover(isPresented: $showNewNotePopover, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("New Note")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(theme.inkPrimary)
                        TextField("Title", text: $newNoteTitle, prompt: Text("e.g., Cooperative Cancellation"))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 260)
                        Picker("Type", selection: $newNoteType) {
                            Text("Concept").tag(NoteType.concept)
                            Text("Literature").tag(NoteType.literature)
                            Text("Synthesis").tag(NoteType.synthesis)
                            Text("Feynman").tag(NoteType.feynman)
                        }
                        .controlSize(.small)
                        HStack {
                            Spacer()
                            Button("Cancel") { showNewNotePopover = false }
                            Button("Create") {
                                let title = newNoteTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                                showNewNotePopover = false
                                Task {
                                    await appState.createNewNote(
                                        title: title.isEmpty ? "Untitled Note" : title,
                                        noteType: newNoteType
                                    )
                                }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                    .padding(14)
                    .background(theme.card)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(theme.inkTertiary)
                    .font(.system(size: 11))
                TextField("Filter notes…", text: $noteSearchFilter)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(theme.inkPrimary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(theme.inputSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(theme.border, lineWidth: 0.75)
            )
            .padding(.horizontal, 10)
            .padding(.bottom, 10)

            Divider()
                .overlay(theme.border)

            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(filteredNotes) { note in
                        noteListRow(note, theme: theme)
                    }
                }
                .padding(8)
            }
        }
        .background(theme.rail)
    }

    private func noteListRow(_ note: Note, theme: ThemePalette) -> some View {
        let isSelected = appState.selectedNoteID == note.id

        return Button {
            Task { await appState.selectNote(note.id) }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(note.title)
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(theme.inkPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 4)
                    if note.stalenessStatus.requiresReview {
                        Circle()
                            .fill(OLNTheme.staleIndigo)
                            .frame(width: 6.5, height: 6.5)
                            .help("Contains a citation whose source changed upstream")
                    }
                }

                HStack(spacing: 6) {
                    Text(note.noteType.rawValue.capitalized)
                        .font(.system(size: 10.5))
                        .foregroundStyle(theme.inkTertiary)
                    Text("·")
                        .foregroundStyle(theme.inkTertiary)
                    Text(OLNFormatters.relativeDate(note.updatedAt))
                        .font(.system(size: 10.5))
                        .foregroundStyle(theme.inkTertiary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? theme.card : Color.clear)
                    .shadow(color: isSelected ? theme.cardShadow : Color.clear, radius: 3, y: 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isSelected ? theme.borderStrong : Color.clear, lineWidth: 0.75)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Center Calm TextKit 2 Editor

    private func noteEditorColumn(theme: ThemePalette) -> some View {
        VStack(spacing: 0) {
            if let doc = appState.activeNoteDocument {
                // Calm Minimal Editor Header
                VStack(alignment: .leading, spacing: 9) {
                    HStack(alignment: .center, spacing: 10) {
                        Text(doc.note.title)
                            .font(.system(size: 16.5, weight: .semibold))
                            .foregroundStyle(theme.inkPrimary)
                            .lineLimit(1)
                            .layoutPriority(1)

                        Spacer(minLength: 8)

                        notesDictationButton(theme: theme)

                        Button {
                            wikilinkQuery = ""
                            showWikilinkPopover = true
                        } label: {
                            Label("[[Link]]", systemImage: "link")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .popover(isPresented: $showWikilinkPopover, arrowEdge: .bottom) {
                            wikilinkInsertPopover(theme: theme)
                        }

                        Button {
                            let url = appState.vaultURL.appendingPathComponent(doc.note.fileRelPath)
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        } label: {
                            Image(systemName: "folder")
                                .font(.system(size: 11.5))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Reveal Markdown file in Finder")

                        Button {
                            withAnimation(.easeOut(duration: 0.16)) {
                                showRightInspector.toggle()
                            }
                        } label: {
                            Image(systemName: "sidebar.right")
                                .font(.system(size: 11.5))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help(showRightInspector ? "Hide Inspector" : "Show Inspector")
                    }

                    // Clean Metadata Line (Type · Path · Saved)
                    HStack(spacing: 8) {
                        SoftBadge(
                            text: doc.note.noteType.rawValue.capitalized,
                            ink: theme.purpleInk,
                            background: theme.purpleBg
                        )

                        if doc.note.stalenessStatus.requiresReview {
                            Button {
                                appState.openSourcesTab(.updates)
                            } label: {
                                SoftBadge(
                                    text: "Source updated",
                                    systemImage: "arrow.triangle.2.circlepath",
                                    ink: theme.indigoInk,
                                    background: theme.indigoBg
                                )
                            }
                            .buttonStyle(.plain)
                        }

                        Text(doc.note.fileRelPath)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(theme.inkTertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Text("·")
                            .foregroundStyle(theme.inkTertiary)

                        Text(appState.noteSaveStatus)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(theme.emeraldInk)
                            .fixedSize()

                        Spacer(minLength: 0)
                    }

                    // Subtle Compact Citation Chips (no noisy uppercase banner!)
                    if !doc.anchors.isEmpty {
                        citationStrip(doc: doc, theme: theme)
                    }

                    if let deniedKind = appState.speechDictation.permissionDeniedKind {
                        DictationPermissionHintBar(
                            kind: deniedKind,
                            theme: theme,
                            onOpenSettings: {
                                appState.speechDictation.openPrivacySettings(for: deniedKind)
                            },
                            onDismiss: {
                                appState.speechDictation.dismissPermissionNotice()
                            }
                        )
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(theme.editorSurface)

                Divider()
                    .overlay(theme.border)

                // Adaptive Light/Dark TextKit 2 NSTextView
                TextKit2MarkdownEditor(
                    text: $appState.activeNoteBodyDraft,
                    pendingInsertion: $appState.pendingEditorInsertion,
                    colorScheme: colorScheme,
                    onTextEdited: { newBody in
                        appState.updateActiveNoteBody(newBody)
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 28))
                        .foregroundStyle(theme.inkTertiary)
                    Text("Select or create a note")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(theme.inkSecondary)
                    Button("New Note") {
                        Task { await appState.createNewNote() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme.editorSurface)
            }
        }
    }

    // MARK: - Compact Notes Voice Dictation Control

    @ViewBuilder
    private func notesDictationButton(theme: ThemePalette) -> some View {
        let phase = appState.speechDictation.phase(for: .notesEditor)

        switch phase {
        case .idle:
            Button {
                appState.toggleNotesDictation()
            } label: {
                Image(systemName: "mic")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(isHoveringNotesMic ? theme.inkPrimary : theme.inkSecondary)
                    .frame(width: 24, height: 24)
                    .background(
                        Circle()
                            .fill(isHoveringNotesMic ? theme.hoverRow : theme.cardMuted.opacity(0.75))
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(theme.border, lineWidth: 0.7)
                    )
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                isHoveringNotesMic = hovering
            }
            .help("Voice dictation (⇧⌘D) — local Whisper + agent polish")

        case .recording:
            HStack(spacing: 4) {
                Button {
                    appState.toggleNotesDictation()
                } label: {
                    HStack(spacing: 5) {
                        DictationWaveformBars(
                            level: appState.speechDictation.audioLevel,
                            tint: theme.coralInk,
                            maxHeight: 10,
                            barWidth: 2.0
                        )
                        Text("Stop")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(theme.coralInk)
                            .lineLimit(1)
                        DictationPulsingStopDot(size: 15)
                    }
                    .padding(.leading, 8)
                    .padding(.trailing, 3.5)
                    .frame(height: 24)
                    .background(
                        Capsule(style: .continuous)
                            .fill(theme.coralBg)
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(OLNTheme.fragileCoral.opacity(0.45), lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
                .help("Stop and transcribe (⇧⌘D)")

                Button {
                    appState.speechDictation.cancel()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(theme.inkSecondary)
                        .frame(width: 20, height: 20)
                        .background(
                            Circle()
                                .fill(theme.cardMuted)
                        )
                        .overlay(
                            Circle()
                                .strokeBorder(theme.border, lineWidth: 0.7)
                        )
                }
                .buttonStyle(.plain)
                .help("Cancel recording")
            }

        case .transcribing, .polishing:
            let isPolishing = (phase == .polishing)
            HStack(spacing: 5) {
                ProgressView()
                    .controlSize(.mini)
                Text(isPolishing ? "Polishing…" : "Transcribing…")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isPolishing ? theme.accent : theme.inkSecondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(
                Capsule(style: .continuous)
                    .fill(isPolishing ? theme.accentSoft : theme.cardMuted)
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(
                        isPolishing ? theme.accent.opacity(0.32) : theme.border,
                        lineWidth: 0.75
                    )
            )
            .help(isPolishing ? "Polishing grammar & project terminology…" : "Transcribing recorded audio…")
        }
    }

    // MARK: - Subtle Citation Strip

    private func citationStrip(doc: NoteDocument, theme: ThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(doc.anchors) { anchor in
                        let isStale = anchor.anchorStatus.requiresReview
                        let leaf = anchor.headingPath.components(separatedBy: " > ").last ?? anchor.headingPath
                        let ink = isStale ? theme.indigoInk : theme.blueInk
                        let bg = isStale ? theme.indigoBg : theme.blueBg

                        Button {
                            Task { await appState.inspectAnchor(anchorID: anchor.id, openInSheet: true) }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: isStale ? "exclamationmark.circle.fill" : "bookmark")
                                    .font(.system(size: 9.5))
                                Text(leaf)
                                    .font(.system(size: 11, weight: .medium))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 8.5)
                            .padding(.vertical, 4)
                            .foregroundStyle(ink)
                            .background(Capsule(style: .continuous).fill(bg))
                        }
                        .buttonStyle(.plain)
                        .onHover { hovering in
                            hoveredAnchorID = hovering ? anchor.id : (hoveredAnchorID == anchor.id ? nil : hoveredAnchorID)
                        }
                        .help("“\(anchor.quoteExact)”")
                    }
                }
            }

            if let hoveredID = hoveredAnchorID,
               let hoveredAnchor = doc.anchors.first(where: { $0.id == hoveredID }) {
                Text("“\(hoveredAnchor.quoteExact)”")
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.inkSecondary)
                    .lineLimit(2)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(theme.cardMuted)
                    )
            }
        }
    }

    // MARK: - [[Link]] Insert Popover

    private func wikilinkInsertPopover(theme: ThemePalette) -> some View {
        let q = wikilinkQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let matchingConcepts = appState.concepts.filter {
            q.isEmpty || $0.canonicalName.lowercased().contains(q) || $0.slug.lowercased().contains(q)
        }
        let matchingNotes = appState.notes.filter {
            $0.id != appState.selectedNoteID && (q.isEmpty || $0.title.lowercased().contains(q))
        }

        return VStack(alignment: .leading, spacing: 10) {
            Text("Insert Link")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(theme.inkPrimary)

            TextField("Filter concepts & notes…", text: $wikilinkQuery)
                .textFieldStyle(.roundedBorder)

            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if !matchingConcepts.isEmpty {
                        Text("CONCEPTS")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(theme.inkTertiary)
                        ForEach(matchingConcepts) { concept in
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(OLNTheme.color(for: concept.cachedMasteryState))
                                    .frame(width: 7, height: 7)
                                Text(concept.canonicalName)
                                    .font(.system(size: 12))
                                    .foregroundStyle(theme.inkPrimary)
                                    .lineLimit(1)
                                Spacer()
                                Button("Link") {
                                    appState.insertTextIntoActiveNote("[[\(concept.canonicalName)]]")
                                    showWikilinkPopover = false
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)

                                Button("Prereq") {
                                    appState.insertTextIntoActiveNote("prereq:: [[\(concept.canonicalName)]]\n")
                                    showWikilinkPopover = false
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                        }
                    }

                    if !matchingNotes.isEmpty {
                        Text("NOTES")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(theme.inkTertiary)
                            .padding(.top, 4)
                        ForEach(matchingNotes) { note in
                            HStack(spacing: 6) {
                                Image(systemName: "doc.text")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(theme.inkSecondary)
                                Text(note.title)
                                    .font(.system(size: 12))
                                    .foregroundStyle(theme.inkPrimary)
                                    .lineLimit(1)
                                Spacer()
                                Button("Insert") {
                                    appState.insertTextIntoActiveNote("[[\(note.title)]]")
                                    showWikilinkPopover = false
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                        }
                    }
                }
            }
            .frame(height: 210)
        }
        .padding(14)
        .frame(width: 330)
        .background(theme.card)
    }

    // MARK: - Collapsible Right Backlinks & Concepts Inspector

    private func backlinksInspectorColumn(theme: ThemePalette) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Backlinks
                VStack(alignment: .leading, spacing: 8) {
                    Text("BACKLINKS (\(appState.activeNoteBacklinks.count))")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(theme.inkTertiary)
                        .tracking(0.6)

                    if appState.activeNoteBacklinks.isEmpty {
                        Text("No notes link here yet.")
                            .font(.system(size: 12))
                            .foregroundStyle(theme.inkTertiary)
                    } else {
                        ForEach(appState.activeNoteBacklinks) { backlink in
                            Button {
                                Task { await appState.selectNote(backlink.sourceNote.id) }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(backlink.sourceNote.title)
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(theme.inkPrimary)
                                        .lineLimit(1)
                                    if let snippet = backlink.contextSnippet {
                                        Text(snippet)
                                            .font(.system(size: 11))
                                            .foregroundStyle(theme.inkSecondary)
                                            .lineLimit(3)
                                    }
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

                if let doc = appState.activeNoteDocument {
                    Divider()
                        .overlay(theme.border)

                    // Outgoing Links
                    VStack(alignment: .leading, spacing: 8) {
                        Text("OUTGOING LINKS (\(doc.wikilinks.count))")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(theme.inkTertiary)
                            .tracking(0.6)

                        if doc.wikilinks.isEmpty {
                            Text("Use [[Concept]] or prereq:: [[Topic]] to connect notes.")
                                .font(.system(size: 11.5))
                                .foregroundStyle(theme.inkTertiary)
                        } else {
                            ForEach(Array(doc.wikilinks.enumerated()), id: \.offset) { _, link in
                                HStack(spacing: 6) {
                                    SoftBadge(text: OLNTheme.label(for: link.edgeType), ink: theme.blueInk, background: theme.blueBg)
                                    Text(link.target)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(theme.inkPrimary)
                                        .lineLimit(1)
                                    Spacer()
                                }
                            }
                        }
                    }

                    Divider()
                        .overlay(theme.border)

                    // Linked Concepts
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("CONCEPTS")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(theme.inkTertiary)
                                .tracking(0.6)
                            Spacer()
                            Button("Focus Graph") {
                                Task {
                                    await appState.focusEgoGraph(on: GraphNodeRef(kind: .note, id: doc.note.id))
                                }
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(theme.accent)
                        }

                        let linkedConcepts = appState.concepts.filter { doc.note.conceptIDs.contains($0.id) }
                        if linkedConcepts.isEmpty {
                            Text("No linked concepts yet.")
                                .font(.system(size: 11.5))
                                .foregroundStyle(theme.inkTertiary)
                        } else {
                            ForEach(linkedConcepts) { concept in
                                HStack(spacing: 8) {
                                    Circle()
                                        .fill(OLNTheme.color(for: concept.cachedMasteryState))
                                        .frame(width: 7.5, height: 7.5)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(concept.canonicalName)
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundStyle(theme.inkPrimary)
                                            .lineLimit(1)
                                        Text("\(OLNTheme.label(for: concept.cachedMasteryState)) · \(concept.activeItemCount) card\(concept.activeItemCount == 1 ? "" : "s")")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(theme.inkTertiary)
                                    }
                                    Spacer()
                                }
                                .padding(9)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(theme.card)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(theme.border, lineWidth: 0.75)
                                )
                            }
                        }
                    }
                }
            }
            .padding(14)
        }
        .background(theme.rail)
    }
}
