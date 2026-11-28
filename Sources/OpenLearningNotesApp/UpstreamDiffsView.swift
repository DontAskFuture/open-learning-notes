import CoreEngine
import CoreModels
import SwiftUI

struct UpstreamDiffsView: View {
    @Bindable var appState: AppState
    @State private var editedPrompts: [ULID: String] = [:]
    @State private var editedAnswers: [ULID: String] = [:]

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            if appState.staleArtifacts.isEmpty && appState.staleNotes.isEmpty {
                emptyUpToDateView
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if !appState.staleArtifacts.isEmpty {
                            VStack(alignment: .leading, spacing: 12) {
                                HStack {
                                    Label("Stale Study Cards Pending Human Approval (\(appState.staleArtifacts.count))", systemImage: "rectangle.stack.badge.exclamationmark")
                                        .font(.system(size: 14, weight: .bold))
                                    Spacer()
                                    Text("Cards are never silently overwritten — review evidence diff & choose FSRS impact")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }

                                ForEach(appState.staleArtifacts) { diff in
                                    staleCardDiffView(diff)
                                }
                            }
                        }

                        if !appState.staleNotes.isEmpty {
                            VStack(alignment: .leading, spacing: 12) {
                                Label("Notes Citing Mutated Passages (\(appState.staleNotes.count))", systemImage: "doc.text.magnifyingglass")
                                    .font(.system(size: 14, weight: .bold))

                                ForEach(appState.staleNotes) { noteDiff in
                                    staleNoteDiffView(noteDiff)
                                }
                            }
                        }
                    }
                    .padding(20)
                }
            }
        }
    }

    // MARK: - Header Bar

    private var headerBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(OLNTheme.staleIndigo)
            VStack(alignment: .leading, spacing: 2) {
                Text("Upstream Diffs · Ping Staleness Inbox")
                    .font(.system(size: 15, weight: .bold))
                Text("Surgical W3C 3-tier fuzzy re-anchoring isolates only cards and notes whose cited section drifted below 85% similarity.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()

            Button {
                Task { await appState.simulateUpstreamDocEdit() }
            } label: {
                Label("Simulate Upstream Doc Edit (Demo)", systemImage: "wand.and.stars")
            }
            .buttonStyle(.bordered)
            .tint(OLNTheme.staleIndigo)
            .controlSize(.small)
            .disabled(appState.isPingingSources)

            Button {
                Task { await appState.pingAllSources() }
            } label: {
                Label("Ping All Docs", systemImage: "antenna.radiowaves.left.and.right")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(appState.isPingingSources)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(OLNTheme.cardBackground)
    }

    // MARK: - Stale Flashcard Side-by-Side Diff Card

    private func staleCardDiffView(_ diff: StaleArtifactDiff) -> some View {
        let itemID = diff.studyItem.id
        let patchDraft = appState.stalePatchDrafts[itemID]
        let isDrafting = appState.draftingPatchItemIDs.contains(itemID)

        let promptBinding = Binding<String>(
            get: { editedPrompts[itemID] ?? patchDraft?.patch.updatedPromptMarkdown ?? diff.studyItem.promptMarkdown },
            set: { editedPrompts[itemID] = $0 }
        )
        let answerBinding = Binding<String>(
            get: { editedAnswers[itemID] ?? patchDraft?.patch.updatedAnswerMarkdown ?? diff.studyItem.answerMarkdown },
            set: { editedAnswers[itemID] = $0 }
        )

        return SurfaceCard(padding: 16) {
            VStack(alignment: .leading, spacing: 14) {
                // Card & Source Metadata Strip
                HStack(spacing: 8) {
                    PillBadge(
                        text: diff.anchor.anchorStatus == .sourceRemoved ? "Source Removed" : "Stale · Pending Review",
                        systemImage: "exclamationmark.triangle.fill",
                        tint: OLNTheme.staleIndigo,
                        filled: true
                    )
                    PillBadge(
                        text: "W3C Similarity \(OLNFormatters.percentage(diff.similarity))",
                        tint: OLNTheme.consolidatingAmber
                    )
                    PillBadge(
                        text: "Current FSRS S = \(String(format: "%.1fd", diff.studyItem.fsrs.stability))",
                        tint: OLNTheme.pinnedTierBlue
                    )
                    Spacer()
                    Text("\(diff.sourceTitle) § \(diff.headingPath)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                // Side-by-Side Comparison: Previous Cited Passage vs Current Updated Section
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 5) {
                            Image(systemName: "minus.circle.fill")
                                .foregroundStyle(OLNTheme.fragileCoral)
                                .font(.system(size: 11))
                            Text("PREVIOUS CITED PASSAGE (snapshot at anchor time)")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(OLNTheme.fragileCoral)
                        }
                        Text(diff.previousQuoteExact)
                            .font(.system(size: 12.5))
                            .lineSpacing(3.5)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(OLNTheme.fragileCoral.opacity(0.08))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(OLNTheme.fragileCoral.opacity(0.30), lineWidth: 0.8)
                    )

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 5) {
                            Image(systemName: "plus.circle.fill")
                                .foregroundStyle(OLNTheme.masteredEmerald)
                                .font(.system(size: 11))
                            Text("CURRENT UPSTREAM SECTION")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(OLNTheme.masteredEmerald)
                        }
                        Text(diff.currentSectionText)
                            .font(.system(size: 12.5))
                            .lineSpacing(3.5)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(OLNTheme.masteredEmerald.opacity(0.08))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(OLNTheme.masteredEmerald.opacity(0.30), lineWidth: 0.8)
                    )
                }
                .fixedSize(horizontal: false, vertical: true)

                // AI Patch Banner if drafted
                if let draft = patchDraft {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .foregroundStyle(OLNTheme.staleIndigo)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text("Proposed Patch (\(draft.patch.changeSeverity.rawValue))")
                                    .font(.system(size: 12, weight: .bold))
                                if draft.patch.recommendedSoftReset {
                                    PillBadge(text: "Recommended: Soft Reset ≤ 3d", tint: OLNTheme.consolidatingAmber)
                                }
                                if draft.usedOfflineFallback {
                                    PillBadge(text: "Offline Draft", tint: OLNTheme.unexploredSlate)
                                }
                            }
                            Text(draft.patch.changeSummary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(OLNTheme.staleIndigo.opacity(0.09))
                    )
                }

                // Editable Card Prompt & Answer
                VStack(alignment: .leading, spacing: 8) {
                    Text("FLASHCARD PROMPT (EDITABLE)")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.tertiary)
                    TextEditor(text: promptBinding)
                        .font(.system(size: 13))
                        .frame(height: 54)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(OLNTheme.subtleBorder, lineWidth: 0.75)
                        )

                    Text("FLASHCARD ANSWER (EDITABLE)")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.tertiary)
                    TextEditor(text: answerBinding)
                        .font(.system(size: 13))
                        .frame(height: 68)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(OLNTheme.subtleBorder, lineWidth: 0.75)
                        )
                }

                Divider()

                // Explicit Human-Gated Actions
                HStack(spacing: 10) {
                    Button {
                        Task {
                            await appState.draftStaleCardPatch(studyItemID: itemID)
                            if let drafted = appState.stalePatchDrafts[itemID] {
                                editedPrompts[itemID] = drafted.patch.updatedPromptMarkdown
                                editedAnswers[itemID] = drafted.patch.updatedAnswerMarkdown
                            }
                        }
                    } label: {
                        if isDrafting {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Label("Draft Updated Card (~1 turn)", systemImage: "wand.and.stars")
                        }
                    }
                    .buttonStyle(.bordered)
                    .tint(OLNTheme.staleIndigo)
                    .disabled(isDrafting)

                    Spacer()

                    Button {
                        let p = promptBinding.wrappedValue
                        let a = answerBinding.wrappedValue
                        Task {
                            await appState.approveStaleCardUpdate(
                                studyItemID: itemID,
                                updatedPrompt: p,
                                updatedAnswer: a,
                                isSubstantive: false
                            )
                            editedPrompts.removeValue(forKey: itemID)
                            editedAnswers.removeValue(forKey: itemID)
                        }
                    } label: {
                        Label("Approve Minor Fix (Keep Stability)", systemImage: "checkmark.circle")
                    }
                    .buttonStyle(.bordered)

                    Button {
                        let p = promptBinding.wrappedValue
                        let a = answerBinding.wrappedValue
                        Task {
                            await appState.approveStaleCardUpdate(
                                studyItemID: itemID,
                                updatedPrompt: p,
                                updatedAnswer: a,
                                isSubstantive: true
                            )
                            editedPrompts.removeValue(forKey: itemID)
                            editedAnswers.removeValue(forKey: itemID)
                        }
                    } label: {
                        Label("Approve Substantive Change (Soft Reset ≤ 3d)", systemImage: "arrow.counterclockwise.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(OLNTheme.staleIndigo)
                }
            }
        }
    }

    // MARK: - Stale Note Side-by-Side Diff Card

    private func staleNoteDiffView(_ noteDiff: StaleNoteDiff) -> some View {
        SurfaceCard(padding: 15) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    PillBadge(text: "Note Citation [^\(noteDiff.citationKey)]", tint: OLNTheme.userNotePurple)
                    PillBadge(text: "Similarity \(OLNFormatters.percentage(noteDiff.similarity))", tint: OLNTheme.staleIndigo)
                    Text(noteDiff.note.title)
                        .font(.system(size: 14, weight: .bold))
                    Spacer()
                    Button("Open Note") {
                        appState.selectedSection = .notes
                        Task { await appState.selectNote(noteDiff.note.id) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("Inspect Source") {
                        Task { await appState.inspectAnchor(anchorID: noteDiff.anchor.id, openInSheet: true) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("PREVIOUS QUOTE")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(OLNTheme.fragileCoral)
                        Text(noteDiff.previousQuoteExact)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(RoundedRectangle(cornerRadius: 7).fill(OLNTheme.fragileCoral.opacity(0.07)))

                    VStack(alignment: .leading, spacing: 4) {
                        Text("CURRENT SECTION (\(noteDiff.sourceTitle) § \(noteDiff.headingPath))")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(OLNTheme.masteredEmerald)
                        Text(noteDiff.currentSectionText)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(RoundedRectangle(cornerRadius: 7).fill(OLNTheme.masteredEmerald.opacity(0.07)))
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Empty State

    private var emptyUpToDateView: some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.shield.fill")
                .font(.system(size: 40))
                .foregroundStyle(OLNTheme.masteredEmerald)
            Text("All Anchors & Study Items Are Fresh")
                .font(.title3.bold())
            Text("Zero stale cards or notes pending review. Click \"Simulate Upstream Doc Edit (Demo)\" to watch per-heading SHA-256 diffing and W3C fuzzy re-anchoring flag impacted items live.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 480)
            Button {
                Task { await appState.simulateUpstreamDocEdit() }
            } label: {
                Label("Simulate Upstream Doc Edit (Demo)", systemImage: "wand.and.stars")
            }
            .buttonStyle(.borderedProminent)
            .tint(OLNTheme.staleIndigo)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
