import CoreEngine
import CoreModels
import SwiftUI

struct IdentifiableCitation: Identifiable, Sendable {
    let id = UUID()
    let citation: ResolvedCitation
}

// MARK: - Adaptive Canonical Markdown Passage Reader with Exact Citation Highlighting

struct HighlightedMarkdownPassageView: View {
    @Environment(\.colorScheme) private var colorScheme
    let markdown: String
    var highlightQuote: String?
    var highlightHeadingPath: String?

    private struct SectionBlock: Identifiable {
        let id: String
        let heading: String?
        let headingLevel: Int
        let body: String
        let isHighlightedSection: Bool
    }

    var body: some View {
        let theme = ThemePalette.resolve(colorScheme)
        let blocks = parseBlocks()

        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(blocks) { block in
                        VStack(alignment: .leading, spacing: 7) {
                            if let heading = block.heading {
                                HStack(spacing: 8) {
                                    Text(heading)
                                        .font(fontForHeadingLevel(block.headingLevel))
                                        .foregroundStyle(theme.inkPrimary)
                                    if block.isHighlightedSection {
                                        SoftBadge(text: "Cited", ink: theme.indigoInk, background: theme.indigoBg)
                                    }
                                }
                                .padding(.top, block.headingLevel == 1 ? 2 : 8)
                            }

                            if !block.body.isEmpty {
                                Text(attributedBody(block.body, theme: theme))
                                    .font(.system(size: 14))
                                    .foregroundStyle(theme.inkPrimary.opacity(0.92))
                                    .lineSpacing(5.5)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(block.isHighlightedSection ? 14 : 2)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(block.isHighlightedSection ? theme.indigoBg.opacity(theme.isDark ? 0.55 : 0.65) : Color.clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(
                                    block.isHighlightedSection ? theme.indigoInk.opacity(0.28) : Color.clear,
                                    lineWidth: 0.9
                                )
                        )
                        .id(block.id)
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 22)
                .frame(maxWidth: 740, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(theme.editorSurface)
            .onAppear {
                scrollToTarget(proxy: proxy, blocks: blocks)
            }
            .onChange(of: highlightQuote) { _, _ in
                scrollToTarget(proxy: proxy, blocks: parseBlocks())
            }
            .onChange(of: highlightHeadingPath) { _, _ in
                scrollToTarget(proxy: proxy, blocks: parseBlocks())
            }
        }
    }

    private func scrollToTarget(proxy: ScrollViewProxy, blocks: [SectionBlock]) {
        guard let match = blocks.first(where: \.isHighlightedSection) else { return }
        DispatchQueue.main.async {
            withAnimation(.easeInOut(duration: 0.2)) {
                proxy.scrollTo(match.id, anchor: .top)
            }
        }
    }

    private func fontForHeadingLevel(_ level: Int) -> Font {
        switch level {
        case 1: return .system(size: 20, weight: .bold)
        case 2: return .system(size: 16.5, weight: .semibold)
        default: return .system(size: 14.5, weight: .semibold)
        }
    }

    private func attributedBody(_ text: String, theme: ThemePalette) -> AttributedString {
        let lines = text.components(separatedBy: "\n")
        var attributed = AttributedString()
        for (idx, line) in lines.enumerated() {
            if idx > 0 {
                attributed.append(AttributedString("\n"))
            }
            let safeLine = balanceUnclosedBackticks(line)
            if let parsed = try? AttributedString(
                markdown: safeLine,
                options: AttributedString.MarkdownParsingOptions(
                    interpretedSyntax: .inlineOnlyPreservingWhitespace
                )
            ) {
                attributed.append(parsed)
            } else {
                attributed.append(AttributedString(safeLine))
            }
        }

        guard let rawQuote = highlightQuote?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawQuote.isEmpty else {
            return attributed
        }

        let strippedQuote = rawQuote
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
        let candidates = [
            rawQuote,
            strippedQuote,
            rawQuote.components(separatedBy: "\n").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            strippedQuote.components(separatedBy: "\n").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            String(strippedQuote.prefix(90))
        ].filter { $0.count >= 12 }

        for needle in candidates {
            if let range = attributed.range(of: needle, options: [.caseInsensitive]) {
                attributed[range].backgroundColor = theme.amberBg
                attributed[range].foregroundColor = theme.inkPrimary
                attributed[range].underlineStyle = .single
                attributed[range].underlineColor = NSColor(theme.amberInk)
                break
            }
        }
        return attributed
    }

    private func balanceUnclosedBackticks(_ text: String) -> String {
        let count = text.reduce(0) { $0 + ($1 == "`" ? 1 : 0) }
        guard count % 2 == 1, let lastTick = text.lastIndex(of: "`") else {
            return text
        }
        var copy = text
        copy.remove(at: lastTick)
        return copy
    }

    private func parseBlocks() -> [SectionBlock] {
        let lines = markdown.components(separatedBy: "\n")
        var blocks: [SectionBlock] = []
        var currentHeading: String?
        var currentLevel = 1
        var currentBodyLines: [String] = []
        let targetLeaf = highlightHeadingPath?.components(separatedBy: " > ").last?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let quoteProbe = highlightQuote?.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64).lowercased()

        func flush(index: Int) {
            let body = currentBodyLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard currentHeading != nil || !body.isEmpty else { return }
            let headingMatches = targetLeaf != nil && currentHeading?.lowercased() == targetLeaf
            let quoteMatches = quoteProbe.map { !$0.isEmpty && body.lowercased().contains(String($0)) } ?? false
            blocks.append(
                SectionBlock(
                    id: "sec-\(index)-\(currentHeading ?? "root")",
                    heading: currentHeading,
                    headingLevel: currentLevel,
                    body: body,
                    isHighlightedSection: headingMatches || quoteMatches
                )
            )
            currentBodyLines = []
        }

        for (idx, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("### ") {
                flush(index: idx)
                currentHeading = String(trimmed.dropFirst(4))
                currentLevel = 3
            } else if trimmed.hasPrefix("## ") {
                flush(index: idx)
                currentHeading = String(trimmed.dropFirst(3))
                currentLevel = 2
            } else if trimmed.hasPrefix("# ") {
                flush(index: idx)
                currentHeading = String(trimmed.dropFirst(2))
                currentLevel = 1
            } else {
                currentBodyLines.append(line)
            }
        }
        flush(index: lines.count)
        return blocks
    }
}

// MARK: - Side-by-Side Source Inspector Pane

struct SourceInspectorPane: View {
    let citation: ResolvedCitation
    @Bindable var appState: AppState
    let onClose: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var pdfData: Data?

    var body: some View {
        let theme = ThemePalette.resolve(colorScheme)

        VStack(spacing: 0) {
            // Clean Header
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        SoftBadge(
                            text: OLNTheme.badgeTitle(for: citation.trustTier),
                            ink: citation.trustTier == .pinnedAuthoritative ? theme.blueInk : theme.tealInk,
                            background: citation.trustTier == .pinnedAuthoritative ? theme.blueBg : theme.tealBg
                        )
                        if citation.anchorStatus.requiresReview {
                            SoftBadge(text: "Updated upstream", ink: theme.indigoInk, background: theme.indigoBg)
                        }
                        if let page = citation.pageNumber {
                            SoftBadge(text: "p. \(page)", ink: theme.slateInk, background: theme.slateBg)
                        }
                    }

                    Text(citation.sourceTitle)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(theme.inkPrimary)
                        .lineLimit(2)

                    Text(citation.headingPath)
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.inkSecondary)
                        .lineLimit(1)
                }

                Spacer()

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.inkSecondary)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(theme.cardMuted))
                }
                .buttonStyle(.plain)
            }
            .padding(14)
            .background(theme.card)

            Divider()
                .overlay(theme.border)

            // Verbatim Supporting Quote
            VStack(alignment: .leading, spacing: 5) {
                Text("CITED EXCERPT")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(theme.amberInk)
                    .tracking(0.5)
                Text("“\(citation.excerpt)”")
                    .font(.system(size: 12.5))
                    .foregroundStyle(theme.inkPrimary)
                    .lineSpacing(3.5)
                    .textSelection(.enabled)
                    .lineLimit(5)
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.amberBg.opacity(theme.isDark ? 0.55 : 0.75))

            Divider()
                .overlay(theme.border)

            // Body: PDFView or Markdown Passage Reader
            if citation.sourceType == .pdf, let pdfData {
                PDFKitView(
                    data: pdfData,
                    targetPageNumber: citation.pageNumber,
                    highlightQuote: citation.excerpt,
                    colorScheme: colorScheme
                )
            } else {
                HighlightedMarkdownPassageView(
                    markdown: citation.snapshotMarkdown,
                    highlightQuote: citation.excerpt,
                    highlightHeadingPath: citation.headingPath
                )
            }

            Divider()
                .overlay(theme.border)

            // Footer Actions
            HStack(spacing: 8) {
                if citation.trustTier != .userNote {
                    Button {
                        Task {
                            await appState.clipToNote(
                                sourceID: citation.sourceID,
                                quote: citation.excerpt,
                                headingPath: citation.headingPath
                            )
                        }
                    } label: {
                        Label("Save to Note", systemImage: "square.and.pencil")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        Task { await appState.jumpToSourceReader(citation: citation) }
                    } label: {
                        Label("Open in Library", systemImage: "arrow.up.right.square")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(theme.card)
        }
        .task(id: citation.snapshotID) {
            if citation.sourceType == .pdf, let engine = appState.engine {
                pdfData = try? await engine.loadSourcePDFData(
                    sourceID: citation.sourceID,
                    snapshotID: citation.snapshotID
                )
            } else {
                pdfData = nil
            }
        }
    }
}

// MARK: - Modal Sheet Wrapper

struct SourceInspectorSheet: View {
    let citation: ResolvedCitation
    @Bindable var appState: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SourceInspectorPane(citation: citation, appState: appState) {
            dismiss()
        }
        .frame(width: 680, height: 580)
    }
}
