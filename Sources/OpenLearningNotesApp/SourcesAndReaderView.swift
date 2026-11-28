import AppKit
import CoreEngine
import CoreModels
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Unified Sources Hub (`Library` · `Inbox` · `Updates`)

struct SourcesWorkspaceView: View {
    @Bindable var appState: AppState
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let theme = ThemePalette.resolve(colorScheme)

        VStack(spacing: 0) {
            unifiedHeaderBar(theme: theme)

            Divider()
                .overlay(theme.border)

            switch appState.selectedSourcesTab {
            case .library:
                SourcesLibraryView(appState: appState)
            case .inbox:
                ReadingTriageView(appState: appState)
            case .updates:
                UpstreamDiffsView(appState: appState)
            }
        }
        .background(theme.canvas)
    }

    private func unifiedHeaderBar(theme: ThemePalette) -> some View {
        HStack(spacing: 12) {
            // Segmented Hub Switcher: Library · Inbox · Updates
            HStack(spacing: 2) {
                segmentButton(.library, count: nil, badgeTint: nil, theme: theme)
                segmentButton(
                    .inbox,
                    count: appState.pendingTriageCount > 0 ? appState.pendingTriageCount : nil,
                    badgeTint: (theme.amberInk, theme.amberBg),
                    theme: theme
                )
                segmentButton(
                    .updates,
                    count: appState.totalStaleCount > 0 ? appState.totalStaleCount : nil,
                    badgeTint: (theme.indigoInk, theme.indigoBg),
                    theme: theme
                )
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

            Button {
                Task { await appState.pingAllSources() }
            } label: {
                HStack(spacing: 5) {
                    if appState.isPingingSources {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 11, weight: .medium))
                    }
                    Text("Ping")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(theme.inkPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5.5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(theme.card)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(theme.border, lineWidth: 0.75)
                )
            }
            .buttonStyle(.plain)
            .disabled(appState.isPingingSources || appState.sources.isEmpty)
            .help("Check sources for upstream changes")

            Button {
                appState.showPinSourceSheet = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                    Text("Pin")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(Color.white)
                .padding(.horizontal, 11)
                .padding(.vertical, 5.5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(theme.accentFill)
                )
            }
            .buttonStyle(.plain)
            .help("Pin a URL, PDF, or Markdown source")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(theme.canvas)
    }

    private func segmentButton(
        _ tab: SourcesHubTab,
        count: Int?,
        badgeTint: (Color, Color)?,
        theme: ThemePalette
    ) -> some View {
        let isSelected = appState.selectedSourcesTab == tab
        return Button {
            withAnimation(.easeOut(duration: 0.14)) {
                appState.selectedSourcesTab = tab
            }
        } label: {
            HStack(spacing: 6) {
                Text(tab.rawValue)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? theme.inkPrimary : theme.inkSecondary)

                if let count, let badgeTint {
                    Text("\(count)")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(badgeTint.0)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(badgeTint.1))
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
}

// MARK: - Library Segment (Source List + Native Markdown / PDF Reader)

private struct SourcesLibraryView: View {
    @Bindable var appState: AppState
    @Environment(\.colorScheme) private var colorScheme
    @State private var showExtractedTextForPDF: Bool = false
    @State private var showClipPopover: Bool = false
    @State private var clipQuoteDraft: String = ""

    var body: some View {
        let theme = ThemePalette.resolve(colorScheme)

        HSplitView {
            sourceListColumn(theme: theme)
                .frame(minWidth: 250, idealWidth: 280, maxWidth: 340)

            sourceReaderColumn(theme: theme)
                .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Left Source List

    private func sourceListColumn(theme: ThemePalette) -> some View {
        VStack(spacing: 0) {
            if appState.sources.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "books.vertical")
                        .font(.system(size: 28))
                        .foregroundStyle(theme.inkTertiary)
                    Text("No sources yet")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(theme.inkPrimary)
                    Text("Pin documentation, web articles, PDFs, or Markdown files.")
                        .font(.system(size: 12))
                        .foregroundStyle(theme.inkSecondary)
                        .multilineTextAlignment(.center)
                    Button("Pin First Source") {
                        appState.showPinSourceSheet = true
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(appState.sources) { source in
                            sourceRow(source, theme: theme)
                        }
                    }
                    .padding(10)
                }
            }
        }
        .background(theme.rail)
    }

    private func sourceRow(_ source: SourceDTO, theme: ThemePalette) -> some View {
        let isSelected = appState.selectedSource?.id == source.id

        return HStack(alignment: .top, spacing: 8) {
            Toggle("", isOn: Binding(
                get: { source.isSelectedForQA },
                set: { checked in
                    Task { await appState.toggleSourceSelection(sourceID: source.id, isSelected: checked) }
                }
            ))
            .labelsHidden()
            .toggleStyle(.checkbox)
            .controlSize(.small)
            .padding(.top, 2)

            Button {
                Task { await appState.loadSourceReader(sourceID: source.id) }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .top, spacing: 6) {
                        Text(source.title)
                            .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(theme.inkPrimary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 4)
                        if source.trustTier == .pinnedAuthoritative {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 9.5))
                                .foregroundStyle(theme.accent)
                                .padding(.top, 2)
                        }
                    }

                    HStack(spacing: 6) {
                        Text(OLNFormatters.shortHost(from: source.canonicalURL))
                            .font(.system(size: 11))
                            .foregroundStyle(theme.inkTertiary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 4)
                        Text(OLNTheme.label(for: source.sourceType))
                            .font(.system(size: 10.5))
                            .foregroundStyle(theme.inkTertiary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isSelected ? theme.card : Color.clear)
                .shadow(color: isSelected ? theme.cardShadow : Color.clear, radius: 4, y: 1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(isSelected ? theme.borderStrong : Color.clear, lineWidth: 0.75)
        )
    }

    // MARK: - Right Native Source Reader

    private func sourceReaderColumn(theme: ThemePalette) -> some View {
        VStack(spacing: 0) {
            if let source = appState.selectedSource {
                readerHeader(source, theme: theme)

                Divider()
                    .overlay(theme.border)

                if let pingReport = appState.lastPingReport, pingReport.source.id == source.id {
                    pingReportBanner(pingReport, theme: theme)
                    Divider()
                        .overlay(theme.border)
                }

                if source.sourceType == .pdf, let pdfData = appState.selectedSourcePDFData, !showExtractedTextForPDF {
                    PDFKitView(
                        data: pdfData,
                        targetPageNumber: appState.activeReaderHighlight?.pageNumber,
                        highlightQuote: appState.activeReaderHighlight?.excerpt,
                        colorScheme: colorScheme
                    )
                } else {
                    HighlightedMarkdownPassageView(
                        markdown: appState.selectedSourceMarkdown,
                        highlightQuote: appState.activeReaderHighlight?.excerpt,
                        highlightHeadingPath: appState.activeReaderHighlight?.headingPath
                    )
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "doc.plaintext")
                        .font(.system(size: 28))
                        .foregroundStyle(theme.inkTertiary)
                    Text("Select a source to read")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(theme.inkSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme.editorSurface)
            }
        }
    }

    private func readerHeader(_ source: SourceDTO, theme: ThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(source.title)
                        .font(.system(size: 16.5, weight: .semibold))
                        .foregroundStyle(theme.inkPrimary)
                        .lineLimit(2)

                    HStack(spacing: 8) {
                        if source.trustTier == .pinnedAuthoritative {
                            SoftBadge(text: "Pinned", systemImage: "pin.fill", ink: theme.blueInk, background: theme.blueBg)
                        } else {
                            SoftBadge(text: "Supplemental", ink: theme.tealInk, background: theme.tealBg)
                        }

                        Text(source.canonicalURL)
                            .font(.system(size: 11))
                            .foregroundStyle(theme.inkTertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                Spacer(minLength: 10)

                if source.sourceType == .pdf && appState.selectedSourcePDFData != nil {
                    Picker("View", selection: $showExtractedTextForPDF) {
                        Text("PDF").tag(false)
                        Text("Text").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 140)
                    .controlSize(.small)
                }
            }

            HStack(spacing: 8) {
                Button {
                    Task { await appState.pingSource(source.id) }
                } label: {
                    Label("Check Update", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(appState.isPingingSources)

                Button {
                    let firstSentence = appState.selectedSourceMarkdown
                        .components(separatedBy: "\n")
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .first(where: { !$0.isEmpty && !$0.hasPrefix("#") && $0.count > 30 }) ?? ""
                    clipQuoteDraft = firstSentence
                    showClipPopover = true
                } label: {
                    Label("Clip to Note", systemImage: "paperclip")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .popover(isPresented: $showClipPopover, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Clip Passage to Note")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(theme.inkPrimary)
                        TextEditor(text: $clipQuoteDraft)
                            .font(.system(size: 12.5))
                            .frame(width: 340, height: 96)
                            .overlay(
                                RoundedRectangle(cornerRadius: 7)
                                    .strokeBorder(theme.border, lineWidth: 0.8)
                            )
                        HStack {
                            Spacer()
                            Button("Cancel") { showClipPopover = false }
                            Button("Save to Note") {
                                let quote = clipQuoteDraft
                                showClipPopover = false
                                Task {
                                    await appState.clipToNote(
                                        sourceID: source.id,
                                        quote: quote,
                                        headingPath: nil
                                    )
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(clipQuoteDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                    .padding(14)
                    .background(theme.card)
                }

                Button {
                    Task { await appState.draftFlashcards(sourceID: source.id, targetCardCount: 5) }
                } label: {
                    if appState.isDraftingCards {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Label("Draft Cards", systemImage: "rectangle.stack.badge.plus")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(appState.isDraftingCards)

                Spacer()

                Menu {
                    Button {
                        Task { await appState.simulateUpstreamDocEdit(sourceID: source.id) }
                    } label: {
                        Label("Simulate Upstream Edit (Demo)", systemImage: "wand.and.stars")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 14))
                        .foregroundStyle(theme.inkSecondary)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("More source actions")
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 13)
        .background(theme.card)
    }

    private func pingReportBanner(_ report: PingDiffReport, theme: ThemePalette) -> some View {
        let changed = report.response.changed
        let staleCount = report.response.staleAnchorCount
        return HStack(spacing: 10) {
            Image(systemName: changed ? "arrow.triangle.2.circlepath.circle.fill" : "checkmark.circle.fill")
                .foregroundStyle(changed ? theme.indigoInk : theme.emeraldInk)
            VStack(alignment: .leading, spacing: 2) {
                Text(report.response.message ?? (changed ? "Upstream changes detected" : "Source is up to date"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(theme.inkPrimary)
                if let diff = report.diffSummary, diff.hasSubstantiveChanges {
                    Text("Changed sections: \((diff.mutatedHeadings + diff.addedHeadings).joined(separator: ", "))")
                        .font(.system(size: 11))
                        .foregroundStyle(theme.inkSecondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            if staleCount > 0 {
                Button("Review Updates") {
                    appState.openSourcesTab(.updates)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            Button {
                appState.lastPingReport = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(theme.inkTertiary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
        .background(changed ? theme.indigoBg : theme.emeraldBg)
    }
}

// MARK: - Pin New Source Modal Sheet

struct PinSourceSheet: View {
    @Bindable var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    enum PinTab: String, CaseIterable, Identifiable {
        case url = "URL"
        case localFile = "Local File"
        case pasteMarkdown = "Paste Markdown"

        var id: String { rawValue }
    }

    @State private var selectedTab: PinTab = .url
    @State private var urlString: String = ""
    @State private var title: String = ""
    @State private var pastedMarkdown: String = "# Title\n\n## Section\n\nPaste documentation or notes here…"
    @State private var selectedFileURL: URL?
    @State private var trustTier: CorpusTrustTier = .pinnedAuthoritative
    @State private var versionMode: VersionMode = .rollingLatest
    @State private var watchCadence: WatchCadence = .daily
    @State private var isSubmitting: Bool = false

    var body: some View {
        let theme = ThemePalette.resolve(colorScheme)

        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Pin Source")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(theme.inkPrimary)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.inkSecondary)
                }
                .buttonStyle(.plain)
            }

            Picker("Source Mode", selection: $selectedTab) {
                ForEach(PinTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Group {
                switch selectedTab {
                case .url:
                    VStack(alignment: .leading, spacing: 10) {
                        TextField("URL (docs, llms.txt, GitHub, article, or PDF)", text: $urlString, prompt: Text("https://docs.swift.org/llms.txt"))
                            .textFieldStyle(.roundedBorder)
                        TextField("Title (optional)", text: $title, prompt: Text("Auto-detected from page"))
                            .textFieldStyle(.roundedBorder)
                    }

                case .localFile:
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(selectedFileURL?.path ?? "Choose a .md, .pdf, .html, or .txt file")
                                .font(.system(size: 12))
                                .foregroundStyle(selectedFileURL == nil ? theme.inkSecondary : theme.inkPrimary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button("Browse…") {
                                pickLocalFile()
                            }
                            .buttonStyle(.bordered)
                        }
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(theme.cardMuted)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(theme.border, lineWidth: 0.75)
                        )

                        TextField("Title (optional)", text: $title, prompt: Text("Defaults to filename"))
                            .textFieldStyle(.roundedBorder)
                    }

                case .pasteMarkdown:
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("Title", text: $title, prompt: Text("e.g., Swift 6.2 Executor Specification"))
                            .textFieldStyle(.roundedBorder)
                        TextEditor(text: $pastedMarkdown)
                            .font(.system(size: 12.5, design: .monospaced))
                            .frame(height: 170)
                            .overlay(
                                RoundedRectangle(cornerRadius: 7)
                                    .strokeBorder(theme.border, lineWidth: 0.8)
                            )
                    }
                }
            }

            HStack(spacing: 12) {
                Picker("Tier", selection: $trustTier) {
                    Text("Pinned").tag(CorpusTrustTier.pinnedAuthoritative)
                    Text("Supplemental").tag(CorpusTrustTier.supplementalReading)
                }
                Picker("Updates", selection: $versionMode) {
                    Text("Rolling").tag(VersionMode.rollingLatest)
                    Text("Frozen").tag(VersionMode.versionPinned)
                }
                Picker("Check", selection: $watchCadence) {
                    Text("Manual").tag(WatchCadence.manual)
                    Text("Daily").tag(WatchCadence.daily)
                    Text("Weekly").tag(WatchCadence.weekly)
                }
            }
            .controlSize(.small)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button {
                    submit()
                } label: {
                    if isSubmitting {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text("Pin Source")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isSubmitting || !canSubmit)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 520)
        .background(theme.card)
    }

    private var canSubmit: Bool {
        switch selectedTab {
        case .url: return !urlString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .localFile: return selectedFileURL != nil
        case .pasteMarkdown: return !pastedMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private func pickLocalFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.pdf, .plainText, .html, UTType(filenameExtension: "md") ?? .plainText]
        if panel.runModal() == .OK {
            selectedFileURL = panel.url
        }
    }

    private func submit() {
        isSubmitting = true
        Task {
            let ok: Bool
            switch selectedTab {
            case .url:
                ok = await appState.pinURLSource(
                    urlString: urlString,
                    title: title,
                    trustTier: trustTier,
                    versionMode: versionMode,
                    watchCadence: watchCadence
                )
            case .localFile:
                if let fileURL = selectedFileURL {
                    ok = await appState.pinLocalFileSource(
                        fileURL: fileURL,
                        title: title,
                        trustTier: trustTier,
                        watchCadence: watchCadence
                    )
                } else {
                    ok = false
                }
            case .pasteMarkdown:
                ok = await appState.pinPastedMarkdownSource(
                    title: title,
                    markdown: pastedMarkdown,
                    canonicalURL: nil,
                    trustTier: trustTier,
                    versionMode: versionMode,
                    watchCadence: watchCadence
                )
            }
            isSubmitting = false
            if ok {
                dismiss()
            }
        }
    }
}
