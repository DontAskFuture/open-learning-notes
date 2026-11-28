import AppKit
import CoreEngine
import CoreModels
import Foundation
import LLMBackends
import SwiftUI

// MARK: - Adaptive Appearance Mode

enum AppearanceMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return "Auto"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    var systemImage: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    static func fromCLIArgument(_ raw: String) -> AppearanceMode? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "system", "auto": return .system
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }
}

// MARK: - Workspace Navigation Sections (5 Concise Workspaces)

enum WorkspaceSection: String, CaseIterable, Identifiable, Hashable {
    case qa
    case sources
    case notes
    case study
    case graph

    var id: String { rawValue }

    var title: String {
        switch self {
        case .qa: return "Ask"
        case .sources: return "Sources"
        case .notes: return "Notes"
        case .study: return "Study"
        case .graph: return "Graph"
        }
    }

    var systemImage: String {
        switch self {
        case .qa: return "bubble.left.and.text.bubble.right"
        case .sources: return "books.vertical"
        case .notes: return "square.and.pencil"
        case .study: return "rectangle.stack"
        case .graph: return "point.3.connected.trianglepath.dotted"
        }
    }

    var shortcutIndex: Int {
        switch self {
        case .qa: return 1
        case .sources: return 2
        case .notes: return 3
        case .study: return 4
        case .graph: return 5
        }
    }

    var shortcutKey: KeyEquivalent {
        KeyEquivalent(Character("\(shortcutIndex)"))
    }

    static func fromCLIArgument(_ raw: String) -> WorkspaceSection? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "qa", "ask", "ground", "chat": return .qa
        case "sources", "source", "ping", "reader", "library", "triage", "crawl", "inbox", "diffs", "diff", "stale", "updates":
            return .sources
        case "notes", "note", "editor": return .notes
        case "study", "fsrs", "review", "cards", "staging", "dashboard", "progress": return .study
        case "graph", "mastery", "dag": return .graph
        default: return nil
        }
    }
}

enum SourcesHubTab: String, CaseIterable, Identifiable, Hashable {
    case library = "Library"
    case inbox = "Inbox"
    case updates = "Updates"

    var id: String { rawValue }
}

// MARK: - Semantic Adaptive Theme Palette (Light & Dark)

struct ThemePalette: Sendable {
    let isDark: Bool

    // Surfaces
    let canvas: Color
    let sidebar: Color
    let rail: Color
    let card: Color
    let cardMuted: Color
    let editorSurface: Color
    let inputSurface: Color
    let selectedRow: Color
    let hoverRow: Color

    // Hairline Borders & Shadows
    let border: Color
    let borderStrong: Color
    let cardShadow: Color
    let floatingShadow: Color

    // Typography Ink
    let inkPrimary: Color
    let inkSecondary: Color
    let inkTertiary: Color

    // Brand Accent
    let accent: Color
    let accentFill: Color
    let accentSoft: Color

    // Canvas Dot Grid
    let dotGrid: Color

    // High-Contrast Adaptive Status Tints (Ink + Soft Pastel/Translucent Background)
    let emeraldInk: Color
    let emeraldBg: Color
    let amberInk: Color
    let amberBg: Color
    let coralInk: Color
    let coralBg: Color
    let indigoInk: Color
    let indigoBg: Color
    let blueInk: Color
    let blueBg: Color
    let purpleInk: Color
    let purpleBg: Color
    let slateInk: Color
    let slateBg: Color
    let tealInk: Color
    let tealBg: Color

    static func resolve(_ colorScheme: ColorScheme) -> ThemePalette {
        colorScheme == .dark ? dark : light
    }

    static let light = ThemePalette(
        isDark: false,
        canvas: Color(hex: 0xF9FAFB),
        sidebar: Color(hex: 0xF3F4F6),
        rail: Color(hex: 0xF6F7F9),
        card: Color(hex: 0xFFFFFF),
        cardMuted: Color(hex: 0xF3F4F6),
        editorSurface: Color(hex: 0xFFFFFF),
        inputSurface: Color(hex: 0xFFFFFF),
        selectedRow: Color(hex: 0xE5E7EB).opacity(0.65),
        hoverRow: Color(hex: 0xE5E7EB).opacity(0.38),
        border: Color(hex: 0xE5E7EB),
        borderStrong: Color(hex: 0xD1D5DB),
        cardShadow: Color.black.opacity(0.045),
        floatingShadow: Color.black.opacity(0.09),
        inkPrimary: Color(hex: 0x111827),
        inkSecondary: Color(hex: 0x6B7280),
        inkTertiary: Color(hex: 0x9CA3AF),
        accent: Color(hex: 0x2563EB),
        accentFill: Color(hex: 0x2563EB),
        accentSoft: Color(hex: 0xEFF6FF),
        dotGrid: Color(hex: 0xCBD5E1).opacity(0.65),
        emeraldInk: Color(hex: 0x047857),
        emeraldBg: Color(hex: 0xECFDF5),
        amberInk: Color(hex: 0xB45309),
        amberBg: Color(hex: 0xFFFBEB),
        coralInk: Color(hex: 0xB91C1C),
        coralBg: Color(hex: 0xFEF2F2),
        indigoInk: Color(hex: 0x4338CA),
        indigoBg: Color(hex: 0xEEF2FF),
        blueInk: Color(hex: 0x1D4ED8),
        blueBg: Color(hex: 0xEFF6FF),
        purpleInk: Color(hex: 0x6D28D9),
        purpleBg: Color(hex: 0xF5F3FF),
        slateInk: Color(hex: 0x475569),
        slateBg: Color(hex: 0xF1F5F9),
        tealInk: Color(hex: 0x0F766E),
        tealBg: Color(hex: 0xF0FDFA)
    )

    static let dark = ThemePalette(
        isDark: true,
        canvas: Color(hex: 0x121316),
        sidebar: Color(hex: 0x16181D),
        rail: Color(hex: 0x15171C),
        card: Color(hex: 0x1A1C21),
        cardMuted: Color(hex: 0x22252C),
        editorSurface: Color(hex: 0x14161A),
        inputSurface: Color(hex: 0x1C1F26),
        selectedRow: Color.white.opacity(0.085),
        hoverRow: Color.white.opacity(0.045),
        border: Color.white.opacity(0.085),
        borderStrong: Color.white.opacity(0.15),
        cardShadow: Color.black.opacity(0.28),
        floatingShadow: Color.black.opacity(0.45),
        inkPrimary: Color(hex: 0xF3F4F6),
        inkSecondary: Color(hex: 0x9CA3AF),
        inkTertiary: Color(hex: 0x6B7280),
        accent: Color(hex: 0x60A5FA),
        accentFill: Color(hex: 0x3B82F6),
        accentSoft: Color(hex: 0x3B82F6).opacity(0.16),
        dotGrid: Color.white.opacity(0.085),
        emeraldInk: Color(hex: 0x34D399),
        emeraldBg: Color(hex: 0x10B981).opacity(0.16),
        amberInk: Color(hex: 0xFBBF24),
        amberBg: Color(hex: 0xF59E0B).opacity(0.16),
        coralInk: Color(hex: 0xF87171),
        coralBg: Color(hex: 0xEF4444).opacity(0.16),
        indigoInk: Color(hex: 0x818CF8),
        indigoBg: Color(hex: 0x6366F1).opacity(0.18),
        blueInk: Color(hex: 0x60A5FA),
        blueBg: Color(hex: 0x3B82F6).opacity(0.16),
        purpleInk: Color(hex: 0xA78BFA),
        purpleBg: Color(hex: 0x8B5CF6).opacity(0.16),
        slateInk: Color(hex: 0x94A3B8),
        slateBg: Color(hex: 0x64748B).opacity(0.18),
        tealInk: Color(hex: 0x2DD4BF),
        tealBg: Color(hex: 0x14B8A6).opacity(0.16)
    )

    func masteryColors(for state: MasteryState) -> (ink: Color, bg: Color, dot: Color) {
        switch state {
        case .unexplored: return (slateInk, slateBg, OLNTheme.unexploredSlate)
        case .fragile: return (coralInk, coralBg, OLNTheme.fragileCoral)
        case .consolidating: return (amberInk, amberBg, OLNTheme.consolidatingAmber)
        case .mastered: return (emeraldInk, emeraldBg, OLNTheme.masteredEmerald)
        }
    }

    func healthColors(for status: ProviderHealthStatus) -> (ink: Color, bg: Color, dot: Color) {
        switch status {
        case .healthy: return (emeraldInk, emeraldBg, OLNTheme.masteredEmerald)
        case .degraded, .unauthenticated: return (amberInk, amberBg, OLNTheme.consolidatingAmber)
        case .unavailable: return (slateInk, slateBg, OLNTheme.unexploredSlate)
        }
    }
}

// MARK: - Color Palette & Domain Labels

enum OLNTheme {
    // Mastery Heatmap Dots & Swatches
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

    static let projectAccentSwatches: [String] = [
        "#3B82F6", "#10B981", "#8B5CF6", "#F59E0B",
        "#EF4444", "#06B6D4", "#EC4899", "#6366F1"
    ]

    static let projectIconChoices: [String] = [
        "cpu", "sparkles", "folder", "book.closed",
        "terminal", "network", "atom", "graduationcap",
        "flask", "function", "globe", "doc.text"
    ]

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
        case .pinnedAuthoritative: return "Pinned"
        case .supplementalReading: return "Supplemental"
        case .userNote: return "Note"
        }
    }

    static func label(for provider: ProviderKind) -> String {
        switch provider {
        case .claudeCode: return "Claude Code"
        case .antigravity: return "Antigravity"
        case .directAPI: return "Direct API"
        case .codex: return "Codex"
        case .acpGeneric: return "ACP"
        case .localMLX: return "Local MLX"
        }
    }

    static func shortLabel(for provider: ProviderKind) -> String {
        switch provider {
        case .claudeCode: return "Claude Code"
        case .antigravity: return "Antigravity"
        case .directAPI: return "Direct API"
        case .codex: return "Codex"
        case .acpGeneric: return "ACP"
        case .localMLX: return "MLX"
        }
    }

    static func conciseScopeLabel(for mode: StrictGroundingMode) -> String {
        switch mode {
        case .pinnedOnly: return "Pinned"
        case .allSources: return "All"
        case .augmented: return "Open"
        }
    }

    static func label(for mode: StrictGroundingMode) -> String {
        switch mode {
        case .pinnedOnly: return "Pinned only"
        case .allSources: return "All selected"
        case .augmented: return "Open knowledge"
        }
    }

    static func label(for sourceType: SourceType) -> String {
        switch sourceType {
        case .llmsTxt: return "Docs"
        case .gitRepo: return "GitHub"
        case .sitemapDoc: return "Docs"
        case .webArticle: return "Article"
        case .pdf: return "PDF"
        case .localMarkdown: return "Markdown"
        }
    }

    static func icon(for sourceType: SourceType) -> String {
        switch sourceType {
        case .llmsTxt: return "doc.plaintext"
        case .gitRepo: return "chevron.left.forwardslash.chevron.right"
        case .sitemapDoc: return "doc.text"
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
        case .mcq: return "Multiple Choice"
        case .shortAnswer: return "Short Answer"
        }
    }

    static func label(for edgeType: GraphEdgeType) -> String {
        switch edgeType {
        case .prerequisiteOf: return "prerequisite"
        case .partOf: return "part of"
        case .implements: return "implements"
        case .contrastsWith: return "contrasts"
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
        case .unauthenticated: return "Sign in"
        case .unavailable: return "Not installed"
        }
    }

    static func color(for health: ProviderHealthStatus) -> Color {
        switch health {
        case .healthy: return masteredEmerald
        case .degraded, .unauthenticated: return consolidatingAmber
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

    init(hexString: String, fallback: Color = OLNTheme.pinnedTierBlue) {
        let cleaned = hexString
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        guard cleaned.count == 6, let value = UInt32(cleaned, radix: 16) else {
            self = fallback
            return
        }
        self.init(hex: value)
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

    static func relativeDate(_ date: Date?) -> String {
        guard let date else { return "Never" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    static func percentage(_ value: Double) -> String {
        "\(Int((min(max(value, 0.0), 1.0) * 100.0).rounded()))%"
    }

    static func shortHost(from urlString: String) -> String {
        if let url = URL(string: urlString), let host = url.host, !host.isEmpty {
            return host.replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
        }
        return urlString
    }
}

// MARK: - Refined Adaptive Micro-Components

struct SoftBadge: View {
    let text: String
    var systemImage: String? = nil
    let ink: Color
    let background: Color

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 9.5, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
        }
        .padding(.horizontal, 7.5)
        .padding(.vertical, 3)
        .foregroundStyle(ink)
        .background(
            Capsule(style: .continuous)
                .fill(background)
        )
        .fixedSize(horizontal: true, vertical: false)
    }
}

struct KeycapBadge: View {
    @Environment(\.colorScheme) private var colorScheme
    let label: String

    init(_ label: String) {
        self.label = label
    }

    var body: some View {
        let theme = ThemePalette.resolve(colorScheme)
        Text(label)
            .font(.system(size: 10, weight: .medium, design: .rounded))
            .foregroundStyle(theme.inkSecondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(theme.cardMuted)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(theme.border, lineWidth: 0.75)
            )
    }
}

struct SurfaceCard<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    var padding: CGFloat = 16
    var cornerRadius: CGFloat = 12
    @ViewBuilder let content: () -> Content

    var body: some View {
        let theme = ThemePalette.resolve(colorScheme)
        content()
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(theme.card)
                    .shadow(color: theme.cardShadow, radius: 8, y: 2)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(theme.border, lineWidth: 0.75)
            )
    }
}

/// Compact shield icon button tucked cleanly inside the composer — opens Mode A security details on demand.
struct ModeAShieldIconButton: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var showPopover = false

    var body: some View {
        let theme = ThemePalette.resolve(colorScheme)
        Button {
            showPopover.toggle()
        } label: {
            Image(systemName: "lock.shield")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(theme.emeraldInk)
                .frame(width: 24, height: 24)
                .background(
                    Circle()
                        .fill(theme.emeraldBg)
                )
        }
        .buttonStyle(.plain)
        .help("Mode A Zero-Tool Isolation active")
        .popover(isPresented: $showPopover, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 7) {
                    Image(systemName: "checkmark.shield.fill")
                        .foregroundStyle(theme.emeraldInk)
                    Text("Zero-Tool Isolation Active")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.inkPrimary)
                }
                Text("Untrusted documents run under strict Mode A prompt-injection lockdown:")
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.inkSecondary)
                VStack(alignment: .leading, spacing: 5) {
                    Label("No shell, filesystem, or network tools exposed", systemImage: "nosign")
                    Label("Read-only sandbox directory outside your vault", systemImage: "folder.badge.minus")
                    Label("Every citation verified locally against source spans", systemImage: "checkmark.seal")
                    Label("Inbox articles quarantined until promoted", systemImage: "tray")
                }
                .font(.system(size: 11.5))
                .foregroundStyle(theme.inkPrimary)
            }
            .padding(14)
            .frame(width: 310)
            .background(theme.card)
        }
    }
}

struct ToastBanner: View {
    @Environment(\.colorScheme) private var colorScheme

    enum Style {
        case info
        case success
        case warning
        case error

        func tint(in theme: ThemePalette) -> Color {
            switch self {
            case .info: return theme.blueInk
            case .success: return theme.emeraldInk
            case .warning: return theme.amberInk
            case .error: return theme.coralInk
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
        let theme = ThemePalette.resolve(colorScheme)
        let tint = style.tint(in: theme)

        HStack(spacing: 10) {
            Image(systemName: style.icon)
                .foregroundStyle(tint)
                .font(.system(size: 13.5, weight: .semibold))
            Text(message)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(theme.inkPrimary)
                .lineLimit(2)
            Spacer(minLength: 8)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(theme.inkTertiary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(theme.card)
                .shadow(color: theme.floatingShadow, radius: 16, y: 6)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(theme.borderStrong, lineWidth: 0.75)
        )
        .frame(maxWidth: 480)
    }
}
