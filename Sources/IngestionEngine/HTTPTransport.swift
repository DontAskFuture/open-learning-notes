import CoreModels
import Foundation

/// Supported HTTP methods for ingestion, conditional Ping checks, and bounded crawling.
public enum HTTPMethod: String, Codable, Sendable, Hashable {
    case get = "GET"
    case head = "HEAD"
}

/// Constants governing safe, bounded HTTP ingestion (PRD FR-2.2 / FR-3.2).
public enum HTTPTransportDefaults {
    /// Hard maximum single-response body cap: 5 MB (PRD FR-3.2).
    public static let hardMaxResponseBytes: Int = 5 * 1024 * 1024
    /// Default per-request network timeout: 15 seconds (PRD FR-3.2).
    public static let defaultTimeoutSeconds: TimeInterval = 15.0
    /// Default User-Agent token used for polite HTTP requests and `robots.txt` matching.
    public static let defaultUserAgentToken: String = "OpenLearningNotes"
    public static let defaultUserAgentHeader: String = "OpenLearningNotes/0.1 (+https://open-learning-notes.local)"
    /// Tier 0 Markdown-preferring Accept header.
    public static let markdownAcceptHeader: String = "text/markdown, text/plain;q=0.9, text/html;q=0.8, application/xml;q=0.7, */*;q=0.5"
}

/// Outbound HTTP request descriptor passed through `HTTPTransport`.
public struct HTTPRequest: Sendable, Hashable {
    public let url: URL
    public let method: HTTPMethod
    public var headers: [String: String]
    public var timeoutSeconds: TimeInterval
    public var maxResponseBytes: Int

    public init(
        url: URL,
        method: HTTPMethod = .get,
        headers: [String: String] = [:],
        ifNoneMatch: String? = nil,
        ifModifiedSince: String? = nil,
        accept: String? = nil,
        timeoutSeconds: TimeInterval = HTTPTransportDefaults.defaultTimeoutSeconds,
        maxResponseBytes: Int = HTTPTransportDefaults.hardMaxResponseBytes
    ) {
        self.url = url
        self.method = method
        var merged = headers
        if let ifNoneMatch, !ifNoneMatch.isEmpty {
            merged["If-None-Match"] = ifNoneMatch
        }
        if let ifModifiedSince, !ifModifiedSince.isEmpty {
            merged["If-Modified-Since"] = ifModifiedSince
        }
        if let accept, !accept.isEmpty {
            merged["Accept"] = accept
        }
        if merged.keys.first(where: { $0.caseInsensitiveCompare("User-Agent") == .orderedSame }) == nil {
            merged["User-Agent"] = HTTPTransportDefaults.defaultUserAgentHeader
        }
        self.headers = merged
        self.timeoutSeconds = max(1.0, timeoutSeconds)
        self.maxResponseBytes = min(max(1, maxResponseBytes), HTTPTransportDefaults.hardMaxResponseBytes)
    }

    /// Case-insensitive header lookup helper.
    public func header(_ name: String) -> String? {
        let lower = name.lowercased()
        for (key, value) in headers where key.lowercased() == lower {
            return value
        }
        return nil
    }
}

/// Inbound HTTP response captured by `HTTPTransport`.
public struct HTTPResponse: Sendable, Hashable {
    public let url: URL
    public let statusCode: Int
    /// Header map normalized to lowercased keys for deterministic lookup.
    public let headers: [String: String]
    public let body: Data

    public init(
        url: URL,
        statusCode: Int,
        headers: [String: String] = [:],
        body: Data = Data()
    ) {
        self.url = url
        self.statusCode = statusCode
        var normalized: [String: String] = [:]
        normalized.reserveCapacity(headers.count)
        for (key, value) in headers {
            normalized[key.lowercased()] = value
        }
        self.headers = normalized
        self.body = body
    }

    /// Case-insensitive header lookup.
    public func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }

    public var etag: String? { header("etag") }
    public var lastModified: String? { header("last-modified") }
    public var contentType: String? { header("content-type") }
    public var contentLength: Int? { header("content-length").flatMap(Int.init) }
    public var retryAfter: String? { header("retry-after") }
    public var utf8String: String? { String(data: body, encoding: .utf8) }
}

/// Injectable, mockable HTTP transport abstraction for `ContentExtractor`, `DocWatcherService`, and `AutoCrawlEngine`.
public protocol HTTPTransport: Sendable {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
}

/// Production `URLSession`-backed HTTP transport enforcing the 5 MB hard body cap and 15 s default timeout.
public final class URLSessionHTTPTransport: HTTPTransport, @unchecked Sendable {
    private let session: URLSession

    public init(configuration: URLSessionConfiguration? = nil) {
        if let configuration {
            self.session = URLSession(configuration: configuration)
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = HTTPTransportDefaults.defaultTimeoutSeconds
            config.timeoutIntervalForResource = HTTPTransportDefaults.defaultTimeoutSeconds * 2
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.httpShouldSetCookies = false
            config.httpCookieAcceptPolicy = .never
            self.session = URLSession(configuration: config)
        }
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        try Task.checkCancellation()

        var urlRequest = URLRequest(url: request.url, timeoutInterval: request.timeoutSeconds)
        urlRequest.httpMethod = request.method.rawValue
        for (key, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: key)
        }

        let effectiveCap = min(request.maxResponseBytes, HTTPTransportDefaults.hardMaxResponseBytes)

        do {
            if request.method == .head {
                let (_, rawResponse) = try await session.data(for: urlRequest)
                guard let httpResponse = rawResponse as? HTTPURLResponse else {
                    throw IngestionError.networkError(
                        url: request.url.absoluteString,
                        message: "Non-HTTP response received"
                    )
                }
                return HTTPResponse(
                    url: httpResponse.url ?? request.url,
                    statusCode: httpResponse.statusCode,
                    headers: Self.extractHeaders(from: httpResponse),
                    body: Data()
                )
            }

            let (asyncBytes, rawResponse) = try await session.bytes(for: urlRequest)
            guard let httpResponse = rawResponse as? HTTPURLResponse else {
                throw IngestionError.networkError(
                    url: request.url.absoluteString,
                    message: "Non-HTTP response received"
                )
            }

            let headers = Self.extractHeaders(from: httpResponse)
            let finalURL = httpResponse.url ?? request.url

            if httpResponse.statusCode == 304 {
                return HTTPResponse(
                    url: finalURL,
                    statusCode: 304,
                    headers: headers,
                    body: Data()
                )
            }

            if let declaredLength = headers["content-length"].flatMap(Int.init),
               declaredLength > effectiveCap {
                throw IngestionError.responseTooLarge(bytes: declaredLength, limitBytes: effectiveCap)
            }

            var buffer = Data()
            if let declaredLength = headers["content-length"].flatMap(Int.init), declaredLength > 0 {
                buffer.reserveCapacity(min(declaredLength, effectiveCap))
            }

            for try await byte in asyncBytes {
                try Task.checkCancellation()
                if buffer.count >= effectiveCap {
                    throw IngestionError.responseTooLarge(bytes: buffer.count + 1, limitBytes: effectiveCap)
                }
                buffer.append(byte)
            }

            return HTTPResponse(
                url: finalURL,
                statusCode: httpResponse.statusCode,
                headers: headers,
                body: buffer
            )
        } catch let error as IngestionError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw IngestionError.networkError(
                url: request.url.absoluteString,
                message: error.localizedDescription
            )
        }
    }

    private static func extractHeaders(from response: HTTPURLResponse) -> [String: String] {
        var result: [String: String] = [:]
        for (rawKey, rawValue) in response.allHeaderFields {
            let key = String(describing: rawKey).lowercased()
            let value = String(describing: rawValue)
            result[key] = value
        }
        return result
    }
}
