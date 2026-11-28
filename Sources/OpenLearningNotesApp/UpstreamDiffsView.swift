import CoreEngine
import CoreModels
import SwiftUI

struct UpstreamDiffsView: View {
    @Bindable var appState: AppState
    @Environment(\.colorScheme) private var colorScheme
    @State private var editedPrompts: [ULID: String] = [:]
    @State private var editedAnswers: [ULID: String] = [:]

    var body: some View {
        let theme = ThemePalette.resolve(colorScheme)

        VStack(spacing: 0) {
            if appState.staleArtifacts.isEmpty && appState.staleNotes.isEmpty {
                emptyUpToDateView(theme: theme)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Upstream Changes")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(theme.inkPrimary)
                                Text("Review changed source passages before updating flashcards or notes.")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(theme.inkSecondary)
                            }
                            Spacer()
                            Button {
                                Task { await appState.simulateUpstreamDocEdit() }
                            } label: {
                                Label("Simulate Update", systemImage: "wand.and.stars")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(appState.isPingingSources)
                        }

                        if !appState.staleArtifacts.isEmpty {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("STUDY CARDS (\(appState.staleArtifacts.count))")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(theme.inkTertiary)
                                    .tracking(0.6)

                                ForEach(appState.staleArtifacts) { diff in
                                    staleCardDiffView(diff, theme: theme)
                                }
                            }
                        }

                        if !appState.staleNotes.isEmpty {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("NOTES (\(appState.staleNotes.count))")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(theme.inkTertiary)
                                    .tracking(0.6)

                                ForEach(appState.staleNotes) { noteDiff in
                                    staleNoteDiffView(noteDiff, theme: theme)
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
        .background(theme.canvas)
    }

    // MARK: - Equal-Height Side-by-Side Stale Flashcard Diff Card

    private func staleCardDiffView(_ diff: StaleArtifactDiff, theme: ThemePalette) -> some View {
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

        return SurfaceCard(padding: 18, cornerRadius: 12) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Text(diff.sourceTitle)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(theme.inkPrimary)
                        .lineLimit(1)
                    Text("·")
                        .foregroundStyle(theme.inkTertiary)
                    Text(diff.headingPath.components(separatedBy: " > ").last ?? diff.headingPath)
                        .font(.system(size: 12))
                        .foregroundStyle(theme.inkSecondary)
                        .lineLimit(1)
                    Spacer()
                    SoftBadge(
                        text: "\(OLNFormatters.percentage(diff.similarity)) match",
                        ink: theme.amberInk,
                        background: theme.amberBg
                    )
                    SoftBadge(
                        text: "Stability \(String(format: "%.1fd", diff.studyItem.fsrs.stability))",
                        ink: theme.slateInk,
                        background: theme.slateBg
                    )
                }

                // Equal-height side-by-side comparison
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("PREVIOUS")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(theme.coralInk)
                            .tracking(0.5)
                        Text(diff.previousQuoteExact)
                            .font(.system(size: 12.5))
                            .foregroundStyle(theme.inkPrimary.opacity(0.92))
                            .lineSpacing(4)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(13)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(theme.coralBg)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(theme.coralInk.opacity(0.22), lineWidth: 0.75)
                    )

                    VStack(alignment: .leading, spacing: 6) {
                        Text("CURRENT")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(theme.emeraldInk)
                            .tracking(0.5)
                        Text(diff.currentSectionText)
                            .font(.system(size: 12.5))
                            .foregroundStyle(theme.inkPrimary.opacity(0.92))
                            .lineSpacing(4)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(13)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(theme.emeraldBg)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(theme.emeraldInk.opacity(0.22), lineWidth: 0.75)
                    )
                }
                .fixedSize(horizontal: false, vertical: true)

                if let draft = patchDraft {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .foregroundStyle(theme.indigoInk)
                        Text(draft.patch.changeSummary)
                            .font(.system(size: 12))
                            .foregroundStyle(theme.inkPrimary)
                        Spacer()
                        if draft.patch.recommendedSoftReset {
                            SoftBadge(text: "Soft reset recommended", ink: theme.amberInk, background: theme.amberBg)
                        }
                    }
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(theme.indigoBg)
                    )
                }

                // Editable Card Prompt & Answer
                VStack(alignment: .leading, spacing: 8) {
                    Text("Card Prompt")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(theme.inkSecondary)
                    TextEditor(text: promptBinding)
                        .font(.system(size: 13))
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .frame(height: 56)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(theme.editorSurface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(theme.border, lineWidth: 0.75)
                        )

                    Text("Card Answer")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(theme.inkSecondary)
                    TextEditor(text: answerBinding)
                        .font(.system(size: 13))
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .frame(height: 68)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(theme.editorSurface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(theme.border, lineWidth: 0.75)
                        )
                }

                Divider()
                    .overlay(theme.border)

                HStack(spacing: 8) {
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
                            Label("Draft Update", systemImage: "wand.and.stars")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isDrafting)

                    Spacer()

                    Button("Keep Stability") {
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
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("Apply & Soft Reset") {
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
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        }
    }

    // MARK: - Equal-Height Side-by-Side Stale Note Diff Card

    private func staleNoteDiffView(_ noteDiff: StaleNoteDiff, theme: ThemePalette) -> some View {
        SurfaceCard(padding: 16, cornerRadius: 12) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text(noteDiff.note.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(theme.inkPrimary)
                    SoftBadge(
                        text: "\(OLNFormatters.percentage(noteDiff.similarity)) match",
                        ink: theme.indigoInk,
                        background: theme.indigoBg
                    )
                    Spacer()
                    Button("Open Note") {
                        appState.selectedSection = .notes
                        Task { await appState.selectNote(noteDiff.note.id) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("View Source") {
                        Task { await appState.inspectAnchor(anchorID: noteDiff.anchor.id, openInSheet: true) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("PREVIOUS QUOTE")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(theme.coralInk)
                            .tracking(0.5)
                        Text(noteDiff.previousQuoteExact)
                            .font(.system(size: 12))
                            .foregroundStyle(theme.inkPrimary.opacity(0.9))
                            .lineSpacing(3.5)
                    }
                    .padding(11)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(theme.coralBg))

                    VStack(alignment: .leading, spacing: 5) {
                        Text("CURRENT — \(noteDiff.sourceTitle)")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(theme.emeraldInk)
                            .tracking(0.5)
                            .lineLimit(1)
                        Text(noteDiff.currentSectionText)
                            .font(.system(size: 12))
                            .foregroundStyle(theme.inkPrimary.opacity(0.9))
                            .lineSpacing(3.5)
                    }
                    .padding(11)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(theme.emeraldBg))
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Empty State

    private func emptyUpToDateView(theme: ThemePalette) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 34))
                .foregroundStyle(theme.emeraldInk)
            Text("Everything is up to date")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(theme.inkPrimary)
            Text("No flashcards or notes need review after upstream documentation updates.")
                .font(.system(size: 13))
                .foregroundStyle(theme.inkSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 400)
            Button("Simulate Upstream Update") {
                Task { await appState.simulateUpstreamDocEdit() }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
