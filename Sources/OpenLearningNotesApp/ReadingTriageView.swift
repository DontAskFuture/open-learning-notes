import CoreEngine
import CoreModels
import SwiftUI

struct ReadingTriageView: View {
    @Bindable var appState: AppState

    enum TriageFilter: String, CaseIterable, Identifiable {
        case pending = "Pending Triage"
        case savedLater = "Saved Later"
        case promoted = "Promoted"
        case dismissed = "Dismissed / Muted"

        var id: String { rawValue }
    }

    @State private var seedURL: String = ""
    @State private var crawlMode: CrawlMode = .docTree
    @State private var maxDepth: Int = 1
    @State private var maxPages: Int = 20
    @State private var relevanceThreshold: Double = 0.55
    @State private var filter: TriageFilter = .pending
    @State private var selectedCandidateID: ULID?
    @State private var showCrawlLog: Bool = false
    @FocusState private var isSeedURLFocused: Bool

    private var filteredCandidates: [CrawlCandidate] {
        switch filter {
        case .pending:
            return appState.triageCandidates
        case .savedLater:
            return appState.allTriageCandidates.filter { $0.triageStatus == .savedLater }
        case .promoted:
            return appState.allTriageCandidates.filter {
                $0.triageStatus == .promotedSupplemental || $0.triageStatus == .promotedPinned
            }
        case .dismissed:
            return appState.allTriageCandidates.filter {
                $0.triageStatus == .dismissed || $0.triageStatus == .domainMuted
            }
        }
    }

    private var conceptNameByID: [ULID: String] {
        Dictionary(uniqueKeysWithValues: appState.concepts.map { ($0.id, $0.canonicalName) })
    }

    var body: some View {
        VStack(spacing: 0) {
            crawlLauncherHeader
            Divider()
            triageInboxBody
        }
        .onAppear {
            if selectedCandidateID == nil {
                selectedCandidateID = filteredCandidates.first?.id
            }
        }
        .onChange(of: filteredCandidates.map(\.id)) { _, ids in
            if let current = selectedCandidateID, ids.contains(current) { return }
            selectedCandidateID = ids.first
        }
        .background(triageKeyboardShortcuts)
        .focusable(interactions: .activate)
        .onKeyPress(characters: CharacterSet(charactersIn: "aplxmAPLXM")) { press in
            guard !isSeedURLFocused, filter == .pending else { return .ignored }
            switch press.characters.lowercased() {
            case "a":
                triggerSelected(.promoteSupplemental)
                return .handled
            case "p":
                triggerSelected(.promotePinned)
                return .handled
            case "l":
                triggerSelected(.saveLater)
                return .handled
            case "x":
                triggerSelected(.dismiss)
                return .handled
            case "m":
                triggerSelected(.muteDomain)
                return .handled
            default:
                return .ignored
            }
        }
    }

    // MARK: - Bounded Auto-Crawl Launcher Card

    private var crawlLauncherHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "network.badge.shield.half.filled")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(OLNTheme.supplementalTeal)
                Text("Bounded Auto-Crawl & Reading Triage Inbox")
                    .font(.system(size: 15, weight: .bold))
                PillBadge(text: "0% RAG Leakage Quarantine", systemImage: "lock.shield", tint: OLNTheme.modeAShieldGreen)
                PillBadge(text: "0 CLI Calls · Local Relevance Gate", tint: OLNTheme.pinnedTierBlue)
                Spacer()
            }

            // Seed URL + Controls
            HStack(spacing: 10) {
                TextField(
                    "Seed URL to crawl or capture (respects robots.txt, <= 1 req/s/host)...",
                    text: $seedURL,
                    prompt: Text("https://docs.swift.org/swift-book/documentation/the-swift-programming-language/")
                )
                .textFieldStyle(.roundedBorder)
                .focused($isSeedURLFocused)

                if appState.isCrawling {
                    Button {
                        appState.cancelAutoCrawl()
                    } label: {
                        Label("Stop Crawl", systemImage: "stop.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(OLNTheme.fragileCoral)
                } else {
                    Button {
                        appState.startAutoCrawl(
                            seedURL: seedURL,
                            mode: crawlMode,
                            maxDepth: maxDepth,
                            maxPages: maxPages,
                            relevanceThreshold: relevanceThreshold
                        )
                    } label: {
                        Label("Start Bounded Crawl", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(seedURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button {
                        let url = seedURL
                        Task { await appState.captureInboxURL(urlString: url) }
                    } label: {
                        Label("Capture URL", systemImage: "tray.and.arrow.down")
                    }
                    .buttonStyle(.bordered)
                    .disabled(seedURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("Capture a single URL directly into quarantined Reading Triage")
                }
            }

            HStack(spacing: 16) {
                Picker("Mode", selection: $crawlMode) {
                    Text("Doc Tree").tag(CrawlMode.docTree)
                    Text("Sitemap").tag(CrawlMode.sitemap)
                    Text("RSS / Atom").tag(CrawlMode.rssFeed)
                    Text("Single URL").tag(CrawlMode.singleURL)
                }
                .frame(width: 175)
                .controlSize(.small)

                Stepper("Depth: \(maxDepth) (cap 2)", value: $maxDepth, in: 1...CrawlJob.hardCapMaxDepth)
                    .font(.caption)
                    .controlSize(.small)

                Stepper("Max Pages: \(maxPages)", value: $maxPages, in: 5...CrawlJob.hardCapMaxPages, step: 5)
                    .font(.caption)
                    .controlSize(.small)

                HStack(spacing: 6) {
                    Text("Relevance τ = \(String(format: "%.2f", relevanceThreshold))")
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    Slider(value: $relevanceThreshold, in: 0.25...0.85, step: 0.05)
                        .frame(width: 110)
                        .controlSize(.small)
                }

                Spacer()

                if !appState.crawlEventLog.isEmpty {
                    Button(showCrawlLog ? "Hide Crawl Log" : "Crawl Log (\(appState.crawlEventLog.count))") {
                        showCrawlLog.toggle()
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                }
            }

            // Live Crawl Streaming Progress
            if appState.isCrawling || showCrawlLog {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        if appState.isCrawling {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text("Fetched: \(appState.crawlPagesFetched)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        Text("Staged: \(appState.crawlPagesStaged)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(OLNTheme.masteredEmerald)
                        Text("Filtered (< τ): \(appState.crawlPagesFiltered)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                        if let currentURL = appState.crawlCurrentURL, appState.isCrawling {
                            Text(currentURL)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                    }

                    if showCrawlLog && !appState.crawlEventLog.isEmpty {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 3) {
                                ForEach(Array(appState.crawlEventLog.enumerated()), id: \.offset) { _, line in
                                    Text(line)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                        .frame(maxHeight: 88)
                    }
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
        }
        .padding(16)
        .background(OLNTheme.cardBackground)
    }

    // MARK: - Quarantined Candidate Inbox

    private var triageInboxBody: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("Filter", selection: $filter) {
                    ForEach(TriageFilter.allCases) { f in
                        Text(f.rawValue).tag(f)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 440)

                Spacer()

                if filter == .pending && !filteredCandidates.isEmpty {
                    HStack(spacing: 8) {
                        Text("Keyboard Triage:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        shortcutLegend("A", "Supplemental")
                        shortcutLegend("P", "Pin")
                        shortcutLegend("L", "Later")
                        shortcutLegend("X", "Dismiss")
                        shortcutLegend("M", "Mute")
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(OLNTheme.windowBackground)

            Divider()

            if filteredCandidates.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "tray")
                        .font(.system(size: 32))
                        .foregroundStyle(.tertiary)
                    Text(filter == .pending ? "Reading Triage Inbox Clear" : "No Items in \(filter.rawValue)")
                        .font(.headline)
                    Text("Crawled pages and mobile captures land here in quarantine and remain invisible to Q&A RAG until you promote them.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(filteredCandidates) { candidate in
                            candidateCard(candidate)
                        }
                    }
                    .padding(16)
                }
            }
        }
    }

    private func candidateCard(_ candidate: CrawlCandidate) -> some View {
        let isSelected = selectedCandidateID == candidate.id
        let relevanceColor: Color = candidate.relevanceScore >= 0.80
            ? OLNTheme.masteredEmerald
            : (candidate.relevanceScore >= 0.60 ? OLNTheme.pinnedTierBlue : OLNTheme.consolidatingAmber)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(candidate.title)
                            .font(.system(size: 14.5, weight: .bold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Spacer(minLength: 8)
                    }

                    Text(candidate.canonicalURL)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                // Local Relevance Score Bar
                VStack(alignment: .trailing, spacing: 4) {
                    HStack(spacing: 5) {
                        Text("Relevance")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text(OLNFormatters.percentage(candidate.relevanceScore))
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundStyle(relevanceColor)
                    }
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color(nsColor: .quaternaryLabelColor).opacity(0.3))
                            .frame(width: 110, height: 6)
                        Capsule()
                            .fill(relevanceColor)
                            .frame(width: max(6, 110 * CGFloat(min(max(candidate.relevanceScore, 0), 1))), height: 6)
                    }
                }
            }

            if !candidate.snippet.isEmpty {
                Text(candidate.snippet)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }

            if let manualReason = candidate.needsManualCaptureReason {
                HStack(spacing: 6) {
                    Image(systemName: "hand.raised.fill")
                        .foregroundStyle(OLNTheme.fragileCoral)
                    Text("Manual capture required (hard-stopped on anti-bot/gate): \(manualReason)")
                        .font(.caption)
                        .foregroundStyle(OLNTheme.fragileCoral)
                }
            }

            // Metadata badges + Matched Concept Tags
            HStack(spacing: 6) {
                PillBadge(
                    text: "\(candidate.wordCount) words",
                    systemImage: "text.word.spacing",
                    tint: OLNTheme.unexploredSlate
                )
                PillBadge(
                    text: "SimHash \(OLNFormatters.simHashHex(candidate.simhash64))",
                    systemImage: "number",
                    tint: OLNTheme.unexploredSlate
                )
                PillBadge(
                    text: "Tier \(candidate.extractionTier.rawValue)",
                    tint: OLNTheme.supplementalTeal
                )

                ForEach(candidate.matchedConceptIDs, id: \.self) { cid in
                    if let name = conceptNameByID[cid] {
                        PillBadge(text: name, systemImage: "tag.fill", tint: OLNTheme.pinnedTierBlue)
                    }
                }
                Spacer()
            }

            Divider()

            // Crisp Triage Buttons (with Keycap hints)
            HStack(spacing: 8) {
                Button {
                    Task { await appState.triageCandidate(candidate.id, action: .promoteSupplemental) }
                } label: {
                    HStack(spacing: 5) {
                        KeycapBadge("A")
                        Text("Promote Supplemental")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(OLNTheme.supplementalTeal)
                .controlSize(.small)

                Button {
                    Task { await appState.triageCandidate(candidate.id, action: .promotePinned) }
                } label: {
                    HStack(spacing: 5) {
                        KeycapBadge("P")
                        Text("Promote & Pin")
                    }
                }
                .buttonStyle(.bordered)
                .tint(OLNTheme.pinnedTierBlue)
                .controlSize(.small)

                Button {
                    Task { await appState.triageCandidate(candidate.id, action: .saveLater) }
                } label: {
                    HStack(spacing: 5) {
                        KeycapBadge("L")
                        Text("Later")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Button {
                    Task { await appState.triageCandidate(candidate.id, action: .dismiss) }
                } label: {
                    HStack(spacing: 5) {
                        KeycapBadge("X")
                        Text("Dismiss")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    Task { await appState.triageCandidate(candidate.id, action: .muteDomain) }
                } label: {
                    HStack(spacing: 5) {
                        KeycapBadge("M")
                        Text("Mute Domain")
                    }
                }
                .buttonStyle(.bordered)
                .tint(OLNTheme.fragileCoral)
                .controlSize(.small)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(OLNTheme.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isSelected ? Color.accentColor.opacity(0.6) : OLNTheme.subtleBorder,
                    lineWidth: isSelected ? 1.5 : 0.75
                )
        )
        .contentShape(Rectangle())
        .onTapGesture {
            selectedCandidateID = candidate.id
        }
    }

    private func shortcutLegend(_ key: String, _ label: String) -> some View {
        HStack(spacing: 3) {
            KeycapBadge(key)
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
        }
    }

    // Hidden keyboard action triggers for active selected candidate when focus isn't inside TextField
    private var triageKeyboardShortcuts: some View {
        Group {
            Button("") { triggerSelected(.promoteSupplemental) }
                .keyboardShortcut("a", modifiers: [.command, .option])
            Button("") { triggerSelected(.promotePinned) }
                .keyboardShortcut("p", modifiers: [.command, .control])
            Button("") { triggerSelected(.saveLater) }
                .keyboardShortcut("l", modifiers: [.command, .option])
            Button("") { triggerSelected(.dismiss) }
                .keyboardShortcut("x", modifiers: [.command, .option])
            Button("") { triggerSelected(.muteDomain) }
                .keyboardShortcut("m", modifiers: [.command, .option])
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }

    private func triggerSelected(_ action: TriageActionDTO) {
        guard let targetID = selectedCandidateID ?? filteredCandidates.first?.id else { return }
        Task { await appState.triageCandidate(targetID, action: action) }
    }
}
