import AppKit
import CoreEngine
import CoreModels
import StorageEngine
import SwiftUI

struct NotesWorkspaceView: View {
    @Bindable var appState: AppState
    @State private var noteSearchFilter: String = ""
    @State private var showNewNotePopover: Bool = false
    @State private var newNoteTitle: String = ""
    @State private var newNoteType: NoteType = .concept
    @State private var showWikilinkPopover: Bool = false
    @State private var wikilinkQuery: String = ""
    @State private var hoveredAnchorID: ULID?
    @State private var showRightInspector: Bool = true

    private var filteredNotes: [Note] {
        let q = noteSearchFilter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return appState.notes }
        return appState.notes.filter { $0.title.lowercased().contains(q) }
    }

    var body: some View {
        HSplitView {
            notesListColumn
                .frame(minWidth: 230, idealWidth: 265, maxWidth: 320)

            noteEditorColumn
                .frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)

            if showRightInspector {
                backlinksInspectorColumn
                    .frame(minWidth: 230, idealWidth: 270, maxWidth: 330)
            }
        }
    }

    // MARK: - Left Notes List

    private var notesListColumn: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Notes (\(appState.notes.count))")
                    .font(.system(size: 13.5, weight: .bold))
                Spacer()
                Button {
                    newNoteTitle = ""
                    showNewNotePopover = true
                } label: {
                    Label("New", systemImage: "square.and.pencil")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .popover(isPresented: $showNewNotePopover, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Create Canonical Markdown Note")
                            .font(.headline)
                        TextField("Note Title", text: $newNoteTitle, prompt: Text("e.g., Cooperative Cancellation Notes"))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 280)
                        Picker("Note Type", selection: $newNoteType) {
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
                }
            }
            .padding(12)
            .background(OLNTheme.cardBackground)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .font(.system(size: 11))
                TextField("Filter notes...", text: $noteSearchFilter)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(OLNTheme.editorBackground)

            Divider()

            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(filteredNotes) { note in
                        noteListRow(note)
                    }
                }
                .padding(8)
            }
        }
        .background(OLNTheme.windowBackground)
    }

    private func noteListRow(_ note: Note) -> some View {
        let isSelected = appState.selectedNoteID == note.id
        return Button {
            Task { await appState.selectNote(note.id) }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(note.title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer()
                    if note.stalenessStatus.requiresReview {
                        Circle()
                            .fill(OLNTheme.staleIndigo)
                            .frame(width: 8, height: 8)
                            .help("Contains stale citation anchor awaiting upstream review")
                    }
                }

                HStack(spacing: 6) {
                    PillBadge(text: note.noteType.rawValue.capitalized, tint: OLNTheme.userNotePurple)
                    Spacer()
                    Text(OLNFormatters.relativeDate(note.updatedAt))
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.12) : OLNTheme.cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor.opacity(0.45) : OLNTheme.subtleBorder, lineWidth: isSelected ? 1.2 : 0.75)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Center TextKit 2 Markdown Editor

    private var noteEditorColumn: some View {
        VStack(spacing: 0) {
            if let doc = appState.activeNoteDocument {
                // Editor Header Bar
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(doc.note.title)
                                .font(.system(size: 16, weight: .bold))
                                .lineLimit(1)
                                .layoutPriority(1)
                            HStack(spacing: 6) {
                                PillBadge(text: doc.note.noteType.rawValue.capitalized, tint: OLNTheme.userNotePurple)
                                PillBadge(text: "TextKit 2", systemImage: "bolt.fill", tint: OLNTheme.masteredEmerald)
                                if doc.note.stalenessStatus.requiresReview {
                                    Button {
                                        appState.selectedSection = .diffs
                                    } label: {
                                        PillBadge(
                                            text: "Stale Citation",
                                            systemImage: "exclamationmark.triangle.fill",
                                            tint: OLNTheme.staleIndigo,
                                            filled: true
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                                Text(doc.note.fileRelPath)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text("·")
                                    .foregroundStyle(.tertiary)
                                Text(appState.noteSaveStatus)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(OLNTheme.masteredEmerald)
                                    .fixedSize()
                            }
                        }

                        Spacer()

                        // [[wikilink]] Quick-Insert Popover
                        Button {
                            wikilinkQuery = ""
                            showWikilinkPopover = true
                        } label: {
                            Label("[[Wikilink]]", systemImage: "link.badge.plus")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .popover(isPresented: $showWikilinkPopover, arrowEdge: .bottom) {
                            wikilinkInsertPopover
                        }

                        Button {
                            Task { await appState.saveActiveNoteNow() }
                        } label: {
                            Label("Save", systemImage: "square.and.arrow.down")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button {
                            let url = appState.vaultURL.appendingPathComponent(doc.note.fileRelPath)
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        } label: {
                            Image(systemName: "folder")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Reveal canonical .md file in Finder (Obsidian / VS Code compatible)")

                        Button {
                            showRightInspector.toggle()
                        } label: {
                            Image(systemName: "sidebar.right")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Toggle Backlinks & Graph Panel")
                    }

                    // Interactive Citation Pills Bar (hover = quote preview; click = <100 ms Source Reader jump!)
                    if !doc.anchors.isEmpty {
                        citationPillsBar(doc: doc)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(OLNTheme.cardBackground)

                Divider()

                // Real AppKit TextKit 2 NSTextView
                TextKit2MarkdownEditor(
                    text: $appState.activeNoteBodyDraft,
                    pendingInsertion: $appState.pendingEditorInsertion,
                    onTextEdited: { newBody in
                        appState.updateActiveNoteBody(newBody)
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 32))
                        .foregroundStyle(.tertiary)
                    Text("Select or Create a Markdown Note")
                        .font(.headline)
                    Button("Create Note (⌘N)") {
                        Task { await appState.createNewNote() }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    // MARK: - Interactive Citation Pills Bar

    private func citationPillsBar(doc: NoteDocument) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("VERIFIED W3C CITATION PILLS")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.tertiary)
                Text("(hover for verbatim quote · click to jump to source)")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(doc.anchors) { anchor in
                        let citationKey = doc.citations.first?.citationKey ?? "cite"
                        let isStale = anchor.anchorStatus.requiresReview
                        let tint = isStale ? OLNTheme.staleIndigo : OLNTheme.pinnedTierBlue

                        Button {
                            Task { await appState.inspectAnchor(anchorID: anchor.id, openInSheet: true) }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: isStale ? "exclamationmark.triangle.fill" : "bookmark.fill")
                                    .font(.system(size: 10))
                                Text("§ \(anchor.headingPath.components(separatedBy: " > ").last ?? anchor.headingPath)")
                                    .font(.system(size: 11, weight: .semibold))
                                    .lineLimit(1)
                                Text(isStale ? "Stale" : "Intact")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(tint.opacity(0.18)))
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4.5)
                            .foregroundStyle(tint)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(tint.opacity(0.10))
                            )
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(tint.opacity(0.35), lineWidth: 0.8)
                            )
                        }
                        .buttonStyle(.plain)
                        .onHover { hovering in
                            hoveredAnchorID = hovering ? anchor.id : (hoveredAnchorID == anchor.id ? nil : hoveredAnchorID)
                        }
                        .help("[\(citationKey)] \(anchor.headingPath)\n“\(anchor.quoteExact)”")
                    }
                }
            }

            if let hoveredID = hoveredAnchorID,
               let hoveredAnchor = doc.anchors.first(where: { $0.id == hoveredID }) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "quote.opening")
                        .foregroundStyle(hoveredAnchor.anchorStatus.requiresReview ? OLNTheme.staleIndigo : OLNTheme.pinnedTierBlue)
                        .font(.system(size: 11))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(hoveredAnchor.headingPath)
                            .font(.system(size: 10.5, weight: .bold))
                        Text("“\(hoveredAnchor.quoteExact)”")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                    }
                    Spacer()
                }
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(OLNTheme.editorBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(OLNTheme.subtleBorder, lineWidth: 0.75)
                )
            }
        }
    }

    // MARK: - [[Wikilink]] Quick-Insert Popover

    private var wikilinkInsertPopover: some View {
        let q = wikilinkQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let matchingConcepts = appState.concepts.filter {
            q.isEmpty || $0.canonicalName.lowercased().contains(q) || $0.slug.lowercased().contains(q)
        }
        let matchingNotes = appState.notes.filter {
            $0.id != appState.selectedNoteID && (q.isEmpty || $0.title.lowercased().contains(q))
        }

        return VStack(alignment: .leading, spacing: 10) {
            Text("Insert [[Wikilink]] or Typed Edge")
                .font(.headline)

            TextField("Filter concepts & notes...", text: $wikilinkQuery)
                .textFieldStyle(.roundedBorder)

            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if !matchingConcepts.isEmpty {
                        Text("CONCEPTS")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.tertiary)
                        ForEach(matchingConcepts) { concept in
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(OLNTheme.color(for: concept.cachedMasteryState))
                                    .frame(width: 8, height: 8)
                                Text(concept.canonicalName)
                                    .font(.system(size: 12))
                                    .lineLimit(1)
                                Spacer()
                                Button("[[Link]]") {
                                    appState.insertTextIntoActiveNote("[[\(concept.canonicalName)]]")
                                    showWikilinkPopover = false
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)

                                Button("prereq::") {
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
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.tertiary)
                            .padding(.top, 4)
                        ForEach(matchingNotes) { note in
                            HStack(spacing: 6) {
                                Image(systemName: "doc.text")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                Text(note.title)
                                    .font(.system(size: 12))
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
            .frame(height: 220)
        }
        .padding(14)
        .frame(width: 340)
    }

    // MARK: - Right Live Backlinks & Outgoing Wikilinks Panel

    private var backlinksInspectorColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Live Backlinks Panel
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("Backlinks (\(appState.activeNoteBacklinks.count))", systemImage: "arrow.uturn.backward.circle.fill")
                            .font(.system(size: 12.5, weight: .bold))
                        Spacer()
                    }

                    if appState.activeNoteBacklinks.isEmpty {
                        Text("No incoming [[wikilinks]] reference this note yet.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(appState.activeNoteBacklinks) { backlink in
                            Button {
                                Task { await appState.selectNote(backlink.sourceNote.id) }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 5) {
                                        Image(systemName: "doc.text.fill")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(OLNTheme.userNotePurple)
                                        Text(backlink.sourceNote.title)
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                    }
                                    if let snippet = backlink.contextSnippet {
                                        Text(snippet)
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(3)
                                    }
                                }
                                .padding(9)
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

                Divider()

                // Outgoing Wikilinks extracted from canonical Markdown
                if let doc = appState.activeNoteDocument {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Outgoing Links (\(doc.wikilinks.count))", systemImage: "link")
                            .font(.system(size: 12.5, weight: .bold))

                        if doc.wikilinks.isEmpty {
                            Text("Add [[Concept]] or prereq:: [[Topic]] links to build the pedagogical graph.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(Array(doc.wikilinks.enumerated()), id: \.offset) { _, link in
                                HStack(spacing: 6) {
                                    PillBadge(text: OLNTheme.label(for: link.edgeType), tint: OLNTheme.pinnedTierBlue)
                                    Text(link.target)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .lineLimit(1)
                                    Spacer()
                                }
                            }
                        }
                    }

                    Divider()

                    // Linked Concepts & Quick 2-Hop Ego Jump
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label("Linked Concepts", systemImage: "point.3.connected.trianglepath.dotted")
                                .font(.system(size: 12.5, weight: .bold))
                            Spacer()
                            Button("2-Hop Ego") {
                                Task {
                                    await appState.focusEgoGraph(on: GraphNodeRef(kind: .note, id: doc.note.id))
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }

                        let linkedConcepts = appState.concepts.filter { doc.note.conceptIDs.contains($0.id) }
                        if linkedConcepts.isEmpty {
                            Text("Link concepts via frontmatter or [[wikilinks]].")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(linkedConcepts) { concept in
                                HStack(spacing: 8) {
                                    Circle()
                                        .fill(OLNTheme.color(for: concept.cachedMasteryState))
                                        .frame(width: 9, height: 9)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(concept.canonicalName)
                                            .font(.system(size: 12, weight: .semibold))
                                            .lineLimit(1)
                                        Text("\(OLNTheme.label(for: concept.cachedMasteryState)) · \(concept.activeItemCount) card(s)")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                                .padding(8)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(OLNTheme.cardBackground)
                                )
                            }
                        }
                    }
                }
            }
            .padding(12)
        }
        .background(OLNTheme.windowBackground)
    }
}
