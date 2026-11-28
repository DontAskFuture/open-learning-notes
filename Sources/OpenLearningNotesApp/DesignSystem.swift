import AppKit
import CoreEngine
import CoreModels
import Foundation
import LLMBackends
import SwiftUI

// MARK: - Workspace Navigation Sections

enum WorkspaceSection: String, CaseIterable, Identifiable, Hashable {
    case qa
    case sources
    case triage
    case notes
    case study
    case graph
    case diffs

    var id: String { rawValue }

    var title: String {
        switch self {
        case .qa: return "Ask & Ground"
        case .sources: return "Sources & Ping"
        case .triage: return "Reading Triage"
        case .notes: return "Notes"
        case .study: return "Study & FSRS"
        case .graph: return "Mastery Graph"
        case .diffs: return "Upstream Diffs"
        }
    }

    var shortTitle: String {
        switch self {
        case .qa: return "Q&A"
        case .sources: return "Sources"
        case .triage: return "Triage"
        case .notes: return "Notes"
        case .study: return "Study"
        case .graph: return "Graph"
        case .diffs: return "Diffs"
        }
    }

    var systemImage: String {
        switch self {
        case .qa: return "sparkles.rectangle.stack"
        case .sources: return "doc.text.magnifyingglass"
        case .triage: return "tray.and.arrow.down"
        case .notes: return "square.and.pencil"
        case .study: return "rectangle.stack.badge.play"
        case .graph: return "point.3.connected.trianglepath.dotted"
        case .diffs: return "exclamationmark.triangle"
        }
    }

    var shortcutIndex: Int {
        switch self {
        case .qa: return 1
        case .sources: return 2
        case .triage: return 3
        case .notes: return 4
        case .study: return 5
        case .graph: return 6
        case .diffs: return 7
        }
    }

    var shortcutKey: KeyEquivalent {
        KeyEquivalent(Character("\(shortcutIndex)"))
    }

    static func fromCLIArgument(_ raw: String) -> WorkspaceSection? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "qa", "ask", "ground": return .qa
        case "sources", "source", "ping", "reader": return .sources
        case "triage", "crawl", "inbox": return .triage
        case "notes", "note", "editor": return .notes
        case "study", "fsrs", "review", "cards": return .study
        case "graph", "mastery", "dag": return .graph
        case "diffs", "diff", "stale", "updates": return .diffs
        default: return nil
        }
    }
}

// MARK: - Color Palette (PRD §5.3 Mastery Heatmap & Native macOS Semantics)

enum OLNTheme {
    // Exact PRD FR-5.3 Mastery Heatmap Colors
    static let unexploredSlate = Color(hex: 0x64748B)
    static let fragileCoral = Color(hex: 0xEF4444)
    static let consolidatingAmber = Color(hex: 0xF59E0B)
    static let masteredEmerald = Color(hex: 0x10B981)
    static let staleIndigo = Color(hex: 0x6366F1)

    // Semantic Accents
    static let modeAShieldGreen = Color(hex: 0x059669)
    static let beyondSourcesAmber = Color(hex: 0xD97706)
    static let pinnedTierBlue = Color(hex: 0x2563EB)
    static let supplementalTeal = Color(hex: 0x0D9488)
    static let userNotePurple = Color(hex: 0x7C3AED)

    // Native Adaptive Surfaces
    static let cardBackground = Color(nsColor: .controlBackgroundColor)
    static let windowBackground = Color(nsColor: .windowBackgroundColor)
    static let editorBackground = Color(nsColor: .textBackgroundColor)
    static let subtleBorder = Color(nsColor: .separatorColor).opacity(0.65)

    static func color(for mastery: MasteryState) -> Color {
        switch mastery {
        case .unexplored: return unexploredSlate
        case .fragile: return fragileCoral
        case .consolidating: return consolidatingAmber
        case .mastered: return masteredEmerald
        }
    }

    static func label(for mastery: MasteryState) -> String {
        switch mastery {
        case .unexplored: return "Unexplored"
        case .fragile: return "Fragile"
        case .consolidating: return "Consolidating"
        case .mastered: return "Mastered"
        }
    }

    static func color(for tier: CorpusTrustTier) -> Color {
        switch tier {
        case .pinnedAuthoritative: return pinnedTierBlue
        case .supplementalReading: return supplementalTeal
        case .userNote: return userNotePurple
        }
    }

    static func badgeTitle(for tier: CorpusTrustTier) -> String {
        switch tier {
        case .pinnedAuthoritative: return "Tier 1 · Pinned"
        case .supplementalReading: return "Tier 2 · Supplemental"
        case .userNote: return "Tier 3 · Note"
        }
    }

    static func shortBadgeTitle(for tier: CorpusTrustTier) -> String {
        switch tier {
        case .pinnedAuthoritative: return "T1"
        case .supplementalReading: return "T2"
        case .userNote: return "T3"
        }
    }

    static func label(for provider: ProviderKind) -> String {
        switch provider {
        case .claudeCode: return "Claude Code"
        case .antigravity: return "Antigravity (agy)"
        case .directAPI: return "BYOK Direct API"
        case .codex: return "Codex"
        case .acpGeneric: return "ACP CLI"
        case .localMLX: return "Local MLX"
        }
    }

    static func shortLabel(for provider: ProviderKind) -> String {
        switch provider {
        case .claudeCode: return "Claude Code"
        case .antigravity: return "Antigravity agy"
        case .directAPI: return "BYOK API"
        case .codex: return "Codex"
        case .acpGeneric: return "ACP"
        case .localMLX: return "MLX"
        }
    }

    static func label(for mode: StrictGroundingMode) -> String {
        switch mode {
        case .pinnedOnly: return "Pinned Only"
        case .allSources: return "All Selected"
        case .augmented: return "Beyond Sources"
        }
    }

    static func label(for sourceType: SourceType) -> String {
        switch sourceType {
        case .llmsTxt: return "llms.txt"
        case .gitRepo: return "GitHub Docs"
        case .sitemapDoc: return "Docs Sitemap"
        case .webArticle: return "Web Article"
        case .pdf: return "PDF"
        case .localMarkdown: return "Markdown"
        }
    }

    static func icon(for sourceType: SourceType) -> String {
        switch sourceType {
        case .llmsTxt: return "doc.plaintext"
        case .gitRepo: return "chevron.left.forwardslash.chevron.right"
        case .sitemapDoc: return "network"
        case .webArticle: return "globe"
        case .pdf: return "doc.richtext"
        case .localMarkdown: return "doc.text"
        }
    }

    static func label(for itemType: StudyItemType) -> String {
        switch itemType {
        case .flashcardQA: return "Q&A"
        case .flashcardCloze: return "Cloze"
        case .contrastCard: return "Contrast"
        case .codePrediction: return "Code"
        case .mcq: return "MCQ"
        case .shortAnswer: return "Short Answer"
        }
    }

    static func label(for edgeType: GraphEdgeType) -> String {
        switch edgeType {
        case .prerequisiteOf: return "prerequisite of"
        case .partOf: return "part of"
        case .implements: return "implements"
        case .contrastsWith: return "contrasts with"
        case .citedIn: return "cited in"
        case .linksTo: return "links to"
        case .contradicts: return "contradicts"
        case .encompasses: return "encompasses"
        }
    }

    static func label(for health: ProviderHealthStatus) -> String {
        switch health {
        case .healthy: return "Ready"
        case .degraded: return "Degraded"
        case .unauthenticated: return "Sign In Required"
        case .unavailable: return "Not Installed"
        }
    }

    static func color(for health: ProviderHealthStatus) -> Color {
        switch health {
        case .healthy: return masteredEmerald
        case .degraded: return consolidatingAmber
        case .unauthenticated: return consolidatingAmber
        case .unavailable: return unexploredSlate
        }
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

// MARK: - Formatting Helpers

enum OLNFormatters {
    static func intervalDays(_ days: Double) -> String {
        if days < 1.0 / 24.0 {
            let mins = max(1, Int((days * 1_440.0).rounded()))
            return "\(mins)m"
        } else if days < 1.0 {
            let hours = max(1, Int((days * 24.0).rounded()))
            return "\(hours)h"
        } else if days < 30.0 {
            if days < 10.0 {
                return String(format: "%.1fd", days)
            }
            return "\(Int(days.rounded()))d"
        } else if days < 365.0 {
            let months = days / 30.0
            return String(format: "%.1fmo", months)
        } else {
            let years = days / 365.0
            return String(format: "%.1fy", years)
        }
    }

    static func simHashHex(_ value: UInt64) -> String {
        String(format: "0x%08X", UInt32(truncatingIfNeeded: value >> 32))
    }

    static func relativeDate(_ date: Date?) -> String {
        guard let date else { return "Never" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    static func percentage(_ value: Double) -> String {
        "\(Int((min(max(value, 0.0), 1.0) * 100.0).rounded()))%"
    }
}

// MARK: - Reusable Micro-Components

struct PillBadge: View {
    let text: String
    var systemImage: String? = nil
    let tint: Color
    var filled: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .foregroundStyle(filled ? Color.white : tint)
        .background(
            Capsule(style: .continuous)
                .fill(filled ? tint : tint.opacity(0.14))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(tint.opacity(filled ? 0.0 : 0.28), lineWidth: 0.75)
        )
        .fixedSize(horizontal: true, vertical: false)
    }
}

struct KeycapBadge: View {
    let label: String

    init(_ label: String) {
        self.label = label
    }

    var body: some View {
        Text(label)
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color(nsColor: .quaternaryLabelColor).opacity(0.25))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.75)
            )
    }
}

struct SurfaceCard<Content: View>: View {
    var padding: CGFloat = 14
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(OLNTheme.cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(OLNTheme.subtleBorder, lineWidth: 0.75)
            )
    }
}

struct ModeAShieldBadge: View {
    @State private var showPopover = false

    var body: some View {
        Button {
            showPopover.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.system(size: 11, weight: .semibold))
                Text("Mode A · Zero-Tool Shield")
                    .font(.system(size: 11, weight: .semibold))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .foregroundStyle(OLNTheme.modeAShieldGreen)
            .background(
                Capsule(style: .continuous)
                    .fill(OLNTheme.modeAShieldGreen.opacity(0.12))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(OLNTheme.modeAShieldGreen.opacity(0.32), lineWidth: 0.8)
            )
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showPopover, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Label("Mode A Zero-Tool Prompt-Injection Lockdown", systemImage: "lock.shield.fill")
                    .font(.headline)
                    .foregroundStyle(OLNTheme.modeAShieldGreen)
                Text("All untrusted documents, web pages, and PDFs execute under runtime-enforced zero-tool isolation:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Label("Zero shell, filesystem, or network tools exposed to LLM", systemImage: "nosign")
                    Label("Empty 0555 sandbox CWD outside vault and $HOME", systemImage: "folder.badge.minus")
                    Label("Deterministic <source_chunks> [C#] Swift citation verification", systemImage: "checkmark.seal")
                    Label("Quarantined Reading Triage never leaks into RAG", systemImage: "tray.full")
                }
                .font(.caption)
            }
            .padding(14)
            .frame(width: 340)
        }
    }
}

struct ToastBanner: View {
    enum Style {
        case info
        case success
        case warning
        case error

        var tint: Color {
            switch self {
            case .info: return OLNTheme.pinnedTierBlue
            case .success: return OLNTheme.masteredEmerald
            case .warning: return OLNTheme.consolidatingAmber
            case .error: return OLNTheme.fragileCoral
            }
        }

        var icon: String {
            switch self {
            case .info: return "info.circle.fill"
            case .success: return "checkmark.circle.fill"
            case .warning: return "exclamationmark.triangle.fill"
            case .error: return "xmark.octagon.fill"
            }
        }
    }

    let message: String
    let style: Style
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: style.icon)
                .foregroundStyle(style.tint)
                .font(.system(size: 14, weight: .semibold))
            Text(message)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer(minLength: 8)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(style.tint.opacity(0.35), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.14), radius: 12, y: 4)
        .frame(maxWidth: 540)
    }
}
