import CoreEngine
import CoreModels
import Foundation
import LLMBackends

// MARK: - Selectable Model Option

/// Normalized selectable model entry shown in the chat composer toggle and Settings.
struct ModelOption: Identifiable, Hashable, Sendable {
    /// Stable SwiftUI identifier (`"__auto__"` for provider default `nil`, otherwise exact `modelID`).
    let id: String
    /// Exact model ID passed into `CoreEngine` / `TurnRequest` (`nil` = provider default / Auto).
    let modelID: String?
    /// Human-readable title displayed in menus and Settings (e.g., `"Gemini 3.8 Flash"`).
    let displayName: String
    /// Concise title for tight surfaces like the composer pill (e.g., `"Sonnet"`, `"Gemini 3.8 Flash"`).
    let compactName: String
    /// Fast / Balanced / Deep tier badge.
    let tier: ModelTier
    /// Whether this model appears in the Recommended group when a provider exposes many models.
    let isRecommended: Bool
    /// Whether this entry was confirmed by live provider health discovery.
    let isLiveDiscovered: Bool

    static let autoSelectionID = "__auto__"

    init(
        modelID: String?,
        displayName: String,
        compactName: String? = nil,
        tier: ModelTier = .fast,
        isRecommended: Bool = false,
        isLiveDiscovered: Bool = false
    ) {
        self.id = modelID ?? Self.autoSelectionID
        self.modelID = modelID
        self.displayName = displayName
        self.compactName = compactName ?? displayName
        self.tier = tier
        self.isRecommended = isRecommended
        self.isLiveDiscovered = isLiveDiscovered
    }
}

// MARK: - Model Catalog & Live Discovery Merger

/// Central model catalog merging live `ProviderHealth.availableModels` with curated presets
/// across Claude Code, Antigravity (`agy`), and Direct API (Anthropic / OpenAI / Gemini).
enum ModelCatalog {
    static let primaryProviders: [ProviderKind] = [.claudeCode, .antigravity, .directAPI]

    // MARK: - Provider & Sub-Provider Labels

    static func directAPILabel(for subProvider: DirectAPIProvider) -> String {
        switch subProvider {
        case .anthropic: return "Anthropic"
        case .openAI: return "OpenAI"
        case .gemini: return "Gemini"
        }
    }

    static func providerShortPrefix(
        providerKind: ProviderKind,
        directAPIProvider: DirectAPIProvider
    ) -> String {
        switch providerKind {
        case .claudeCode: return "Claude"
        case .antigravity: return "Antigravity"
        case .directAPI: return directAPILabel(for: directAPIProvider)
        case .codex: return "Codex"
        case .acpGeneric: return "ACP"
        case .localMLX: return "MLX"
        }
    }

    /// Storage bucket key for remembering the user's last-chosen model per provider (and Direct API vendor).
    static func persistenceBucketKey(
        providerKind: ProviderKind,
        directAPIProvider: DirectAPIProvider
    ) -> String {
        if providerKind == .directAPI {
            return "\(providerKind.rawValue).\(directAPIProvider.rawValue)"
        }
        return providerKind.rawValue
    }

    // MARK: - Curated Presets

    static let claudeCodePresets: [ModelOption] = [
        ModelOption(modelID: nil, displayName: "Auto (Default)", compactName: "Auto", tier: .fast, isRecommended: true),
        ModelOption(modelID: "sonnet", displayName: "Claude Sonnet", compactName: "Sonnet", tier: .fast, isRecommended: true),
        ModelOption(modelID: "opus", displayName: "Claude Opus", compactName: "Opus", tier: .deep, isRecommended: true),
        ModelOption(modelID: "haiku", displayName: "Claude Haiku", compactName: "Haiku", tier: .fast, isRecommended: true)
    ]

    static let antigravityCuratedPresets: [ModelOption] = [
        ModelOption(modelID: "gemini-3.8-flash", displayName: "Gemini 3.8 Flash", compactName: "Gemini 3.8 Flash", tier: .fast, isRecommended: true),
        ModelOption(modelID: "gemini-4-neon", displayName: "Gemini 4 Neon", compactName: "Gemini 4 Neon", tier: .deep, isRecommended: true),
        ModelOption(modelID: "claude-sonnet-5-5", displayName: "Claude Sonnet 5.5", compactName: "Sonnet 5.5", tier: .balanced, isRecommended: true),
        ModelOption(modelID: "claude-opus-5-5", displayName: "Claude Opus 5.5", compactName: "Opus 5.5", tier: .deep, isRecommended: true)
    ]

    static func directAPIPresets(for subProvider: DirectAPIProvider) -> [ModelOption] {
        switch subProvider {
        case .anthropic:
            return [
                ModelOption(modelID: "claude-sonnet-4-5", displayName: "Claude Sonnet 4.5", compactName: "Sonnet 4.5", tier: .fast, isRecommended: true),
                ModelOption(modelID: "claude-opus-4-1", displayName: "Claude Opus 4.1", compactName: "Opus 4.1", tier: .deep, isRecommended: true),
                ModelOption(modelID: "claude-haiku-3-5", displayName: "Claude Haiku 3.5", compactName: "Haiku 3.5", tier: .fast, isRecommended: true)
            ]
        case .openAI:
            return [
                ModelOption(modelID: "gpt-4.1", displayName: "GPT-4.1", compactName: "GPT-4.1", tier: .deep, isRecommended: true),
                ModelOption(modelID: "gpt-4.1-mini", displayName: "GPT-4.1 Mini", compactName: "GPT-4.1 Mini", tier: .fast, isRecommended: true),
                ModelOption(modelID: "o4-mini", displayName: "o4-mini", compactName: "o4-mini", tier: .balanced, isRecommended: true)
            ]
        case .gemini:
            return [
                ModelOption(modelID: "gemini-2.5-pro", displayName: "Gemini 2.5 Pro", compactName: "Gemini 2.5 Pro", tier: .deep, isRecommended: true),
                ModelOption(modelID: "gemini-2.5-flash", displayName: "Gemini 2.5 Flash", compactName: "Gemini 2.5 Flash", tier: .fast, isRecommended: true)
            ]
        }
    }

    // MARK: - Dynamic Merged Model List

    /// Returns all selectable models for `(providerKind, directAPIProvider)`, merging live health discovery
    /// cleanly with curated presets and deduplicating Antigravity effort variants by base model.
    static func models(
        for providerKind: ProviderKind,
        directAPIProvider: DirectAPIProvider,
        healths: [ProviderHealth]
    ) -> [ModelOption] {
        let health = healths.first(where: { $0.provider == providerKind })
        let liveIDs = health?.availableModels ?? []

        switch providerKind {
        case .claudeCode:
            return mergeClaudeCodeModels(liveIDs: liveIDs)
        case .antigravity:
            return mergeAntigravityModels(liveIDs: liveIDs)
        case .directAPI:
            let matchesSubProvider = health?.loggedInAccount == "BYOK (\(directAPIProvider.rawValue))"
            return mergeDirectAPIModels(
                subProvider: directAPIProvider,
                liveIDs: matchesSubProvider ? liveIDs : []
            )
        default:
            if liveIDs.isEmpty {
                return [ModelOption(modelID: nil, displayName: "Auto (Default)", compactName: "Auto", tier: .fast, isRecommended: true)]
            }
            return deduplicatedOptions(from: liveIDs, providerKind: providerKind, isRecommended: true)
        }
    }

    private static func mergeClaudeCodeModels(liveIDs: [String]) -> [ModelOption] {
        let liveSet = Set(liveIDs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        var results: [ModelOption] = claudeCodePresets.map { preset in
            let isLive = preset.modelID.map { liveSet.contains($0.lowercased()) } ?? !liveSet.isEmpty
            return ModelOption(
                modelID: preset.modelID,
                displayName: preset.displayName,
                compactName: preset.compactName,
                tier: preset.tier,
                isRecommended: true,
                isLiveDiscovered: isLive
            )
        }
        var seen = Set(results.compactMap { $0.modelID?.lowercased() })

        for raw in liveIDs {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            results.append(
                ModelOption(
                    modelID: trimmed,
                    displayName: humanizeModelName(trimmed),
                    compactName: compactModelName(trimmed),
                    tier: inferTier(for: trimmed),
                    isRecommended: false,
                    isLiveDiscovered: true
                )
            )
        }
        return results
    }

    private static func mergeAntigravityModels(liveIDs: [String]) -> [ModelOption] {
        guard !liveIDs.isEmpty else {
            return antigravityCuratedPresets
        }

        // Antigravity `agy models` returns effort-suffixed entries (`gemini-3.8-flash-low`, `-medium`, `-high`).
        // `AntigravityAdapter.parseModelAndThoughtLevel` maps base model IDs + separately selected `ReasoningEffort`
        // directly to ACP `model` + `thought_level` config options, so deduplicate cleanly by base model!
        let curatedByID = Dictionary(uniqueKeysWithValues: antigravityCuratedPresets.compactMap { opt in
            opt.modelID.map { ($0.lowercased(), opt) }
        })
        let recommendedPriority = ["gemini-3.8-flash", "gemini-4-neon", "claude-sonnet-5-5", "claude-opus-5-5"]

        var orderedBaseIDs: [String] = []
        var seen = Set<String>()
        for raw in liveIDs {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let base = AntigravityAdapter.parseModelAndThoughtLevel(modelID: trimmed, fallbackEffort: .low).baseModel
            let key = base.lowercased()
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            orderedBaseIDs.append(base)
        }

        // Surface recommended flagship & fast models first in deterministic order, then remaining live models.
        var recommended: [ModelOption] = []
        var remaining: [ModelOption] = []

        for priorityID in recommendedPriority {
            if let liveMatch = orderedBaseIDs.first(where: { $0.lowercased() == priorityID }) {
                let preset = curatedByID[priorityID]
                recommended.append(
                    ModelOption(
                        modelID: liveMatch,
                        displayName: preset?.displayName ?? humanizeModelName(liveMatch),
                        compactName: preset?.compactName ?? compactModelName(liveMatch),
                        tier: preset?.tier ?? inferTier(for: liveMatch),
                        isRecommended: true,
                        isLiveDiscovered: true
                    )
                )
            }
        }

        let recommendedSet = Set(recommended.compactMap { $0.modelID?.lowercased() })
        for base in orderedBaseIDs where !recommendedSet.contains(base.lowercased()) {
            remaining.append(
                ModelOption(
                    modelID: base,
                    displayName: humanizeModelName(base),
                    compactName: compactModelName(base),
                    tier: inferTier(for: base),
                    isRecommended: false,
                    isLiveDiscovered: true
                )
            )
        }

        // If a future agy build ships entirely new model names, promote the first 4 as recommended.
        if recommended.isEmpty && remaining.count > 4 {
            for idx in 0..<4 {
                let item = remaining[idx]
                remaining[idx] = ModelOption(
                    modelID: item.modelID,
                    displayName: item.displayName,
                    compactName: item.compactName,
                    tier: item.tier,
                    isRecommended: true,
                    isLiveDiscovered: item.isLiveDiscovered
                )
            }
        }

        return recommended + remaining
    }

    private static func mergeDirectAPIModels(
        subProvider: DirectAPIProvider,
        liveIDs: [String]
    ) -> [ModelOption] {
        let presets = directAPIPresets(for: subProvider)
        let normalizedLive = liveIDs.map { normalizeDirectAPIModelID($0) }.filter { !$0.isEmpty }
        let liveSet = Set(normalizedLive.map { $0.lowercased() })

        var results: [ModelOption] = presets.map { preset in
            let isLive = preset.modelID.map { liveSet.contains($0.lowercased()) } ?? false
            return ModelOption(
                modelID: preset.modelID,
                displayName: preset.displayName,
                compactName: preset.compactName,
                tier: preset.tier,
                isRecommended: true,
                isLiveDiscovered: isLive
            )
        }
        var seen = Set(results.compactMap { $0.modelID?.lowercased() })

        for live in normalizedLive {
            let key = live.lowercased()
            guard !seen.contains(key), isChatCapableDirectAPIModel(live, subProvider: subProvider) else { continue }
            seen.insert(key)
            results.append(
                ModelOption(
                    modelID: live,
                    displayName: humanizeModelName(live),
                    compactName: compactModelName(live),
                    tier: inferTier(for: live),
                    isRecommended: false,
                    isLiveDiscovered: true
                )
            )
        }
        return results
    }

    private static func deduplicatedOptions(
        from rawIDs: [String],
        providerKind: ProviderKind,
        isRecommended: Bool
    ) -> [ModelOption] {
        var seen = Set<String>()
        var options: [ModelOption] = []
        for raw in rawIDs {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            options.append(
                ModelOption(
                    modelID: trimmed,
                    displayName: humanizeModelName(trimmed),
                    compactName: compactModelName(trimmed),
                    tier: inferTier(for: trimmed),
                    isRecommended: isRecommended,
                    isLiveDiscovered: true
                )
            )
        }
        return options
    }

    // MARK: - Defaults, Quick Toggle & Normalization

    static func defaultModelID(
        for providerKind: ProviderKind,
        directAPIProvider: DirectAPIProvider,
        healths: [ProviderHealth]
    ) -> String? {
        switch providerKind {
        case .claudeCode:
            return nil // Auto (Default)
        case .antigravity:
            let available = models(for: .antigravity, directAPIProvider: directAPIProvider, healths: healths)
            if let flash = available.first(where: { $0.modelID == "gemini-3.8-flash" }) {
                return flash.modelID
            }
            return available.first?.modelID ?? "gemini-3.8-flash"
        case .directAPI:
            switch directAPIProvider {
            case .anthropic: return "claude-sonnet-4-5"
            case .openAI: return "gpt-4.1-mini"
            case .gemini: return "gemini-2.5-flash"
            }
        default:
            return nil
        }
    }

    /// Normalizes a saved/legacy model ID for a provider (e.g., stripping `-low`/`-high` on Antigravity).
    static func normalizedModelID(_ raw: String?, for providerKind: ProviderKind) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        if providerKind == .antigravity {
            return AntigravityAdapter.parseModelAndThoughtLevel(modelID: trimmed, fallbackEffort: .low).baseModel
        }
        if providerKind == .directAPI {
            return normalizeDirectAPIModelID(trimmed)
        }
        return trimmed
    }

    /// Resolves the active `ModelOption` matching `selection` (or synthesizes one for custom IDs).
    static func resolvedOption(
        for selection: ProviderSelection,
        healths: [ProviderHealth]
    ) -> ModelOption {
        let available = models(
            for: selection.providerKind,
            directAPIProvider: selection.directAPIProvider,
            healths: healths
        )
        let normalizedCurrent = normalizedModelID(selection.modelID, for: selection.providerKind)
        if let exact = available.first(where: { $0.modelID?.lowercased() == normalizedCurrent?.lowercased() }) {
            return exact
        }
        if let normalizedCurrent {
            return ModelOption(
                modelID: normalizedCurrent,
                displayName: humanizeModelName(normalizedCurrent),
                compactName: compactModelName(normalizedCurrent),
                tier: inferTier(for: normalizedCurrent),
                isRecommended: false,
                isLiveDiscovered: false
            )
        }
        if selection.providerKind == .claudeCode {
            return claudeCodePresets[0]
        }
        return available.first ?? ModelOption(modelID: nil, displayName: "Auto (Default)", compactName: "Auto")
    }

    /// Cycles cleanly between the active provider's Fast and Deep model for `⇧⌘M`.
    static func nextQuickToggleModel(
        for selection: ProviderSelection,
        healths: [ProviderHealth]
    ) -> ModelOption {
        let available = models(
            for: selection.providerKind,
            directAPIProvider: selection.directAPIProvider,
            healths: healths
        )
        let current = resolvedOption(for: selection, healths: healths)

        switch selection.providerKind {
        case .claudeCode:
            let fast = available.first(where: { $0.modelID == "sonnet" }) ?? available[0]
            let deep = available.first(where: { $0.modelID == "opus" }) ?? available.last ?? fast
            return current.modelID == deep.modelID ? fast : deep

        case .antigravity:
            let fast = available.first(where: { $0.modelID == "gemini-3.8-flash" })
                ?? available.first(where: { $0.tier == .fast })
                ?? available.first
            let deep = available.first(where: { $0.modelID == "gemini-4-neon" })
                ?? available.first(where: { $0.tier == .deep })
                ?? available.last
            guard let fast, let deep else { return current }
            return current.modelID == deep.modelID ? fast : deep

        case .directAPI:
            let fast = available.first(where: { $0.tier == .fast }) ?? available.first
            let deep = available.first(where: { $0.tier == .deep }) ?? available.last
            guard let fast, let deep else { return current }
            return current.modelID == deep.modelID ? fast : deep

        default:
            return current
        }
    }

    // MARK: - Formatting for Composer Pill & Assistant Turn Tag

    /// Concise composer pill display text (e.g. `"Gemini 3.8 Flash"`, `"Sonnet"`, `"GPT-4.1 Mini"`, `"Auto"`).
    static func composerPillParts(
        for selection: ProviderSelection,
        healths: [ProviderHealth]
    ) -> (providerPrefix: String, modelLabel: String) {
        let option = resolvedOption(for: selection, healths: healths)
        let prefix = providerShortPrefix(
            providerKind: selection.providerKind,
            directAPIProvider: selection.directAPIProvider
        )
        return (prefix, option.compactName)
    }

    /// Persisted & live turn `providerLabel` matching `CoreEngine` format (e.g. `"Antigravity · gemini-3.8-flash"`).
    static func turnProviderLabel(
        providerKind: ProviderKind,
        modelID: String?,
        directAPIProvider: DirectAPIProvider
    ) -> String {
        let baseName: String
        switch providerKind {
        case .claudeCode: baseName = "Claude Code"
        case .antigravity: baseName = "Antigravity"
        case .directAPI: baseName = directAPILabel(for: directAPIProvider)
        case .codex: baseName = "Codex"
        case .acpGeneric: baseName = "ACP"
        case .localMLX: baseName = "Local MLX"
        }
        if let normalized = normalizedModelID(modelID, for: providerKind), normalized != "default" {
            return "\(baseName) · \(normalized)"
        }
        return baseName
    }

    /// Formats a persisted or live `ConversationMessage.providerLabel` into an understated assistant turn badge
    /// (e.g. `"Claude Code · claude-sonnet"` -> `"Claude Sonnet"`, `"Antigravity · gemini-3.8-flash"` -> `"Gemini 3.8 Flash"`).
    static func compactTurnBadgeLabel(from rawProviderLabel: String) -> String? {
        let trimmed = rawProviderLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.caseInsensitiveCompare("You") != .orderedSame else {
            return nil
        }
        if trimmed.localizedCaseInsensitiveContains("Local Grounded Fallback") {
            return "Local fallback"
        }

        let parts = trimmed.components(separatedBy: " · ")
        if parts.count >= 2 {
            let rawModel = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            if !rawModel.isEmpty, rawModel != "default" {
                let stripped = AntigravityAdapter.parseModelAndThoughtLevel(modelID: rawModel, fallbackEffort: .low).baseModel
                return humanizeModelName(stripped)
            }
            return parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }

    // MARK: - Humanizing & Tier Inference Helpers

    static func humanizeModelName(_ modelID: String) -> String {
        let trimmed = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()

        let knownDisplayNames: [String: String] = [
            "sonnet": "Claude Sonnet",
            "opus": "Claude Opus",
            "haiku": "Claude Haiku",
            "claude-sonnet": "Claude Sonnet",
            "claude-opus": "Claude Opus",
            "claude-haiku": "Claude Haiku",
            "claude-sonnet-4-5": "Claude Sonnet 4.5",
            "claude-opus-4-5": "Claude Opus 4.5",
            "claude-opus-4-1": "Claude Opus 4.1",
            "claude-haiku-3-5": "Claude Haiku 3.5",
            "claude-sonnet-5-5": "Claude Sonnet 5.5",
            "claude-opus-5-5": "Claude Opus 5.5",
            "gpt-4.1": "GPT-4.1",
            "gpt-4.1-mini": "GPT-4.1 Mini",
            "gpt-4.1-nano": "GPT-4.1 Nano",
            "o4-mini": "o4-mini",
            "o3-mini": "o3-mini",
            "gpt-oss-120b": "GPT-OSS 120B",
            "gemini-2.5-pro": "Gemini 2.5 Pro",
            "gemini-2.5-flash": "Gemini 2.5 Flash",
            "gemini-3.8-flash": "Gemini 3.8 Flash",
            "gemini-4-neon": "Gemini 4 Neon",
            "gemini-4-carbon": "Gemini 4 Carbon",
            "gemini-4-argon": "Gemini 4 Argon",
            "gemini-4-hydrogen": "Gemini 4 Hydrogen",
            "gemini-pro-orchestrator-neon": "Orchestrator (Neon)",
            "gemini-pro-orchestrator": "Orchestrator (Carbon)",
            "gemini-pro-orchestrator-argon": "Orchestrator (Argon)"
        ]
        if let exact = knownDisplayNames[lower] {
            return exact
        }

        // Strip trailing date stamps like `-20250929` for cleaner reading in turn tags
        let withoutDate = trimmed.replacingOccurrences(
            of: #"-\d{8}$"#,
            with: "",
            options: .regularExpression
        )
        if let mappedAfterDate = knownDisplayNames[withoutDate.lowercased()] {
            return mappedAfterDate
        }

        let tokens = withoutDate.split(separator: "-").map(String.init)
        var formatted: [String] = []
        var i = 0
        while i < tokens.count {
            let token = tokens[i]
            let tokLower = token.lowercased()

            // Merge consecutive single-digit version tokens (`5`, `5` -> `5.5`; `4`, `5` -> `4.5`)
            if token.count == 1, token.allSatisfy(\.isNumber),
               i + 1 < tokens.count, tokens[i + 1].count == 1, tokens[i + 1].allSatisfy(\.isNumber)
            {
                formatted.append("\(token).\(tokens[i + 1])")
                i += 2
                continue
            }

            switch tokLower {
            case "gpt":
                if i + 1 < tokens.count, tokens[i + 1].first?.isNumber == true {
                    formatted.append("GPT-\(tokens[i + 1])")
                    i += 2
                    continue
                }
                formatted.append("GPT")
            case "oss":
                formatted.append("OSS")
            case "o1", "o3", "o4":
                if i + 1 < tokens.count, tokens[i + 1].lowercased() == "mini" {
                    formatted.append("\(tokLower)-mini")
                    i += 2
                    continue
                }
                formatted.append(tokLower)
            default:
                if tokLower.hasSuffix("b"), tokLower.dropLast().allSatisfy(\.isNumber) {
                    formatted.append(tokLower.uppercased())
                } else if token.first?.isNumber == true {
                    formatted.append(token)
                } else {
                    formatted.append(token.prefix(1).uppercased() + token.dropFirst())
                }
            }
            i += 1
        }
        return formatted.isEmpty ? trimmed : formatted.joined(separator: " ")
    }

    static func compactModelName(_ modelID: String) -> String {
        let lower = modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let compactMap: [String: String] = [
            "sonnet": "Sonnet",
            "opus": "Opus",
            "haiku": "Haiku",
            "claude-sonnet-4-5": "Sonnet 4.5",
            "claude-opus-4-1": "Opus 4.1",
            "claude-haiku-3-5": "Haiku 3.5",
            "claude-sonnet-5-5": "Sonnet 5.5",
            "claude-opus-5-5": "Opus 5.5",
            "gemini-pro-orchestrator-neon": "Orchestrator Neon",
            "gemini-pro-orchestrator": "Orchestrator Carbon",
            "gemini-pro-orchestrator-argon": "Orchestrator Argon"
        ]
        if let compact = compactMap[lower] {
            return compact
        }
        return humanizeModelName(modelID)
    }

    static func inferTier(for modelID: String) -> ModelTier {
        let lower = modelID.lowercased()
        if lower.contains("flash") || lower.contains("haiku") || lower.contains("mini") || lower.contains("nano") || lower == "sonnet" {
            return .fast
        }
        if lower.contains("opus") || lower.contains("neon") || lower.contains("hydrogen") || lower.contains("pro") || lower == "gpt-4.1" {
            return .deep
        }
        return .balanced
    }

    static func tierLabel(for tier: ModelTier) -> String {
        switch tier {
        case .fast: return "Fast"
        case .balanced: return "Balanced"
        case .deep: return "Deep"
        }
    }

    private static func normalizeDirectAPIModelID(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("models/") {
            return String(trimmed.dropFirst("models/".count))
        }
        return trimmed
    }

    private static func isChatCapableDirectAPIModel(_ modelID: String, subProvider: DirectAPIProvider) -> Bool {
        let lower = modelID.lowercased()
        let excludedTokens = ["embedding", "whisper", "tts", "dall-e", "moderation", "audio", "realtime", "imagen", "veo", "aqa", "babbage", "davinci"]
        if excludedTokens.contains(where: { lower.contains($0) }) {
            return false
        }
        switch subProvider {
        case .anthropic:
            return lower.contains("claude")
        case .openAI:
            return lower.hasPrefix("gpt-") || lower.hasPrefix("o1") || lower.hasPrefix("o3") || lower.hasPrefix("o4")
        case .gemini:
            return lower.contains("gemini")
        }
    }
}
