import CoreModels
import Foundation

/// Deterministic URL canonicalizer and trap-path / scope filter (PRD FR-3.2).
public enum URLCanonicalizer {
    /// Tracking query parameters stripped unconditionally during canonicalization.
    private static let exactTrackingParams: Set<String> = [
        "fbclid", "gclid", "dclid", "msclkid", "yclid", "twclid",
        "mc_cid", "mc_eid", "igshid", "_hsenc", "_hsmi", "mkt_tok",
        "ref_src", "s_kwcid", "spm", "si"
    ]

    /// Non-document static asset extensions ignored during web crawling.
    private static let nonDocumentExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "svg", "webp", "ico", "bmp", "tiff",
        "css", "js", "mjs", "map", "woff", "woff2", "ttf", "otf", "eot",
        "mp4", "webm", "mov", "avi", "mp3", "wav", "ogg", "m4a",
        "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "dmg", "pkg", "exe", "iso"
    ]

    /// Canonicalizes an HTTP/HTTPS URL string by lowercasing scheme/host, stripping default ports,
    /// removing `#fragments` and tracking query parameters (`utm_*`, `fbclid`, etc.), sorting remaining
    /// query items, and normalizing path slashes.
    /// Returns `nil` for non-HTTP(S) schemes or malformed URLs.
    public static func canonicalize(_ rawURL: String, relativeTo baseURL: URL? = nil) -> URL? {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let initialURL = URL(string: trimmed, relativeTo: baseURL)?.absoluteURL else {
            return nil
        }
        return canonicalize(initialURL)
    }

    /// Canonicalizes a `URL` into its normalized HTTP/HTTPS form.
    public static func canonicalize(_ url: URL) -> URL? {
        guard var components = URLComponents(url: url.absoluteURL, resolvingAgainstBaseURL: true) else {
            return nil
        }

        guard let rawScheme = components.scheme?.lowercased(),
              rawScheme == "http" || rawScheme == "https" else {
            return nil
        }
        guard let rawHost = components.host?.lowercased(), !rawHost.isEmpty else {
            return nil
        }

        components.scheme = rawScheme
        components.host = rawHost

        // Strip default ports
        if (rawScheme == "http" && components.port == 80) ||
           (rawScheme == "https" && components.port == 443) {
            components.port = nil
        }

        // Strip fragments unconditionally
        components.fragment = nil

        // Normalize path: collapse duplicate slashes, resolve dot segments, strip trailing slash except "/"
        let normalizedPath = normalizePath(components.path)
        components.path = normalizedPath

        // Strip tracking parameters (`utm_*`, `fbclid`, etc.) and sort deterministically
        if let queryItems = components.queryItems, !queryItems.isEmpty {
            let filtered = queryItems.filter { item in
                let key = item.name.lowercased()
                if key.hasPrefix("utm_") { return false }
                if exactTrackingParams.contains(key) { return false }
                return true
            }
            if filtered.isEmpty {
                components.queryItems = nil
            } else {
                components.queryItems = filtered.sorted { lhs, rhs in
                    if lhs.name != rhs.name {
                        return lhs.name < rhs.name
                    }
                    return (lhs.value ?? "") < (rhs.value ?? "")
                }
            }
        } else if components.query == "" {
            components.query = nil
        }

        return components.url
    }

    /// Returns a human-readable skip reason if `url` violates `rules`, is a trap path, or is a binary asset;
    /// returns `nil` when allowed.
    public static func skipReason(
        for url: URL,
        rules: CrawlDomainRules,
        defaultAllowedHosts: Set<String> = []
    ) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return "Unsupported URL scheme"
        }
        guard let host = url.host?.lowercased(), !host.isEmpty else {
            return "Missing URL host"
        }

        // Non-document static asset check
        let ext = url.pathExtension.lowercased()
        if !ext.isEmpty && nonDocumentExtensions.contains(ext) {
            return "Non-document asset extension (.\(ext))"
        }

        // Blocked hosts
        let blockedHosts = Set(rules.blockedHosts.map { $0.lowercased() })
        if matchesHostSet(host, in: blockedHosts) {
            return "Host '\(host)' is blocked"
        }

        // Allowed hosts (explicit rules override default seed-host scoping)
        let explicitAllowed = Set(rules.allowedHosts.map { $0.lowercased() })
        if !explicitAllowed.isEmpty {
            if !matchesHostSet(host, in: explicitAllowed) {
                return "Host '\(host)' outside allowedHosts"
            }
        } else if !defaultAllowedHosts.isEmpty {
            if !matchesHostSet(host, in: defaultAllowedHosts) {
                return "Host '\(host)' outside seed host scope"
            }
        }

        // Allowed path prefixes
        let path = url.path.isEmpty ? "/" : url.path
        if !rules.allowedPathPrefixes.isEmpty {
            let matchesPrefix = rules.allowedPathPrefixes.contains { rawPrefix in
                let prefix = rawPrefix.hasPrefix("/") ? rawPrefix : "/" + rawPrefix
                return path == prefix || path.hasPrefix(prefix.hasSuffix("/") ? prefix : prefix + "/") || path.hasPrefix(prefix)
            }
            if !matchesPrefix {
                return "Path '\(path)' outside allowedPathPrefixes"
            }
        }

        // Denied trap-path patterns (supports both plain substrings and regex like `/page/\d+`)
        let pathAndQuery: String
        if let query = url.query, !query.isEmpty {
            pathAndQuery = "\(path)?\(query)"
        } else {
            pathAndQuery = path
        }

        for pattern in rules.deniedPathPatterns {
            if matchesTrapPattern(pattern, target: pathAndQuery) {
                return "Trap path matched deny pattern '\(pattern)'"
            }
        }

        return nil
    }

    /// Returns true if `url` matches any trap-path deny pattern.
    public static func isTrapPath(_ url: URL, patterns: [String] = CrawlDomainRules.defaultDeniedPathPatterns) -> Bool {
        let path = url.path.isEmpty ? "/" : url.path
        let target = url.query.map { "\(path)?\($0)" } ?? path
        return patterns.contains { matchesTrapPattern($0, target: target) }
    }

    private static func matchesTrapPattern(_ pattern: String, target: String) -> Bool {
        guard !pattern.isEmpty else { return false }
        if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
            let range = NSRange(target.startIndex..<target.endIndex, in: target)
            return regex.firstMatch(in: target, options: [], range: range) != nil
        }
        return target.localizedCaseInsensitiveContains(pattern)
    }

    private static func matchesHostSet(_ host: String, in hostSet: Set<String>) -> Bool {
        if hostSet.contains(host) { return true }
        for allowed in hostSet {
            if allowed.hasPrefix("*.") {
                let suffix = String(allowed.dropFirst(1)) // ".example.com"
                if host.hasSuffix(suffix) || host == String(allowed.dropFirst(2)) {
                    return true
                }
            }
        }
        return false
    }

    private static func normalizePath(_ rawPath: String) -> String {
        guard !rawPath.isEmpty else { return "/" }

        // Split and resolve `.` and `..` segments
        let rawSegments = rawPath.split(separator: "/", omittingEmptySubsequences: true)
        var resolved: [Substring] = []
        resolved.reserveCapacity(rawSegments.count)

        for seg in rawSegments {
            if seg == "." {
                continue
            } else if seg == ".." {
                if !resolved.isEmpty {
                    resolved.removeLast()
                }
            } else {
                resolved.append(seg)
            }
        }

        if resolved.isEmpty {
            return "/"
        }
        return "/" + resolved.joined(separator: "/")
    }
}
