import CoreEngine
import CoreModels
import StudyGraphEngine
import SwiftUI

struct StudyHubView: View {
    @Bindable var appState: AppState
    @Environment(\.colorScheme) private var colorScheme

    // Reviewer state
    @State private var isAnswerRevealed: Bool = false
    @State private var selectedConfidence: Double? = nil
    @State private var isAnchorExpanded: Bool = false
    @State private var cardShownAt: Date = Date()

    // Staging Queue state
    @State private var selectedStagedID: ULID?
    @State private var editingStagedID: ULID?
    @State private var editPromptDraft: String = ""
    @State private var editAnswerDraft: String = ""

    var body: some View {
        let theme = ThemePalette.resolve(colorScheme)

        VStack(spacing: 0) {
            hubTopBar(theme: theme)

            Divider()
                .overlay(theme.border)

            switch appState.selectedStudyTab {
            case .dailyReview:
                dailyReviewerView(theme: theme)
            case .stagingQueue:
                cardStagingQueueView(theme: theme)
            case .masteryDashboard:
                masteryDashboardView(theme: theme)
            }
        }
        .background(theme.canvas)
        .onChange(of: appState.dailyQueue.first?.id) { _, _ in
            isAnswerRevealed = false
            selectedConfidence = nil
            isAnchorExpanded = false
            cardShownAt = Date()
        }
    }

    // MARK: - Clean Top Segmented Switcher (`Review` · `Staging` · `Progress`)

    private func hubTopBar(theme: ThemePalette) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 2) {
                studySegment(.dailyReview, count: appState.dailyQueue.count > 0 ? appState.dailyQueue.count : nil, tint: (theme.emeraldInk, theme.emeraldBg), theme: theme)
                studySegment(.stagingQueue, count: appState.stagedCards.count > 0 ? appState.stagedCards.count : nil, tint: (theme.amberInk, theme.amberBg), theme: theme)
                studySegment(.masteryDashboard, count: nil, tint: nil, theme: theme)
            }
            .padding(3)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(theme.cardMuted)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(theme.border, lineWidth: 0.75)
            )

            Spacer()

            if let summary = appState.masterySummary {
                Text("Avg retention \(OLNFormatters.percentage(summary.averageRetrievability))")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(theme.inkSecondary)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(theme.canvas)
    }

    private func studySegment(
        _ tab: StudyHubTab,
        count: Int?,
        tint: (Color, Color)?,
        theme: ThemePalette
    ) -> some View {
        let isSelected = appState.selectedStudyTab == tab
        return Button {
            withAnimation(.easeOut(duration: 0.14)) {
                appState.selectedStudyTab = tab
            }
        } label: {
            HStack(spacing: 6) {
                Text(tab.rawValue)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? theme.inkPrimary : theme.inkSecondary)

                if let count, let tint {
                    Text("\(count)")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(tint.0)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(tint.1))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                    .fill(isSelected ? theme.card : Color.clear)
                    .shadow(color: isSelected ? theme.cardShadow : Color.clear, radius: 2, y: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 1. Focused Serene Flashcard Reviewer (`maxWidth: 620`)

    private func dailyReviewerView(theme: ThemePalette) -> some View {
        ZStack {
            if let entry = appState.dailyQueue.first {
                ScrollView {
                    VStack(spacing: 18) {
                        // Quiet Session Progress Line
                        HStack {
                            Text("\(appState.dailyQueue.count) remaining")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(theme.inkSecondary)
                            if appState.completedReviewsToday > 0 {
                                Text("·")
                                    .foregroundStyle(theme.inkTertiary)
                                Text("\(appState.completedReviewsToday) reviewed")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(theme.inkTertiary)
                            }
                            Spacer()
                            if entry.studyItem.enrollmentStatus == .leech || entry.studyItem.fsrs.lapses >= 4 {
                                SoftBadge(text: "Frequent lapse", ink: theme.coralInk, background: theme.coralBg)
                            }
                        }

                        // Subtle Stale Notice (only if backing source changed)
                        if entry.studyItem.stalenessStatus.requiresReview {
                            HStack(spacing: 10) {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(theme.indigoInk)
                                Text("The source passage for this card changed upstream.")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(theme.inkPrimary)
                                Spacer()
                                Button("Review Update") {
                                    appState.openSourcesTab(.updates)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(theme.indigoBg)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(theme.indigoInk.opacity(0.24), lineWidth: 0.75)
                            )
                        }

                        // Centered Serene Flashcard
                        SurfaceCard(padding: 30, cornerRadius: 16) {
                            VStack(alignment: .leading, spacing: 22) {
                                // Subtle Concept Label
                                HStack(spacing: 8) {
                                    if let primaryConcept = entry.conceptNames.first {
                                        Text(primaryConcept)
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundStyle(theme.accent)
                                    }
                                    if entry.conceptNames.first != nil {
                                        Text("·")
                                            .foregroundStyle(theme.inkTertiary)
                                    }
                                    Text(OLNTheme.label(for: entry.studyItem.itemType))
                                        .font(.system(size: 12))
                                        .foregroundStyle(theme.inkTertiary)
                                    Spacer()
                                }

                                // Bold Readable Prompt
                                Text(renderPromptMarkdown(entry.studyItem, revealed: isAnswerRevealed))
                                    .font(.system(size: 19, weight: .semibold))
                                    .foregroundStyle(theme.inkPrimary)
                                    .lineSpacing(6)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.vertical, 6)

                                if !isAnswerRevealed {
                                    Divider()
                                        .overlay(theme.border)

                                    // Clean Optional Confidence Row
                                    HStack(spacing: 8) {
                                        Text("Confidence")
                                            .font(.system(size: 12))
                                            .foregroundStyle(theme.inkTertiary)
                                        confidenceChip(label: "Low", value: 0.25, ink: theme.coralInk, bg: theme.coralBg, theme: theme)
                                        confidenceChip(label: "Medium", value: 0.60, ink: theme.amberInk, bg: theme.amberBg, theme: theme)
                                        confidenceChip(label: "High", value: 0.95, ink: theme.emeraldInk, bg: theme.emeraldBg, theme: theme)
                                        Spacer()
                                    }

                                    // Show Answer CTA
                                    HStack {
                                        Spacer()
                                        Button {
                                            withAnimation(.easeInOut(duration: 0.16)) {
                                                isAnswerRevealed = true
                                            }
                                        } label: {
                                            HStack(spacing: 8) {
                                                Text("Show Answer")
                                                    .font(.system(size: 13.5, weight: .semibold))
                                                Text("Space")
                                                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(
                                                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                            .fill(Color.white.opacity(0.20))
                                                    )
                                            }
                                            .foregroundStyle(Color.white)
                                            .padding(.horizontal, 22)
                                            .padding(.vertical, 10)
                                            .background(
                                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                    .fill(theme.accentFill)
                                            )
                                        }
                                        .buttonStyle(.plain)
                                        .keyboardShortcut(.space, modifiers: [])
                                        Spacer()
                                    }
                                    .padding(.top, 4)
                                } else {
                                    // Smooth Revealed Answer
                                    Divider()
                                        .overlay(theme.border)

                                    VStack(alignment: .leading, spacing: 8) {
                                        Text("ANSWER")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(theme.emeraldInk)
                                            .tracking(0.6)

                                        Text(renderMarkdown(entry.studyItem.answerMarkdown))
                                            .font(.system(size: 15.5))
                                            .foregroundStyle(theme.inkPrimary)
                                            .lineSpacing(5.5)
                                            .textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .padding(16)
                                    .background(
                                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                                            .fill(theme.emeraldBg.opacity(theme.isDark ? 0.55 : 0.7))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                                            .strokeBorder(theme.emeraldInk.opacity(0.22), lineWidth: 0.75)
                                    )

                                    // Collapsible Source Quote
                                    if let anchor = entry.anchors.first {
                                        DisclosureGroup(isExpanded: $isAnchorExpanded) {
                                            VStack(alignment: .leading, spacing: 8) {
                                                Text("“\(anchor.quoteExact)”")
                                                    .font(.system(size: 12.5))
                                                    .foregroundStyle(theme.inkSecondary)
                                                    .lineSpacing(4)
                                                    .textSelection(.enabled)
                                                HStack {
                                                    Text(anchor.headingPath)
                                                        .font(.system(size: 11))
                                                        .foregroundStyle(theme.inkTertiary)
                                                        .lineLimit(1)
                                                    Spacer()
                                                    Button("Open Source") {
                                                        Task { await appState.inspectAnchor(anchorID: anchor.id, openInSheet: true) }
                                                    }
                                                    .buttonStyle(.plain)
                                                    .font(.system(size: 11.5, weight: .medium))
                                                    .foregroundStyle(theme.accent)
                                                }
                                            }
                                            .padding(.top, 8)
                                        } label: {
                                            Text("Source passage")
                                                .font(.system(size: 12, weight: .medium))
                                                .foregroundStyle(theme.inkSecondary)
                                        }
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 9)
                                        .background(
                                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                                .fill(theme.cardMuted.opacity(0.65))
                                        )
                                    }

                                    // 4 Refined Rating Buttons with Intervals
                                    HStack(spacing: 10) {
                                        ratingButton(for: entry, rating: .again, shortcut: "1", title: "Again", ink: theme.coralInk, bg: theme.coralBg, theme: theme)
                                        ratingButton(for: entry, rating: .hard, shortcut: "2", title: "Hard", ink: theme.amberInk, bg: theme.amberBg, theme: theme)
                                        ratingButton(for: entry, rating: .good, shortcut: "3", title: "Good", ink: theme.emeraldInk, bg: theme.emeraldBg, theme: theme)
                                        ratingButton(for: entry, rating: .easy, shortcut: "4", title: "Easy", ink: theme.blueInk, bg: theme.blueBg, theme: theme)
                                    }
                                    .padding(.top, 4)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.top, 36)
                    .padding(.bottom, 44)
                    .frame(maxWidth: 620)
                    .frame(maxWidth: .infinity)
                }
            } else {
                // Queue Complete
                VStack(spacing: 14) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 40))
                        .foregroundStyle(theme.emeraldInk)
                    Text("All caught up")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(theme.inkPrimary)
                    Text("You completed \(appState.completedReviewsToday) review\(appState.completedReviewsToday == 1 ? "" : "s") this session.")
                        .font(.system(size: 13.5))
                        .foregroundStyle(theme.inkSecondary)
                    HStack(spacing: 10) {
                        if !appState.stagedCards.isEmpty {
                            Button("Review Staging (\(appState.stagedCards.count))") {
                                appState.selectedStudyTab = .stagingQueue
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        Button("View Progress") {
                            appState.selectedStudyTab = .masteryDashboard
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.top, 4)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func confidenceChip(
        label: String,
        value: Double,
        ink: Color,
        bg: Color,
        theme: ThemePalette
    ) -> some View {
        let selected = selectedConfidence == value
        return Button {
            selectedConfidence = selected ? nil : value
        } label: {
            Text(label)
                .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? ink : theme.inkSecondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4.5)
                .background(
                    Capsule(style: .continuous)
                        .fill(selected ? bg : theme.cardMuted)
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(selected ? ink.opacity(0.4) : theme.border, lineWidth: 0.75)
                )
        }
        .buttonStyle(.plain)
    }

    private func ratingButton(
        for entry: DailyReviewQueueCard,
        rating: ReviewRating,
        shortcut: KeyEquivalent,
        title: String,
        ink: Color,
        bg: Color,
        theme: ThemePalette
    ) -> some View {
        let preview = entry.intervalPreviews.first(where: { $0.rating == rating })
        let intervalLabel = preview.map { OLNFormatters.intervalDays($0.scheduledDays) } ?? "—"

        return Button {
            let durationMs = max(250, Int(Date().timeIntervalSince(cardShownAt) * 1000))
            let conf = selectedConfidence
            Task {
                await appState.commitCardReview(
                    studyItemID: entry.studyItem.id,
                    rating: rating,
                    preConfidence: conf,
                    durationMs: durationMs
                )
            }
        } label: {
            VStack(spacing: 4) {
                HStack(spacing: 5) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(ink)
                    KeycapBadge("\(rating.rawValue)")
                }
                Text(intervalLabel)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(theme.inkSecondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(bg)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(ink.opacity(0.24), lineWidth: 0.85)
            )
        }
        .buttonStyle(.plain)
        .keyboardShortcut(shortcut, modifiers: [])
    }

    // MARK: - 2. Card Staging Queue

    private func cardStagingQueueView(theme: ThemePalette) -> some View {
        VStack(spacing: 0) {
            if appState.stagedCards.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "rectangle.stack")
                        .font(.system(size: 30))
                        .foregroundStyle(theme.inkTertiary)
                    Text("No cards awaiting review")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(theme.inkPrimary)
                    Text("Draft flashcards from Sources or Ask to review and approve them here.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(theme.inkSecondary)
                    if let source = appState.sources.first {
                        Button("Draft Cards from Source") {
                            Task { await appState.draftFlashcards(sourceID: source.id, targetCardCount: 4) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(appState.isDraftingCards)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text("Review drafted cards before adding them to your schedule.")
                                .font(.system(size: 12.5))
                                .foregroundStyle(theme.inkSecondary)
                            Spacer()
                            if let source = appState.sources.first {
                                Button("Draft More") {
                                    Task { await appState.draftFlashcards(sourceID: source.id, targetCardCount: 4) }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(appState.isDraftingCards)
                            }
                        }

                        LazyVStack(spacing: 12) {
                            ForEach(appState.stagedCards) { card in
                                stagedCardRow(card, theme: theme)
                            }
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 20)
                    .frame(maxWidth: 740)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .onAppear {
            if selectedStagedID == nil {
                selectedStagedID = appState.stagedCards.first?.id
            }
        }
        .focusable(interactions: .activate)
        .onKeyPress(characters: CharacterSet(charactersIn: "aexAEX")) { press in
            guard editingStagedID == nil,
                  let card = appState.stagedCards.first(where: { $0.id == selectedStagedID }) ?? appState.stagedCards.first
            else { return .ignored }
            switch press.characters.lowercased() {
            case "a":
                Task { await appState.approveStagedCard(card.id) }
                return .handled
            case "e":
                editingStagedID = card.id
                editPromptDraft = card.promptMarkdown
                editAnswerDraft = card.answerMarkdown
                return .handled
            case "x":
                Task { await appState.rejectStagedCard(card.id) }
                return .handled
            default:
                return .ignored
            }
        }
    }

    private func stagedCardRow(_ card: StudyItem, theme: ThemePalette) -> some View {
        let isEditing = editingStagedID == card.id
        let isSelected = selectedStagedID == card.id
        let conceptNames = card.conceptIDs.compactMap { cid in
            appState.concepts.first(where: { $0.id == cid })?.canonicalName
        }

        return SurfaceCard(padding: 18, cornerRadius: 12) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    if let firstConcept = conceptNames.first {
                        Text(firstConcept)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(theme.accent)
                    }
                    Text(OLNTheme.label(for: card.itemType))
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.inkTertiary)
                    Spacer()
                    if card.qualityLintIssues.isEmpty {
                        SoftBadge(text: "Clear prompt", ink: theme.emeraldInk, background: theme.emeraldBg)
                    } else {
                        SoftBadge(text: "Needs refinement", systemImage: "exclamationmark.circle", ink: theme.coralInk, background: theme.coralBg)
                    }
                }

                if !card.qualityLintIssues.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(card.qualityLintIssues, id: \.code) { issue in
                            Text("• \(issue.message)")
                                .font(.system(size: 11.5))
                                .foregroundStyle(theme.coralInk)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(theme.coralBg)
                    )
                }

                if isEditing {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Prompt")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(theme.inkSecondary)
                        TextEditor(text: $editPromptDraft)
                            .font(.system(size: 13))
                            .scrollContentBackground(.hidden)
                            .padding(8)
                            .frame(height: 66)
                            .background(RoundedRectangle(cornerRadius: 8).fill(theme.editorSurface))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(theme.border))

                        Text("Answer")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(theme.inkSecondary)
                        TextEditor(text: $editAnswerDraft)
                            .font(.system(size: 13))
                            .scrollContentBackground(.hidden)
                            .padding(8)
                            .frame(height: 76)
                            .background(RoundedRectangle(cornerRadius: 8).fill(theme.editorSurface))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(theme.border))
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(renderMarkdown(card.promptMarkdown))
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(theme.inkPrimary)
                        Text(renderMarkdown(card.answerMarkdown))
                            .font(.system(size: 13))
                            .foregroundStyle(theme.inkSecondary)
                            .lineSpacing(3.5)
                            .padding(11)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(theme.cardMuted.opacity(0.65))
                            )
                    }
                }

                Divider()
                    .overlay(theme.border)

                HStack(spacing: 8) {
                    if isEditing {
                        Button("Save & Approve") {
                            let p = editPromptDraft
                            let a = editAnswerDraft
                            editingStagedID = nil
                            Task { await appState.editAndApproveStagedCard(card.id, prompt: p, answer: a) }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button("Cancel") {
                            editingStagedID = nil
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    } else {
                        Button {
                            Task { await appState.approveStagedCard(card.id) }
                        } label: {
                            HStack(spacing: 5) {
                                Text("Approve")
                                KeycapBadge("A")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button {
                            editingStagedID = card.id
                            editPromptDraft = card.promptMarkdown
                            editAnswerDraft = card.answerMarkdown
                        } label: {
                            HStack(spacing: 5) {
                                Text("Edit")
                                KeycapBadge("E")
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        if let anchorID = card.anchorIDs.first {
                            Button("Source") {
                                Task { await appState.inspectAnchor(anchorID: anchorID, openInSheet: true) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        Spacer()

                        Button {
                            Task { await appState.rejectStagedCard(card.id) }
                        } label: {
                            Text("Dismiss")
                                .font(.system(size: 12))
                                .foregroundStyle(theme.coralInk)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isSelected ? theme.accent.opacity(0.45) : Color.clear, lineWidth: 1.2)
        )
        .onTapGesture {
            selectedStagedID = card.id
        }
    }

    // MARK: - 3. Progress Dashboard

    private func masteryDashboardView(theme: ThemePalette) -> some View {
        ScrollView {
            if let summary = appState.masterySummary {
                VStack(alignment: .leading, spacing: 18) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 5), spacing: 12) {
                        masteryKPI(title: "Mastered", count: summary.masteredCount, dot: OLNTheme.masteredEmerald, ink: theme.emeraldInk, theme: theme)
                        masteryKPI(title: "Consolidating", count: summary.consolidatingCount, dot: OLNTheme.consolidatingAmber, ink: theme.amberInk, theme: theme)
                        masteryKPI(title: "Fragile", count: summary.fragileCount, dot: OLNTheme.fragileCoral, ink: theme.coralInk, theme: theme)
                        masteryKPI(title: "Unexplored", count: summary.unexploredCount, dot: OLNTheme.unexploredSlate, ink: theme.slateInk, theme: theme)
                        masteryKPI(title: "Needs Update", count: summary.staleConceptCount, dot: OLNTheme.staleIndigo, ink: theme.indigoInk, theme: theme)
                    }

                    HStack(alignment: .top, spacing: 14) {
                        // 7-Day Review Forecast
                        SurfaceCard(padding: 18, cornerRadius: 12) {
                            VStack(alignment: .leading, spacing: 14) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("7-Day Review Forecast")
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(theme.inkPrimary)
                                        Text("\(summary.forecast30DayReviews.reduce(0, +)) reviews scheduled over 30 days")
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(theme.inkSecondary)
                                    }
                                    Spacer()
                                    SoftBadge(text: "\(summary.dueTodayCount) due today", ink: theme.emeraldInk, background: theme.emeraldBg)
                                }

                                let days = summary.forecast7DayReviews.isEmpty ? [0, 0, 0, 0, 0, 0, 0] : summary.forecast7DayReviews
                                let maxVal = max(1, days.max() ?? 1)

                                HStack(alignment: .bottom, spacing: 12) {
                                    ForEach(Array(days.enumerated()), id: \.offset) { offset, count in
                                        VStack(spacing: 6) {
                                            Text("\(count)")
                                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                                                .foregroundStyle(offset == 0 ? theme.accent : theme.inkTertiary)

                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .fill(offset == 0 ? theme.accentFill : theme.accentFill.opacity(0.35))
                                                .frame(height: max(6, CGFloat(count) / CGFloat(maxVal) * 108))

                                            Text(offset == 0 ? "Today" : "+\(offset)d")
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(theme.inkSecondary)
                                        }
                                        .frame(maxWidth: .infinity)
                                    }
                                }
                                .frame(height: 148, alignment: .bottom)
                            }
                        }

                        // Study Goals & Calibration
                        SurfaceCard(padding: 18, cornerRadius: 12) {
                            VStack(alignment: .leading, spacing: 14) {
                                Text("Study Goals")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(theme.inkPrimary)

                                if let brier = summary.rollingBrierScore {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("CONFIDENCE CALIBRATION")
                                            .font(.system(size: 9.5, weight: .semibold))
                                            .foregroundStyle(theme.inkTertiary)
                                            .tracking(0.5)
                                        HStack(spacing: 8) {
                                            Text(String(format: "%.2f", brier))
                                                .font(.system(size: 20, weight: .bold, design: .rounded))
                                                .foregroundStyle(theme.inkPrimary)
                                            SoftBadge(
                                                text: brier <= 0.18 ? "Well calibrated" : "Needs calibration",
                                                ink: brier <= 0.18 ? theme.emeraldInk : theme.amberInk,
                                                background: brier <= 0.18 ? theme.emeraldBg : theme.amberBg
                                            )
                                        }
                                    }
                                    Divider().overlay(theme.border)
                                }

                                if let nb = appState.activeNotebook {
                                    VStack(alignment: .leading, spacing: 8) {
                                        HStack {
                                            Text("Target retention")
                                                .font(.system(size: 12, weight: .medium))
                                                .foregroundStyle(theme.inkSecondary)
                                            Spacer()
                                            Text(OLNFormatters.percentage(nb.defaultTargetRetention))
                                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                                .foregroundStyle(theme.inkPrimary)
                                        }
                                        Slider(
                                            value: Binding(
                                                get: { nb.defaultTargetRetention },
                                                set: { val in
                                                    Task { await appState.updateActiveNotebookSettings(targetRetention: val) }
                                                }
                                            ),
                                            in: 0.80...0.95,
                                            step: 0.01
                                        )
                                        .controlSize(.small)

                                        Stepper(
                                            "Daily new cards: \(nb.dailyNewCardLimit)",
                                            value: Binding(
                                                get: { nb.dailyNewCardLimit },
                                                set: { cap in
                                                    Task { await appState.updateActiveNotebookSettings(dailyNewLimit: cap) }
                                                }
                                            ),
                                            in: 1...50
                                        )
                                        .font(.system(size: 12))
                                        .foregroundStyle(theme.inkPrimary)
                                        .controlSize(.small)
                                    }
                                }
                            }
                        }
                        .frame(width: 300)
                    }

                    // Up Next Frontier
                    SurfaceCard(padding: 18, cornerRadius: 12) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Up Next")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(theme.inkPrimary)

                            if summary.frontier.isEmpty {
                                Text("All concepts are currently in good shape.")
                                    .font(.system(size: 13))
                                    .foregroundStyle(theme.inkSecondary)
                            } else {
                                VStack(spacing: 8) {
                                    ForEach(summary.frontier) { item in
                                        Button {
                                            Task { await appState.handleFrontierTap(item) }
                                        } label: {
                                            HStack(spacing: 12) {
                                                Circle()
                                                    .fill(OLNTheme.color(for: item.masteryState))
                                                    .frame(width: 8.5, height: 8.5)
                                                    .overlay(
                                                        Circle()
                                                            .strokeBorder(
                                                                item.hasStaleAnchors ? OLNTheme.staleIndigo : Color.clear,
                                                                lineWidth: 2
                                                            )
                                                            .frame(width: 14, height: 14)
                                                    )

                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text(item.conceptName)
                                                        .font(.system(size: 13, weight: .semibold))
                                                        .foregroundStyle(theme.inkPrimary)
                                                    Text(frontierReasonLabel(item.reason))
                                                        .font(.system(size: 11.5))
                                                        .foregroundStyle(theme.inkSecondary)
                                                }

                                                Spacer()

                                                if item.dueCardCount > 0 {
                                                    SoftBadge(text: "\(item.dueCardCount) due", ink: theme.amberInk, background: theme.amberBg)
                                                }

                                                Image(systemName: "chevron.right")
                                                    .font(.system(size: 11, weight: .medium))
                                                    .foregroundStyle(theme.inkTertiary)
                                            }
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 10)
                                            .background(
                                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                                    .fill(theme.cardMuted.opacity(0.6))
                                            )
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
                .frame(maxWidth: 920)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func masteryKPI(title: String, count: Int, dot: Color, ink: Color, theme: ThemePalette) -> some View {
        SurfaceCard(padding: 14, cornerRadius: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(dot)
                        .frame(width: 7, height: 7)
                    Text(title)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(theme.inkSecondary)
                        .lineLimit(1)
                }
                Text("\(count)")
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .foregroundStyle(count > 0 ? ink : theme.inkTertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func frontierReasonLabel(_ reason: StudyFrontierReason) -> String {
        switch reason {
        case .staleMasteredConcept: return "Source changed upstream — verify knowledge"
        case .weakPrerequisite: return "Foundational concept blocking downstream topics"
        case .dueHighValueReview: return "Scheduled review ready"
        }
    }

    private func renderPromptMarkdown(_ item: StudyItem, revealed: Bool) -> AttributedString {
        var text = item.promptMarkdown
        if item.itemType == .flashcardCloze {
            if let regex = try? NSRegularExpression(pattern: #"\{\{c\d+::([^}]+)\}\}"#) {
                let ns = text as NSString
                let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed()
                for match in matches {
                    guard let whole = Range(match.range, in: text),
                          let inner = Range(match.range(at: 1), in: text) else { continue }
                    let replacement = revealed ? "**\(text[inner])**" : "[ ••• ]"
                    text.replaceSubrange(whole, with: replacement)
                }
            }
        }
        return renderMarkdown(text)
    }

    private func renderMarkdown(_ text: String) -> AttributedString {
        (try? AttributedString(
            markdown: text,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(text)
    }
}
