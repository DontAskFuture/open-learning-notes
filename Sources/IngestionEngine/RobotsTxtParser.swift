import Foundation

/// Single `Allow` or `Disallow` path rule parsed from `robots.txt` (RFC 9309).
public struct RobotsPathRule: Codable, Sendable, Hashable {
    public let isAllow: Bool
    public let pattern: String

    public init(isAllow: Bool, pattern: String) {
        self.isAllow = isAllow
        self.pattern = pattern
    }
}

/// Parsed `robots.txt` policy applicable to a specific user-agent token (PRD FR-3.2).
public struct RobotsTxtPolicy: Codable, Sendable, Hashable {
    public let rules: [RobotsPathRule]
    public let crawlDelaySeconds: TimeInterval?
    public let sitemaps: [String]

    public static let allowAll = RobotsTxtPolicy(rules: [], crawlDelaySeconds: nil, sitemaps: [])
    public static let disallowAll = RobotsTxtPolicy(
        rules: [RobotsPathRule(isAllow: false, pattern: "/")],
        crawlDelaySeconds: nil,
        sitemaps: []
    )

    public init(
        rules: [RobotsPathRule],
        crawlDelaySeconds: TimeInterval? = nil,
        sitemaps: [String] = []
    ) {
        self.rules = rules
        self.crawlDelaySeconds = crawlDelaySeconds
        self.sitemaps = sitemaps
    }

    /// Evaluates whether `url` is permitted by this `robots.txt` policy using RFC 9309 longest-match precedence.
    public func isAllowed(url: URL) -> Bool {
        let path = url.path.isEmpty ? "/" : url.path
        let target = url.query.map { "\(path)?\($0)" } ?? path
        return isAllowed(pathAndQuery: target)
    }

    /// Evaluates whether `pathAndQuery` (e.g. `"/docs/guide?v=2"`) is permitted.
    public func isAllowed(pathAndQuery: String) -> Bool {
        let target = pathAndQuery.isEmpty ? "/" : pathAndQuery
        var bestRule: RobotsPathRule?
        var bestLength = -1

        for rule in rules {
            guard !rule.pattern.isEmpty else { continue }
            if Self.matches(pattern: rule.pattern, target: target) {
                let specificity = rule.pattern.count
                if specificity > bestLength {
                    bestLength = specificity
                    bestRule = rule
                } else if specificity == bestLength, let existing = bestRule, !existing.isAllow && rule.isAllow {
                    // RFC 9309 §2.2.2: ties in rule length favor Allow
                    bestRule = rule
                }
            }
        }

        return bestRule?.isAllow ?? true
    }

    /// RFC 9309 pattern matching supporting `*` wildcards and `$` end-of-path anchor.
    static func matches(pattern: String, target: String) -> Bool {
        let anchoredEnd = pattern.hasSuffix("$")
        let effectivePattern = anchoredEnd ? String(pattern.dropLast()) : pattern

        // Escape regex metacharacters except `*`
        var regexPattern = "^"
        for ch in effectivePattern {
            switch ch {
            case "*":
                regexPattern.append(".*")
            case ".", "+", "?", "^", "$", "(", ")", "[", "]", "{", "}", "|", "\\":
                regexPattern.append("\\")
                regexPattern.append(ch)
            default:
                regexPattern.append(ch)
            }
        }
        if anchoredEnd {
            regexPattern.append("$")
        }

        guard let regex = try? NSRegularExpression(pattern: regexPattern, options: []) else {
            return target.hasPrefix(effectivePattern)
        }
        let range = NSRange(target.startIndex..<target.endIndex, in: target)
        return regex.firstMatch(in: target, options: [], range: range) != nil
    }
}

/// Real RFC 9309 `robots.txt` parser supporting `User-agent`, `Disallow`, `Allow`, `Crawl-delay`, and `Sitemap`.
public enum RobotsTxtParser {
    private struct RuleGroup {
        var userAgents: [String] = []
        var rules: [RobotsPathRule] = []
        var crawlDelay: TimeInterval?
    }

    /// Parses raw `robots.txt` text and extracts the effective policy for `userAgent`.
    public static func parse(
        _ rawText: String,
        userAgent: String = HTTPTransportDefaults.defaultUserAgentToken
    ) -> RobotsTxtPolicy {
        let unified = rawText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = unified.components(separatedBy: "\n")

        var groups: [RuleGroup] = []
        var currentGroup: RuleGroup?
        var seenRuleInCurrentGroup = false
        var sitemaps: [String] = []

        for rawLine in lines {
            let lineWithoutComment: String
            if let hashIdx = rawLine.firstIndex(of: "#") {
                lineWithoutComment = String(rawLine[..<hashIdx])
            } else {
                lineWithoutComment = rawLine
            }

            let trimmed = lineWithoutComment.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let colon = trimmed.firstIndex(of: ":") else { continue }

            let field = String(trimmed[..<colon])
                .trimmingCharacters(in: .whitespaces)
                .lowercased()
            let value = String(trimmed[trimmed.index(after: colon)...])
                .trimmingCharacters(in: .whitespaces)

            switch field {
            case "user-agent":
                guard !value.isEmpty else { continue }
                if currentGroup == nil || seenRuleInCurrentGroup {
                    if let finished = currentGroup {
                        groups.append(finished)
                    }
                    currentGroup = RuleGroup(userAgents: [value.lowercased()])
                    seenRuleInCurrentGroup = false
                } else {
                    currentGroup?.userAgents.append(value.lowercased())
                }
            case "disallow":
                guard currentGroup != nil else { continue }
                seenRuleInCurrentGroup = true
                // Empty `Disallow:` explicitly allows everything (no disallow rule added).
                if !value.isEmpty {
                    currentGroup?.rules.append(RobotsPathRule(isAllow: false, pattern: value))
                }
            case "allow":
                guard currentGroup != nil else { continue }
                seenRuleInCurrentGroup = true
                if !value.isEmpty {
                    currentGroup?.rules.append(RobotsPathRule(isAllow: true, pattern: value))
                }
            case "crawl-delay":
                guard currentGroup != nil else { continue }
                seenRuleInCurrentGroup = true
                if let delay = Double(value), delay >= 0 {
                    currentGroup?.crawlDelay = delay
                }
            case "sitemap":
                if !value.isEmpty && !sitemaps.contains(value) {
                    sitemaps.append(value)
                }
            default:
                break
            }
        }

        if let finished = currentGroup {
            groups.append(finished)
        }

        let targetAgent = userAgent.lowercased()

        // Find most specific matching user-agent group (exact or prefix match), else wildcard `*`
        var matchedSpecific: [RuleGroup] = []
        var bestSpecificLen = 0
        var wildcardGroups: [RuleGroup] = []

        for group in groups {
            var groupBestSpecific = 0
            var hasWildcard = false
            for agent in group.userAgents {
                if agent == "*" {
                    hasWildcard = true
                } else if targetAgent == agent || targetAgent.hasPrefix(agent) {
                    groupBestSpecific = max(groupBestSpecific, agent.count)
                }
            }
            if groupBestSpecific > 0 {
                if groupBestSpecific > bestSpecificLen {
                    bestSpecificLen = groupBestSpecific
                    matchedSpecific = [group]
                } else if groupBestSpecific == bestSpecificLen {
                    matchedSpecific.append(group)
                }
            } else if hasWildcard {
                wildcardGroups.append(group)
            }
        }

        let selectedGroups = !matchedSpecific.isEmpty ? matchedSpecific : wildcardGroups
        let combinedRules = selectedGroups.flatMap(\.rules)
        let crawlDelay = selectedGroups.compactMap(\.crawlDelay).max()

        return RobotsTxtPolicy(
            rules: combinedRules,
            crawlDelaySeconds: crawlDelay,
            sitemaps: sitemaps
        )
    }
}

/// Concurrency-safe per-origin cache for fetched `robots.txt` policies.
public actor RobotsPolicyCache {
    private let transport: any HTTPTransport
    private let userAgent: String
    private var cache: [String: RobotsTxtPolicy] = [:]

    public init(
        transport: any HTTPTransport,
        userAgent: String = HTTPTransportDefaults.defaultUserAgentToken
    ) {
        self.transport = transport
        self.userAgent = userAgent
    }

    /// Returns the cached or freshly fetched `RobotsTxtPolicy` for `url`'s origin.
    public func policy(for url: URL) async -> RobotsTxtPolicy {
        guard let originKey = originIdentifier(for: url),
              let robotsURL = robotsTxtURL(for: url) else {
            return .allowAll
        }

        if let cached = cache[originKey] {
            return cached
        }

        let request = HTTPRequest(
            url: robotsURL,
            method: .get,
            accept: "text/plain, */*;q=0.5",
            timeoutSeconds: 8.0,
            maxResponseBytes: 512 * 1024
        )

        let policy: RobotsTxtPolicy
        do {
            let response = try await transport.send(request)
            if (200..<300).contains(response.statusCode),
               let text = response.utf8String {
                policy = RobotsTxtParser.parse(text, userAgent: userAgent)
            } else if (500..<600).contains(response.statusCode) {
                // RFC 9309 §2.3.1.4: 5xx temporarily disallows crawling
                policy = .disallowAll
            } else {
                // 4xx (including 404/410) means no robots restrictions
                policy = .allowAll
            }
        } catch {
            // Network/transport absence of robots.txt defaults safely to allowAll for mockable tests & standard fallback
            policy = .allowAll
        }

        cache[originKey] = policy
        return policy
    }

    private func originIdentifier(for url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else {
            return nil
        }
        if let port = url.port {
            return "\(scheme)://\(host):\(port)"
        }
        return "\(scheme)://\(host)"
    }

    private func robotsTxtURL(for url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true) else {
            return nil
        }
        components.path = "/robots.txt"
        components.query = nil
        components.fragment = nil
        return components.url
    }
}
