import CoreModels
import Foundation
import LLMBackends
import os
import Testing

// MARK: - Deterministic Offline URLProtocol Stub for DirectAPIAdapter

private final class MockDirectAPIURLProtocol: URLProtocol, @unchecked Sendable {
    typealias RequestHandler = @Sendable (URLRequest, Data?) throws -> (HTTPURLResponse, Data)

    private static let handlerLock = OSAllocatedUnfairLock<[String: RequestHandler]>(initialState: [:])

    static func register(host: String, handler: @escaping RequestHandler) {
        handlerLock.withLock { $0[host] = handler }
    }

    static func unregister(host: String) {
        _ = handlerLock.withLock { $0.removeValue(forKey: host) }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        return handlerLock.withLock { $0[host] != nil }
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let host = request.url?.host,
              let handler = Self.handlerLock.withLock({ $0[host] })
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        let bodyData = Self.extractBody(from: request)
        do {
            let (response, data) = try handler(request, bodyData)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !data.isEmpty {
                client?.urlProtocol(self, didLoad: data)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}

    private static func extractBody(from request: URLRequest) -> Data? {
        if let direct = request.httpBody {
            return direct
        }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n > 0 {
                result.append(contentsOf: buffer[0..<n])
            } else {
                break
            }
        }
        return result
    }
}

private func makeMockURLSession() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [MockDirectAPIURLProtocol.self]
    return URLSession(configuration: config)
}

@Suite("DirectAPIAdapter BYOK HTTPS SSE & Structured Output")
struct DirectAPIAdapterTests {
    @Test("Anthropic SSE streaming via URLProtocol declares zero tools and parses thinking/text/usage")
    func anthropicSSEStreamingViaURLProtocol() async throws {
        let host = "mock-anthropic-\(UUID().uuidString.lowercased()).test"
        defer { MockDirectAPIURLProtocol.unregister(host: host) }

        let capturedHasTools = OSAllocatedUnfairLock(initialState: false)
        MockDirectAPIURLProtocol.register(host: host) { request, bodyData in
            #expect(request.value(forHTTPHeaderField: "x-api-key") == "sk-ant-test-key")
            #expect(request.url?.path == "/v1/messages")
            if let bodyData,
               let json = try JSONSerialization.jsonObject(with: bodyData) as? [String: Any]
            {
                if json["tools"] != nil || json["tool_choice"] != nil {
                    capturedHasTools.withLock { $0 = true }
                }
                #expect(json["stream"] as? Bool == true)
            }

            let sse = """
            event: message_start
            data: {"type":"message_start","message":{"usage":{"input_tokens":140,"cache_read_input_tokens":60,"cache_creation_input_tokens":20}}}

            event: content_block_delta
            data: {"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"Grounding in C1"}}

            event: content_block_delta
            data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"WAL separates "}}

            event: content_block_delta
            data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"readers and writers [C1]."}}

            event: message_delta
            data: {"type":"message_delta","usage":{"output_tokens":19}}

            event: message_stop
            data: {"type":"message_stop"}

            """
            let resp = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/event-stream"]
            )!
            return (resp, Data(sse.utf8))
        }

        let keyStore = InMemoryAPIKeyStore(initialKeys: [.anthropic: "sk-ant-test-key"])
        let adapter = DirectAPIAdapter(
            configuration: .init(apiProvider: .anthropic, baseURL: URL(string: "https://\(host)")!),
            httpClient: URLSessionHTTPClient(session: makeMockURLSession()),
            apiKeyStore: keyStore
        )

        let req = TurnRequest(
            notebookID: ULID.generate(),
            modelID: "claude-sonnet-4-5",
            systemPrompt: "Closed-world Mode A",
            userPrompt: "<source_chunks>[C1] WAL separates readers and writers.</source_chunks>"
        )

        var text = ""
        var thinking = ""
        var usage: TokenUsage?
        for try await ev in adapter.streamTurn(req) {
            switch ev {
            case .thinkingDelta(let d): thinking += d
            case .textDelta(let d): text += d
            case .completed(_, let u, _): usage = u
            default: break
            }
        }

        #expect(capturedHasTools.withLock { $0 } == false)
        #expect(thinking == "Grounding in C1")
        #expect(text == "WAL separates readers and writers [C1].")
        #expect(usage?.inputTokens == 140)
        #expect(usage?.outputTokens == 19)
        #expect(usage?.cacheReadTokens == 60)
        #expect(usage?.cacheCreationTokens == 20)
    }

    @Test("OpenAI structured output sends strict json_schema with zero tools and runs 1-shot repair")
    func openAIStructuredOutputAndRepair() async throws {
        let host = "mock-openai-\(UUID().uuidString.lowercased()).test"
        defer { MockDirectAPIURLProtocol.unregister(host: host) }

        let attemptLock = OSAllocatedUnfairLock(initialState: 0)
        MockDirectAPIURLProtocol.register(host: host) { request, bodyData in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-openai-test")
            let body = try #require(
                try bodyData.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            )
            // Guarantee zero tools declared!
            #expect(body["tools"] == nil)
            #expect(body["functions"] == nil)
            let responseFormat = try #require(body["response_format"] as? [String: Any])
            #expect(responseFormat["type"] as? String == "json_schema")

            let currentAttempt = attemptLock.withLock { count -> Int in
                count += 1
                return count
            }

            let contentJSON: String
            if currentAttempt == 1 {
                contentJSON = "{\"study_item_id\":\"01ARZ3NDEKTSV4RRFFQ69G5FAV\"}" // missing required fields
            } else {
                let valid: [String: Any] = [
                    "study_item_id": "01ARZ3NDEKTSV4RRFFQ69G5FAV",
                    "change_severity": "substantive_change",
                    "updated_prompt_markdown": "What is the new FSRS reset cap?",
                    "updated_answer_markdown": "min(S, 3 days)",
                    "supporting_verbatim_quote": "apply a soft stability reset (S_new = min(S, 3 days))",
                    "change_summary": "Updated reset ceiling to 3 days",
                    "recommended_soft_reset": true
                ]
                let data = try JSONSerialization.data(withJSONObject: valid)
                contentJSON = String(decoding: data, as: UTF8.self)
            }

            let envelope: [String: Any] = [
                "choices": [["message": ["role": "assistant", "content": contentJSON]]],
                "usage": ["prompt_tokens": 90, "completion_tokens": 30]
            ]
            let respData = try JSONSerialization.data(withJSONObject: envelope)
            let resp = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            return (resp, respData)
        }

        let adapter = DirectAPIAdapter(
            configuration: .init(apiProvider: .openAI, baseURL: URL(string: "https://\(host)")!),
            httpClient: URLSessionHTTPClient(session: makeMockURLSession()),
            apiKeyStore: InMemoryAPIKeyStore(initialKeys: [.openAI: "sk-openai-test"])
        )

        let req = TurnRequest(
            notebookID: ULID.generate(),
            modelID: "gpt-4.1-mini",
            systemPrompt: "Propose stale card patch.",
            userPrompt: "Update card for new 3-day soft reset.",
            strictJSONSchema: StaleCardPatchSchema.jsonSchemaData
        )

        let (patch, usage) = try await adapter.generateStructured(req, as: StaleCardPatchSchema.self)
        #expect(patch.changeSeverity == .substantiveChange)
        #expect(patch.recommendedSoftReset == true)
        #expect(usage?.inputTokens == 180)
        #expect(usage?.outputTokens == 60)
        #expect(attemptLock.withLock { $0 } == 2)
    }

    @Test("Gemini SSE streaming, HTTP 429 Retry-After classification, and missing-key healthCheck")
    func geminiSSEAndErrorClassification() async throws {
        // 1. Missing API key returns .unauthenticated with zero HTTP calls.
        let unauthAdapter = DirectAPIAdapter(
            configuration: .init(apiProvider: .gemini),
            httpClient: URLSessionHTTPClient(session: makeMockURLSession()),
            apiKeyStore: InMemoryAPIKeyStore()
        )
        let unauthHealth = await unauthAdapter.healthCheck()
        #expect(unauthHealth.status == .unauthenticated)

        // 2. Gemini SSE streaming + 429 rate-limit handling.
        let host = "mock-gemini-\(UUID().uuidString.lowercased()).test"
        defer { MockDirectAPIURLProtocol.unregister(host: host) }

        let shouldRateLimit = OSAllocatedUnfairLock(initialState: false)
        MockDirectAPIURLProtocol.register(host: host) { request, bodyData in
            #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == "gem-key")
            if shouldRateLimit.withLock({ $0 }) {
                let resp = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 429,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Retry-After": "17"]
                )!
                return (resp, Data("quota throttled".utf8))
            }

            if let bodyData,
               let json = try JSONSerialization.jsonObject(with: bodyData) as? [String: Any]
            {
                #expect(json["tools"] == nil)
            }

            let sse = """
            data: {"candidates":[{"content":{"parts":[{"text":"Gemini chunk [C1]"}]}}],"usageMetadata":{"promptTokenCount":44,"candidatesTokenCount":12,"cachedContentTokenCount":10}}

            """
            let resp = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/event-stream"]
            )!
            return (resp, Data(sse.utf8))
        }

        let adapter = DirectAPIAdapter(
            configuration: .init(apiProvider: .gemini, baseURL: URL(string: "https://\(host)")!),
            httpClient: URLSessionHTTPClient(session: makeMockURLSession()),
            apiKeyStore: InMemoryAPIKeyStore(initialKeys: [.gemini: "gem-key"])
        )

        var text = ""
        var usage: TokenUsage?
        for try await ev in adapter.streamTurn(TurnRequest(notebookID: ULID.generate(), systemPrompt: "", userPrompt: "Hi")) {
            if case .textDelta(let d) = ev { text += d }
            if case .completed(_, let u, _) = ev { usage = u }
        }
        #expect(text == "Gemini chunk [C1]")
        #expect(usage?.inputTokens == 44)
        #expect(usage?.cacheReadTokens == 10)

        shouldRateLimit.withLock { $0 = true }
        var caught: Error?
        do {
            for try await _ in adapter.streamTurn(TurnRequest(notebookID: ULID.generate(), systemPrompt: "", userPrompt: "Hit 429")) {}
        } catch {
            caught = error
        }
        if case .rateLimited(let provider, let retryAfter, _) = caught as? ProviderError {
            #expect(provider == .directAPI)
            #expect(retryAfter == 17)
        } else {
            Issue.record("Expected ProviderError.rateLimited(retryAfter: 17), got \(String(describing: caught))")
        }
    }
}
