import CoreEngine
import CoreModels
import StudyGraphEngine
import SwiftUI

struct StudyHubView: View {
    @Bindable var appState: AppState

    // Reviewer state
    @State private var isAnswerRevealed: Bool = false
    @State private var selectedConfidence: Double? = nil
    @State private var isAnchorExpanded: Bool = true
    @State private var cardShownAt: Date = Date()

    // Staging Queue state
    @State private var selectedStagedID: ULID?
    @State private var editingStagedID: ULID?
    @State private var editPromptDraft: String = ""
    @State private var editAnswerDraft: String = ""

    var body: some View {
        VStack(spacing: 0) {
            hubTopBar
            Divider()

            switch appState.selectedStudyTab {
            case .dailyReview:
                dailyReviewerView
            case .stagingQueue:
                cardStagingQueueView
            case .masteryDashboard:
                masteryDashboardView
            }
        }
        .onChange(of: appState.dailyQueue.first?.id) { _, _ in
            isAnswerRevealed = false
            selectedConfidence = nil
            cardShownAt = Date()
        }
    }

    // MARK: - Top Tab Switcher Bar

    private var hubTopBar: some View {
        HStack(spacing: 12) {
            Picker("Study Hub", selection: $appState.selectedStudyTab) {
                Text("Daily FSRS-6 Review (\(appState.dailyQueue.count))").tag(StudyHubTab.dailyReview)
                Text("Card Staging Queue (\(appState.stagedCards.count))").tag(StudyHubTab.stagingQueue)
                Text("Mastery Dashboard").tag(StudyHubTab.masteryDashboard)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 500)

            Spacer()

            if let summary = appState.masterySummary {
                HStack(spacing: 8) {
                    PillBadge(
                        text: "Avg R \(OLNFormatters.percentage(summary.averageRetrievability))",
                        systemImage: "brain",
                        tint: OLNTheme.masteredEmerald
                    )
                    if let brier = summary.rollingBrierScore {
                        PillBadge(
                            text: String(format: "Brier %.2f", brier),
                            systemImage: "target",
                            tint: brier <= 0.18 ? OLNTheme.masteredEmerald : OLNTheme.consolidatingAmber
                        )
                    }
                    PillBadge(
                        text: "0 ms Local FSRS-6",
                        tint: OLNTheme.pinnedTierBlue
                    )
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(OLNTheme.cardBackground)
    }

    // MARK: - 1. FSRS-6 Daily Interleaved Reviewer

    private var dailyReviewerView: some View {
        ZStack {
            if let entry = appState.dailyQueue.first {
                ScrollView {
                    VStack(spacing: 16) {
                        // Session Progress Header
                        HStack(spacing: 12) {
                            Label("\(appState.dailyQueue.count) due remaining", systemImage: "flame.fill")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(OLNTheme.consolidatingAmber)
                            Text("·")
                                .foregroundStyle(.tertiary)
                            Text("\(appState.completedReviewsToday) completed this session")
                                .font(.system(size: 12.5))
                                .foregroundStyle(.secondary)
                            Spacer()
                            if let nb = appState.activeNotebook {
                                PillBadge(
                                    text: "Target \(OLNFormatters.percentage(nb.defaultTargetRetention)) · Cap \(nb.dailyNewCardLimit)/d",
                                    tint: OLNTheme.unexploredSlate
                                )
                            }
                            PillBadge(text: "Interleaved", systemImage: "shuffle", tint: OLNTheme.pinnedTierBlue)
                        }

                        // Stale Warning Banner if Backing Anchor Changed Upstream
                        if entry.studyItem.stalenessStatus.requiresReview {
                            HStack(spacing: 10) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(OLNTheme.staleIndigo)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Upstream Documentation Changed for This Card")
                                        .font(.system(size: 12.5, weight: .bold))
                                    Text("This card's supporting passage drifted below 85% W3C similarity. Review the side-by-side diff before trusting this answer.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Inspect Upstream Diff") {
                                    appState.selectedSection = .diffs
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(OLNTheme.staleIndigo)
                                .controlSize(.small)
                            }
                            .padding(12)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(OLNTheme.staleIndigo.opacity(0.10))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(OLNTheme.staleIndigo.opacity(0.4), lineWidth: 1)
                            )
                        }

                        // Flashcard Main Surface
                        SurfaceCard(padding: 22) {
                            VStack(alignment: .leading, spacing: 16) {
                                // Card Metadata Strip
                                HStack(spacing: 6) {
                                    ForEach(entry.conceptNames, id: \.self) { name in
                                        PillBadge(text: name, systemImage: "tag.fill", tint: OLNTheme.pinnedTierBlue)
                                    }
                                    PillBadge(text: OLNTheme.label(for: entry.studyItem.itemType), tint: OLNTheme.unexploredSlate)
                                    PillBadge(text: entry.studyItem.bloomLevel.rawValue.capitalized, tint: OLNTheme.userNotePurple)

                                    if entry.studyItem.enrollmentStatus == .leech || entry.studyItem.fsrs.lapses >= 3 {
                                        PillBadge(
                                            text: entry.studyItem.fsrs.lapses >= 4 ? "Leech (≥4 lapses)" : "Leech Risk (\(entry.studyItem.fsrs.lapses) lapses)",
                                            systemImage: "exclamationmark.circle.fill",
                                            tint: OLNTheme.fragileCoral,
                                            filled: true
                                        )
                                    }

                                    Spacer()

                                    Text("S = \(String(format: "%.1fd", entry.studyItem.fsrs.stability)) · R = \(OLNFormatters.percentage(entry.retrievabilityNow))")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }

                                // Prompt
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("PROMPT")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(.tertiary)
                                    Text(renderPromptMarkdown(entry.studyItem, revealed: isAnswerRevealed))
                                        .font(.system(size: 18, weight: .semibold))
                                        .lineSpacing(5)
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .padding(.vertical, 6)

                                // Optional Pre-Reveal Metacognitive Confidence Pills
                                if !isAnswerRevealed {
                                    Divider()
                                    HStack(spacing: 10) {
                                        Text("Pre-Reveal Confidence (optional · Brier calibration):")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        confidencePill(label: "Guess 25%", value: 0.25, tint: OLNTheme.fragileCoral)
                                        confidencePill(label: "Unsure 60%", value: 0.60, tint: OLNTheme.consolidatingAmber)
                                        confidencePill(label: "Certain 95%", value: 0.95, tint: OLNTheme.masteredEmerald)
                                        Spacer()
                                    }

                                    HStack {
                                        Spacer()
                                        Button {
                                            withAnimation(.easeInOut(duration: 0.15)) {
                                                isAnswerRevealed = true
                                            }
                                        } label: {
                                            HStack(spacing: 8) {
                                                Text("Reveal Answer")
                                                    .font(.system(size: 14, weight: .semibold))
                                                KeycapBadge("Space")
                                            }
                                            .padding(.horizontal, 18)
                                            .padding(.vertical, 6)
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .keyboardShortcut(.space, modifiers: [])
                                        Spacer()
                                    }
                                    .padding(.top, 6)
                                } else {
                                    // Revealed Answer
                                    Divider()
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text("ANSWER")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(OLNTheme.masteredEmerald)
                                        Text(renderMarkdown(entry.studyItem.answerMarkdown))
                                            .font(.system(size: 15.5))
                                            .lineSpacing(4.5)
                                            .textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .padding(14)
                                    .background(
                                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            .fill(OLNTheme.masteredEmerald.opacity(0.08))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            .strokeBorder(OLNTheme.masteredEmerald.opacity(0.28), lineWidth: 0.8)
                                    )

                                    // Collapsible Verified SourceAnchor Quote + 1-Click Jump
                                    if let anchor = entry.anchors.first {
                                        DisclosureGroup(isExpanded: $isAnchorExpanded) {
                                            VStack(alignment: .leading, spacing: 8) {
                                                Text("“\(anchor.quoteExact)”")
                                                    .font(.system(size: 12.5))
                                                    .foregroundStyle(.secondary)
                                                    .textSelection(.enabled)
                                                HStack {
                                                    Text(anchor.headingPath)
                                                        .font(.system(size: 11, design: .monospaced))
                                                        .foregroundStyle(.tertiary)
                                                    Spacer()
                                                    Button {
                                                        Task { await appState.inspectAnchor(anchorID: anchor.id, openInSheet: true) }
                                                    } label: {
                                                        Label("Jump to Source (<100 ms)", systemImage: "arrow.up.right.square")
                                                    }
                                                    .buttonStyle(.bordered)
                                                    .controlSize(.small)
                                                }
                                            }
                                            .padding(.top, 6)
                                        } label: {
                                            HStack(spacing: 6) {
                                                Image(systemName: anchor.anchorStatus.requiresReview ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                                                    .foregroundStyle(anchor.anchorStatus.requiresReview ? OLNTheme.staleIndigo : OLNTheme.masteredEmerald)
                                                Text("Verified W3C Source Anchor")
                                                    .font(.system(size: 12, weight: .semibold))
                                                PillBadge(
                                                    text: anchor.anchorStatus.requiresReview ? "Stale" : "Intact",
                                                    tint: anchor.anchorStatus.requiresReview ? OLNTheme.staleIndigo : OLNTheme.masteredEmerald
                                                )
                                            }
                                        }
                                        .padding(10)
                                        .background(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .fill(OLNTheme.editorBackground)
                                        )
                                    }

                                    // 4 FSRS-6 Rating Buttons with Live Interval Previews (Keyboard 1 / 2 / 3 / 4)
                                    Divider()
                                    HStack(spacing: 10) {
                                        ratingButton(for: entry, rating: .again, shortcut: "1", title: "Again", tint: OLNTheme.fragileCoral)
                                        ratingButton(for: entry, rating: .hard, shortcut: "2", title: "Hard", tint: OLNTheme.consolidatingAmber)
                                        ratingButton(for: entry, rating: .good, shortcut: "3", title: "Good", tint: OLNTheme.masteredEmerald)
                                        ratingButton(for: entry, rating: .easy, shortcut: "4", title: "Easy", tint: OLNTheme.pinnedTierBlue)
                                    }
                                }
                            }
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: 820)
                    .frame(maxWidth: .infinity)
                }
            } else {
                // Daily Queue Complete
                VStack(spacing: 14) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(OLNTheme.masteredEmerald)
                    Text("Daily FSRS-6 Queue Complete")
                        .font(.title2.bold())
                    Text("You've completed \(appState.completedReviewsToday) review(s) today with zero overdue debt.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        if !appState.stagedCards.isEmpty {
                            Button("Review Card Staging Queue (\(appState.stagedCards.count))") {
                                appState.selectedStudyTab = .stagingQueue
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        Button("Open Mastery Dashboard") {
                            appState.selectedStudyTab = .masteryDashboard
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func confidencePill(label: String, value: Double, tint: Color) -> some View {
        let selected = selectedConfidence == value
        return Button {
            selectedConfidence = selected ? nil : value
        } label: {
            Text(label)
                .font(.system(size: 11.5, weight: .semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .foregroundStyle(selected ? Color.white : tint)
                .background(
                    Capsule(style: .continuous)
                        .fill(selected ? tint : tint.opacity(0.12))
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(tint.opacity(0.35), lineWidth: 0.8)
                )
        }
        .buttonStyle(.plain)
    }

    private func ratingButton(
        for entry: DailyReviewQueueCard,
        rating: ReviewRating,
        shortcut: KeyEquivalent,
        title: String,
        tint: Color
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
                    KeycapBadge("\(rating.rawValue)")
                    Text(title)
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(tint)
                }
                Text(intervalLabel)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(tint.opacity(0.11))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(tint.opacity(0.38), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .keyboardShortcut(shortcut, modifiers: [])
    }

    // MARK: - 2. Human-Gated Card Staging Queue

    private var cardStagingQueueView: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.rectangle.stack.fill")
                    .foregroundStyle(OLNTheme.consolidatingAmber)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Human-Gated Card Staging Queue (\(appState.stagedCards.count) pending)")
                        .font(.system(size: 13.5, weight: .bold))
                    Text("AI-drafted cards never enter active FSRS-6 until ratified. Matuschak 5-criteria quality lint scores highlight vague or oversized prompts.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let source = appState.sources.first {
                    Button {
                        Task { await appState.draftFlashcards(sourceID: source.id, targetCardCount: 4) }
                    } label: {
                        Label("Draft Cards from Source", systemImage: "wand.and.stars")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(appState.isDraftingCards)
                }
            }
            .padding(14)
            .background(OLNTheme.windowBackground)

            Divider()

            if appState.stagedCards.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 32))
                        .foregroundStyle(.tertiary)
                    Text("Staging Queue Empty")
                        .font(.headline)
                    Text("Draft flashcards from Sources & Reader or Grounded Q&A to inspect and activate them here.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(appState.stagedCards) { card in
                            stagedCardRow(card)
                        }
                    }
                    .padding(16)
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

    private func stagedCardRow(_ card: StudyItem) -> some View {
        let isEditing = editingStagedID == card.id
        let isSelected = selectedStagedID == card.id
        let lintColor: Color = card.qualityLintScore >= 0.85
            ? OLNTheme.masteredEmerald
            : (card.qualityLintScore >= 0.60 ? OLNTheme.consolidatingAmber : OLNTheme.fragileCoral)
        let conceptNames = card.conceptIDs.compactMap { cid in
            appState.concepts.first(where: { $0.id == cid })?.canonicalName
        }

        return SurfaceCard(padding: 15) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    PillBadge(
                        text: "Matuschak Lint \(OLNFormatters.percentage(card.qualityLintScore))",
                        systemImage: card.qualityLintIssues.isEmpty ? "checkmark.seal.fill" : "exclamationmark.triangle.fill",
                        tint: lintColor,
                        filled: !card.qualityLintIssues.isEmpty
                    )
                    PillBadge(text: OLNTheme.label(for: card.itemType), tint: OLNTheme.unexploredSlate)
                    PillBadge(text: card.bloomLevel.rawValue.capitalized, tint: OLNTheme.userNotePurple)
                    ForEach(conceptNames, id: \.self) { name in
                        PillBadge(text: name, tint: OLNTheme.pinnedTierBlue)
                    }
                    Spacer()
                }

                // Quality Lint Warning Badges
                if !card.qualityLintIssues.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(card.qualityLintIssues, id: \.code) { issue in
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: "exclamationmark.bubble.fill")
                                    .foregroundStyle(OLNTheme.fragileCoral)
                                    .font(.system(size: 11))
                                Text("[\(issue.code)] \(issue.message)")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(OLNTheme.fragileCoral)
                            }
                        }
                    }
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(OLNTheme.fragileCoral.opacity(0.09))
                    )
                }

                if isEditing {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("EDIT PROMPT")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.secondary)
                        TextEditor(text: $editPromptDraft)
                            .font(.system(size: 13))
                            .frame(height: 68)
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(OLNTheme.subtleBorder))

                        Text("EDIT ANSWER")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.secondary)
                        TextEditor(text: $editAnswerDraft)
                            .font(.system(size: 13))
                            .frame(height: 76)
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(OLNTheme.subtleBorder))
                    }
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(renderMarkdown(card.promptMarkdown))
                            .font(.system(size: 14, weight: .semibold))
                        Text(renderMarkdown(card.answerMarkdown))
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(OLNTheme.editorBackground)
                            )
                    }
                }

                Divider()

                HStack(spacing: 8) {
                    if isEditing {
                        Button("Save, Re-Lint & Activate") {
                            let p = editPromptDraft
                            let a = editAnswerDraft
                            editingStagedID = nil
                            Task { await appState.editAndApproveStagedCard(card.id, prompt: p, answer: a) }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(OLNTheme.masteredEmerald)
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
                                KeycapBadge("A")
                                Text("Activate")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(OLNTheme.masteredEmerald)
                        .controlSize(.small)

                        Button {
                            editingStagedID = card.id
                            editPromptDraft = card.promptMarkdown
                            editAnswerDraft = card.answerMarkdown
                        } label: {
                            HStack(spacing: 5) {
                                KeycapBadge("E")
                                Text("Edit & Activate")
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        if let anchorID = card.anchorIDs.first {
                            Button {
                                Task { await appState.inspectAnchor(anchorID: anchorID, openInSheet: true) }
                            } label: {
                                Label("Inspect Anchor", systemImage: "bookmark")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        Spacer()

                        Button {
                            Task { await appState.rejectStagedCard(card.id) }
                        } label: {
                            HStack(spacing: 5) {
                                KeycapBadge("X")
                                Text("Reject")
                            }
                        }
                        .buttonStyle(.bordered)
                        .tint(OLNTheme.fragileCoral)
                        .controlSize(.small)
                    }
                }
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor.opacity(0.45) : Color.clear, lineWidth: 1.5)
        )
        .onTapGesture {
            selectedStagedID = card.id
        }
    }

    // MARK: - 3. Notebook Mastery Dashboard

    private var masteryDashboardView: some View {
        ScrollView {
            if let summary = appState.masterySummary {
                VStack(alignment: .leading, spacing: 18) {
                    // Mastery Distribution Strip
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 5), spacing: 12) {
                        masteryKPI(title: "Mastered", count: summary.masteredCount, tint: OLNTheme.masteredEmerald, icon: "checkmark.seal.fill")
                        masteryKPI(title: "Consolidating", count: summary.consolidatingCount, tint: OLNTheme.consolidatingAmber, icon: "chart.line.uptrend.xyaxis")
                        masteryKPI(title: "Fragile", count: summary.fragileCount, tint: OLNTheme.fragileCoral, icon: "exclamationmark.triangle.fill")
                        masteryKPI(title: "Unexplored", count: summary.unexploredCount, tint: OLNTheme.unexploredSlate, icon: "circle.dashed")
                        masteryKPI(title: "Stale Ring", count: summary.staleConceptCount, tint: OLNTheme.staleIndigo, icon: "arrow.triangle.2.circlepath")
                    }

                    HStack(alignment: .top, spacing: 16) {
                        // 7-Day Predicted Review Workload Bar Chart
                        SurfaceCard(padding: 16) {
                            VStack(alignment: .leading, spacing: 14) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("7-Day Predicted Review Workload")
                                            .font(.system(size: 14, weight: .bold))
                                        Text("Local FSRS-6 forecast · 30d total: \(summary.forecast30DayReviews.reduce(0, +)) reviews")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    PillBadge(
                                        text: "\(summary.dueTodayCount) due today",
                                        tint: OLNTheme.masteredEmerald
                                    )
                                }

                                let days = summary.forecast7DayReviews.isEmpty ? [0, 0, 0, 0, 0, 0, 0] : summary.forecast7DayReviews
                                let maxVal = max(1, days.max() ?? 1)

                                HStack(alignment: .bottom, spacing: 12) {
                                    ForEach(Array(days.enumerated()), id: \.offset) { offset, count in
                                        VStack(spacing: 6) {
                                            Text("\(count)")
                                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                                .foregroundStyle(offset == 0 ? OLNTheme.pinnedTierBlue : .secondary)

                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .fill(
                                                    offset == 0
                                                    ? OLNTheme.pinnedTierBlue
                                                    : OLNTheme.pinnedTierBlue.opacity(0.45)
                                                )
                                                .frame(height: max(8, CGFloat(count) / CGFloat(maxVal) * 115))

                                            Text(offset == 0 ? "Today" : "+\(offset)d")
                                                .font(.system(size: 10.5, weight: .medium))
                                                .foregroundStyle(.secondary)
                                        }
                                        .frame(maxWidth: .infinity)
                                    }
                                }
                                .frame(height: 155, alignment: .bottom)
                            }
                        }

                        // Brier Calibration + Anti-Burnout Controls
                        SurfaceCard(padding: 16) {
                            VStack(alignment: .leading, spacing: 14) {
                                Text("Calibration & Anti-Burnout Controls")
                                    .font(.system(size: 14, weight: .bold))

                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("ROLLING BRIER SCORE")
                                            .font(.system(size: 9.5, weight: .bold))
                                            .foregroundStyle(.tertiary)
                                        if let brier = summary.rollingBrierScore {
                                            HStack(spacing: 6) {
                                                Text(String(format: "%.3f", brier))
                                                    .font(.system(size: 22, weight: .bold, design: .monospaced))
                                                PillBadge(
                                                    text: brier <= 0.15 ? "Well-Calibrated" : (brier <= 0.25 ? "Moderate" : "Overconfident"),
                                                    tint: brier <= 0.15 ? OLNTheme.masteredEmerald : (brier <= 0.25 ? OLNTheme.consolidatingAmber : OLNTheme.fragileCoral)
                                                )
                                            }
                                        } else {
                                            Text("No confidence ratings yet")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                }

                                Divider()

                                if let nb = appState.activeNotebook {
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack {
                                            Text("Target Retention")
                                                .font(.system(size: 12, weight: .semibold))
                                            Spacer()
                                            Text(OLNFormatters.percentage(nb.defaultTargetRetention))
                                                .font(.system(size: 12, weight: .bold, design: .monospaced))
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
                                            "Daily New-Card Cap: \(nb.dailyNewCardLimit)/day",
                                            value: Binding(
                                                get: { nb.dailyNewCardLimit },
                                                set: { cap in
                                                    Task { await appState.updateActiveNotebookSettings(dailyNewLimit: cap) }
                                                }
                                            ),
                                            in: 1...50
                                        )
                                        .font(.system(size: 12))
                                        .controlSize(.small)
                                    }
                                }
                            }
                        }
                        .frame(width: 340)
                    }

                    // Clickable "What to Study Next" Frontier
                    SurfaceCard(padding: 16) {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Label("\"What to Study Next\" Frontier", systemImage: "scope")
                                    .font(.system(size: 14.5, weight: .bold))
                                Spacer()
                                Text("Ranked: Stale Mastered -> Weak Prerequisites -> Due High-Value")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            if summary.frontier.isEmpty {
                                Text("All concepts are currently up to date.")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            } else {
                                VStack(spacing: 8) {
                                    ForEach(summary.frontier) { item in
                                        Button {
                                            Task { await appState.handleFrontierTap(item) }
                                        } label: {
                                            HStack(spacing: 12) {
                                                Text("#\(item.priorityRank)")
                                                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                                                    .foregroundStyle(.secondary)
                                                    .frame(width: 24)

                                                Circle()
                                                    .fill(OLNTheme.color(for: item.masteryState))
                                                    .frame(width: 10, height: 10)
                                                    .overlay(
                                                        Circle()
                                                            .strokeBorder(
                                                                item.hasStaleAnchors ? OLNTheme.staleIndigo : Color.clear,
                                                                lineWidth: 2.5
                                                            )
                                                            .frame(width: 15, height: 15)
                                                    )

                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text(item.conceptName)
                                                        .font(.system(size: 13, weight: .semibold))
                                                        .foregroundStyle(.primary)
                                                    Text(frontierReasonLabel(item.reason))
                                                        .font(.caption)
                                                        .foregroundStyle(.secondary)
                                                }

                                                Spacer()

                                                if item.dueCardCount > 0 {
                                                    PillBadge(text: "\(item.dueCardCount) due", tint: OLNTheme.consolidatingAmber)
                                                }

                                                PillBadge(
                                                    text: item.recommendedCTA,
                                                    systemImage: "arrow.right",
                                                    tint: item.hasStaleAnchors ? OLNTheme.staleIndigo : OLNTheme.pinnedTierBlue
                                                )
                                            }
                                            .padding(10)
                                            .background(
                                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                    .fill(OLNTheme.editorBackground)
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
                        }
                    }
                }
                .padding(20)
            }
        }
    }

    private func masteryKPI(title: String, count: Int, tint: Color, icon: String) -> some View {
        SurfaceCard(padding: 13) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: icon)
                        .foregroundStyle(tint)
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                }
                Text("\(count)")
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func frontierReasonLabel(_ reason: StudyFrontierReason) -> String {
        switch reason {
        case .staleMasteredConcept: return "Upstream docs changed — verify mastery"
        case .weakPrerequisite: return "Weak foundational prerequisite blocking downstream concepts"
        case .dueHighValueReview: return "High-leverage due FSRS-6 review"
        }
    }

    private func renderPromptMarkdown(_ item: StudyItem, revealed: Bool) -> AttributedString {
        var text = item.promptMarkdown
        if item.itemType == .flashcardCloze {
            // Render `{{c1::answer}}` as `[ ... ]` before reveal, and `**answer**` after reveal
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
