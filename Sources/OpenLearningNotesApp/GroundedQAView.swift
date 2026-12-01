import CoreEngine
import CoreModels
import LLMBackends
import SwiftUI

struct GroundedQAView: View {
    @Bindable var appState: AppState
    @Environment(\.colorScheme) private var colorScheme

    @State private var expandedSourcesTurns: Set<ULID> = []
    @State private var hoveredTurnID: ULID?
    @State private var hoveredConversationID: ULID?
    @State private var showModelPicker: Bool = false
    @State private var isHoveringModelToggle: Bool = false
    @State private var isHoveringMicButton: Bool = false
    @FocusState private var composerFocused: Bool

    private let starterPrompts: [String] = [
        "Why are Swift actors reentrant across await suspension points?",
        "How does SQLite WAL mode allow concurrent readers without blocking writers?",
        "How does Reciprocal Rank Fusion combine lexical and vector search?",
        "What lifetime guarantees does withTaskGroup enforce?"
    ]

    var body: some View {
        let theme = ThemePalette.resolve(colorScheme)

        HStack(spacing: 0) {
            if appState.showConversationsRail {
                conversationsRail(theme: theme)
                    .frame(width: 224)

                Divider()
                    .overlay(theme.border)
            }

            HSplitView {
                chatPane(theme: theme)
                    .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)

                if let resolved = appState.activeCitationInspector {
                    SourceInspectorPane(citation: resolved, appState: appState) {
                        withAnimation(.easeOut(duration: 0.18)) {
                            appState.activeCitationInspector = nil
                        }
                    }
                    .frame(minWidth: 340, idealWidth: 410, maxWidth: 520)
                }
            }
        }
        .background(theme.canvas)
    }

    // MARK: - Collapsible Conversations Rail (224pt)

    private func conversationsRail(theme: ThemePalette) -> some View {
        VStack(spacing: 0) {
            // New Chat Header
            HStack(spacing: 8) {
                Button {
                    appState.startNewChat()
                    composerFocused = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text("New Chat")
                            .font(.system(size: 12.5, weight: .medium))
                        Spacer()
                    }
                    .foregroundStyle(theme.inkPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(theme.card)
                            .shadow(color: theme.cardShadow, radius: 3, y: 1)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(theme.border, lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 10)

            Divider()
                .overlay(theme.border)

            if appState.conversations.isEmpty {
                VStack(spacing: 8) {
                    Text("No conversations yet")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(theme.inkSecondary)
                    Text("Ask a question to start a saved thread.")
                        .font(.system(size: 11))
                        .foregroundStyle(theme.inkTertiary)
                        .multilineTextAlignment(.center)
                }
                .padding(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if !appState.pinnedConversations.isEmpty {
                            conversationGroup(
                                title: "PINNED",
                                items: appState.pinnedConversations,
                                theme: theme
                            )
                        }

                        if !appState.recentConversations.isEmpty {
                            conversationGroup(
                                title: "RECENT",
                                items: appState.recentConversations,
                                theme: theme
                            )
                        }
                    }
                    .padding(.vertical, 10)
                    .padding(.horizontal, 8)
                }
            }
        }
        .background(theme.rail)
    }

    private func conversationGroup(title: String, items: [Conversation], theme: ThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(theme.inkTertiary)
                .tracking(0.6)
                .padding(.horizontal, 8)
                .padding(.bottom, 2)

            ForEach(items) { conversation in
                conversationRow(conversation, theme: theme)
            }
        }
    }

    private func conversationRow(_ conversation: Conversation, theme: ThemePalette) -> some View {
        let isSelected = appState.selectedConversationID == conversation.id
        let isHovered = hoveredConversationID == conversation.id
        let turnCount = max(0, conversation.messageCount / 2)

        return HStack(spacing: 6) {
            Button {
                Task { await appState.selectConversation(conversation.id) }
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        if conversation.isPinned {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 8.5))
                                .foregroundStyle(theme.accent)
                        }
                        Text(conversation.title)
                            .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? theme.inkPrimary : theme.inkPrimary.opacity(0.84))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    HStack(spacing: 4) {
                        if !conversation.lastMessagePreview.isEmpty {
                            Text(plainPreview(conversation.lastMessagePreview))
                                .font(.system(size: 10.5))
                                .foregroundStyle(theme.inkTertiary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        } else {
                            Text(turnCount == 1 ? "1 turn" : "\(turnCount) turns")
                                .font(.system(size: 10.5))
                                .foregroundStyle(theme.inkTertiary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isHovered || isSelected {
                Menu {
                    Button {
                        Task { await appState.togglePinConversation(conversation) }
                    } label: {
                        Label(conversation.isPinned ? "Unpin" : "Pin", systemImage: conversation.isPinned ? "pin.slash" : "pin")
                    }

                    Button {
                        appState.activeRenameTarget = .conversation(conversation)
                    } label: {
                        Label("Rename…", systemImage: "pencil")
                    }

                    Divider()

                    Button(role: .destructive) {
                        Task { await appState.deleteConversation(conversation.id) }
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(theme.inkSecondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? theme.selectedRow : (isHovered ? theme.hoverRow : Color.clear))
        )
        .onHover { hovering in
            hoveredConversationID = hovering ? conversation.id : (hoveredConversationID == conversation.id ? nil : hoveredConversationID)
        }
        .contextMenu {
            Button {
                Task { await appState.togglePinConversation(conversation) }
            } label: {
                Label(conversation.isPinned ? "Unpin" : "Pin", systemImage: conversation.isPinned ? "pin.slash" : "pin")
            }

            Button {
                appState.activeRenameTarget = .conversation(conversation)
            } label: {
                Label("Rename…", systemImage: "pencil")
            }

            Divider()

            Button(role: .destructive) {
                Task { await appState.deleteConversation(conversation.id) }
            } label: {
                Label("Delete Conversation", systemImage: "trash")
            }
        }
    }

    // MARK: - Main Chat Column (Centered 740pt Measure + Floating Composer)

    private func chatPane(theme: ThemePalette) -> some View {
        VStack(spacing: 0) {
            chatHeaderBar(theme: theme)

            Divider()
                .overlay(theme.border)

            if appState.qaTurns.isEmpty {
                emptyWelcomeState(theme: theme)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 26) {
                            ForEach(appState.qaTurns) { turn in
                                qaTurnView(turn, theme: theme)
                                    .id(turn.id)
                            }

                            Color.clear
                                .frame(height: 1)
                                .id("chat-bottom-anchor")
                        }
                        .padding(.horizontal, 28)
                        .padding(.top, 20)
                        .padding(.bottom, 20)
                        .frame(maxWidth: 740, alignment: .leading)
                        .frame(maxWidth: .infinity)
                    }
                    .onChange(of: appState.qaTurns.count) { _, _ in
                        scrollToBottom(proxy: proxy)
                    }
                    .onChange(of: appState.isStreamingQA) { _, isStreaming in
                        if !isStreaming {
                            scrollToBottom(proxy: proxy)
                        }
                    }
                }
            }

            // Floating Rounded Composer Card (never overlaps scroll content)
            composerCard(theme: theme)
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .padding(.bottom, 16)
                .frame(maxWidth: 788)
                .frame(maxWidth: .infinity)
                .background(theme.canvas)
        }
    }

    private func chatHeaderBar(theme: ThemePalette) -> some View {
        HStack(spacing: 10) {
            Button {
                withAnimation(.easeOut(duration: 0.16)) {
                    appState.showConversationsRail.toggle()
                }
            } label: {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(theme.inkSecondary)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(appState.showConversationsRail ? "Hide conversations" : "Show conversations")

            Text(appState.activeConversation?.title ?? "New Conversation")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(theme.inkPrimary)
                .lineLimit(1)
                .truncationMode(.tail)

            if let active = appState.activeConversation {
                Button {
                    Task { await appState.togglePinConversation(active) }
                } label: {
                    Image(systemName: active.isPinned ? "pin.fill" : "pin")
                        .font(.system(size: 11))
                        .foregroundStyle(active.isPinned ? theme.accent : theme.inkTertiary)
                }
                .buttonStyle(.plain)
                .help(active.isPinned ? "Unpin conversation" : "Pin conversation")
            }

            Spacer()

            Text("\(appState.selectedSourcesCount) source\(appState.selectedSourcesCount == 1 ? "" : "s")")
                .font(.system(size: 11.5))
                .foregroundStyle(theme.inkTertiary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(theme.canvas)
    }

    // MARK: - Calm Empty State

    private func emptyWelcomeState(theme: ThemePalette) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                VStack(alignment: .leading, spacing: 8) {
                    let project = appState.activeNotebookDTO
                    let projectTint = Color(hexString: project?.accentColorHex ?? "#3B82F6", fallback: theme.accent)

                    HStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(projectTint.opacity(theme.isDark ? 0.20 : 0.13))
                                .frame(width: 32, height: 32)
                            Image(systemName: project?.iconName ?? "folder")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(projectTint)
                        }

                        Text(project?.title ?? "Ask your sources")
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(theme.inkPrimary)
                            .tracking(-0.4)
                    }

                    if let summary = project?.summary, !summary.isEmpty {
                        Text(summary)
                            .font(.system(size: 13.5))
                            .foregroundStyle(theme.inkSecondary)
                    }

                    Text("Answers stay grounded in your \(appState.selectedSourcesCount) active source\(appState.selectedSourcesCount == 1 ? "" : "s") with clickable citations.")
                        .font(.system(size: 13))
                        .foregroundStyle(theme.inkTertiary)
                }

                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                    spacing: 12
                ) {
                    ForEach(starterPrompts, id: \.self) { prompt in
                        Button {
                            appState.submitQuestion(prompt)
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Text(prompt)
                                    .font(.system(size: 13, weight: .regular))
                                    .foregroundStyle(theme.inkPrimary)
                                    .multilineTextAlignment(.leading)
                                    .lineLimit(3)
                                Spacer(minLength: 4)
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(theme.inkTertiary)
                                    .padding(.top, 2)
                            }
                            .padding(15)
                            .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(theme.card)
                                    .shadow(color: theme.cardShadow, radius: 6, y: 2)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(theme.border, lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 64)
            .padding(.bottom, 28)
            .frame(maxWidth: 740, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Concise Conversation Turn (Single-Line Sources Chip + Breathable Prose + Compact [1][2] Pills)

    private func qaTurnView(_ turn: QAConversationTurn, theme: ThemePalette) -> some View {
        let chipLookup = buildChipLookup(for: turn)
        let isSourcesExpanded = expandedSourcesTurns.contains(turn.id)
        let isHovered = hoveredTurnID == turn.id

        return VStack(alignment: .leading, spacing: 14) {
            // User Prompt (right-aligned soft subtle pill)
            HStack {
                Spacer(minLength: 60)
                Text(renderSimpleMarkdown(turn.question))
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(theme.inkPrimary)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .padding(.horizontal, 15)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(theme.cardMuted)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(theme.border, lineWidth: 0.75)
                    )
            }

            // Assistant Response Column
            VStack(alignment: .leading, spacing: 11) {
                let displayAnswerText = Self.stripLegacyFallbackPreamble(from: turn.answerText)
                let hasAnswerBody = !displayAnswerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let turnModelTag = ModelCatalog.compactTurnBadgeLabel(from: turn.providerLabel)
                let showGeneralKnowledgeFooter = !turn.isStreaming
                    && turn.verifiedChips.isEmpty
                    && turn.isBeyondSources
                    && turn.errorMessage == nil
                    && hasAnswerBody

                // Single-line expandable retrieved sources disclosure chip + subtle model tag
                if !turn.groundingRail.isEmpty || turnModelTag != nil {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            if !turn.groundingRail.isEmpty {
                                Button {
                                    withAnimation(.easeOut(duration: 0.16)) {
                                        if isSourcesExpanded {
                                            expandedSourcesTurns.remove(turn.id)
                                        } else {
                                            expandedSourcesTurns.insert(turn.id)
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "doc.text")
                                            .font(.system(size: 10.5, weight: .medium))
                                            .foregroundStyle(theme.accent)
                                        Text(sourcesDisclosureLabel(for: turn))
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundStyle(theme.inkSecondary)
                                        Image(systemName: isSourcesExpanded ? "chevron.up" : "chevron.down")
                                            .font(.system(size: 9, weight: .semibold))
                                            .foregroundStyle(theme.inkTertiary)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(theme.card)
                                    )
                                    .overlay(
                                        Capsule(style: .continuous)
                                            .strokeBorder(theme.border, lineWidth: 0.75)
                                    )
                                }
                                .buttonStyle(.plain)
                            }

                            if let turnModelTag {
                                HStack(spacing: 4.5) {
                                    Image(systemName: "sparkles")
                                        .font(.system(size: 9, weight: .medium))
                                        .foregroundStyle(theme.inkTertiary)
                                    Text(turnModelTag)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(theme.inkTertiary)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 8.5)
                                .padding(.vertical, 4.5)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(theme.cardMuted.opacity(0.65))
                                )
                                .overlay(
                                    Capsule(style: .continuous)
                                        .strokeBorder(theme.border.opacity(0.75), lineWidth: 0.65)
                                )
                                .help(turn.providerLabel)
                            }
                        }

                        if isSourcesExpanded && !turn.groundingRail.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(turn.groundingRail, id: \.chunkID) { chip in
                                        retrievedSourceTile(chip, theme: theme)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                }

                // Warnings (if any)
                ForEach(turn.warnings, id: \.self) { warning in
                    HStack(alignment: .top, spacing: 7) {
                        Image(systemName: "info.circle")
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.amberInk)
                            .padding(.top, 1)
                        Text(warning)
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.inkSecondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(theme.amberBg.opacity(0.75))
                    )
                }

                // Breathable Assistant Prose
                if let error = turn.errorMessage {
                    Label(error, systemImage: "exclamationmark.circle")
                        .font(.system(size: 13.5))
                        .foregroundStyle(theme.coralInk)
                } else if turn.answerText.isEmpty && turn.isStreaming {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Thinking…")
                            .font(.system(size: 13))
                            .foregroundStyle(theme.inkSecondary)
                    }
                    .padding(.vertical, 4)
                } else {
                    renderStructuredAnswer(displayAnswerText, chipLookup: chipLookup, theme: theme)
                }

                // Answer Footer: Quiet General-Knowledge Notice OR Compact Cited Sources + Subtle Hover Actions
                let citedChips = turn.verifiedChips.isEmpty
                    ? (showGeneralKnowledgeFooter ? [] : Array(turn.groundingRail.prefix(3)))
                    : turn.verifiedChips
                if !turn.isStreaming && hasAnswerBody && turn.errorMessage == nil {
                    if showGeneralKnowledgeFooter {
                        VStack(alignment: .leading, spacing: 8) {
                            Rectangle()
                                .fill(theme.border.opacity(0.7))
                                .frame(height: 0.75)

                            ViewThatFits(in: .horizontal) {
                                HStack(alignment: .center, spacing: 10) {
                                    generalKnowledgeFooterNote(theme: theme)
                                    Spacer(minLength: 10)
                                    turnActionsRow(
                                        turn: turn,
                                        copyText: displayAnswerText,
                                        isHovered: isHovered,
                                        theme: theme
                                    )
                                }

                                VStack(alignment: .leading, spacing: 8) {
                                    generalKnowledgeFooterNote(theme: theme)
                                    HStack {
                                        turnActionsRow(
                                            turn: turn,
                                            copyText: displayAnswerText,
                                            isHovered: isHovered,
                                            theme: theme
                                        )
                                        Spacer()
                                    }
                                }
                            }
                        }
                        .padding(.top, 6)
                    } else if citedChips.count <= 2 {
                        HStack(alignment: .center, spacing: 8) {
                            if !citedChips.isEmpty {
                                HStack(spacing: 6) {
                                    ForEach(citedChips, id: \.chunkID) { chip in
                                        citationChipPill(chip, theme: theme)
                                    }
                                }
                            }
                            Spacer(minLength: 8)
                            turnActionsRow(
                                turn: turn,
                                copyText: displayAnswerText,
                                isHovered: isHovered,
                                theme: theme
                            )
                        }
                        .padding(.top, 4)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            FlowLayout(spacing: 6) {
                                ForEach(citedChips, id: \.chunkID) { chip in
                                    citationChipPill(chip, theme: theme)
                                }
                            }
                            HStack {
                                turnActionsRow(
                                    turn: turn,
                                    copyText: displayAnswerText,
                                    isHovered: isHovered,
                                    theme: theme
                                )
                                Spacer()
                            }
                        }
                        .padding(.top, 4)
                    }
                }
            }
            .onHover { hovering in
                hoveredTurnID = hovering ? turn.id : (hoveredTurnID == turn.id ? nil : hoveredTurnID)
            }
        }
    }

    private func generalKnowledgeFooterNote(theme: ThemePalette) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkles")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(theme.amberInk.opacity(0.9))
            Text("General knowledge — not covered in your selected sources")
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(theme.inkSecondary)
                .lineLimit(2)
        }
    }

    private func turnActionsRow(
        turn: QAConversationTurn,
        copyText: String,
        isHovered: Bool,
        theme: ThemePalette
    ) -> some View {
        HStack(spacing: 4) {
            if let primary = (turn.verifiedChips.first ?? turn.groundingRail.first),
               primary.trustTier != .userNote {
                subtleActionButton("Save to Note", icon: "square.and.pencil", theme: theme) {
                    Task {
                        await appState.clipToNote(
                            sourceID: primary.sourceID,
                            quote: primary.verbatimExcerpt,
                            headingPath: primary.headingPath,
                            newNoteTitle: String(turn.question.prefix(52))
                        )
                    }
                }

                subtleActionButton("Draft Cards", icon: "rectangle.stack.badge.plus", theme: theme) {
                    Task {
                        await appState.draftFlashcards(
                            sourceID: primary.sourceID,
                            targetCardCount: 5
                        )
                    }
                }
                .disabled(appState.isDraftingCards)
            }

            subtleActionButton("Copy", icon: "doc.on.doc", theme: theme) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(copyText, forType: .string)
                appState.showToast("Copied response.", style: .info)
            }
        }
        .opacity(isHovered ? 1.0 : 0.62)
        .animation(.easeOut(duration: 0.14), value: isHovered)
    }

    private func scrollToBottom(proxy: ScrollViewProxy) {
        DispatchQueue.main.async {
            withAnimation(.easeOut(duration: 0.22)) {
                proxy.scrollTo("chat-bottom-anchor", anchor: .bottom)
            }
        }
    }

    private func sourcesDisclosureLabel(for turn: QAConversationTurn) -> String {
        let count = turn.groundingRail.count
        let noun = count == 1 ? "source" : "sources"
        if let ms = turn.retrievalLatencyMs {
            return "\(count) \(noun) · \(Int(ms.rounded())) ms"
        }
        return "\(count) \(noun)"
    }

    private func citationChipPill(_ chip: CitationChip, theme: ThemePalette) -> some View {
        let isActive = appState.activeCitationInspector?.chunkID == chip.chunkID
        let shortNum = compactCitationNumber(chip.citationKey)
        let leafHeading = chip.headingPath.components(separatedBy: " > ").last ?? chip.sourceTitle

        return Button {
            Task { await appState.inspectCitation(chip: chip) }
        } label: {
            HStack(spacing: 4) {
                Text("[\(shortNum)]")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(theme.accent)
                Text(leafHeading)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(theme.inkSecondary)
                    .lineLimit(1)
                    .frame(maxWidth: 136, alignment: .leading)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule(style: .continuous)
                    .fill(isActive ? theme.accentSoft : theme.card)
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(isActive ? theme.accent.opacity(0.55) : theme.border, lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
        .help("\(chip.sourceTitle) — \(chip.headingPath)")
    }

    private func retrievedSourceTile(_ chip: CitationChip, theme: ThemePalette) -> some View {
        let isSelected = appState.activeCitationInspector?.chunkID == chip.chunkID
        let shortNum = compactCitationNumber(chip.citationKey)

        return Button {
            Task { await appState.inspectCitation(chip: chip) }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Text("[\(shortNum)]")
                        .font(.system(size: 10.5, weight: .bold, design: .rounded))
                        .foregroundStyle(theme.accent)
                    Text(chip.sourceTitle)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(theme.inkPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    if let page = chip.pageNumber {
                        Text("p.\(page)")
                            .font(.system(size: 10))
                            .foregroundStyle(theme.inkTertiary)
                    }
                }

                Text(chip.headingPath)
                    .font(.system(size: 10.5))
                    .foregroundStyle(theme.inkTertiary)
                    .lineLimit(1)

                Text(chip.verbatimExcerpt)
                    .font(.system(size: 11))
                    .foregroundStyle(theme.inkSecondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .padding(10)
            .frame(width: 230, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(theme.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isSelected ? theme.accent : theme.border, lineWidth: isSelected ? 1.2 : 0.75)
            )
        }
        .buttonStyle(.plain)
    }

    private func subtleActionButton(
        _ title: String,
        icon: String,
        theme: ThemePalette,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10.5))
                Text(title)
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(theme.inkSecondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(theme.cardMuted.opacity(0.65))
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Floating Rounded Composer Card

    private func composerCard(theme: ThemePalette) -> some View {
        let canSend = !appState.qaDraftQuestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let dictationPhase = appState.speechDictation.phase(for: .chatComposer)
        let isRecording = dictationPhase == .recording
        let isProcessingVoice = dictationPhase == .transcribing || dictationPhase == .polishing

        let placeholder: String = {
            switch dictationPhase {
            case .idle:
                return "Ask anything about your sources…"
            case .recording:
                return "Recording… click Stop or press ⇧⌘D when finished"
            case .transcribing:
                return "Transcribing speech locally…"
            case .polishing:
                return "Polishing grammar & project terms…"
            }
        }()

        let borderColor: Color = {
            if isRecording {
                return OLNTheme.fragileCoral.opacity(0.6)
            }
            if isProcessingVoice {
                return theme.accent.opacity(0.45)
            }
            return composerFocused ? theme.accent.opacity(0.55) : theme.borderStrong
        }()

        return VStack(spacing: 10) {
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

            TextField(
                placeholder,
                text: $appState.qaDraftQuestion,
                axis: .vertical
            )
            .textFieldStyle(.plain)
            .font(.system(size: 14))
            .foregroundStyle(theme.inkPrimary)
            .lineLimit(1...5)
            .focused($composerFocused)
            .onSubmit {
                if !appState.isStreamingQA && canSend {
                    appState.submitQuestion()
                }
            }

            HStack(spacing: 8) {
                // Unified Provider + Model + Reasoning Effort Toggle Popover
                composerModelToggleButton(theme: theme)

                ModeAShieldIconButton()

                // Concise Scope Selector (Pinned / All / Open)
                HStack(spacing: 1) {
                    ForEach([StrictGroundingMode.pinnedOnly, .allSources, .augmented], id: \.self) { mode in
                        let isSelected = appState.qaGroundingMode == mode
                        Button {
                            Task { await appState.updateActiveNotebookSettings(groundingMode: mode) }
                        } label: {
                            Text(OLNTheme.conciseScopeLabel(for: mode))
                                .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                                .foregroundStyle(
                                    isSelected
                                        ? (mode == .augmented ? theme.amberInk : theme.inkPrimary)
                                        : theme.inkTertiary
                                )
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(isSelected ? theme.card : Color.clear)
                                        .shadow(color: isSelected ? theme.cardShadow : Color.clear, radius: 2, y: 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(theme.cardMuted)
                )

                // Subtle Include Notes Toggle
                Button {
                    Task { await appState.updateActiveNotebookSettings(includeNotes: !appState.qaIncludeNotes) }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: appState.qaIncludeNotes ? "checkmark.circle.fill" : "doc.text")
                            .font(.system(size: 10.5))
                        Text("Notes")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(appState.qaIncludeNotes ? theme.purpleInk : theme.inkTertiary)
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(appState.qaIncludeNotes ? theme.purpleBg : Color.clear)
                    )
                }
                .buttonStyle(.plain)
                .help("Include your Markdown notes in search context")

                Spacer()

                // Voice Dictation Toggle (just to the left of Send)
                composerDictationButton(theme: theme)

                // Crisp Send / Stop Button
                if appState.isStreamingQA {
                    Button {
                        appState.cancelActiveQA()
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(Color.white)
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(OLNTheme.fragileCoral))
                    }
                    .buttonStyle(.plain)
                    .help("Stop generating")
                } else {
                    Button {
                        appState.submitQuestion()
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(canSend ? Color.white : theme.inkTertiary)
                            .frame(width: 28, height: 28)
                            .background(
                                Circle()
                                    .fill(canSend ? theme.accentFill : theme.cardMuted)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                    .help("Send question")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(theme.inputSurface)
                .shadow(color: theme.floatingShadow, radius: 18, y: 6)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    borderColor,
                    lineWidth: (isRecording || isProcessingVoice) ? 1.1 : 0.9
                )
        )
        .animation(.easeOut(duration: 0.16), value: dictationPhase)
    }

    @ViewBuilder
    private func composerDictationButton(theme: ThemePalette) -> some View {
        let phase = appState.speechDictation.phase(for: .chatComposer)

        switch phase {
        case .idle:
            Button {
                composerFocused = true
                appState.toggleChatDictation()
            } label: {
                Image(systemName: "mic")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(isHoveringMicButton ? theme.inkPrimary : theme.inkSecondary)
                    .frame(width: 28, height: 28)
                    .background(
                        Circle()
                            .fill(isHoveringMicButton ? theme.hoverRow : theme.cardMuted.opacity(0.72))
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(theme.border, lineWidth: 0.7)
                    )
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                isHoveringMicButton = hovering
            }
            .help("Voice dictation (⇧⌘D) — local Whisper + agent polish")

        case .recording:
            HStack(spacing: 4) {
                Button {
                    appState.toggleChatDictation()
                } label: {
                    HStack(spacing: 5.5) {
                        DictationWaveformBars(
                            level: appState.speechDictation.audioLevel,
                            tint: theme.coralInk,
                            maxHeight: 11,
                            barWidth: 2.0
                        )
                        Text("Stop")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(theme.coralInk)
                            .lineLimit(1)
                        DictationPulsingStopDot(size: 16)
                    }
                    .padding(.leading, 9)
                    .padding(.trailing, 4)
                    .frame(height: 28)
                    .background(
                        Capsule(style: .continuous)
                            .fill(theme.coralBg)
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(OLNTheme.fragileCoral.opacity(0.45), lineWidth: 0.8)
                    )
                }
                .buttonStyle(.plain)
                .help("Stop and transcribe (⇧⌘D)")

                Button {
                    appState.speechDictation.cancel()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(theme.inkSecondary)
                        .frame(width: 22, height: 22)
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
            HStack(spacing: 5.5) {
                ProgressView()
                    .controlSize(.mini)
                Text(isPolishing ? "Polishing…" : "Transcribing…")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isPolishing ? theme.accent : theme.inkSecondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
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

    private func composerModelToggleButton(theme: ThemePalette) -> some View {
        let parts = appState.composerModelPillParts
        let status = appState.activeProviderHealth?.status ?? .unavailable
        let statusDot = appState.activeProviderHealth != nil
            ? theme.healthColors(for: status).dot
            : OLNTheme.unexploredSlate
        let effort = appState.providerSelection.effort
        let showEffortBadge = effort != .low && appState.providerSelection.providerKind != .directAPI

        return Button {
            showModelPicker.toggle()
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(statusDot)
                    .frame(width: 6.5, height: 6.5)
                    .fixedSize()

                Text(parts.providerPrefix)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(theme.inkSecondary)
                    .lineLimit(1)
                    .fixedSize()

                Text("·")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.inkTertiary)
                    .fixedSize()

                Text(parts.modelLabel)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(theme.inkPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if showEffortBadge {
                    Text(effortShortLabel(effort))
                        .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(theme.accent)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(
                            Capsule(style: .continuous)
                                .fill(theme.accentSoft)
                        )
                        .fixedSize()
                }

                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(theme.inkTertiary)
                    .fixedSize()
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .fill(showModelPicker ? theme.selectedRow : (isHoveringModelToggle ? theme.hoverRow : theme.cardMuted))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .strokeBorder(showModelPicker ? theme.accent.opacity(0.55) : theme.border, lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: false, vertical: true)
        .onHover { hovering in
            isHoveringModelToggle = hovering
        }
        .help("\(parts.providerPrefix) · \(appState.activeModelOption.displayName) · Effort: \(effort.rawValue.capitalized) (⇧⌘M to toggle Fast/Deep)")
        .popover(isPresented: $showModelPicker, arrowEdge: .top) {
            ChatModelPickerPopover(appState: appState, isPresented: $showModelPicker)
                .preferredColorScheme(appState.appearanceMode.preferredColorScheme)
        }
    }

    private func effortShortLabel(_ effort: ReasoningEffort) -> String {
        switch effort {
        case .low: return "Low"
        case .medium: return "Med"
        case .high: return "High"
        case .max: return "Max"
        }
    }

    // MARK: - Inline [C#] -> Compact [1], [2] Interactive Citation Rendering

    private func compactCitationNumber(_ key: String) -> String {
        let upper = key.uppercased()
        if upper.hasPrefix("C"), upper.count > 1 {
            return String(upper.dropFirst())
        }
        return upper
    }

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

    private enum AnswerBlock: Identifiable {
        case heading(id: Int, level: Int, text: String)
        case bullet(id: Int, text: String)
        case codeBlock(id: Int, code: String)
        case paragraph(id: Int, text: String)

        var id: Int {
            switch self {
            case .heading(let id, _, _): return id
            case .bullet(let id, _): return id
            case .codeBlock(let id, _): return id
            case .paragraph(let id, _): return id
            }
        }
    }

    @ViewBuilder
    private func renderStructuredAnswer(
        _ rawMarkdown: String,
        chipLookup: [String: CitationChip],
        theme: ThemePalette
    ) -> some View {
        let blocks = parseAnswerBlocks(rawMarkdown)

        VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks) { block in
                switch block {
                case .heading(_, let level, let text):
                    Text(renderInteractiveInline(text, chipLookup: chipLookup, theme: theme))
                        .font(.system(size: level == 1 ? 17 : (level == 2 ? 15.5 : 14.5), weight: .semibold))
                        .foregroundStyle(theme.inkPrimary)
                        .padding(.top, 4)

                case .bullet(_, let text):
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Circle()
                            .fill(theme.inkTertiary)
                            .frame(width: 4.5, height: 4.5)
                            .offset(y: -2.5)
                        Text(renderInteractiveInline(text, chipLookup: chipLookup, theme: theme))
                            .font(.system(size: 14))
                            .foregroundStyle(theme.inkPrimary)
                            .lineSpacing(5.5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.leading, 4)

                case .codeBlock(_, let code):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(code)
                            .font(.system(size: 12.5, design: .monospaced))
                            .foregroundStyle(theme.inkPrimary)
                            .textSelection(.enabled)
                            .padding(12)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(theme.cardMuted)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(theme.border, lineWidth: 0.75)
                    )

                case .paragraph(_, let text):
                    Text(renderInteractiveInline(text, chipLookup: chipLookup, theme: theme))
                        .font(.system(size: 14.5))
                        .foregroundStyle(theme.inkPrimary)
                        .lineSpacing(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.openURL, OpenURLAction { url in
            if url.scheme == "oln-cite", let key = url.host,
               let chip = chipLookup[key.uppercased()] {
                Task { await appState.inspectCitation(chip: chip) }
                return .handled
            }
            return .systemAction
        })
    }

    private func parseAnswerBlocks(_ raw: String) -> [AnswerBlock] {
        let lines = raw.components(separatedBy: "\n")
        var blocks: [AnswerBlock] = []
        var paragraphLines: [String] = []
        var inCodeFence = false
        var codeLines: [String] = []
        var nextID = 0

        func flushParagraph() {
            let joined = paragraphLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty {
                blocks.append(.paragraph(id: nextID, text: joined))
                nextID += 1
            }
            paragraphLines = []
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCodeFence {
                    blocks.append(.codeBlock(id: nextID, code: codeLines.joined(separator: "\n")))
                    nextID += 1
                    codeLines = []
                    inCodeFence = false
                } else {
                    flushParagraph()
                    inCodeFence = true
                }
                continue
            }

            if inCodeFence {
                codeLines.append(line)
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
            } else if trimmed.hasPrefix("### ") {
                flushParagraph()
                blocks.append(.heading(id: nextID, level: 3, text: String(trimmed.dropFirst(4))))
                nextID += 1
            } else if trimmed.hasPrefix("## ") {
                flushParagraph()
                blocks.append(.heading(id: nextID, level: 2, text: String(trimmed.dropFirst(3))))
                nextID += 1
            } else if trimmed.hasPrefix("# ") {
                flushParagraph()
                blocks.append(.heading(id: nextID, level: 1, text: String(trimmed.dropFirst(2))))
                nextID += 1
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                flushParagraph()
                blocks.append(.bullet(id: nextID, text: String(trimmed.dropFirst(2))))
                nextID += 1
            } else {
                paragraphLines.append(line)
            }
        }

        if inCodeFence && !codeLines.isEmpty {
            blocks.append(.codeBlock(id: nextID, code: codeLines.joined(separator: "\n")))
        } else {
            flushParagraph()
        }

        return blocks
    }

    /// Parses inline markdown per segment between `[C#]` markers and appends clickable `[1]` pills directly,
    /// ensuring an unclosed backtick or truncated excerpt can NEVER leak raw link syntax or break citations.
    private func renderInteractiveInline(
        _ rawLine: String,
        chipLookup: [String: CitationChip],
        theme: ThemePalette
    ) -> AttributedString {
        let pattern = #"\[(C(\d+))\]"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return parseSafeInlineMarkdown(rawLine)
        }

        let nsText = rawLine as NSString
        let matches = regex.matches(in: rawLine, range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else {
            return parseSafeInlineMarkdown(rawLine)
        }

        var result = AttributedString()
        var cursor = rawLine.startIndex

        for match in matches {
            guard let wholeRange = Range(match.range, in: rawLine),
                  let keyRange = Range(match.range(at: 1), in: rawLine),
                  let numRange = Range(match.range(at: 2), in: rawLine) else { continue }

            if cursor < wholeRange.lowerBound {
                let segment = String(rawLine[cursor..<wholeRange.lowerBound])
                result.append(parseSafeInlineMarkdown(segment))
            }

            let key = String(rawLine[keyRange]).uppercased()
            let num = String(rawLine[numRange])
            if chipLookup[key] != nil, let url = URL(string: "oln-cite://\(key)") {
                var pill = AttributedString("[\(num)]")
                pill.link = url
                pill.foregroundColor = theme.blueInk
                pill.backgroundColor = theme.blueBg
                pill.font = .system(size: 11.5, weight: .semibold, design: .rounded)
                result.append(pill)
            } else {
                result.append(AttributedString(String(rawLine[wholeRange])))
            }
            cursor = wholeRange.upperBound
        }

        if cursor < rawLine.endIndex {
            let tail = String(rawLine[cursor..<rawLine.endIndex])
            result.append(parseSafeInlineMarkdown(tail))
        }

        return result
    }

    private func parseSafeInlineMarkdown(_ segment: String) -> AttributedString {
        let safe = balanceUnclosedBackticks(segment)
        return (try? AttributedString(
            markdown: safe,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace
            )
        )) ?? AttributedString(safe)
    }

    private func balanceUnclosedBackticks(_ text: String) -> String {
        let backtickCount = text.reduce(0) { $0 + ($1 == "`" ? 1 : 0) }
        guard backtickCount % 2 == 1, let lastTick = text.lastIndex(of: "`") else {
            return text
        }
        let afterTick = text[text.index(after: lastTick)...]
        if let ellipsisRange = afterTick.range(of: "...") ?? afterTick.range(of: "…") {
            var copy = text
            copy.insert("`", at: ellipsisRange.lowerBound)
            return copy
        }
        var copy = text
        copy.remove(at: lastTick)
        return copy
    }

    private func renderSimpleMarkdown(_ text: String) -> AttributedString {
        parseSafeInlineMarkdown(text)
    }

    private func plainPreview(_ text: String) -> String {
        Self.stripLegacyFallbackPreamble(from: text)
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "*", with: "")
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "# ", with: "")
    }

    /// Strips any legacy leading general-knowledge disclaimer paragraph (e.g.,
    /// `*Note: Your selected sources do not cover this topic, so the following is based on general knowledge.*`)
    /// from older persisted turns so provenance lives exclusively in the calm answer footer.
    static func stripLegacyFallbackPreamble(from raw: String) -> String {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
        let trimmedStart = normalized.drop(while: { $0.isWhitespace || $0.isNewline })
        guard !trimmedStart.isEmpty else { return raw }

        let working = String(trimmedStart)

        // Check first paragraph (up to first blank line) and first line (when model omitted a blank line).
        if let blankRange = working.range(of: "\n\n") {
            let firstParagraph = String(working[..<blankRange.lowerBound])
            let remainder = stripLeadingSeparator(String(working[blankRange.upperBound...]))
            if !remainder.isEmpty && isLegacyFallbackDisclaimer(firstParagraph) {
                return remainder
            }
        }

        if let newlineIdx = working.firstIndex(of: "\n") {
            let firstLine = String(working[..<newlineIdx])
            let remainder = stripLeadingSeparator(String(working[working.index(after: newlineIdx)...]))
            if !remainder.isEmpty && isLegacyFallbackDisclaimer(firstLine) {
                return remainder
            }
        }

        return raw
    }

    private static func isLegacyFallbackDisclaimer(_ candidate: String) -> Bool {
        let stripped = candidate
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "*", with: "")
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ">")))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !stripped.isEmpty, stripped.count <= 260, !stripped.contains("\n") else {
            return false
        }

        let lower = stripped.lowercased()
        let mentionsSources = lower.contains("selected sources")
            || lower.contains("provided sources")
            || lower.contains("your sources")
        let mentionsNotCovered = lower.contains("do not cover")
            || lower.contains("don't cover")
            || lower.contains("does not cover")
            || lower.contains("doesn't cover")
            || lower.contains("not covered")
        let isDisclaimerFraming = lower.hasPrefix("note:")
            || lower.hasPrefix("note —")
            || lower.hasPrefix("note -")
            || lower.contains("general knowledge")
            || lower.contains("general model knowledge")
            || lower.contains("following is based")
            || lower.contains("following answer")

        return mentionsSources && mentionsNotCovered && isDisclaimerFraming
    }

    private static func stripLeadingSeparator(_ text: String) -> String {
        var remaining = String(text.drop(while: { $0.isWhitespace || $0.isNewline }))
        if let newlineIdx = remaining.firstIndex(of: "\n") {
            let firstLine = remaining[..<newlineIdx].trimmingCharacters(in: .whitespaces)
            if firstLine == "---" || firstLine == "***" || firstLine == "___" {
                remaining = String(remaining[remaining.index(after: newlineIdx)...])
                    .drop(while: { $0.isWhitespace || $0.isNewline })
                    .description
            }
        }
        return remaining
    }
}

// MARK: - Chat Composer Model Picker Popover

private struct ChatModelPickerPopover: View {
    @Bindable var appState: AppState
    @Binding var isPresented: Bool
    @Environment(\.colorScheme) private var colorScheme

    @State private var searchQuery: String = ""
    @State private var hoveredModelID: String?

    var body: some View {
        let theme = ThemePalette.resolve(colorScheme)
        let allModels = appState.availableModelsForCurrentProvider
        let filteredModels = filterModels(allModels)
        let activeOption = appState.activeModelOption
        let currentProvider = appState.providerSelection.providerKind
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let shouldGroup = trimmedQuery.isEmpty && allModels.count > 8
        let recommendedModels = filteredModels.filter(\.isRecommended)
        let otherModels = filteredModels.filter { !$0.isRecommended }

        VStack(alignment: .leading, spacing: 0) {
            // 1. Provider Switcher Tabs with Live Status Dots
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 3) {
                    ForEach(ModelCatalog.primaryProviders, id: \.self) { kind in
                        providerTabButton(kind: kind, theme: theme)
                    }
                }
                .padding(3)
                .background(
                    RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                        .fill(theme.cardMuted)
                )

                // Sub-provider switcher for Direct API (Anthropic / OpenAI / Gemini)
                if currentProvider == .directAPI {
                    HStack(spacing: 4) {
                        ForEach(DirectAPIProvider.allCases, id: \.self) { sub in
                            let isSelected = appState.providerSelection.directAPIProvider == sub
                            Button {
                                searchQuery = ""
                                Task {
                                    await appState.selectProvider(kind: .directAPI, directAPIProvider: sub)
                                }
                            } label: {
                                Text(ModelCatalog.directAPILabel(for: sub))
                                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                                    .foregroundStyle(isSelected ? theme.inkPrimary : theme.inkSecondary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 4.5)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(isSelected ? theme.card : Color.clear)
                                            .shadow(color: isSelected ? theme.cardShadow : Color.clear, radius: 2, y: 1)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(2.5)
                    .background(
                        RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                            .fill(theme.cardMuted.opacity(0.75))
                    )
                }

                // Quick search input when the active provider exposes > 6 models
                if allModels.count > 6 {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(theme.inkTertiary)
                        TextField("Filter \(allModels.count) models…", text: $searchQuery)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                            .foregroundStyle(theme.inkPrimary)
                        if !searchQuery.isEmpty {
                            Button {
                                searchQuery = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(theme.inkTertiary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 8.5)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                            .fill(theme.cardMuted.opacity(0.8))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                            .strokeBorder(theme.border, lineWidth: 0.7)
                    )
                }
            }
            .padding(12)

            Divider()
                .overlay(theme.border)

            // 2. Models List (Grouped cleanly into Recommended / All Available when > 8 models)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if filteredModels.isEmpty {
                        Text("No matching models")
                            .font(.system(size: 12))
                            .foregroundStyle(theme.inkTertiary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 18)
                    } else if shouldGroup && !recommendedModels.isEmpty && !otherModels.isEmpty {
                        modelSection(
                            title: "RECOMMENDED",
                            options: recommendedModels,
                            activeID: activeOption.id,
                            theme: theme
                        )
                        modelSection(
                            title: "ALL AVAILABLE",
                            options: otherModels,
                            activeID: activeOption.id,
                            theme: theme
                        )
                    } else {
                        modelSection(
                            title: "MODELS",
                            options: filteredModels,
                            activeID: activeOption.id,
                            theme: theme
                        )
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 10)
            }
            .frame(maxHeight: 248)

            Divider()
                .overlay(theme.border)

            // 3. Reasoning Effort Selector
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("REASONING EFFORT")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(theme.inkTertiary)
                        .tracking(0.55)
                    Spacer()
                    if currentProvider == .directAPI {
                        Text("CLI providers")
                            .font(.system(size: 10))
                            .foregroundStyle(theme.inkTertiary)
                    }
                }

                HStack(spacing: 3) {
                    ForEach(ReasoningEffort.allCases, id: \.self) { effort in
                        let isSelected = appState.providerSelection.effort == effort
                        Button {
                            Task { await appState.selectReasoningEffort(effort) }
                        } label: {
                            Text(effort.rawValue.capitalized)
                                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? theme.inkPrimary : theme.inkSecondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4.5)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(isSelected ? theme.card : Color.clear)
                                        .shadow(color: isSelected ? theme.cardShadow : Color.clear, radius: 2, y: 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2.5)
                .background(
                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                        .fill(theme.cardMuted)
                )
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()
                .overlay(theme.border)

            // 4. Compact Status & Utility Footer
            popoverFooter(allModelsCount: allModels.count, theme: theme)
        }
        .frame(width: 332)
        .background(theme.card)
    }

    private func providerTabButton(kind: ProviderKind, theme: ThemePalette) -> some View {
        let isSelected = appState.providerSelection.providerKind == kind
        let health = appState.providerHealth(for: kind)
        let dotColor = health.map { theme.healthColors(for: $0.status).dot } ?? OLNTheme.unexploredSlate

        return Button {
            searchQuery = ""
            Task { await appState.selectProvider(kind: kind) }
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)
                Text(compactProviderTabLabel(for: kind))
                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? theme.inkPrimary : theme.inkSecondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5.5)
            .padding(.horizontal, 4)
            .background(
                RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                    .fill(isSelected ? theme.card : Color.clear)
                    .shadow(color: isSelected ? theme.cardShadow : Color.clear, radius: 2, y: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(providerTabTooltip(for: kind, health: health))
    }

    private func modelSection(
        title: String,
        options: [ModelOption],
        activeID: String,
        theme: ThemePalette
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(theme.inkTertiary)
                .tracking(0.55)
                .padding(.horizontal, 8)
                .padding(.bottom, 2)

            ForEach(options) { option in
                modelRow(option: option, isSelected: option.id == activeID, theme: theme)
            }
        }
    }

    private func modelRow(option: ModelOption, isSelected: Bool, theme: ThemePalette) -> some View {
        let isHovered = hoveredModelID == option.id

        return Button {
            Task { await appState.selectModel(option.modelID) }
            isPresented = false
        } label: {
            HStack(spacing: 8) {
                Text(option.displayName)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(theme.inkPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 6)

                Text(ModelCatalog.tierLabel(for: option.tier))
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(theme.inkTertiary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule(style: .continuous)
                            .fill(theme.cardMuted.opacity(0.85))
                    )

                Image(systemName: "checkmark")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(theme.accent)
                    .opacity(isSelected ? 1.0 : 0.0)
                    .frame(width: 13)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? theme.selectedRow : (isHovered ? theme.hoverRow : Color.clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredModelID = hovering ? option.id : (hoveredModelID == option.id ? nil : hoveredModelID)
        }
    }

    private func popoverFooter(allModelsCount: Int, theme: ThemePalette) -> some View {
        let health = appState.activeProviderHealth
        let status = health?.status ?? .unavailable
        let statusColors = theme.healthColors(for: status)

        return HStack(spacing: 8) {
            HStack(spacing: 5) {
                Circle()
                    .fill(health != nil ? statusColors.dot : OLNTheme.unexploredSlate)
                    .frame(width: 6, height: 6)

                if appState.isCheckingProviders {
                    Text("Checking…")
                        .font(.system(size: 10.5))
                        .foregroundStyle(theme.inkTertiary)
                } else if status == .healthy {
                    Text("Ready · \(allModelsCount) model\(allModelsCount == 1 ? "" : "s")")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(theme.emeraldInk)
                        .lineLimit(1)
                } else {
                    Text(OLNTheme.label(for: status))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(statusColors.ink)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if status != .healthy && !appState.isCheckingProviders {
                Button("Configure…") {
                    isPresented = false
                    appState.showSettingsSheet = true
                }
                .buttonStyle(.plain)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(theme.accent)
            } else {
                HStack(spacing: 4) {
                    Text("Fast/Deep")
                        .font(.system(size: 10))
                        .foregroundStyle(theme.inkTertiary)
                    KeycapBadge("⇧⌘M")
                }
            }

            Button {
                Task { await appState.refreshProviderHealth() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(theme.inkSecondary)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .disabled(appState.isCheckingProviders)
            .help("Refresh available models & provider status")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8.5)
        .background(theme.rail)
    }

    private func filterModels(_ options: [ModelOption]) -> [ModelOption] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return options }
        return options.filter { option in
            option.displayName.lowercased().contains(query)
                || (option.modelID?.lowercased().contains(query) ?? false)
                || ModelCatalog.tierLabel(for: option.tier).lowercased().contains(query)
        }
    }

    private func compactProviderTabLabel(for kind: ProviderKind) -> String {
        switch kind {
        case .claudeCode: return "Claude Code"
        case .antigravity: return "Antigravity"
        case .directAPI: return "Direct API"
        default: return OLNTheme.shortLabel(for: kind)
        }
    }

    private func providerTabTooltip(for kind: ProviderKind, health: ProviderHealth?) -> String {
        let name = OLNTheme.label(for: kind)
        guard let health else { return name }
        let status = OLNTheme.label(for: health.status)
        if let account = health.loggedInAccount, !account.isEmpty {
            return "\(name) — \(status) (\(account))"
        }
        return "\(name) — \(status)"
    }
}

// MARK: - Lightweight Wrapping FlowLayout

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
