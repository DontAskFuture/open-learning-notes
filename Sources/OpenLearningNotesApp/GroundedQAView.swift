import CoreEngine
import CoreModels
import LLMBackends
import SwiftUI

struct GroundedQAView: View {
    @Bindable var appState: AppState
    @State private var expandedRails: Set<ULID> = []
    @State private var showTurnCostHint: String = "~1 turn"
    @FocusState private var composerFocused: Bool

    private let starterPrompts: [String] = [
        "Why are Swift actors reentrant across await suspension points?",
        "How does SQLite WAL mode allow concurrent readers without blocking writers?",
        "How does Reciprocal Rank Fusion (k = 60) combine FTS5 BM25 and vector search?",
        "What lifetime guarantees does withTaskGroup enforce under structured concurrency?"
    ]

    var body: some View {
        VStack(spacing: 0) {
            topControlBar
            Divider()

            HSplitView {
                qaMainColumn
                    .frame(minWidth: 500, maxWidth: .infinity, maxHeight: .infinity)

                if let resolved = appState.activeCitationInspector {
                    SourceInspectorPane(citation: resolved, appState: appState) {
                        withAnimation(.easeOut(duration: 0.18)) {
                            appState.activeCitationInspector = nil
                        }
                    }
                    .frame(minWidth: 360, idealWidth: 440, maxWidth: 560)
                }
            }
        }
        .onAppear {
            updateTurnHint()
        }
        .onChange(of: appState.providerSelection.providerKind) { _, _ in
            updateTurnHint()
        }
    }

    // MARK: - Top Control Bar

    private var topControlBar: some View {
        HStack(spacing: 12) {
            // Provider Picker
            Menu {
                ForEach([ProviderKind.claudeCode, .antigravity, .directAPI], id: \.self) { kind in
                    Button {
                        Task { await appState.selectProvider(kind: kind) }
                    } label: {
                        HStack {
                            Text(OLNTheme.label(for: kind))
                            if appState.providerSelection.providerKind == kind {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
                Divider()
                ForEach(ReasoningEffort.allCases, id: \.self) { effort in
                    Button {
                        Task {
                            await appState.selectProvider(
                                kind: appState.providerSelection.providerKind,
                                effort: effort
                            )
                        }
                    } label: {
                        HStack {
                            Text("Effort: \(effort.rawValue.capitalized)")
                            if appState.providerSelection.effort == effort {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "cpu")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Text(OLNTheme.shortLabel(for: appState.providerSelection.providerKind))
                        .font(.system(size: 12, weight: .semibold))
                    Text("· \(appState.providerSelection.effort.rawValue)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(OLNTheme.cardBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(OLNTheme.subtleBorder, lineWidth: 0.75)
                )
            }
            .menuStyle(.borderlessButton)

            // Mode A Zero-Tool Shield Badge
            ModeAShieldBadge()

            Spacer()

            // Grounding Mode Segmented Picker
            HStack(spacing: 6) {
                if appState.qaGroundingMode == .augmented {
                    PillBadge(
                        text: "Beyond Sources",
                        systemImage: "exclamationmark.triangle.fill",
                        tint: OLNTheme.beyondSourcesAmber,
                        filled: true
                    )
                }

                Picker("Grounding", selection: Binding(
                    get: { appState.qaGroundingMode },
                    set: { mode in
                        Task { await appState.updateActiveNotebookSettings(groundingMode: mode) }
                    }
                )) {
                    Text("Pinned Only").tag(StrictGroundingMode.pinnedOnly)
                    Text("All Selected").tag(StrictGroundingMode.allSources)
                    Text("Beyond Sources").tag(StrictGroundingMode.augmented)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 280)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(OLNTheme.windowBackground)
    }

    // MARK: - Main Q&A Column

    private var qaMainColumn: some View {
        VStack(spacing: 0) {
            if appState.qaTurns.isEmpty {
                emptyWelcomeState
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 18) {
                            ForEach(appState.qaTurns) { turn in
                                qaTurnCard(turn)
                                    .id(turn.id)
                            }
                        }
                        .padding(20)
                    }
                    .onChange(of: appState.qaTurns.count) { _, _ in
                        if let lastID = appState.qaTurns.last?.id {
                            withAnimation(.easeOut(duration: 0.2)) {
                                proxy.scrollTo(lastID, anchor: .bottom)
                            }
                        }
                    }
                }
            }

            Divider()
            composerBar
        }
    }

    // MARK: - Empty / First-Launch State

    private var emptyWelcomeState: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles.rectangle.stack.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(OLNTheme.pinnedTierBlue)
                        Text("Closed-World Grounded Q&A Studio")
                            .font(.system(size: 22, weight: .bold))
                    }
                    Text("Ask across your \(appState.selectedSourcesCount) selected notebook source(s). Local FTS5 + ARM64 vDSP hybrid retrieval renders the Instant Grounding Rail in <30 ms before streaming Mode A zero-tool verified [C#] citations.")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                // Active Scope Strip
                HStack(spacing: 10) {
                    PillBadge(
                        text: "\(appState.selectedSourcesCount) Active Sources",
                        systemImage: "checkmark.square.fill",
                        tint: OLNTheme.pinnedTierBlue
                    )
                    PillBadge(
                        text: OLNTheme.label(for: appState.qaGroundingMode),
                        systemImage: appState.qaGroundingMode == .augmented ? "sparkles" : "lock.fill",
                        tint: appState.qaGroundingMode == .augmented ? OLNTheme.beyondSourcesAmber : OLNTheme.modeAShieldGreen
                    )
                    if appState.qaIncludeNotes {
                        PillBadge(text: "User Notes Included", systemImage: "note.text", tint: OLNTheme.userNotePurple)
                    }
                    if appState.totalStaleCount > 0 {
                        Button {
                            appState.selectedSection = .diffs
                        } label: {
                            PillBadge(
                                text: "\(appState.totalStaleCount) Upstream Diff(s) Pending",
                                systemImage: "exclamationmark.triangle.fill",
                                tint: OLNTheme.staleIndigo,
                                filled: true
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }

                // Starter Technical Prompts
                VStack(alignment: .leading, spacing: 10) {
                    Text("TRY A GROUNDED QUESTION")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.tertiary)

                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                        ForEach(starterPrompts, id: \.self) { prompt in
                            Button {
                                appState.submitQuestion(prompt)
                            } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack {
                                        Image(systemName: "bolt.horizontal.circle.fill")
                                            .foregroundStyle(OLNTheme.pinnedTierBlue)
                                        Spacer()
                                        Text("<30 ms rail")
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.tertiary)
                                    }
                                    Text(prompt)
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(.primary)
                                        .multilineTextAlignment(.leading)
                                        .lineLimit(3)
                                }
                                .padding(14)
                                .frame(maxWidth: .infinity, minHeight: 86, alignment: .topLeading)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(OLNTheme.cardBackground)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(OLNTheme.subtleBorder, lineWidth: 0.75)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                // Keyboard-first workflow hint
                SurfaceCard(padding: 12) {
                    HStack(spacing: 16) {
                        Label("Click any [C#] citation chip to open exact span side-by-side (<100 ms)", systemImage: "cursorarrow.click.2")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        HStack(spacing: 6) {
                            KeycapBadge("⌘K")
                            Text("Hybrid Search")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: 860, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Conversation Turn Card

    private func qaTurnCard(_ turn: QAConversationTurn) -> some View {
        let chipLookup = buildChipLookup(for: turn)
        let isRailCollapsed = expandedRails.contains(turn.id)

        return VStack(alignment: .leading, spacing: 12) {
            // User Question Header
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "person.crop.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text(turn.question)
                        .font(.system(size: 15, weight: .semibold))
                        .textSelection(.enabled)
                    HStack(spacing: 8) {
                        Text(OLNTheme.shortLabel(for: turn.providerKind))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        PillBadge(
                            text: OLNTheme.label(for: turn.groundingMode),
                            tint: turn.groundingMode == .augmented ? OLNTheme.beyondSourcesAmber : OLNTheme.modeAShieldGreen
                        )
                        if let ms = turn.retrievalLatencyMs {
                            PillBadge(
                                text: String(format: "Rail %.1f ms", ms),
                                systemImage: "bolt.fill",
                                tint: OLNTheme.pinnedTierBlue
                            )
                        }
                        if let durationMs = turn.durationMs {
                            Text("\(durationMs) ms total")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                Spacer()
            }

            // 1. Instant <30 ms Pre-Answer Grounding Rail
            if !turn.groundingRail.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        if isRailCollapsed {
                            expandedRails.remove(turn.id)
                        } else {
                            expandedRails.insert(turn.id)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: isRailCollapsed ? "chevron.right" : "chevron.down")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.secondary)
                            Image(systemName: "bolt.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(OLNTheme.pinnedTierBlue)
                            Text("Instant Pre-Answer Grounding Rail")
                                .font(.system(size: 11.5, weight: .bold))
                            Text("(\(turn.groundingRail.count) retrieved passages)")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("FTS5 + vDSP RRF")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .buttonStyle(.plain)

                    if !isRailCollapsed {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(turn.groundingRail, id: \.chunkID) { chip in
                                    groundingRailTile(chip)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
                .padding(11)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(OLNTheme.pinnedTierBlue.opacity(0.05))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(OLNTheme.pinnedTierBlue.opacity(0.18), lineWidth: 0.8)
                )
            }

            // 2. Beyond Sources Amber Warning
            if turn.isBeyondSources {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(OLNTheme.beyondSourcesAmber)
                    Text("Beyond Sources — Augmented mode is active; non-cited claims may draw on parametric model knowledge.")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(OLNTheme.beyondSourcesAmber.opacity(0.12))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(OLNTheme.beyondSourcesAmber.opacity(0.35), lineWidth: 0.8)
                )
            }

            // 3. Warnings (Offline fallback, stripped citations, blocked tool attempts)
            ForEach(turn.warnings, id: \.self) { warning in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(OLNTheme.consolidatingAmber)
                        .font(.system(size: 12))
                        .padding(.top, 1)
                    Text(warning)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(OLNTheme.consolidatingAmber.opacity(0.08))
                )
            }

            // 4. Streamed Answer Pane with Clickable Inline [C#] Citation Chips
            SurfaceCard(padding: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    if let error = turn.errorMessage {
                        Label(error, systemImage: "xmark.octagon.fill")
                            .foregroundStyle(OLNTheme.fragileCoral)
                            .font(.callout)
                    } else if turn.answerText.isEmpty && turn.isStreaming {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Streaming verified Mode A response...")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text(renderInteractiveAnswer(turn.answerText, chipLookup: chipLookup))
                            .font(.system(size: 13.5))
                            .lineSpacing(4.5)
                            .textSelection(.enabled)
                            .environment(\.openURL, OpenURLAction { url in
                                if url.scheme == "oln-cite", let key = url.host,
                                   let chip = chipLookup[key.uppercased()] {
                                    Task { await appState.inspectCitation(chunkID: chip.chunkID) }
                                    return .handled
                                }
                                return .systemAction
                            })
                    }

                    // Clickable Verified Citation Chips Strip
                    let displayedChips = turn.verifiedChips.isEmpty ? turn.groundingRail : turn.verifiedChips
                    if !displayedChips.isEmpty {
                        Divider()
                        VStack(alignment: .leading, spacing: 6) {
                            Text(turn.verifiedChips.isEmpty ? "RETRIEVED SOURCES (CLICK TO INSPECT)" : "VERIFIED CITATIONS (CLICK TO JUMP <100 MS)")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(.tertiary)

                            FlowLayout(spacing: 6) {
                                ForEach(displayedChips, id: \.chunkID) { chip in
                                    Button {
                                        Task { await appState.inspectCitation(chunkID: chip.chunkID) }
                                    } label: {
                                        HStack(spacing: 5) {
                                            Text("[\(chip.citationKey)]")
                                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                                .foregroundStyle(OLNTheme.pinnedTierBlue)
                                            Text("\(chip.sourceTitle) § \(chip.headingPath.components(separatedBy: " > ").last ?? chip.headingPath)")
                                                .font(.system(size: 11, weight: .medium))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                        }
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4.5)
                                        .background(
                                            Capsule(style: .continuous)
                                                .fill(
                                                    appState.activeCitationInspector?.chunkID == chip.chunkID
                                                    ? OLNTheme.pinnedTierBlue.opacity(0.22)
                                                    : OLNTheme.pinnedTierBlue.opacity(0.09)
                                                )
                                        )
                                        .overlay(
                                            Capsule(style: .continuous)
                                                .strokeBorder(OLNTheme.pinnedTierBlue.opacity(0.32), lineWidth: 0.8)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    // Action Row: Clip to Note + Draft Cards (~N turns) + Copy
                    if !turn.isStreaming, !turn.answerText.isEmpty {
                        Divider()
                        HStack(spacing: 10) {
                            if let primaryChip = (turn.verifiedChips.first ?? turn.groundingRail.first),
                               primaryChip.trustTier != .userNote {
                                Button {
                                    Task {
                                        await appState.clipToNote(
                                            sourceID: primaryChip.sourceID,
                                            quote: primaryChip.verbatimExcerpt,
                                            headingPath: primaryChip.headingPath,
                                            newNoteTitle: "Q&A: \(String(turn.question.prefix(48)))"
                                        )
                                    }
                                } label: {
                                    Label("Clip to Note", systemImage: "paperclip")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                Button {
                                    Task {
                                        await appState.draftFlashcards(
                                            sourceID: primaryChip.sourceID,
                                            targetCardCount: 5
                                        )
                                    }
                                } label: {
                                    Label("Draft Cards (\(showTurnCostHint))", systemImage: "rectangle.stack.badge.plus")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(appState.isDraftingCards)
                            }

                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(turn.answerText, forType: .string)
                                appState.showToast("Copied grounded answer to clipboard.", style: .info)
                            } label: {
                                Label("Copy", systemImage: "doc.on.doc")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Spacer()

                            if let usage = turn.usage {
                                Text("\(usage.inputTokens) in · \(usage.outputTokens) out")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
            }
        }
    }

    private func groundingRailTile(_ chip: CitationChip) -> some View {
        let isSelected = appState.activeCitationInspector?.chunkID == chip.chunkID
        return Button {
            Task { await appState.inspectCitation(chunkID: chip.chunkID) }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Text("[\(chip.citationKey)]")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(OLNTheme.pinnedTierBlue)
                    PillBadge(
                        text: OLNTheme.shortBadgeTitle(for: chip.trustTier),
                        tint: OLNTheme.color(for: chip.trustTier)
                    )
                    Spacer()
                    if let page = chip.pageNumber {
                        Text("p.\(page)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }

                Text(chip.sourceTitle)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(chip.headingPath)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Text(chip.verbatimExcerpt)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
            }
            .padding(10)
            .frame(width: 248, height: 116, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(OLNTheme.cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        isSelected ? OLNTheme.pinnedTierBlue : OLNTheme.subtleBorder,
                        lineWidth: isSelected ? 1.5 : 0.75
                    )
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Composer Bar

    private var composerBar: some View {
        VStack(spacing: 8) {
            HStack(alignment: .bottom, spacing: 10) {
                TextField(
                    "Ask your selected sources (strict closed-world grounding)...",
                    text: $appState.qaDraftQuestion,
                    axis: .vertical
                )
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .lineLimit(1...5)
                .focused($composerFocused)
                .onSubmit {
                    if !appState.isStreamingQA {
                        appState.submitQuestion()
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(OLNTheme.editorBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(OLNTheme.subtleBorder, lineWidth: 0.9)
                )

                if appState.isStreamingQA {
                    Button {
                        appState.cancelActiveQA()
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                            .frame(height: 24)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(OLNTheme.fragileCoral)
                } else {
                    Button {
                        appState.submitQuestion()
                    } label: {
                        Label("Ask", systemImage: "arrow.up.circle.fill")
                            .frame(height: 24)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(appState.qaDraftQuestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            HStack(spacing: 10) {
                Text("Scope: \(appState.selectedSourcesCount) selected source(s)\(appState.qaIncludeNotes ? " + user notes" : "")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if !appState.qaTurns.isEmpty {
                    Button("Clear Thread") {
                        appState.qaTurns = []
                        appState.activeCitationInspector = nil
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(OLNTheme.cardBackground)
    }

    // MARK: - Inline [C#] Interactive Rendering

    private func buildChipLookup(for turn: QAConversationTurn) -> [String: CitationChip] {
        var map: [String: CitationChip] = [:]
        for chip in turn.groundingRail {
            map[chip.citationKey.uppercased()] = chip
        }
        for chip in turn.verifiedChips {
            map[chip.citationKey.uppercased()] = chip
        }
        return map
    }

    private func renderInteractiveAnswer(
        _ rawMarkdown: String,
        chipLookup: [String: CitationChip]
    ) -> AttributedString {
        // Convert inline `[C1]` markers to clickable markdown links `[C1](oln-cite://C1)`
        var transformed = rawMarkdown
        let pattern = #"\[(C\d+)\]"#
        if let regex = try? NSRegularExpression(pattern: pattern) {
            let fullRange = NSRange(transformed.startIndex..<transformed.endIndex, in: transformed)
            let matches = regex.matches(in: transformed, range: fullRange).reversed()
            for match in matches {
                guard let wholeRange = Range(match.range, in: transformed),
                      let keyRange = Range(match.range(at: 1), in: transformed) else { continue }
                let key = String(transformed[keyRange]).uppercased()
                if chipLookup[key] != nil {
                    transformed.replaceSubrange(wholeRange, with: "[\(key)](oln-cite://\(key))")
                }
            }
        }

        if var attr = try? AttributedString(
            markdown: transformed,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace
            )
        ) {
            for run in attr.runs {
                if let link = run.link, link.scheme == "oln-cite" {
                    attr[run.range].foregroundColor = OLNTheme.pinnedTierBlue
                    attr[run.range].backgroundColor = OLNTheme.pinnedTierBlue.opacity(0.14)
                    attr[run.range].font = .system(size: 12, weight: .bold, design: .monospaced)
                }
            }
            return attr
        }
        return AttributedString(rawMarkdown)
    }

    private func updateTurnHint() {
        Task {
            guard let engine = appState.engine else { return }
            let estimate = await engine.estimateStudyPackTurns(
                chunkCount: max(1, appState.selectedSourcesCount * 2),
                targetCardCount: 5,
                provider: appState.providerSelection.providerKind
            )
            showTurnCostHint = estimate.displayLabel
        }
    }
}

// MARK: - Lightweight Wrapping FlowLayout (macOS 15 SwiftUI `Layout`)

struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var rowWidth: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalHeight: CGFloat = 0
        var widestRow: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if rowWidth + size.width > maxWidth, rowWidth > 0 {
                totalHeight += rowHeight + spacing
                widestRow = max(widestRow, rowWidth)
                rowWidth = size.width + spacing
                rowHeight = size.height
            } else {
                rowWidth += size.width + spacing
                rowHeight = max(rowHeight, size.height)
            }
        }
        totalHeight += rowHeight
        widestRow = max(widestRow, rowWidth)
        return CGSize(width: min(widestRow, maxWidth), height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
