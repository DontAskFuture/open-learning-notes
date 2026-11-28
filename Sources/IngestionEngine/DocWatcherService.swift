import CoreModels
import Foundation

/// Strategy controlling whether `DocWatcherService` performs a cheap `HEAD` check before `GET`.
public enum ConditionalProbeStrategy: Sendable, Hashable {
    /// Sends conditional `HEAD` first when `etag` or `lastModified` is available, falling back to conditional `GET`.
    case headThenConditionalGet
    /// Sends conditional `GET` directly with `If-None-Match` / `If-Modified-Since` in a single round-trip.
    case conditionalGetOnly
}

/// Detailed result returned by `DocWatcherService.pingSourceDetailed(...)`, exposing both
/// the protocol-level `PingCheckResult` and the computed `SnapshotDiffSummary`.
public struct DetailedPingResult: Sendable, Hashable {
    public let checkResult: PingCheckResult
    public let diffSummary: SnapshotDiffSummary?

    public init(checkResult: PingCheckResult, diffSummary: SnapshotDiffSummary?) {
        self.checkResult = checkResult
        self.diffSummary = diffSummary
    }
}

/// "Ping Documentation" live upstream documentation watcher (PRD FR-2.2 / FR-2.3).
/// Executes cheap-first conditional `HEAD`/`GET` requests, short-circuits `304 Not Modified`
/// with 0 parsing and 0 writes, suppresses volatile-chrome false positives via canonical full
/// SHA-256 comparison, and emits exact `SourceSectionsChanged` + `SnapshotDiffSummary` on
/// substantive per-heading mutations.
public struct DocWatcherService: Sendable {
    public let transport: any HTTPTransport
    public let extractor: ContentExtractor
    public let sectionProcessor: MarkdownSectionProcessor
    public let probeStrategy: ConditionalProbeStrategy

    public init(
        transport: any HTTPTransport,
        extractor: ContentExtractor? = nil,
        sectionProcessor: MarkdownSectionProcessor = MarkdownSectionProcessor(),
        probeStrategy: ConditionalProbeStrategy = .headThenConditionalGet
    ) {
        self.transport = transport
        self.sectionProcessor = sectionProcessor
        self.extractor = extractor ?? ContentExtractor(transport: transport, sectionProcessor: sectionProcessor)
        self.probeStrategy = probeStrategy
    }

    /// Executes a cheap-first conditional Ping check for `source` and returns `PingCheckResult`.
    public func pingSource(
        _ source: Source,
        currentSnapshot: SourceSnapshot?,
        currentMarkdown: String?
    ) async throws -> PingCheckResult {
        let detailed = try await pingSourceDetailed(
            source,
            currentSnapshot: currentSnapshot,
            currentMarkdown: currentMarkdown
        )
        return detailed.checkResult
    }

    /// Executes a cheap-first conditional Ping check and also returns the computed `SnapshotDiffSummary` when changed.
    public func pingSourceDetailed(
        _ source: Source,
        currentSnapshot: SourceSnapshot?,
        currentMarkdown: String?
    ) async throws -> DetailedPingResult {
        let clock = ContinuousClock()
        let start = clock.now

        func elapsedMs() -> Int {
            let duration = clock.now - start
            let seconds = Double(duration.components.seconds)
            let atto = Double(duration.components.attoseconds) / 1e18
            return max(0, Int(((seconds + atto) * 1000.0).rounded()))
        }

        // Version-pinned sources with an existing snapshot do not track rolling upstream mutations.
        if source.versionMode == .versionPinned, currentSnapshot != nil {
            return DetailedPingResult(
                checkResult: PingCheckResult(
                    sourceID: source.id,
                    outcome: .unchangedContentHash(
                        newETag: source.etag,
                        newLastModified: source.lastModified
                    ),
                    latencyMs: elapsedMs()
                ),
                diffSummary: nil
            )
        }

        guard let url = URL(string: source.canonicalURL) else {
            return DetailedPingResult(
                checkResult: PingCheckResult(
                    sourceID: source.id,
                    outcome: .unreachable(reason: "Invalid source URL: \(source.canonicalURL)"),
                    latencyMs: elapsedMs()
                ),
                diffSummary: nil
            )
        }

        // Local file Ping path
        if url.isFileURL {
            do {
                let extracted = try extractor.extractLocalFile(url)
                let (outcome, diff) = evaluateDiff(
                    source: source,
                    currentSnapshot: currentSnapshot,
                    currentMarkdown: currentMarkdown,
                    fetched: extracted.fetched
                )
                return DetailedPingResult(
                    checkResult: PingCheckResult(sourceID: source.id, outcome: outcome, latencyMs: elapsedMs()),
                    diffSummary: diff
                )
            } catch {
                return DetailedPingResult(
                    checkResult: PingCheckResult(
                        sourceID: source.id,
                        outcome: .unreachable(reason: error.localizedDescription),
                        latencyMs: elapsedMs()
                    ),
                    diffSummary: nil
                )
            }
        }

        // GitHub `/tree/...` sources use the GitHub Trees API directly
        if let ghTarget = GitHubDocsResolver.parseGitHubURL(url), ghTarget.kind != .blob {
            do {
                let extracted = try await extractor.extractURL(url, allowSpeculativeTier0Probes: false)
                let (outcome, diff) = evaluateDiff(
                    source: source,
                    currentSnapshot: currentSnapshot,
                    currentMarkdown: currentMarkdown,
                    fetched: extracted.fetched
                )
                return DetailedPingResult(
                    checkResult: PingCheckResult(sourceID: source.id, outcome: outcome, latencyMs: elapsedMs()),
                    diffSummary: diff
                )
            } catch let IngestionError.antiBotDetected(_, _, reason) {
                return DetailedPingResult(
                    checkResult: PingCheckResult(
                        sourceID: source.id,
                        outcome: .needsManualCapture(reason: reason),
                        latencyMs: elapsedMs()
                    ),
                    diffSummary: nil
                )
            } catch {
                return DetailedPingResult(
                    checkResult: PingCheckResult(
                        sourceID: source.id,
                        outcome: .unreachable(reason: error.localizedDescription),
                        latencyMs: elapsedMs()
                    ),
                    diffSummary: nil
                )
            }
        }

        // Resolve direct GitHub `/blob/...` URLs to raw.githubusercontent.com for conditional HTTP checks
        let targetURL: URL
        if let ghTarget = GitHubDocsResolver.parseGitHubURL(url),
           ghTarget.kind == .blob,
           let rawURL = ghTarget.rawContentURL(forPath: ghTarget.subpath) {
            targetURL = rawURL
        } else {
            targetURL = url
        }

        do {
            let hasValidators = (source.etag?.isEmpty == false) || (source.lastModified?.isEmpty == false)

            // Phase 1: Cheap-first conditional HEAD probe (when enabled and validators exist)
            if probeStrategy == .headThenConditionalGet && hasValidators {
                let headRequest = HTTPRequest(
                    url: targetURL,
                    method: .head,
                    ifNoneMatch: source.etag,
                    ifModifiedSince: source.lastModified,
                    accept: HTTPTransportDefaults.markdownAcceptHeader
                )
                let headResponse = try await transport.send(headRequest)

                if headResponse.statusCode == 304 {
                    return DetailedPingResult(
                        checkResult: PingCheckResult(
                            sourceID: source.id,
                            outcome: .notModified304,
                            latencyMs: elapsedMs()
                        ),
                        diffSummary: nil
                    )
                }

                if let antiBot = AntiBotDetector.detect(in: headResponse) {
                    return DetailedPingResult(
                        checkResult: PingCheckResult(
                            sourceID: source.id,
                            outcome: .needsManualCapture(reason: antiBot.reason),
                            latencyMs: elapsedMs()
                        ),
                        diffSummary: nil
                    )
                }

                if headResponse.statusCode == 404 || headResponse.statusCode == 410 {
                    return DetailedPingResult(
                        checkResult: PingCheckResult(
                            sourceID: source.id,
                            outcome: .unreachable(reason: "HTTP \(headResponse.statusCode)"),
                            latencyMs: elapsedMs()
                        ),
                        diffSummary: nil
                    )
                }

                // If server ignored If-None-Match on HEAD but echoed identical ETag, short-circuit with 0 body download.
                if (200..<300).contains(headResponse.statusCode),
                   let previousETag = source.etag,
                   let currentETag = headResponse.etag,
                   etagsMatch(previousETag, currentETag) {
                    return DetailedPingResult(
                        checkResult: PingCheckResult(
                            sourceID: source.id,
                            outcome: .notModified304,
                            latencyMs: elapsedMs()
                        ),
                        diffSummary: nil
                    )
                }
                // Otherwise (changed ETag, missing ETag, or 405/501 HEAD unsupported), fall through to conditional GET.
            }

            // Phase 2: Conditional GET with `If-None-Match` and `If-Modified-Since`
            let getRequest = HTTPRequest(
                url: targetURL,
                method: .get,
                ifNoneMatch: source.etag,
                ifModifiedSince: source.lastModified,
                accept: HTTPTransportDefaults.markdownAcceptHeader
            )
            let getResponse = try await transport.send(getRequest)

            if getResponse.statusCode == 304 {
                return DetailedPingResult(
                    checkResult: PingCheckResult(
                        sourceID: source.id,
                        outcome: .notModified304,
                        latencyMs: elapsedMs()
                    ),
                    diffSummary: nil
                )
            }

            if let antiBot = AntiBotDetector.detect(in: getResponse) {
                return DetailedPingResult(
                    checkResult: PingCheckResult(
                        sourceID: source.id,
                        outcome: .needsManualCapture(reason: antiBot.reason),
                        latencyMs: elapsedMs()
                    ),
                    diffSummary: nil
                )
            }

            guard (200..<300).contains(getResponse.statusCode) else {
                return DetailedPingResult(
                    checkResult: PingCheckResult(
                        sourceID: source.id,
                        outcome: .unreachable(reason: "HTTP \(getResponse.statusCode)"),
                        latencyMs: elapsedMs()
                    ),
                    diffSummary: nil
                )
            }

            // Phase 3: Canonicalize & check full SHA-256 + per-heading diff
            let extracted = try await extractor.extractFromHTTPResponse(
                getResponse,
                requestedURL: url,
                allowMarkdownSuffixProbe: false
            )

            let (outcome, diff) = evaluateDiff(
                source: source,
                currentSnapshot: currentSnapshot,
                currentMarkdown: currentMarkdown,
                fetched: extracted.fetched
            )
            return DetailedPingResult(
                checkResult: PingCheckResult(sourceID: source.id, outcome: outcome, latencyMs: elapsedMs()),
                diffSummary: diff
            )
        } catch let IngestionError.antiBotDetected(_, _, reason) {
            return DetailedPingResult(
                checkResult: PingCheckResult(
                    sourceID: source.id,
                    outcome: .needsManualCapture(reason: reason),
                    latencyMs: elapsedMs()
                ),
                diffSummary: nil
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return DetailedPingResult(
                checkResult: PingCheckResult(
                    sourceID: source.id,
                    outcome: .unreachable(reason: error.localizedDescription),
                    latencyMs: elapsedMs()
                ),
                diffSummary: nil
            )
        }
    }

    /// Computes a `SnapshotDiffSummary` between two per-heading SHA-256 maps.
    public func computeSnapshotDiff(
        oldSectionHashes: [String: String],
        newSectionHashes: [String: String]
    ) -> SnapshotDiffSummary {
        sectionProcessor.computeDiff(
            oldSectionHashes: oldSectionHashes,
            newSectionHashes: newSectionHashes
        )
    }

    // MARK: - Private Diff Evaluation

    private func evaluateDiff(
        source: Source,
        currentSnapshot: SourceSnapshot?,
        currentMarkdown: String?,
        fetched: FetchedSourceResult
    ) -> (PingOutcome, SnapshotDiffSummary?) {
        let baselineContentHash: String?
        if let snapshot = currentSnapshot {
            baselineContentHash = snapshot.contentSHA256
        } else if let currentMarkdown {
            baselineContentHash = sectionProcessor.computeContentSHA256(currentMarkdown)
        } else {
            baselineContentHash = nil
        }

        // Fast false-positive suppression: canonical full SHA-256 matches exactly despite 200 OK / changed chrome.
        if let baselineContentHash, baselineContentHash == fetched.contentSHA256 {
            return (
                .unchangedContentHash(
                    newETag: fetched.etag ?? source.etag,
                    newLastModified: fetched.lastModified ?? source.lastModified
                ),
                nil
            )
        }

        let oldSectionHashes: [String: String]
        if let snapshot = currentSnapshot {
            oldSectionHashes = snapshot.sectionHashes
        } else if let currentMarkdown {
            oldSectionHashes = sectionProcessor.computeSectionHashes(currentMarkdown)
        } else {
            oldSectionHashes = [:]
        }

        let diff = sectionProcessor.computeDiff(
            oldSectionHashes: oldSectionHashes,
            newSectionHashes: fetched.sectionHashes
        )

        // If every heading hash is identical (e.g. only non-semantic whitespace shifted), suppress alert.
        if !diff.hasSubstantiveChanges && baselineContentHash != nil {
            return (
                .unchangedContentHash(
                    newETag: fetched.etag ?? source.etag,
                    newLastModified: fetched.lastModified ?? source.lastModified
                ),
                diff
            )
        }

        let event = SourceSectionsChanged(
            sourceID: source.id,
            notebookID: source.notebookID,
            oldSnapshotID: currentSnapshot?.id,
            newSnapshotID: ULID.generate(),
            addedHeadingPaths: diff.addedHeadings,
            mutatedHeadingPaths: diff.mutatedHeadings,
            removedHeadingPaths: diff.removedHeadings
        )

        return (.updated(event: event, fetched: fetched), diff)
    }

    private func etagsMatch(_ lhs: String, _ rhs: String) -> Bool {
        func normalize(_ raw: String) -> String {
            var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.hasPrefix("W/") || s.hasPrefix("w/") {
                s = String(s.dropFirst(2))
            }
            return s
        }
        return normalize(lhs) == normalize(rhs)
    }
}
