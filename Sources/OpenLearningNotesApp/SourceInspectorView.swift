import CoreEngine
import CoreModels
import SwiftUI

struct IdentifiableCitation: Identifiable, Sendable {
    let id = UUID()
    let citation: ResolvedCitation
}

// MARK: - Canonical Markdown Passage Reader with Exact Citation Highlighting

struct HighlightedMarkdownPassageView: View {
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
        let blocks = parseBlocks()
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(blocks) { block in
                        VStack(alignment: .leading, spacing: 6) {
                            if let heading = block.heading {
                                HStack(spacing: 6) {
                                    Text(heading)
                                        .font(fontForHeadingLevel(block.headingLevel))
                                        .foregroundStyle(.primary)
                                    if block.isHighlightedSection {
                                        PillBadge(text: "Cited Section", systemImage: "bookmark.fill", tint: OLNTheme.staleIndigo)
                                    }
                                }
                                .padding(.top, block.headingLevel == 1 ? 4 : 8)
                            }

                            if !block.body.isEmpty {
                                Text(attributedBody(block.body))
                                    .font(.system(size: 13.5))
                                    .lineSpacing(4)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(block.isHighlightedSection ? 12 : 4)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(block.isHighlightedSection ? OLNTheme.staleIndigo.opacity(0.08) : Color.clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(
                                    block.isHighlightedSection ? OLNTheme.staleIndigo.opacity(0.35) : Color.clear,
                                    lineWidth: 1
                                )
                        )
                        .id(block.id)
                    }
                }
                .padding(16)
            }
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
        case 2: return .system(size: 16, weight: .bold)
        default: return .system(size: 14, weight: .semibold)
        }
    }

    private func attributedBody(_ text: String) -> AttributedString {
        var attributed = AttributedString(text)
        guard let rawQuote = highlightQuote?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawQuote.isEmpty else {
            return attributed
        }

        // Exact match first, then first sentence / 90-char probe
        let candidates = [
            rawQuote,
            rawQuote.components(separatedBy: "\n").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            String(rawQuote.prefix(90))
        ].filter { $0.count >= 12 }

        for needle in candidates {
            if let range = attributed.range(of: needle, options: [.caseInsensitive]) {
                attributed[range].backgroundColor = OLNTheme.consolidatingAmber.opacity(0.32)
                attributed[range].underlineStyle = .single
                attributed[range].underlineColor = NSColor.systemOrange
                break
            }
        }
        return attributed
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

// MARK: - Side-by-Side Source Inspector Pane (Used in Grounded Q&A)

struct SourceInspectorPane: View {
    let citation: ResolvedCitation
    @Bindable var appState: AppState
    let onClose: () -> Void
    @State private var pdfData: Data?

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        PillBadge(
                            text: OLNTheme.badgeTitle(for: citation.trustTier),
                            tint: OLNTheme.color(for: citation.trustTier)
                        )
                        if citation.anchorStatus.requiresReview {
                            PillBadge(text: "Stale Anchor", systemImage: "exclamationmark.triangle.fill", tint: OLNTheme.staleIndigo, filled: true)
                        } else {
                            PillBadge(text: "Verified Span", systemImage: "checkmark.seal.fill", tint: OLNTheme.masteredEmerald)
                        }
                        if let page = citation.pageNumber {
                            PillBadge(text: "p. \(page)", tint: OLNTheme.unexploredSlate)
                        }
                    }

                    Text(citation.sourceTitle)
                        .font(.system(size: 14, weight: .bold))
                        .lineLimit(2)

                    Text(citation.headingPath)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(14)
            .background(OLNTheme.cardBackground)

            Divider()

            // Highlighted Verbatim Quote Banner
            VStack(alignment: .leading, spacing: 6) {
                Text("VERBATIM SUPPORTING PASSAGE")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.secondary)
                Text("“\(citation.excerpt)”")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .lineLimit(5)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(OLNTheme.consolidatingAmber.opacity(0.10))

            Divider()

            // Body: PDFView or Canonical Markdown Reader scrolled to span
            if citation.sourceType == .pdf, let pdfData {
                PDFKitView(
                    data: pdfData,
                    targetPageNumber: citation.pageNumber,
                    highlightQuote: citation.excerpt
                )
            } else {
                HighlightedMarkdownPassageView(
                    markdown: citation.snapshotMarkdown,
                    highlightQuote: citation.excerpt,
                    highlightHeadingPath: citation.headingPath
                )
                .background(OLNTheme.editorBackground)
            }

            Divider()

            // Footer actions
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
                        Label("Clip to Note", systemImage: "paperclip")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        Task { await appState.jumpToSourceReader(citation: citation) }
                    } label: {
                        Label("Open in Reader", systemImage: "arrow.up.right.square")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                Spacer()
                Text("chars \(citation.charStart)–\(citation.charEnd)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(OLNTheme.cardBackground)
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

// MARK: - Modal Sheet Wrapper (Used from Notes, Study Hub & Command Palette)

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
