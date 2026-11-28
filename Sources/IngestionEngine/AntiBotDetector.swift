import CoreModels
import Foundation

/// Outcome of inspecting an HTTP response for anti-bot, CAPTCHA, or login gates (PRD FR-3.1).
public struct AntiBotDetectionResult: Sendable, Hashable {
    public let statusCode: Int?
    public let reason: String

    public init(statusCode: Int?, reason: String) {
        self.statusCode = statusCode
        self.reason = reason
    }
}

/// Zero-bypass, zero-retry anti-bot, CAPTCHA, and login-wall hard-stop detector (PRD FR-3.1 / §7.2).
/// When triggered, callers MUST halt immediately and surface `needsManualCapture` to the user.
public enum AntiBotDetector {
    private static let challengeMarkers: [(marker: String, label: String)] = [
        ("challenges.cloudflare.com", "Cloudflare Turnstile / challenge gate detected"),
        ("cf-turnstile", "Cloudflare Turnstile widget detected"),
        ("cf-browser-verification", "Cloudflare browser verification challenge detected"),
        ("cf_chl_opt", "Cloudflare JS challenge detected"),
        ("cf-challenge-running", "Cloudflare challenge interstitial detected"),
        ("attention required! | cloudflare", "Cloudflare security block page detected"),
        ("checking your browser before accessing", "Browser verification anti-bot interstitial detected"),
        ("ddos-guard", "DDoS-Guard anti-bot interstitial detected"),
        ("g-recaptcha", "Google reCAPTCHA gate detected"),
        ("www.google.com/recaptcha", "Google reCAPTCHA script detected"),
        ("recaptcha/api.js", "reCAPTCHA verification gate detected"),
        ("h-captcha", "hCaptcha verification gate detected"),
        ("hcaptcha.com/1/api.js", "hCaptcha challenge script detected"),
        ("js.hcaptcha.com", "hCaptcha challenge script detected"),
        ("px-captcha", "PerimeterX CAPTCHA gate detected"),
        ("captcha-delivery.com", "DataDome CAPTCHA gate detected"),
        ("verify you are human", "Human verification challenge detected"),
        ("complete the security check", "Security check challenge detected"),
        ("are you a robot", "Bot verification gate detected"),
        ("enable javascript and cookies to continue", "Anti-bot interstitial requiring cookies/JS challenge detected")
    ]

    private static let loginWallPhrases: [String] = [
        "sign in to continue reading",
        "log in to continue reading",
        "please sign in to view",
        "please log in to view",
        "you must be logged in to view",
        "create a free account to continue reading",
        "members-only story"
    ]

    /// Inspects an HTTP response for status-based or HTML-marker anti-bot/CAPTCHA/login walls.
    /// Returns `nil` if no anti-bot or access gate is detected.
    public static func detect(in response: HTTPResponse) -> AntiBotDetectionResult? {
        // 1. Hard stop on HTTP 403 / 429 immediately.
        if response.statusCode == 403 {
            return AntiBotDetectionResult(
                statusCode: 403,
                reason: "HTTP 403 Forbidden (access denied or anti-bot gate)"
            )
        }
        if response.statusCode == 429 {
            let retryHint = response.retryAfter.map { " (Retry-After: \($0))" } ?? ""
            return AntiBotDetectionResult(
                statusCode: 429,
                reason: "HTTP 429 Too Many Requests\(retryHint)"
            )
        }

        // 2. Check Cloudflare / proxy challenge headers.
        if let mitigated = response.header("cf-mitigated"),
           mitigated.lowercased().contains("challenge") {
            return AntiBotDetectionResult(
                statusCode: response.statusCode,
                reason: "Cloudflare cf-mitigated challenge header detected"
            )
        }

        // 3. Inspect textual/HTML payloads for CAPTCHA, Turnstile, or login-wall markers.
        let contentType = (response.contentType ?? "").lowercased()
        let isInspectableText = contentType.isEmpty
            || contentType.contains("html")
            || contentType.contains("text")
            || contentType.contains("xhtml")

        guard isInspectableText, !response.body.isEmpty,
              let bodyString = String(data: response.body, encoding: .utf8)
                ?? String(data: response.body, encoding: .isoLatin1) else {
            return nil
        }

        return detect(inHTML: bodyString, statusCode: response.statusCode)
    }

    /// Inspects raw HTML text for CAPTCHA, Cloudflare Turnstile, or login-wall markers.
    public static func detect(inHTML html: String, statusCode: Int? = nil) -> AntiBotDetectionResult? {
        let lowered = html.lowercased()

        // Explicit challenge markers
        for entry in challengeMarkers {
            if lowered.contains(entry.marker) {
                return AntiBotDetectionResult(statusCode: statusCode, reason: entry.label)
            }
        }

        // Cloudflare "Just a moment..." interstitial title check
        if lowered.contains("<title>just a moment") && (lowered.contains("cloudflare") || lowered.contains("__cf_chl")) {
            return AntiBotDetectionResult(
                statusCode: statusCode,
                reason: "Cloudflare 'Just a moment...' challenge page detected"
            )
        }

        // Explicit login/paywall phrases on short/gated pages
        for phrase in loginWallPhrases {
            if lowered.contains(phrase) {
                return AntiBotDetectionResult(
                    statusCode: statusCode,
                    reason: "Login or paywall gate detected ('\(phrase)')"
                )
            }
        }

        // Login form with password input on a low-content page (avoid false positives on full docs with a tiny modal)
        let hasPasswordInput = lowered.contains("type=\"password\"") || lowered.contains("type='password'")
        let hasLoginTitle = lowered.contains("<title>sign in")
            || lowered.contains("<title>log in")
            || lowered.contains("<title>login")
            || lowered.contains("sign in to your account")
            || lowered.contains("log in to your account")

        if hasPasswordInput && hasLoginTitle {
            let roughTextCount = stripTagsRoughly(lowered).split(whereSeparator: { $0.isWhitespace }).count
            if roughTextCount < 250 {
                return AntiBotDetectionResult(
                    statusCode: statusCode,
                    reason: "Login wall detected (password authentication form)"
                )
            }
        }

        return nil
    }

    /// Throws `IngestionError.antiBotDetected` immediately if any anti-bot or CAPTCHA gate is present.
    public static func verifyNoAntiBot(in response: HTTPResponse) throws {
        if let detected = detect(in: response) {
            throw IngestionError.antiBotDetected(
                url: response.url.absoluteString,
                statusCode: detected.statusCode,
                reason: detected.reason
            )
        }
    }

    private static func stripTagsRoughly(_ html: String) -> String {
        var result = String()
        result.reserveCapacity(min(html.count, 4096))
        var inTag = false
        for ch in html {
            if ch == "<" {
                inTag = true
                result.append(" ")
            } else if ch == ">" {
                inTag = false
            } else if !inTag {
                result.append(ch)
            }
        }
        return result
    }
}
