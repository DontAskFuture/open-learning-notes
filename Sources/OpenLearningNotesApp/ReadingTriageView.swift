import CoreEngine
import CoreModels
import SwiftUI

struct ReadingTriageView: View {
    @Bindable var appState: AppState
    @Environment(\.colorScheme) private var colorScheme

    enum TriageFilter: String, CaseIterable, Identifiable {
        case pending = "Pending"
        case savedLater = "Saved"
        case promoted = "Added"
        case dismissed = "Dismissed"

        var id: String { rawValue }
    }

    @State private var filter: TriageFilter = .pending
    @State private var selectedCandidateID: ULID?
    @State private var showCrawlPopover: Bool = false
    @State private var seedURL: String = ""
    @State private var crawlMode: CrawlMode = .docTree
    @State private var maxDepth: Int = 1
    @State private var maxPages: Int = 20
    @State private var relevanceThreshold: Double = 0.55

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
        let theme = ThemePalette.resolve(colorScheme)

        VStack(spacing: 0) {
            inboxToolbar(theme: theme)

            if appState.isCrawling {
                liveCrawlProgressBanner(theme: theme)
                Divider().overlay(theme.border)
            }

            if filteredCandidates.isEmpty {
                emptyState(theme: theme)
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(filteredCandidates) { candidate in
                            candidateCard(candidate, theme: theme)
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 18)
                    .frame(maxWidth: 820)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .background(theme.canvas)
        .onAppear {
            if selectedCandidateID == nil {
                selectedCandidateID = filteredCandidates.first?.id
            }
        }
        .onChange(of: filteredCandidates.map(\.id)) { _, ids in
            if let current = selectedCandidateID, ids.contains(current) { return }
            selectedCandidateID = ids.first
        }
        .focusable(interactions: .activate)
        .onKeyPress(characters: CharacterSet(charactersIn: "aplxmAPLXM")) { press in
            guard !showCrawlPopover, filter == .pending else { return .ignored }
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

    // MARK: - Clean Inbox Toolbar (Crawl Lives in a Clean Popover!)

    private func inboxToolbar(theme: ThemePalette) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 4) {
                ForEach(TriageFilter.allCases) { f in
                    let isSelected = filter == f
                    Button {
                        filter = f
                    } label: {
                        Text(f.rawValue)
                            .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? theme.inkPrimary : theme.inkSecondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(isSelected ? theme.card : Color.clear)
                            )
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(isSelected ? theme.border : Color.clear, lineWidth: 0.75)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            Spacer()

            if appState.isCrawling {
                Button {
                    appState.cancelAutoCrawl()
                } label: {
                    Label("Stop Crawl", systemImage: "stop.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(OLNTheme.fragileCoral)
                .controlSize(.small)
            } else {
                Button {
                    showCrawlPopover = true
                } label: {
                    Label("Auto-Crawl…", systemImage: "globe.badge.chevron.backward")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .popover(isPresented: $showCrawlPopover, arrowEdge: .bottom) {
                    crawlPopoverContent(theme: theme)
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 10)
        .frame(maxWidth: 868)
        .frame(maxWidth: .infinity)
    }

    private func crawlPopoverContent(theme: ThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Capture or Crawl URL")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.inkPrimary)
                Text("Discovered pages stay in your Inbox until you promote them to your Library.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.inkSecondary)
            }

            TextField("https://docs.swift.org/...", text: $seedURL)
                .textFieldStyle(.roundedBorder)

            HStack(spacing: 12) {
                Picker("Mode", selection: $crawlMode) {
                    Text("Doc Tree").tag(CrawlMode.docTree)
                    Text("Sitemap").tag(CrawlMode.sitemap)
                    Text("RSS / Atom").tag(CrawlMode.rssFeed)
                    Text("Single URL").tag(CrawlMode.singleURL)
                }
                .controlSize(.small)

                Stepper("Depth: \(maxDepth)", value: $maxDepth, in: 1...CrawlJob.hardCapMaxDepth)
                    .font(.system(size: 11.5))
                    .controlSize(.small)
            }

            HStack(spacing: 12) {
                Stepper("Max pages: \(maxPages)", value: $maxPages, in: 5...CrawlJob.hardCapMaxPages, step: 5)
                    .font(.system(size: 11.5))
                    .controlSize(.small)

                HStack(spacing: 6) {
                    Text("Min match \(OLNFormatters.percentage(relevanceThreshold))")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(theme.inkSecondary)
                    Slider(value: $relevanceThreshold, in: 0.25...0.85, step: 0.05)
                        .frame(width: 90)
                        .controlSize(.small)
                }
            }

            HStack(spacing: 8) {
                Button("Capture Single Page") {
                    let url = seedURL
                    showCrawlPopover = false
                    Task { await appState.captureInboxURL(urlString: url) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(seedURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Spacer()

                Button("Start Crawl") {
                    let url = seedURL
                    showCrawlPopover = false
                    appState.startAutoCrawl(
                        seedURL: url,
                        mode: crawlMode,
                        maxDepth: maxDepth,
                        maxPages: maxPages,
                        relevanceThreshold: relevanceThreshold
                    )
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(seedURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 400)
        .background(theme.card)
    }

    private func liveCrawlProgressBanner(theme: ThemePalette) -> some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text("Crawling: \(appState.crawlPagesFetched) fetched · \(appState.crawlPagesStaged) added")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(theme.inkPrimary)
            if let current = appState.crawlCurrentURL {
                Text(current)
                    .font(.system(size: 11))
                    .foregroundStyle(theme.inkTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 8)
        .background(theme.blueBg)
    }

    // MARK: - Candidate Card

    private func candidateCard(_ candidate: CrawlCandidate, theme: ThemePalette) -> some View {
        let isSelected = selectedCandidateID == candidate.id
        let relevanceTint = candidate.relevanceScore >= 0.80
            ? (theme.emeraldInk, theme.emeraldBg)
            : (candidate.relevanceScore >= 0.60 ? (theme.blueInk, theme.blueBg) : (theme.amberInk, theme.amberBg))

        return SurfaceCard(padding: 16, cornerRadius: 12) {
            VStack(alignment: .leading, spacing: 11) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(candidate.title)
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(theme.inkPrimary)
                            .lineLimit(2)

                        HStack(spacing: 6) {
                            Text(OLNFormatters.shortHost(from: candidate.canonicalURL))
                                .font(.system(size: 11.5))
                                .foregroundStyle(theme.inkTertiary)
                            Text("·")
                                .foregroundStyle(theme.inkTertiary)
                            Text("\(candidate.wordCount) words")
                                .font(.system(size: 11.5))
                                .foregroundStyle(theme.inkTertiary)
                        }
                    }

                    Spacer(minLength: 8)

                    SoftBadge(
                        text: "\(OLNFormatters.percentage(candidate.relevanceScore)) match",
                        ink: relevanceTint.0,
                        background: relevanceTint.1
                    )
                }

                if !candidate.snippet.isEmpty {
                    Text(candidate.snippet)
                        .font(.system(size: 13))
                        .foregroundStyle(theme.inkSecondary)
                        .lineSpacing(3.5)
                        .lineLimit(2)
                }

                if let manualReason = candidate.needsManualCaptureReason {
                    HStack(spacing: 6) {
                        Image(systemName: "hand.raised")
                            .font(.system(size: 11))
                            .foregroundStyle(theme.coralInk)
                        Text("Manual capture required: \(manualReason)")
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.coralInk)
                    }
                }

                // Concept Tags
                let matchedNames = candidate.matchedConceptIDs.compactMap { conceptNameByID[$0] }
                if !matchedNames.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(matchedNames, id: \.self) { name in
                            SoftBadge(text: name, ink: theme.slateInk, background: theme.slateBg)
                        }
                    }
                }

                Divider()
                    .overlay(theme.border)

                // Clean Action Row
                HStack(spacing: 8) {
                    Button {
                        Task { await appState.triageCandidate(candidate.id, action: .promoteSupplemental) }
                    } label: {
                        HStack(spacing: 5) {
                            Text("Add to Library")
                            KeycapBadge("A")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button {
                        Task { await appState.triageCandidate(candidate.id, action: .promotePinned) }
                    } label: {
                        HStack(spacing: 5) {
                            Text("Pin")
                            KeycapBadge("P")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        Task { await appState.triageCandidate(candidate.id, action: .saveLater) }
                    } label: {
                        HStack(spacing: 5) {
                            Text("Later")
                            KeycapBadge("L")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Spacer()

                    Button {
                        Task { await appState.triageCandidate(candidate.id, action: .dismiss) }
                    } label: {
                        Text("Dismiss")
                            .font(.system(size: 12))
                            .foregroundStyle(theme.inkSecondary)
                    }
                    .buttonStyle(.plain)

                    Button {
                        Task { await appState.triageCandidate(candidate.id, action: .muteDomain) }
                    } label: {
                        Text("Mute")
                            .font(.system(size: 12))
                            .foregroundStyle(theme.coralInk)
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, 6)
                }
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isSelected ? theme.accent.opacity(0.45) : Color.clear, lineWidth: 1.2)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            selectedCandidateID = candidate.id
        }
    }

    private func emptyState(theme: ThemePalette) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "tray")
                .font(.system(size: 30))
                .foregroundStyle(theme.inkTertiary)
            Text(filter == .pending ? "Inbox is clear" : "No items in \(filter.rawValue)")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(theme.inkPrimary)
            Text("Pages you crawl or capture land here for quick review before entering your Library.")
                .font(.system(size: 12.5))
                .foregroundStyle(theme.inkSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func triggerSelected(_ action: TriageActionDTO) {
        guard let targetID = selectedCandidateID ?? filteredCandidates.first?.id else { return }
        Task { await appState.triageCandidate(targetID, action: action) }
    }
}
