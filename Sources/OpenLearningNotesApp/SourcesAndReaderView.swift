import AppKit
import CoreEngine
import CoreModels
import SwiftUI
import UniformTypeIdentifiers

struct SourcesAndReaderView: View {
    @Bindable var appState: AppState
    @State private var showExtractedTextForPDF: Bool = false
    @State private var showClipPopover: Bool = false
    @State private var clipQuoteDraft: String = ""

    var body: some View {
        HSplitView {
            sourceListColumn
                .frame(minWidth: 270, idealWidth: 315, maxWidth: 390)

            sourceReaderColumn
                .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Left Source List

    private var sourceListColumn: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Sources (\(appState.sources.count))")
                    .font(.system(size: 13.5, weight: .bold))
                Spacer()
                Button {
                    Task { await appState.pingAllSources() }
                } label: {
                    Label("Ping All", systemImage: "antenna.radiowaves.left.and.right")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(appState.isPingingSources || appState.sources.isEmpty)

                Button {
                    appState.showPinSourceSheet = true
                } label: {
                    Label("Pin", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(12)
            .background(OLNTheme.cardBackground)

            Divider()

            if appState.sources.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 30))
                        .foregroundStyle(.tertiary)
                    Text("No Pinned Sources")
                        .font(.headline)
                    Text("Pin official docs (`llms.txt`, GitHub `/docs`, URLs) or local PDF/Markdown files.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Pin First Source") {
                        appState.showPinSourceSheet = true
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(appState.sources) { source in
                            sourceRow(source)
                        }
                    }
                    .padding(10)
                }
            }
        }
        .background(OLNTheme.windowBackground)
    }

    private func sourceRow(_ source: SourceDTO) -> some View {
        let isSelected = appState.selectedSource?.id == source.id
        let tierColor = OLNTheme.color(for: source.trustTier)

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
            .padding(.top, 3)

            Button {
                Task { await appState.loadSourceReader(sourceID: source.id) }
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Image(systemName: OLNTheme.icon(for: source.sourceType))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(tierColor)
                        Text(source.title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }

                    Text(source.canonicalURL)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    HStack(spacing: 6) {
                        PillBadge(text: OLNTheme.badgeTitle(for: source.trustTier), tint: tierColor)
                        PillBadge(
                            text: source.versionMode == .rollingLatest ? "Rolling" : "Frozen",
                            tint: source.versionMode == .rollingLatest ? OLNTheme.masteredEmerald : OLNTheme.unexploredSlate
                        )
                        Spacer()
                        Text("Ping: \(OLNFormatters.relativeDate(source.lastPingedAt))")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.11) : OLNTheme.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor.opacity(0.45) : OLNTheme.subtleBorder, lineWidth: isSelected ? 1.2 : 0.75)
        )
    }

    // MARK: - Right Native Source Reader

    private var sourceReaderColumn: some View {
        VStack(spacing: 0) {
            if let source = appState.selectedSource {
                readerHeader(source)
                Divider()

                if let pingReport = appState.lastPingReport, pingReport.source.id == source.id {
                    pingReportBanner(pingReport)
                    Divider()
                }

                // Native AppKit PDFView or Canonical Markdown Reader
                if source.sourceType == .pdf, let pdfData = appState.selectedSourcePDFData, !showExtractedTextForPDF {
                    PDFKitView(
                        data: pdfData,
                        targetPageNumber: appState.activeReaderHighlight?.pageNumber,
                        highlightQuote: appState.activeReaderHighlight?.excerpt
                    )
                } else {
                    HighlightedMarkdownPassageView(
                        markdown: appState.selectedSourceMarkdown,
                        highlightQuote: appState.activeReaderHighlight?.excerpt,
                        highlightHeadingPath: appState.activeReaderHighlight?.headingPath
                    )
                    .background(OLNTheme.editorBackground)
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "doc.plaintext")
                        .font(.system(size: 32))
                        .foregroundStyle(.tertiary)
                    Text("Select a Source to Read & Ping")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func readerHeader(_ source: SourceDTO) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        PillBadge(
                            text: OLNTheme.badgeTitle(for: source.trustTier),
                            tint: OLNTheme.color(for: source.trustTier)
                        )
                        PillBadge(
                            text: OLNTheme.label(for: source.sourceType),
                            systemImage: OLNTheme.icon(for: source.sourceType),
                            tint: OLNTheme.unexploredSlate
                        )
                        if source.status != .active {
                            PillBadge(
                                text: source.status.rawValue,
                                systemImage: "exclamationmark.triangle.fill",
                                tint: OLNTheme.fragileCoral,
                                filled: true
                            )
                        }
                    }

                    Text(source.title)
                        .font(.system(size: 16, weight: .bold))
                        .lineLimit(2)

                    Text(source.canonicalURL)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()

                if source.sourceType == .pdf && appState.selectedSourcePDFData != nil {
                    Picker("View", selection: $showExtractedTextForPDF) {
                        Text("PDF View").tag(false)
                        Text("OCR Markdown").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 190)
                }
            }

            HStack(spacing: 8) {
                Button {
                    Task { await appState.pingSource(source.id) }
                } label: {
                    Label("Ping Now", systemImage: "antenna.radiowaves.left.and.right")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(appState.isPingingSources)

                Button {
                    Task { await appState.simulateUpstreamDocEdit(sourceID: source.id) }
                } label: {
                    Label("Simulate Upstream Doc Edit (Demo)", systemImage: "wand.and.stars")
                }
                .buttonStyle(.bordered)
                .tint(OLNTheme.staleIndigo)
                .controlSize(.small)
                .disabled(appState.isPingingSources)
                .help("Runs local per-heading SHA-256 diffing + W3C fuzzy re-anchoring to flag stale cards/notes in real time")

                Spacer()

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
                        Text("Clip Verbatim Passage with W3C Anchor")
                            .font(.headline)
                        TextEditor(text: $clipQuoteDraft)
                            .font(.system(size: 12.5))
                            .frame(width: 340, height: 96)
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder(OLNTheme.subtleBorder, lineWidth: 0.8)
                            )
                        HStack {
                            Spacer()
                            Button("Cancel") { showClipPopover = false }
                            Button("Save Clip to Note") {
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
                }

                Button {
                    Task { await appState.draftFlashcards(sourceID: source.id, targetCardCount: 5) }
                } label: {
                    if appState.isDraftingCards {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        let estimateLabel = appState.activeSourceTurnEstimate?.displayLabel ?? "~1 turn"
                        Label("Draft Flashcards (\(estimateLabel))", systemImage: "rectangle.stack.badge.plus")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(appState.isDraftingCards)
            }
        }
        .padding(14)
        .background(OLNTheme.cardBackground)
    }

    private func pingReportBanner(_ report: PingDiffReport) -> some View {
        let changed = report.response.changed
        let staleCount = report.response.staleAnchorCount
        return HStack(spacing: 10) {
            Image(systemName: changed ? "sparkles.square.filled.on.square" : "checkmark.circle.fill")
                .foregroundStyle(changed ? OLNTheme.staleIndigo : OLNTheme.masteredEmerald)
            VStack(alignment: .leading, spacing: 2) {
                Text(report.response.message ?? (changed ? "Upstream changes detected" : "No changes detected"))
                    .font(.system(size: 12, weight: .semibold))
                if let diff = report.diffSummary, diff.hasSubstantiveChanges {
                    Text("Mutated headings: \((diff.mutatedHeadings + diff.addedHeadings).joined(separator: ", ")) · Re-anchored \(report.reanchorResults.count) W3C anchor(s) in \(report.response.latencyMs) ms (0 LLM calls)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer()
            if staleCount > 0 {
                Button("Review Upstream Diffs") {
                    appState.selectedSection = .diffs
                }
                .buttonStyle(.borderedProminent)
                .tint(OLNTheme.staleIndigo)
                .controlSize(.small)
            }
            Button {
                appState.lastPingReport = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background((changed ? OLNTheme.staleIndigo : OLNTheme.masteredEmerald).opacity(0.09))
    }
}

// MARK: - Pin New Source Modal Sheet

struct PinSourceSheet: View {
    @Bindable var appState: AppState
    @Environment(\.dismiss) private var dismiss

    enum PinTab: String, CaseIterable, Identifiable {
        case url = "URL / llms.txt / GitHub"
        case localFile = "Local MD / PDF"
        case pasteMarkdown = "Paste Markdown"

        var id: String { rawValue }
    }

    @State private var selectedTab: PinTab = .url
    @State private var urlString: String = ""
    @State private var title: String = ""
    @State private var pastedMarkdown: String = "# Title\n\n## Section\n\nPaste authoritative technical documentation here..."
    @State private var selectedFileURL: URL?
    @State private var trustTier: CorpusTrustTier = .pinnedAuthoritative
    @State private var versionMode: VersionMode = .rollingLatest
    @State private var watchCadence: WatchCadence = .daily
    @State private var isSubmitting: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("Pin Authoritative Source", systemImage: "pin.fill")
                    .font(.title3.bold())
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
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
                        TextField("URL (supports /llms.txt, GitHub /docs trees, web articles, PDFs)", text: $urlString, prompt: Text("https://docs.swift.org/llms.txt"))
                            .textFieldStyle(.roundedBorder)
                        TextField("Optional Custom Title", text: $title, prompt: Text("Auto-detected from document if blank"))
                            .textFieldStyle(.roundedBorder)
                    }

                case .localFile:
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(selectedFileURL?.path ?? "No file selected (.md, .pdf, .html, .txt)")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(selectedFileURL == nil ? .secondary : .primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button("Choose File...") {
                                pickLocalFile()
                            }
                            .buttonStyle(.bordered)
                        }
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(OLNTheme.cardBackground)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(OLNTheme.subtleBorder, lineWidth: 0.75)
                        )

                        TextField("Optional Custom Title", text: $title, prompt: Text("Defaults to filename"))
                            .textFieldStyle(.roundedBorder)
                    }

                case .pasteMarkdown:
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("Document Title", text: $title, prompt: Text("e.g., Swift 6.2 Executor Specification"))
                            .textFieldStyle(.roundedBorder)
                        TextEditor(text: $pastedMarkdown)
                            .font(.system(size: 12.5, design: .monospaced))
                            .frame(height: 180)
                            .overlay(
                                RoundedRectangle(cornerRadius: 7)
                                    .strokeBorder(OLNTheme.subtleBorder, lineWidth: 0.8)
                            )
                    }
                }
            }

            HStack(spacing: 12) {
                Picker("Trust Tier", selection: $trustTier) {
                    Text("Tier 1 · Pinned Authoritative").tag(CorpusTrustTier.pinnedAuthoritative)
                    Text("Tier 2 · Supplemental").tag(CorpusTrustTier.supplementalReading)
                }
                Picker("Version", selection: $versionMode) {
                    Text("Rolling Latest").tag(VersionMode.rollingLatest)
                    Text("Version Pinned").tag(VersionMode.versionPinned)
                }
                Picker("Ping Cadence", selection: $watchCadence) {
                    Text("Manual").tag(WatchCadence.manual)
                    Text("Daily").tag(WatchCadence.daily)
                    Text("Weekly").tag(WatchCadence.weekly)
                }
            }
            .controlSize(.small)

            HStack {
                Text("Deterministic 5-tier extraction (llms.txt -> GitHub -> Readability -> PDFKit/Vision OCR)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
                        Text("Pin & Index")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isSubmitting || !canSubmit)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560)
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
