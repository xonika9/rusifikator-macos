import Foundation
import XCTest
@testable import Rusifikator

final class APIClientTests: XCTestCase {
    override func setUp() {
        super.setUp()
        URLProtocolStub.reset()
    }

    override func tearDown() {
        URLProtocolStub.reset()
        super.tearDown()
    }

    func testEndpointNormalization() throws {
        let cases = [
            "https://example.com": "https://example.com/v1/chat/completions",
            "https://example.com/": "https://example.com/v1/chat/completions",
            "https://example.com/v1": "https://example.com/v1/chat/completions",
            "https://example.com/v1/": "https://example.com/v1/chat/completions",
            "https://example.com/chat/completions": "https://example.com/v1/chat/completions",
            "https://example.com/v1/chat/completions": "https://example.com/v1/chat/completions",
            "https://example.com/v1/chat/completions/": "https://example.com/v1/chat/completions"
        ]

        for (base, expected) in cases {
            XCTAssertEqual(
                try OpenAICompatibleClient.endpoint(for: XCTUnwrap(URL(string: base))).absoluteString,
                expected,
                "Unexpected endpoint for \(base)"
            )
        }
    }

    func testEndpointRejectsNonHTTPSAndMalformedBaseURLs() throws {
        let invalidURLs = [
            "http://example.com",
            "https://user:password@example.com",
            "https://@example.com",
            "https://example.com/v2",
            "https://example.com/v1?debug=true",
            "https://example.com:0",
            "https://example.com:65536",
            "https://example.com:999999999999999999999",
            "https://example.com:/v1",
            "https://example.com%00.evil/v1",
            "https://example.com%2f.evil/v1",
            "https://[not-an-ip]/v1"
        ]

        for value in invalidURLs {
            XCTAssertThrowsError(
                try OpenAICompatibleClient.endpoint(for: XCTUnwrap(URL(string: value))),
                value
            ) { error in
                XCTAssertEqual(error as? APIError, .invalidURL, value)
            }
        }
    }

    func testInvalidProviderURLsNeverReachTransport() async throws {
        let lock = NSLock()
        var requestCount = 0
        URLProtocolStub.handler = { _ in
            lock.withLock { requestCount += 1 }
            return .json(#"{"choices":[{"index":0,"finish_reason":"stop","message":{"content":"unexpected"}}]}"#)
        }
        let invalidBaseURLs = [
            "https://example.com:0/v1",
            "https://example.com:65536/v1",
            "https://example.com:999999999999999999999/v1",
            "https://example.com:/v1",
            "https://@example.com/v1",
            "https://example.com%00.evil/v1",
            "https://example.com%2f.evil/v1",
            "https://[not-an-ip]/v1"
        ]

        for raw in invalidBaseURLs {
            let url = try XCTUnwrap(URL(string: raw))
            do {
                _ = try await makeClient().clean(
                    text: "TEXT",
                    baseURL: url,
                    model: "model",
                    apiKey: "key",
                    systemPrompt: "SYSTEM",
                    requestID: fixedRequestID
                )
                XCTFail("Expected invalidURL for \(raw)")
            } catch {
                XCTAssertEqual(error as? APIError, .invalidURL, raw)
            }
        }
        XCTAssertEqual(lock.withLock { requestCount }, 0)
    }

    func testRequestHasOnlyRequiredFieldsAndExactlyTwoMessages() async throws {
        let requestID = UUID(uuidString: "A1B2C3D4-1111-2222-3333-444455556666")!
        URLProtocolStub.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-key")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            XCTAssertEqual(
                request.value(forHTTPHeaderField: "X-Request-ID"),
                requestID.uuidString
            )

            let body = try requestBody(request)
            let json = try XCTUnwrap(
                JSONSerialization.jsonObject(with: body) as? [String: Any]
            )
            XCTAssertEqual(Set(json.keys), ["model", "messages", "stream"])
            XCTAssertEqual(json["model"] as? String, "proxy/gpt-5.6-terra")
            XCTAssertEqual(json["stream"] as? Bool, false)

            let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
            XCTAssertEqual(messages.count, 2)
            XCTAssertEqual(Set(messages[0].keys), ["role", "content"])
            XCTAssertEqual(messages[0]["role"] as? String, "system")
            XCTAssertEqual(messages[0]["content"] as? String, "SYSTEM")
            XCTAssertEqual(Set(messages[1].keys), ["role", "content"])
            XCTAssertEqual(messages[1]["role"] as? String, "user")
            XCTAssertEqual(messages[1]["content"] as? String, "CURRENT")

            return .json(#"{"choices":[{"index":0,"finish_reason":"stop","message":{"content":"Готово"}}]}"#)
        }

        let result = try await makeClient().clean(
            text: "CURRENT",
            baseURL: XCTUnwrap(URL(string: "https://example.com/v1")),
            model: "proxy/gpt-5.6-terra",
            apiKey: "test-key",
            systemPrompt: "SYSTEM",
            requestID: requestID
        )

        XCTAssertEqual(result, "Готово")
    }

    func testConsecutiveRequestsDoNotCarryHistory() async throws {
        let lock = NSLock()
        var bodies: [[String: Any]] = []
        URLProtocolStub.handler = { request in
            let body = try requestBody(request)
            let json = try XCTUnwrap(
                JSONSerialization.jsonObject(with: body) as? [String: Any]
            )
            lock.withLock {
                bodies.append(json)
            }

            let index = lock.withLock { bodies.count }
            return .json(
                index == 1
                    ? #"{"choices":[{"index":0,"finish_reason":"stop","message":{"content":"FIRST RESULT"}}]}"#
                    : #"{"choices":[{"index":0,"finish_reason":"stop","message":{"content":"SECOND RESULT"}}]}"#
            )
        }

        let client = makeClient()
        let baseURL = try XCTUnwrap(URL(string: "https://example.com"))
        _ = try await client.clean(
            text: "FIRST INPUT",
            baseURL: baseURL,
            model: "model",
            apiKey: "key",
            systemPrompt: "SYSTEM"
        )
        _ = try await client.clean(
            text: "SECOND INPUT",
            baseURL: baseURL,
            model: "model",
            apiKey: "key",
            systemPrompt: "SYSTEM"
        )

        let captured = lock.withLock { bodies }
        XCTAssertEqual(captured.count, 2)
        let secondData = try JSONSerialization.data(withJSONObject: captured[1])
        let secondBody = try XCTUnwrap(String(data: secondData, encoding: .utf8))
        XCTAssertFalse(secondBody.contains("FIRST INPUT"))
        XCTAssertFalse(secondBody.contains("FIRST RESULT"))

        let secondMessages = try XCTUnwrap(
            captured[1]["messages"] as? [[String: Any]]
        )
        XCTAssertEqual(secondMessages.count, 2)
        XCTAssertEqual(secondMessages.map { $0["role"] as? String }, ["system", "user"])
        XCTAssertEqual(secondMessages[1]["content"] as? String, "SECOND INPUT")
    }

    func testSuccessTrimsEdgesAndPreservesInternalLineBreaks() async throws {
        URLProtocolStub.handler = { _ in
            .json(#"{"choices":[{"index":0,"finish_reason":"stop","message":{"content":" \nПервая строка\n\nВторая строка\t "}}]}"#)
        }

        let result = try await performRequest()

        XCTAssertEqual(result, "Первая строка\n\nВторая строка")
    }

    func testRemovesExactlyOneMatchingOuterQuotePair() async throws {
        let cases = [
            (#""Текст с "внутренними" кавычками""#, #"Текст с "внутренними" кавычками"#),
            ("“Текст с «внутренними» кавычками”", "Текст с «внутренними» кавычками"),
            ("“А” и “Б”", "“А” и “Б”"),
            ("“А “Б” В”", "А “Б” В"),
            (#"""Текст"""#, #""Текст""#),
            (#""Несовпадающие”"#, #""Несовпадающие”"#)
        ]

        for (responseContent, expected) in cases {
            URLProtocolStub.handler = { _ in
                let data = try JSONSerialization.data(
                    withJSONObject: [
                        "choices": [
                            [
                                "index": 0,
                                "finish_reason": "stop",
                                "message": ["content": responseContent]
                            ]
                        ]
                    ]
                )
                return .init(body: data)
            }

            let result = try await performRequest()
            XCTAssertEqual(result, expected)
        }
    }

    func testPreservesSeparateTypographicQuotesAndStripsOnlyWrappingPair() async throws {
        let cases = [
            ("“А” и “Б”", "“А” и “Б”"),
            ("“А “Б” В”", "А “Б” В"),
            ("“А”", "А"),
            ("\"А\" и \"Б\"", "\"А\" и \"Б\""),
            ("\"Текст с \"внутренними\" кавычками\"", "Текст с \"внутренними\" кавычками"),
            ("\"\"Текст\"\"", "\"Текст\"")
        ]

        for (responseContent, expected) in cases {
            for streamed in [false, true] {
                let stub = try responseStub(content: responseContent, streamed: streamed)
                URLProtocolStub.handler = { _ in stub }
                let result = try await performRequest(partialPreviewEnabled: streamed)
                XCTAssertEqual(
                    result,
                    expected,
                    "streamed=\(streamed), content=\(responseContent)"
                )
            }
        }
    }

    func testWhitespaceOnlyQuotedContentIsRejected() async throws {
        let contents = [
            "\" \n\t \"",
            "“ \n\t ”",
            "\"   \"",
            "“\n”"
        ]

        for content in contents {
            for streamed in [false, true] {
                let stub = try responseStub(content: content, streamed: streamed)
                URLProtocolStub.handler = { _ in stub }
                await assertRequestThrows(
                    .emptyResponse,
                    partialPreviewEnabled: streamed
                )
            }
        }
    }

    func testConnectionCheckUsesSameSettingsAndMinimalIndependentText() async throws {
        URLProtocolStub.handler = { request in
            let body = try requestBody(request)
            let json = try XCTUnwrap(
                JSONSerialization.jsonObject(with: body) as? [String: Any]
            )
            XCTAssertEqual(json["model"] as? String, "draft-model")
            let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
            XCTAssertEqual(messages.count, 2)
            XCTAssertEqual(messages[0]["content"] as? String, "SYSTEM")
            XCTAssertEqual(messages[1]["content"] as? String, "Проверка.")
            return .json(#"{"choices":[{"index":0,"finish_reason":"stop","message":{"content":"ОК"}}]}"#)
        }

        try await makeClient().checkConnection(
            baseURL: XCTUnwrap(URL(string: "https://draft.example/v1")),
            model: "draft-model",
            apiKey: "draft-key",
            systemPrompt: "SYSTEM"
        )
    }

    func testHTTPStatusesMapToUserSafeErrors() async throws {
        let requestID = UUID(uuidString: "A1B2C3D4-1111-2222-3333-444455556666")!
        let cases: [(Int, APIError)] = [
            (401, .unauthorized),
            (403, .forbidden),
            (404, .notFound),
            (408, .httpTimeout(requestCode: "A1B2C3D4")),
            (429, .rateLimited),
            (500, .serverError),
            (503, .serverError)
        ]

        for (statusCode, expected) in cases {
            URLProtocolStub.handler = { _ in
                .init(statusCode: statusCode, body: Data())
            }

            await assertRequestThrows(expected, requestID: requestID)
        }
    }

    func testDecodeEmptyAndMissingKeyErrorsAreCategorized() async throws {
        URLProtocolStub.handler = { _ in
            .init(body: Data("not-json".utf8))
        }
        await assertRequestThrows(.invalidResponse)

        URLProtocolStub.handler = { _ in
            .json(#"{"choices":[]}"#)
        }
        await assertRequestThrows(.emptyResponse)

        URLProtocolStub.handler = { _ in
            .json(#"{"choices":[{"index":0,"finish_reason":"stop","message":{"content":"  "}}]}"#)
        }
        await assertRequestThrows(.emptyResponse)

        do {
            _ = try await makeClient().clean(
                text: "text",
                baseURL: XCTUnwrap(URL(string: "https://example.com")),
                model: "model",
                apiKey: "  ",
                systemPrompt: "system"
            )
            XCTFail("Expected missing API key")
        } catch {
            XCTAssertEqual(error as? APIError, .missingAPIKey)
        }
    }

    func testRejectsAPIKeysWithInternalControlCharactersBeforeAnyRequest() async {
        let lock = NSLock()
        var requestCount = 0
        let messages = LockedMessages()
        URLProtocolStub.handler = { _ in
            lock.withLock { requestCount += 1 }
            return .json(#"{"choices":[{"index":0,"finish_reason":"stop","message":{"content":"Готово"}}]}"#)
        }
        let client = OpenAICompatibleClient(
            protocolClasses: [URLProtocolStub.self],
            diagnosticSink: { messages.append($0.message) }
        )
        let invalidKeys = [
            "  sk-" + "SYNTHETIC-CR-KEY\u{000D}TAIL  ",
            "  sk-" + "SYNTHETIC-LF-KEY\u{000A}TAIL  ",
            "  sk-" + "SYNTHETIC-NUL-KEY\u{0000}TAIL  "
        ]

        for key in invalidKeys {
            do {
                _ = try await client.clean(
                    text: "CURRENT",
                    baseURL: XCTUnwrap(URL(string: "https://example.com")),
                    model: "model",
                    apiKey: key,
                    systemPrompt: "SYSTEM"
                )
                XCTFail("Expected invalid API key")
            } catch {
                XCTAssertEqual(error as? APIError, .invalidAPIKey)
                XCTAssertFalse(error.localizedDescription.contains("SYNTHETIC"))
            }

            do {
                try await client.checkConnection(
                    baseURL: XCTUnwrap(URL(string: "https://example.com")),
                    model: "model",
                    apiKey: key,
                    systemPrompt: "SYSTEM"
                )
                XCTFail("Expected invalid API key")
            } catch {
                XCTAssertEqual(error as? APIError, .invalidAPIKey)
                XCTAssertFalse(error.localizedDescription.contains("SYNTHETIC"))
            }
        }

        XCTAssertEqual(lock.withLock { requestCount }, 0)
        XCTAssertTrue(messages.values.isEmpty)
        XCTAssertFalse(messages.values.joined().contains("SYNTHETIC"))
    }

    func testValidAPIKeyWithSurroundingWhitespaceIsTrimmedBeforeAuthorizationHeader() async throws {
        URLProtocolStub.handler = { request in
            XCTAssertEqual(
                request.value(forHTTPHeaderField: "Authorization"),
                "Bearer sk-valid-edge-key"
            )
            return .json(#"{"choices":[{"index":0,"finish_reason":"stop","message":{"content":"Готово"}}]}"#)
        }

        let result = try await makeClient().clean(
            text: "CURRENT",
            baseURL: XCTUnwrap(URL(string: "https://example.com")),
            model: "model",
            apiKey: " \n\t sk-valid-edge-key \r\n ",
            systemPrompt: "SYSTEM"
        )

        XCTAssertEqual(result, "Готово")
    }

    func testJSONCompletionRejectsIncompleteFinishReasonsWithoutRetryOrProviderText() async {
        let cases = [
            ("length", #"{"choices":[{"index":0,"finish_reason":"length","message":{"content":"TRUNCATED RESULT"}}]}"#),
            ("content_filter", #"{"choices":[{"index":0,"finish_reason":"content_filter","message":{"content":"FILTERED RESULT"}}]}"#),
            ("max_tokens", #"{"choices":[{"index":0,"finish_reason":"max_tokens","message":{"content":"INCOMPLETE RESULT"}}]}"#)
        ]
        for partialPreviewEnabled in [false, true] {
            let expected = partialPreviewEnabled ? APIError.invalidStreamingResponse : APIError.invalidResponse
            for (reason, body) in cases {
                let lock = NSLock()
                var count = 0
                URLProtocolStub.handler = { _ in
                    lock.withLock { count += 1 }
                    return .json(body)
                }
                do {
                    _ = try await makeClient().clean(
                        text: "SOURCE",
                        baseURL: XCTUnwrap(URL(string: "https://example.com")),
                        model: "model",
                        apiKey: "key",
                        partialPreviewEnabled: partialPreviewEnabled
                    )
                    XCTFail("Incomplete finish_reason \(reason) accepted")
                } catch {
                    XCTAssertEqual(error as? APIError, expected)
                    XCTAssertEqual(error.localizedDescription, expected.localizedDescription)
                    XCTAssertFalse(error.localizedDescription.contains(reason))
                    XCTAssertFalse(error.localizedDescription.contains("RESULT"))
                }
                XCTAssertEqual(lock.withLock { count }, 1)
            }
        }
    }

    func testJSONCompletionRejectsNullContentWithoutRetryOrProviderText() async {
        let bodies = [
            #"{"choices":[{"index":0,"finish_reason":"stop","message":{"content":null}}]}"#,
            #"{"choices":[{"index":0,"message":{"content":null}}]}"#
        ]
        for partialPreviewEnabled in [false, true] {
            let expected = partialPreviewEnabled ? APIError.invalidStreamingResponse : APIError.invalidResponse
            for body in bodies {
                let lock = NSLock()
                var count = 0
                URLProtocolStub.handler = { _ in
                    lock.withLock { count += 1 }
                    return .json(body)
                }
                do {
                    _ = try await makeClient().clean(
                        text: "SOURCE",
                        baseURL: XCTUnwrap(URL(string: "https://example.com")),
                        model: "model",
                        apiKey: "key",
                        partialPreviewEnabled: partialPreviewEnabled
                    )
                    XCTFail("Null content accepted")
                } catch {
                    XCTAssertEqual(error as? APIError, expected)
                    XCTAssertEqual(error.localizedDescription, expected.localizedDescription)
                }
                XCTAssertEqual(lock.withLock { count }, 1)
            }
        }
    }

    func testJSONCompletionRejectsChoiceShapesOutsideStreamingContract() async {
        let cases: [(label: String, body: String)] = [
            ("missing finish_reason", #"{"choices":[{"index":0,"message":{"content":"Готово"}}]}"#),
            ("null finish_reason", #"{"choices":[{"index":0,"finish_reason":null,"message":{"content":"Готово"}}]}"#),
            ("nonzero index", #"{"choices":[{"index":1,"finish_reason":"stop","message":{"content":"Готово"}}]}"#),
            ("missing index", #"{"choices":[{"finish_reason":"stop","message":{"content":"Готово"}}]}"#),
            ("multiple choices", #"{"choices":[{"index":0,"finish_reason":"stop","message":{"content":"Готово"}},{"index":1,"finish_reason":"stop","message":{"content":"Готово"}}]}"#),
            ("tool_calls", #"{"choices":[{"index":0,"finish_reason":"stop","message":{"content":"Готово","tool_calls":[{"id":"call_1","type":"function"}]}}]}"#),
            ("tool_calls object", #"{"choices":[{"index":0,"finish_reason":"stop","message":{"content":"Готово","tool_calls":{}}}]}"#),
            ("function_call", #"{"choices":[{"index":0,"finish_reason":"stop","message":{"content":"Готово","function_call":{}}}]}"#)
        ]
        for partialPreviewEnabled in [false, true] {
            let expected = partialPreviewEnabled ? APIError.invalidStreamingResponse : APIError.invalidResponse
            for (label, body) in cases {
                let lock = NSLock()
                var count = 0
                URLProtocolStub.handler = { _ in
                    lock.withLock { count += 1 }
                    return .json(body)
                }
                do {
                    _ = try await makeClient().clean(
                        text: "SOURCE",
                        baseURL: XCTUnwrap(URL(string: "https://example.com")),
                        model: "model",
                        apiKey: "key",
                        partialPreviewEnabled: partialPreviewEnabled
                    )
                    XCTFail("Accepted invalid choice shape: \(label)")
                } catch {
                    XCTAssertEqual(error as? APIError, expected, label)
                    XCTAssertEqual(error.localizedDescription, expected.localizedDescription, label)
                    XCTAssertFalse(error.localizedDescription.contains("Готово"), label)
                }
                XCTAssertEqual(lock.withLock { count }, 1, label)
            }
        }
    }

    func testJSONCompletionAcceptsExplicitStopWithEmptyToolCallsOrNullOptionalFields() async throws {
        let bodies = [
            #"{"choices":[{"index":0,"finish_reason":"stop","message":{"content":"Готово"}}]}"#,
            #"{"choices":[{"index":0,"finish_reason":"stop","message":{"content":"Готово","tool_calls":null,"function_call":null}}]}"#,
            #"{"choices":[{"index":0,"finish_reason":"stop","message":{"content":"Готово","tool_calls":[]}}]}"#,
            #"{"choices":[{"index":0,"finish_reason":"stop","message":{"content":"Готово","tool_calls":[],"function_call":null}}]}"#
        ]
        for partialPreviewEnabled in [false, true] {
            for body in bodies {
                let lock = NSLock()
                var count = 0
                URLProtocolStub.handler = { _ in
                    lock.withLock { count += 1 }
                    return .json(body)
                }
                let result = try await makeClient().clean(
                    text: "SOURCE",
                    baseURL: XCTUnwrap(URL(string: "https://example.com")),
                    model: "model",
                    apiKey: "key",
                    partialPreviewEnabled: partialPreviewEnabled
                )
                XCTAssertEqual(result, "Готово")
                XCTAssertEqual(lock.withLock { count }, 1)
            }
        }
    }

    func testTransportFailuresAreCategorized() async {
        for code in [URLError.cannotFindHost, .networkConnectionLost] {
            URLProtocolStub.handler = { _ in
                throw URLError(code)
            }
            await assertRequestThrows(.transport(requestCode: "A1B2C3D4"), requestID: fixedRequestID)
        }
    }

    func testCancellationDuringTLSRetryPauseNeverRepeatsPost() async {
        let lock = NSLock()
        var requestCount = 0
        URLProtocolStub.handler = { _ in
            lock.withLock { requestCount += 1 }
            throw URLError(.secureConnectionFailed)
        }

        let clock = ManualNetworkClock()
        let sleeps = expectation(description: "Deadline and retry pause installed")
        sleeps.expectedFulfillmentCount = 2
        clock.onSleep = { sleeps.fulfill() }
        let client = makeClient(clock: clock)
        let requestID = fixedRequestID
        let task = Task {
            try await client.clean(
                text: "TEXT",
                baseURL: URL(string: "https://example.com")!,
                model: "model",
                apiKey: "key",
                systemPrompt: "SYSTEM",
                requestID: requestID
            )
        }
        await fulfillment(of: [sleeps], timeout: 2)
        XCTAssertEqual(lock.withLock { requestCount }, 1)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch {
            XCTAssertEqual(error as? APIError, .cancelled)
        }
        clock.advance(by: .milliseconds(500))
        XCTAssertEqual(lock.withLock { requestCount }, 1)
    }

    func testSecureConnectionRetryIsIncludedInSafeDiagnostics() async throws {
        let lock = NSLock()
        var requestCount = 0
        let diagnostics = RecordedNetworkDiagnostics()
        let clock = ManualNetworkClock()
        let sleeps = expectation(description: "Deadline and retry pause installed")
        sleeps.expectedFulfillmentCount = 2
        clock.onSleep = { sleeps.fulfill() }
        let client = OpenAICompatibleClient(
            protocolClasses: [URLProtocolStub.self],
            clock: clock,
            diagnosticSink: { diagnostics.append($0) }
        )
        URLProtocolStub.handler = { _ in
            let attempt = lock.withLock {
                requestCount += 1
                return requestCount
            }
            if attempt == 1 {
                throw URLError(.secureConnectionFailed)
            }
            return .json(#"{"choices":[{"index":0,"finish_reason":"stop","message":{"content":"Готово"}}]}"#)
        }

        let requestID = fixedRequestID
        let task = Task {
            try await client.clean(
                text: "Секретный текст",
                baseURL: URL(string: "https://example.com")!,
                model: "model",
                apiKey: "secret-key",
                systemPrompt: "SYSTEM",
                requestID: requestID
            )
        }
        await fulfillment(of: [sleeps], timeout: 2)
        clock.advance(by: .milliseconds(500))
        let result = try await task.value

        XCTAssertEqual(result, "Готово")
        XCTAssertEqual(lock.withLock { requestCount }, 2)
        XCTAssertTrue(
            diagnostics.messages.contains(
                "Request A1B2C3D4 retrying once after TLS handshake failure; delay=500ms"
            )
        )
        XCTAssertFalse(diagnostics.messages.joined().contains("Секретный текст"))
        XCTAssertFalse(diagnostics.messages.joined().contains("secret-key"))
        assertSingleTerminalOutcome(diagnostics.events, expectedOutcome: .success)
        XCTAssertEqual(
            diagnostics.events.filter { if case .completed = $0 { return true }; return false }.count,
            2
        )
    }

    func testTLSRetryKeepsOriginalRequestDeadline() async {
        let lock = NSLock()
        var requestCount = 0
        let clock = ManualNetworkClock()
        URLProtocolStub.handler = { _ in
            lock.withLock { requestCount += 1 }
            clock.advance(by: .milliseconds(89_750))
            throw URLError(.secureConnectionFailed)
        }

        let client = makeClient(clock: clock)
        do {
            _ = try await client.clean(
                text: "TEXT",
                baseURL: URL(string: "https://example.com")!,
                model: "model",
                apiKey: "key",
                systemPrompt: "SYSTEM",
                requestID: fixedRequestID
            )
            XCTFail("Expected secure connection failure without retry")
        } catch {
            XCTAssertEqual(
                error as? APIError,
                .secureConnectionFailed(requestCode: "A1B2C3D4")
            )
        }
        XCTAssertEqual(lock.withLock { requestCount }, 1)
    }

    func testLoggedDurationsFollowManualNetworkClockForSuccessAndFailure() async throws {
        let successClock = ManualNetworkClock()
        let successLogs = RecordedNetworkDiagnostics()
        let successClient = OpenAICompatibleClient(
            protocolClasses: [URLProtocolStub.self],
            clock: successClock,
            diagnosticSink: { successLogs.append($0) }
        )
        URLProtocolStub.handler = { _ in
            successClock.advance(by: .milliseconds(1_250))
            return .json(#"{"choices":[{"index":0,"finish_reason":"stop","message":{"content":"Готово"}}]}"#)
        }
        let result = try await successClient.clean(
            text: "TEXT",
            baseURL: XCTUnwrap(URL(string: "https://example.com")),
            model: "model",
            apiKey: "key",
            systemPrompt: "SYSTEM",
            requestID: fixedRequestID
        )
        XCTAssertEqual(result, "Готово")
        assertSingleTerminalOutcome(successLogs.events, expectedOutcome: .success, expectedDuration: 1_250)

        let failureClock = ManualNetworkClock()
        let failureLogs = RecordedNetworkDiagnostics()
        let failureClient = OpenAICompatibleClient(
            protocolClasses: [URLProtocolStub.self],
            clock: failureClock,
            diagnosticSink: { failureLogs.append($0) }
        )
        URLProtocolStub.handler = { _ in
            failureClock.advance(by: .seconds(3))
            throw URLError(.timedOut)
        }
        do {
            _ = try await failureClient.clean(
                text: "TEXT",
                baseURL: XCTUnwrap(URL(string: "https://example.com")),
                model: "model",
                apiKey: "key",
                systemPrompt: "SYSTEM",
                requestID: fixedRequestID
            )
            XCTFail("Expected timeout")
        } catch {
            XCTAssertEqual(error as? APIError, .networkTimeout(requestCode: "A1B2C3D4"))
        }
        assertSingleTerminalOutcome(failureLogs.events, expectedOutcome: .networkTimeout, expectedDuration: 3_000)
    }

    func testNetworkDiagnosticsExposeRawFailureWithoutRequestSecretsOrContent() async throws {
        let secret = "sk-secret-value"
        let transcript = "Секретное содержимое расшифровки"
        let diagnostics = RecordedNetworkDiagnostics()
        let client = OpenAICompatibleClient(
            protocolClasses: [URLProtocolStub.self],
            diagnosticSink: { diagnostics.append($0) }
        )
        URLProtocolStub.handler = { _ in
            throw URLError(.timedOut, userInfo: [NSLocalizedDescriptionKey: "sk-secret-value Секретное содержимое расшифровки"])
        }

        do {
            _ = try await client.clean(
                text: transcript,
                baseURL: XCTUnwrap(URL(string: "https://example.com")),
                model: "proxy/model",
                apiKey: secret,
                systemPrompt: "SYSTEM",
                requestID: fixedRequestID
            )
            XCTFail("Expected timeout")
        } catch {
            XCTAssertEqual(
                error as? APIError,
                .networkTimeout(requestCode: "A1B2C3D4")
            )
        }

        let captured = diagnostics.messages
        let combined = captured.joined()
        for message in captured {
            XCTAssertFalse(message.contains(secret))
            XCTAssertFalse(message.contains(transcript))
        }
        XCTAssertTrue(combined.contains("NSURLErrorDomain"))
        XCTAssertTrue(combined.contains("-1001"))
        XCTAssertFalse(combined.contains("host=example.com"))
        XCTAssertFalse(combined.contains("model=proxy/model"))
        XCTAssertFalse(combined.contains("host="))
        XCTAssertFalse(combined.contains("model="))
        assertSingleTerminalOutcome(diagnostics.events, expectedOutcome: .networkTimeout)
        URLProtocolStub.handler = { _ in
            throw NSError(
                domain: "sk-secret-value Секретное содержимое расшифровки",
                code: 7,
                userInfo: [NSLocalizedDescriptionKey: "sk-secret-value Секретное содержимое расшифровки"]
            )
        }
        do {
            _ = try await client.clean(
                text: transcript,
                baseURL: XCTUnwrap(URL(string: "https://example.com")),
                model: "proxy/model",
                apiKey: secret,
                systemPrompt: "SYSTEM",
                requestID: fixedRequestID
            )
            XCTFail("Expected untrusted transport failure")
        } catch {
            XCTAssertEqual(error as? APIError, .transport(requestCode: "A1B2C3D4"))
        }
        for message in diagnostics.messages {
            XCTAssertFalse(message.contains(secret))
            XCTAssertFalse(message.contains(transcript))
        }
        XCTAssertEqual(
            diagnostics.events.filter { if case .finished = $0 { return true }; return false }.count,
            2
        )
        XCTAssertEqual(
            diagnostics.events.filter { if case .finished(_, .transport, _) = $0 { return true }; return false }.count,
            1
        )
    }

    func testTerminalOutcomeIsEmittedExactlyOnceForEveryStartedRequest() async throws {
        enum Scenario: String, CaseIterable {
            case success
            case jsonDecodeError
            case emptyChoices
            case http401
            case timeout
        }

        let modelMarker = "sk-" + "model-marker-7b1f"
        let hostMarker = "host-marker-4d2a"
        let keyMarker = "sk-key-marker-9e3c"
        let transcriptMarker = "transcript-marker-8a6d"
        let responseMarker = "response-marker-2f5c"
        let systemErrorMarker = "system-error-marker-6c9e"
        let baseURL = try XCTUnwrap(URL(string: "https://\(hostMarker).example/v1"))

        for scenario in Scenario.allCases {
            let diagnostics = RecordedNetworkDiagnostics()
            let client = OpenAICompatibleClient(
                protocolClasses: [URLProtocolStub.self],
                diagnosticSink: { diagnostics.append($0) }
            )
            let expectedOutcome: NetworkDiagnosticOutcome
            let expectedError: APIError?
            switch scenario {
            case .success:
                URLProtocolStub.handler = { _ in
                    .json(#"{"choices":[{"index":0,"finish_reason":"stop","message":{"content":"\#(responseMarker)"}}]}"#)
                }
                expectedOutcome = .success
                expectedError = nil
            case .jsonDecodeError:
                URLProtocolStub.handler = { _ in
                    .init(body: Data("\(responseMarker) not-json".utf8))
                }
                expectedOutcome = .invalidResponse
                expectedError = .invalidResponse
            case .emptyChoices:
                URLProtocolStub.handler = { _ in
                    .json(#"{"choices":[],"note":"\#(responseMarker)"}"#)
                }
                expectedOutcome = .emptyResponse
                expectedError = .emptyResponse
            case .http401:
                URLProtocolStub.handler = { _ in
                    .init(statusCode: 401, body: Data(responseMarker.utf8))
                }
                expectedOutcome = .unauthorized
                expectedError = .unauthorized
            case .timeout:
                URLProtocolStub.handler = { _ in
                    throw URLError(
                        .timedOut,
                        userInfo: [NSLocalizedDescriptionKey: systemErrorMarker]
                    )
                }
                expectedOutcome = .networkTimeout
                expectedError = .networkTimeout(requestCode: "A1B2C3D4")
            }

            var thrownError: (any Error)?
            do {
                let result = try await client.clean(
                    text: transcriptMarker,
                    baseURL: baseURL,
                    model: modelMarker,
                    apiKey: keyMarker,
                    systemPrompt: "SYSTEM",
                    requestID: fixedRequestID
                )
                XCTAssertNil(expectedError, scenario.rawValue)
                XCTAssertEqual(result, responseMarker, scenario.rawValue)
            } catch {
                thrownError = error
                XCTAssertEqual(error as? APIError, expectedError, scenario.rawValue)
            }

            assertSingleTerminalOutcome(
                diagnostics.events,
                expectedOutcome: expectedOutcome
            )
            var markerSurfaces = diagnostics.messages
                + diagnostics.events.map { String(describing: $0) }
            if let thrownError {
                markerSurfaces.append(String(describing: thrownError))
                markerSurfaces.append(thrownError.localizedDescription)
            }
            for marker in [
                modelMarker,
                hostMarker,
                keyMarker,
                transcriptMarker,
                responseMarker,
                systemErrorMarker
            ] {
                for surface in markerSurfaces {
                    XCTAssertFalse(
                        surface.contains(marker),
                        "\(scenario.rawValue) leaked \(marker) in \(surface)"
                    )
                }
            }
            let startedMessages = diagnostics.messages.filter { $0.contains(" started;") }
            XCTAssertEqual(startedMessages.count, 1, scenario.rawValue)
            if let started = startedMessages.first {
                XCTAssertTrue(
                    started.hasPrefix("Request A1B2C3D4 started; timeout=90s; requestBody=")
                )
                XCTAssertFalse(started.contains("host="))
                XCTAssertFalse(started.contains("model="))
            }
        }
    }

    func testCancellationEmitsExactlyOneTerminalOutcome() async throws {
        let started = expectation(description: "Request started")
        let lock = NSLock()
        var requestCount = 0
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        URLProtocolStub.handler = { _ in
            let isFirst = lock.withLock {
                requestCount += 1
                return requestCount == 1
            }
            if isFirst {
                started.fulfill()
            }
            _ = release.wait(timeout: .now() + 2)
            return .json(#"{"choices":[{"index":0,"finish_reason":"stop","message":{"content":"Поздно"}}]}"#)
        }
        let diagnostics = RecordedNetworkDiagnostics()
        let client = OpenAICompatibleClient(
            protocolClasses: [URLProtocolStub.self],
            diagnosticSink: { diagnostics.append($0) }
        )
        let baseURL = try XCTUnwrap(URL(string: "https://example.com"))
        let requestID = fixedRequestID
        let task = Task {
            try await client.clean(
                text: "TEXT",
                baseURL: baseURL,
                model: "model",
                apiKey: "key",
                systemPrompt: "SYSTEM",
                requestID: requestID
            )
        }
        let startedResult = await XCTWaiter().fulfillment(of: [started], timeout: 2)
        XCTAssertEqual(startedResult, .completed, "Timed out waiting for request to start")
        task.cancel()

        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch {
            XCTAssertEqual(error as? APIError, .cancelled)
        }
        XCTAssertEqual(lock.withLock { requestCount }, 1)
        assertSingleTerminalOutcome(diagnostics.events, expectedOutcome: .cancelled)
    }

    func testRejectsOversizedBodiesWithCorrectMissingAndFalseContentLength() async {
        let oversized = Data(repeating: 0x61, count: OpenAICompatibleClient.maximumResponseBytes + 1)
        let headers: [[String: String]] = [
            ["Content-Length": "\(oversized.count)"],
            [:],
            ["Content-Length": "1"]
        ]

        for responseHeaders in headers {
            URLProtocolStub.handler = { _ in
                .init(headers: responseHeaders, body: oversized, chunkSize: 16_384)
            }
            await assertRequestThrows(.responseTooLarge)
        }
    }

    func testRejectsCrossHostAndHTTPSDowngradeRedirectsWithoutSecondRequest() async {
        let lock = NSLock()
        var requestedURLs: [URL] = []
        let redirectTargets = [
            "https://attacker.example/v1/chat/completions",
            "http://example.com/v1/chat/completions"
        ]

        for target in redirectTargets {
            lock.withLock {
                requestedURLs = []
            }
            URLProtocolStub.handler = { request in
                lock.withLock {
                    requestedURLs.append(request.url!)
                }
                return .init(
                    statusCode: 307,
                    headers: ["Location": target],
                    body: Data()
                )
            }

            await assertRequestThrows(.unsafeRedirect)
            XCTAssertEqual(lock.withLock { requestedURLs.count }, 1)
        }
    }

    func testRedirectChainRejectsUnsafeSecondHopInJSONAndStreamingModes() async throws {
        let initialURL = try XCTUnwrap(
            URL(string: "https://example.com/v1/chat/completions")
        )
        let allowedURL = try XCTUnwrap(
            URL(string: "https://example.com/redirected/v1/chat/completions")
        )
        enum Attack {
            case target(String)
            case method(String)
            case invalidLocation(String)
        }
        let attacks: [(String, Attack)] = [
            ("https downgrade", .target("http://example.com/redirected/v1/chat/completions")),
            ("different host", .target("https://attacker.example/redirected/v1/chat/completions")),
            ("different port", .target("https://example.com:8443/redirected/v1/chat/completions")),
            ("method downgrade", .method("https://example.com/redirected/v1/chat/completions")),
            ("invalid target", .invalidLocation("https://[invalid"))
        ]

        for streaming in [false, true] {
            for (name, attack) in attacks {
                let lock = NSLock()
                var requestedURLs: [URL] = []
                let previews = LockedMessages()
                URLProtocolStub.handler = { request in
                    let url = try XCTUnwrap(request.url)
                    lock.withLock {
                        requestedURLs.append(url)
                    }
                    if url == initialURL {
                        var redirected = URLRequest(url: allowedURL)
                        redirected.httpMethod = "POST"
                        return .init(
                            statusCode: 307,
                            headers: ["Location": allowedURL.absoluteString],
                            body: Data(),
                            redirectRequest: redirected
                        )
                    }
                    XCTAssertEqual(url, allowedURL, "\(name), streaming: \(streaming)")
                    switch attack {
                    case let .target(target):
                        var redirected = URLRequest(url: URL(string: target)!)
                        redirected.httpMethod = "POST"
                        return .init(
                            statusCode: 307,
                            headers: ["Location": target],
                            body: Data(),
                            redirectRequest: redirected
                        )
                    case let .method(target):
                        return .init(
                            statusCode: 307,
                            headers: ["Location": target],
                            body: Data(),
                            redirectRequest: URLRequest(url: URL(string: target)!)
                        )
                    case let .invalidLocation(target):
                        return .init(
                            statusCode: 307,
                            headers: ["Location": target],
                            body: Data()
                        )
                    }
                }

                do {
                    _ = try await makeClient().clean(
                        text: "TEXT",
                        baseURL: URL(string: "https://example.com")!,
                        model: "model",
                        apiKey: "key",
                        systemPrompt: "SYSTEM",
                        partialPreviewEnabled: streaming,
                        onPreview: { previews.append($0) }
                    )
                    XCTFail("\(name) redirect accepted (streaming: \(streaming))")
                } catch {
                    XCTAssertEqual(
                        error as? APIError,
                        .unsafeRedirect,
                        "\(name), streaming: \(streaming)"
                    )
                }

                let captured = lock.withLock { requestedURLs }
                XCTAssertEqual(
                    captured.count,
                    2,
                    "\(name), streaming: \(streaming)"
                )
                XCTAssertTrue(
                    captured.allSatisfy { $0.host == "example.com" },
                    "\(name), streaming: \(streaming)"
                )
                XCTAssertTrue(
                    previews.values.isEmpty,
                    "\(name), streaming: \(streaming)"
                )
            }
        }
    }

    func testSameOrigin307And308RedirectsPreservePOSTBodyAuthorizationAndRequestID() async throws {
        let initialURL = try XCTUnwrap(
            URL(string: "https://example.com/v1/chat/completions")
        )
        let redirectedURL = try XCTUnwrap(
            URL(string: "https://example.com/redirected/v1/chat/completions")
        )
        let requestID = fixedRequestID

        for statusCode in [307, 308] {
            for streaming in [false, true] {
                let lock = NSLock()
                var captured: [(
                    url: URL,
                    method: String?,
                    authorization: String?,
                    requestID: String?,
                    body: Data?
                )] = []
                URLProtocolStub.handler = { request in
                    let url = try XCTUnwrap(request.url)
                    let body = try? requestBody(request)
                    lock.withLock {
                        captured.append((
                            url,
                            request.httpMethod,
                            request.value(forHTTPHeaderField: "Authorization"),
                            request.value(forHTTPHeaderField: "X-Request-ID"),
                            body
                        ))
                    }
                    if url == initialURL {
                        var stripped = URLRequest(url: redirectedURL)
                        stripped.httpMethod = "POST"
                        return .init(
                            statusCode: statusCode,
                            headers: ["Location": redirectedURL.absoluteString],
                            body: Data(),
                            redirectRequest: stripped
                        )
                    }
                    XCTAssertEqual(url, redirectedURL)
                    if streaming {
                        let body = #"data: {"choices":[{"index":0,"delta":{"content":"Готово"},"finish_reason":"stop"}]}"#
                            + "\n\ndata: [DONE]\n\n"
                        return .init(
                            headers: ["Content-Type": "text/event-stream"],
                            body: Data(body.utf8)
                        )
                    }
                    return .json(#"{"choices":[{"index":0,"finish_reason":"stop","message":{"content":"Готово"}}]}"#)
                }

                let result = try await makeClient().clean(
                    text: "TEXT",
                    baseURL: URL(string: "https://example.com")!,
                    model: "model",
                    apiKey: "key",
                    systemPrompt: "SYSTEM",
                    requestID: requestID,
                    partialPreviewEnabled: streaming,
                    onPreview: { _ in }
                )
                XCTAssertEqual(result, "Готово")

                let requests = lock.withLock { captured }
                XCTAssertEqual(requests.count, 2)
                let followed = try XCTUnwrap(requests.last)
                XCTAssertEqual(followed.url, redirectedURL)
                XCTAssertEqual(followed.method, "POST")
                XCTAssertEqual(followed.authorization, "Bearer key")
                XCTAssertEqual(followed.requestID, requestID.uuidString)
                let body = try XCTUnwrap(followed.body)
                let json = try XCTUnwrap(
                    JSONSerialization.jsonObject(with: body) as? [String: Any]
                )
                XCTAssertEqual(json["model"] as? String, "model")
                XCTAssertEqual(json["stream"] as? Bool, streaming)
                let messages = try XCTUnwrap(
                    json["messages"] as? [[String: Any]]
                )
                XCTAssertEqual(messages.count, 2)
                XCTAssertEqual(messages[0]["content"] as? String, "SYSTEM")
                XCTAssertEqual(messages[1]["content"] as? String, "TEXT")
            }
        }
    }

    func testSessionConfigurationIsEphemeralAndDoesNotWaitOrCache() {
        let configuration = OpenAICompatibleClient.makeConfiguration(
            protocolClasses: [URLProtocolStub.self]
        )

        XCTAssertNil(configuration.urlCache)
        XCTAssertNil(configuration.httpCookieStorage)
        XCTAssertNil(configuration.urlCredentialStorage)
        XCTAssertFalse(configuration.httpShouldSetCookies)
        XCTAssertEqual(configuration.requestCachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertEqual(configuration.timeoutIntervalForRequest, 90)
        XCTAssertEqual(configuration.timeoutIntervalForResource, 90)
        XCTAssertFalse(configuration.waitsForConnectivity)
        XCTAssertTrue(configuration.protocolClasses?.first === URLProtocolStub.self)

        let customTimeout = OpenAICompatibleClient.makeConfiguration(
            timeoutInterval: 30,
            protocolClasses: [URLProtocolStub.self]
        )
        XCTAssertEqual(customTimeout.timeoutIntervalForRequest, 30)
        XCTAssertEqual(customTimeout.timeoutIntervalForResource, 30)
    }

    func testStreamedAttemptPublishesRawTextAndNormalizesOnlyConfirmedFinal() async throws {
        let previews = LockedMessages()
        let calls = NSLock()
        var count = 0
        let body = #"data: {"choices":[{"index":0,"delta":{"content":"  \"Привет 👋\n"}}]}"# + "\n\n"
            + #"data: {"choices":[{"index":0,"delta":{"content":"мир\"  "},"finish_reason":"stop"}]}"# + "\n\ndata: [DONE]\n\n"
        URLProtocolStub.handler = { request in
            calls.withLock { count += 1 }
            let json = try JSONSerialization.jsonObject(with: requestBody(request)) as! [String: Any]
            XCTAssertEqual(json["stream"] as? Bool, true)
            return .init(headers: ["Content-Type": "text/event-stream; charset=utf-8"], body: Data(body.utf8), chunkSize: 1)
        }
        let result = try await makeClient().clean(text: "SOURCE", baseURL: URL(string: "https://example.com")!, model: "model", apiKey: "key", partialPreviewEnabled: true, onPreview: { previews.append($0) })
        XCTAssertEqual(result, "Привет 👋\nмир")
        XCTAssertEqual(previews.values.last, "  \"Привет 👋\nмир\"  ")
        XCTAssertEqual(calls.withLock { count }, 1)
    }

    func testStreamingModeAcceptsSameAttemptJSONWithoutPreviewOrSecondPOST() async throws {
        let previews = LockedMessages()
        let lock = NSLock()
        var count = 0
        URLProtocolStub.handler = { _ in
            lock.withLock { count += 1 }
            return .json(#"{"choices":[{"index":0,"finish_reason":"stop","message":{"content":"  \"Готово\"  "}}]}"#)
        }
        let result = try await makeClient().clean(text: "SOURCE", baseURL: URL(string: "https://example.com")!, model: "model", apiKey: "key", partialPreviewEnabled: true, onPreview: { previews.append($0) })
        XCTAssertEqual(result, "Готово")
        XCTAssertTrue(previews.values.isEmpty)
        XCTAssertEqual(lock.withLock { count }, 1)
    }

    func testStreamingModeRejectsUnknownTypeAndIncompleteBodyWithoutResend() async {
        for (type, body) in [("text/plain", "anything"), ("application/json", "broken"), ("text/event-stream", #"data: {"choices":[{"index":0,"delta":{"content":"partial"}}]}"# + "\n\n")] {
            let lock = NSLock()
            var count = 0
            URLProtocolStub.handler = { _ in
                lock.withLock { count += 1 }
                return .init(headers: ["Content-Type": type], body: Data(body.utf8))
            }
            do {
                _ = try await makeClient().clean(text: "SOURCE", baseURL: URL(string: "https://example.com")!, model: "model", apiKey: "key", partialPreviewEnabled: true)
                XCTFail("Invalid stream accepted")
            } catch { XCTAssertEqual(error as? APIError, .invalidStreamingResponse) }
            XCTAssertEqual(lock.withLock { count }, 1)
        }
    }

    func testStreamingRawBodyLimitIncludesIgnoredSSEOverhead() async throws {
        let stop = #"data: {"choices":[{"index":0,"delta":{"content":"done"},"finish_reason":"stop"}]}"# + "\n\ndata: [DONE]\n\n"
        let paddingBytes = 4 * 1_024 * 1_024 - stop.utf8.count
        let longCommentLine = String(repeating: ":", count: 1_023) + "\n\n"
        let remainder = paddingBytes % longCommentLine.utf8.count
        var padding = String(repeating: longCommentLine, count: paddingBytes / longCommentLine.utf8.count)
        if remainder >= 2 {
            padding += String(repeating: ":", count: remainder - 2) + "\n\n"
        } else if remainder == 1 {
            padding += "\n"
        }
        let exact = Data((padding + stop).utf8)
        XCTAssertEqual(exact.count, 4 * 1_024 * 1_024)
        for (body, accepted) in [(exact, true), (exact + Data([10]), false)] {
            URLProtocolStub.handler = { _ in .init(headers: ["Content-Type": "text/event-stream"], body: body, chunkSize: 65536) }
            do {
                let result = try await makeClient().clean(text: "SOURCE", baseURL: URL(string: "https://example.com")!, model: "model", apiKey: "key", partialPreviewEnabled: true)
                XCTAssertTrue(accepted)
                XCTAssertEqual(result, "done")
            } catch { XCTAssertFalse(accepted); XCTAssertEqual(error as? APIError, .responseTooLarge) }
        }
    }


    func testConfirmedMarkersStillRequireSuccessfulTransportAndTLSAfterBytesNeverRetries() async {
        for code in [URLError.Code.secureConnectionFailed, .networkConnectionLost] {
            let previews = LockedMessages()
            let fragmentReceived = DispatchSemaphore(value: 0)
            let lock = NSLock()
            var count = 0
            let body = #"data: {"choices":[{"index":0,"delta":{"content":"partial"},"finish_reason":"stop"}]}"# + "\n\ndata: [DONE]\n\n"
            URLProtocolStub.handler = { _ in
                lock.withLock { count += 1 }
                return .init(headers: ["Content-Type": "text/event-stream"], body: Data(body.utf8), errorAfterBody: URLError(code), failAfterPreview: fragmentReceived)
            }
            do {
                _ = try await makeClient().clean(text: "SOURCE", baseURL: URL(string: "https://example.com")!, model: "model", apiKey: "key", partialPreviewEnabled: true, onPreview: { previews.append($0); fragmentReceived.signal() })
                XCTFail("Transport failure must reject final markers")
            } catch {
                if case .transport = error as? APIError {} else { XCTFail("Unexpected error: \(error)") }
            }
            XCTAssertEqual(previews.values, ["partial"])
            XCTAssertEqual(lock.withLock { count }, 1)
        }
    }

    func testPreviewCallbackCanCancelItsOwnRequestWithoutDeadlock() async {
        let cancellation = LockedCancellationTask()
        let (startStream, startContinuation) = AsyncStream<Void>.makeStream()
        let finishGate = DispatchSemaphore(value: 0)
        defer { finishGate.signal() }
        let preview = expectation(description: "Raw preview invokes cancellation")
        let body = #"data: {"choices":[{"index":0,"delta":{"content":"partial"}}]}"# + "\n\n"
        URLProtocolStub.handler = { _ in
            .init(
                headers: ["Content-Type": "text/event-stream"],
                body: Data(body.utf8),
                finishAfterPreview: finishGate
            )
        }
        let client = makeClient()
        let request = Task {
            for await _ in startStream {}
            return try await client.clean(
                text: "SOURCE",
                baseURL: URL(string: "https://example.com")!,
                model: "model",
                apiKey: "key",
                partialPreviewEnabled: true,
                onPreview: { _ in
                    cancellation.cancel()
                    preview.fulfill()
                    finishGate.signal()
                }
            )
        }
        cancellation.store(request)
        startContinuation.finish()
        await fulfillment(of: [preview], timeout: 2)
        XCTAssertTrue(
            cancellation.didCancelSynchronously,
            "request.cancel() must execute synchronously inside onPreview"
        )
        XCTAssertTrue(request.isCancelled)
        do { _ = try await request.value; XCTFail("Cancelled request accepted") }
        catch { XCTAssertEqual(error as? APIError, .cancelled) }
    }

    func testNetworkMetricsFormatterFormatsCompleteSummary() {
        let base = Date(timeIntervalSinceReferenceDate: 0)
        let snapshot = NetworkMetricsFormatter.Snapshot(
            taskStartDate: base,
            taskEndDate: base.addingTimeInterval(2.5),
            redirectCount: 2,
            transactionCount: 3,
            lastTransaction: .init(
                domainLookupStartDate: base.addingTimeInterval(0.125),
                domainLookupEndDate: base.addingTimeInterval(0.25),
                connectStartDate: base.addingTimeInterval(0.25),
                connectEndDate: base.addingTimeInterval(0.75),
                secureConnectionStartDate: base.addingTimeInterval(0.375),
                secureConnectionEndDate: base.addingTimeInterval(0.625),
                requestStartDate: base.addingTimeInterval(0.75),
                requestEndDate: base.addingTimeInterval(0.875),
                responseStartDate: base.addingTimeInterval(1.5),
                responseEndDate: base.addingTimeInterval(2.25),
                networkProtocolName: "h2",
                isProxyConnection: true,
                isReusedConnection: false
            )
        )

        XCTAssertEqual(
            NetworkMetricsFormatter.summary(from: snapshot),
            "total=2500ms; dns=125ms; connect=500ms; tls=250ms; request=125ms; "
                + "serverWait=625ms; response=750ms; protocol=h2; proxy=true; "
                + "reused=false; redirects=2; transactions=3"
        )
    }

    func testNetworkMetricsFormatterHandlesMissingDatesAndReusedConnection() {
        let base = Date(timeIntervalSinceReferenceDate: 0)
        let snapshot = NetworkMetricsFormatter.Snapshot(
            taskStartDate: base,
            taskEndDate: base.addingTimeInterval(1.0),
            redirectCount: 0,
            transactionCount: 1,
            lastTransaction: .init(
                domainLookupStartDate: base,
                domainLookupEndDate: nil,
                connectStartDate: nil,
                connectEndDate: base.addingTimeInterval(0.25),
                secureConnectionStartDate: nil,
                secureConnectionEndDate: nil,
                requestStartDate: base.addingTimeInterval(0.25),
                requestEndDate: nil,
                responseStartDate: base.addingTimeInterval(0.5),
                responseEndDate: base.addingTimeInterval(0.75),
                networkProtocolName: nil,
                isProxyConnection: false,
                isReusedConnection: true
            )
        )

        XCTAssertEqual(
            NetworkMetricsFormatter.summary(from: snapshot),
            "total=1000ms; dns=-; connect=-; tls=-; request=-; serverWait=-; "
                + "response=250ms; protocol=-; proxy=false; reused=true; "
                + "redirects=0; transactions=1"
        )
    }

    func testNetworkMetricsFormatterClampsNegativeDurationsToZero() {
        let base = Date(timeIntervalSinceReferenceDate: 10)
        let snapshot = NetworkMetricsFormatter.Snapshot(
            taskStartDate: base.addingTimeInterval(1.0),
            taskEndDate: base,
            redirectCount: 1,
            transactionCount: 2,
            lastTransaction: .init(
                domainLookupStartDate: base.addingTimeInterval(0.5),
                domainLookupEndDate: base,
                connectStartDate: base.addingTimeInterval(0.5),
                connectEndDate: base,
                secureConnectionStartDate: base.addingTimeInterval(0.5),
                secureConnectionEndDate: base,
                requestStartDate: base.addingTimeInterval(0.5),
                requestEndDate: base.addingTimeInterval(0.25),
                responseStartDate: base,
                responseEndDate: base.addingTimeInterval(-0.5),
                networkProtocolName: "http/1.1",
                isProxyConnection: false,
                isReusedConnection: false
            )
        )

        XCTAssertEqual(
            NetworkMetricsFormatter.summary(from: snapshot),
            "total=0ms; dns=0ms; connect=0ms; tls=0ms; request=0ms; "
                + "serverWait=0ms; response=0ms; protocol=http/1.1; proxy=false; "
                + "reused=false; redirects=1; transactions=2"
        )
    }

    func testNetworkMetricsFormatterHandlesEmptyTransactionMetrics() {
        let base = Date(timeIntervalSinceReferenceDate: 0)
        let snapshot = NetworkMetricsFormatter.Snapshot(
            taskStartDate: base,
            taskEndDate: base.addingTimeInterval(0.25),
            redirectCount: 1,
            transactionCount: 0,
            lastTransaction: nil
        )

        XCTAssertEqual(
            NetworkMetricsFormatter.summary(from: snapshot),
            "total=250ms; dns=-; connect=-; tls=-; request=-; serverWait=-; "
                + "response=-; protocol=-; proxy=false; reused=false; "
                + "redirects=1; transactions=0"
        )
    }

    func testDiagnosticSingleLineReplacesControlCharactersAndTrimsEdges() {
        let raw = "\r\n  line1\r\nline2\t\u{0000}\u{0007}\u{001B}\u{007F}end  \n"
        XCTAssertEqual(
            NetworkDiagnosticEvent.singleLine(raw),
            "line1  line2     end"
        )

        let event = NetworkDiagnosticEvent.completed(
            requestCode: "A1B2C3D4",
            failure: .init(
                domain: "NS\r\nDomain",
                code: -1,
                description: "first\nsecond\tthird"
            ),
            bytesSent: 10,
            bytesReceived: 20
        )
        XCTAssertFalse(event.message.contains("\n"))
        XCTAssertFalse(event.message.contains("\r"))
        XCTAssertFalse(event.message.contains("\t"))
        XCTAssertEqual(
            event.message,
            "Request A1B2C3D4 transport failed; errorDomain=NS  Domain; "
                + "errorCode=-1; error=first second third; sent=10B; received=20B"
        )
    }

    func testDiagnosticSingleLinePreservesUnicodeWithinCap() {
        let text = "Привет, café 日本語 🚀👍🏽"
        XCTAssertEqual(NetworkDiagnosticEvent.singleLine(text), text)
    }

    func testDiagnosticSingleLineTruncatesAt240UnicodeScalars() {
        let ascii = String(repeating: "a", count: 300)
        let sanitizedASCII = NetworkDiagnosticEvent.singleLine(ascii)
        XCTAssertEqual(sanitizedASCII.unicodeScalars.count, 240)
        XCTAssertEqual(sanitizedASCII, String(repeating: "a", count: 240))

        let cyrillic = String(repeating: "ж", count: 300)
        let sanitizedCyrillic = NetworkDiagnosticEvent.singleLine(cyrillic)
        XCTAssertEqual(sanitizedCyrillic.unicodeScalars.count, 240)
        XCTAssertEqual(sanitizedCyrillic, String(repeating: "ж", count: 240))

        let skinToneEmoji = "👍🏽"
        XCTAssertEqual(skinToneEmoji.unicodeScalars.count, 2)
        let prefixedEmoji = "a" + String(repeating: skinToneEmoji, count: 150)
        let sanitizedSkinTone = NetworkDiagnosticEvent.singleLine(prefixedEmoji)
        XCTAssertEqual(sanitizedSkinTone.unicodeScalars.count, 240)
        XCTAssertEqual(
            sanitizedSkinTone,
            String(prefixedEmoji.unicodeScalars.prefix(240))
        )
        XCTAssertEqual(String(decoding: sanitizedSkinTone.utf8, as: UTF8.self), sanitizedSkinTone)

        let familyEmoji = "👨‍👩‍👧‍👦"
        XCTAssertEqual(familyEmoji.unicodeScalars.count, 7)
        let manyFamilyEmoji = String(repeating: familyEmoji, count: 50)
        let expectedFamily = manyFamilyEmoji.unicodeScalars.prefix(240)
            .reduce(into: "") { result, scalar in
                result.unicodeScalars.append(scalar == "\u{200D}" ? " " : scalar)
            }
            .trimmingCharacters(in: .whitespaces)
        let sanitizedFamily = NetworkDiagnosticEvent.singleLine(manyFamilyEmoji)
        XCTAssertEqual(sanitizedFamily.unicodeScalars.count, 239)
        XCTAssertEqual(sanitizedFamily, expectedFamily)
        XCTAssertEqual(String(decoding: sanitizedFamily.utf8, as: UTF8.self), sanitizedFamily)

        let trailingControl = String(repeating: "x", count: 239) + "\n" + "tail"
        let sanitizedTrailingControl = NetworkDiagnosticEvent.singleLine(trailingControl)
        XCTAssertEqual(sanitizedTrailingControl.unicodeScalars.count, 239)
        XCTAssertEqual(sanitizedTrailingControl, String(repeating: "x", count: 239))
    }

    private func assertSingleTerminalOutcome(
        _ events: [NetworkDiagnosticEvent],
        expectedOutcome: NetworkDiagnosticOutcome,
        expectedDuration: Int? = nil,
        expectedRequestCode: String = "A1B2C3D4",
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let startedCount = events.filter {
            if case .started = $0 { return true }
            return false
        }.count
        XCTAssertEqual(startedCount, 1, file: file, line: line)
        let finished = events.compactMap { event -> (String, NetworkDiagnosticOutcome, Int, String)? in
            guard case let .finished(requestCode, outcome, durationMilliseconds) = event else {
                return nil
            }
            return (requestCode, outcome, durationMilliseconds, event.message)
        }
        XCTAssertEqual(finished.count, 1, file: file, line: line)
        guard let terminal = finished.first else { return }
        XCTAssertEqual(terminal.0, expectedRequestCode, file: file, line: line)
        XCTAssertEqual(terminal.1, expectedOutcome, file: file, line: line)
        XCTAssertGreaterThanOrEqual(terminal.2, 0, file: file, line: line)
        if let expectedDuration {
            XCTAssertEqual(terminal.2, expectedDuration, file: file, line: line)
        }
        let prefix = "Request \(expectedRequestCode) finished; outcome=\(expectedOutcome.label); duration="
        XCTAssertTrue(terminal.3.hasPrefix(prefix), terminal.3, file: file, line: line)
        XCTAssertTrue(terminal.3.hasSuffix("ms"), terminal.3, file: file, line: line)
        let duration = terminal.3.dropFirst(prefix.count).dropLast(2)
        XCTAssertNotNil(Int(duration), terminal.3, file: file, line: line)
    }

    private func makeClient(
        clock: any NetworkClock = ContinuousNetworkClock()
    ) -> OpenAICompatibleClient {
        OpenAICompatibleClient(protocolClasses: [URLProtocolStub.self], clock: clock)
    }

    private func performRequest(partialPreviewEnabled: Bool = false) async throws -> String {
        try await makeClient().clean(
            text: "TEXT",
            baseURL: XCTUnwrap(URL(string: "https://example.com")),
            model: "model",
            apiKey: "key",
            systemPrompt: "SYSTEM",
            requestID: fixedRequestID,
            partialPreviewEnabled: partialPreviewEnabled
        )
    }

    private func responseStub(content: String, streamed: Bool) throws -> URLProtocolStub.Stub {
        if streamed {
            let contentEvent = try JSONSerialization.data(withJSONObject: [
                "choices": [
                    ["index": 0, "delta": ["content": content]]
                ]
            ])
            let stopEvent = try JSONSerialization.data(withJSONObject: [
                "choices": [
                    ["index": 0, "delta": [String: String](), "finish_reason": "stop"]
                ]
            ])
            let body = "data: \(String(decoding: contentEvent, as: UTF8.self))\n\n"
                + "data: \(String(decoding: stopEvent, as: UTF8.self))\n\n"
                + "data: [DONE]\n\n"
            return .init(
                headers: ["Content-Type": "text/event-stream"],
                body: Data(body.utf8)
            )
        }
        let data = try JSONSerialization.data(
            withJSONObject: [
                "choices": [
                    [
                        "index": 0,
                        "finish_reason": "stop",
                        "message": ["content": content]
                    ]
                ]
            ]
        )
        return .init(body: data)
    }

    private func assertRequestThrows(
        _ expected: APIError,
        requestID: UUID? = nil,
        partialPreviewEnabled: Bool = false,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            _ = try await makeClient().clean(
                text: "TEXT",
                baseURL: XCTUnwrap(URL(string: "https://example.com")),
                model: "model",
                apiKey: "key",
                systemPrompt: "SYSTEM",
                requestID: requestID ?? fixedRequestID,
                partialPreviewEnabled: partialPreviewEnabled
            )
            XCTFail("Expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? APIError, expected, file: file, line: line)
        }
    }

    private var fixedRequestID: UUID {
        UUID(uuidString: "A1B2C3D4-1111-2222-3333-444455556666")!
    }
}

@MainActor
final class EditorAPIClientTests: XCTestCase {
    private let baseURL = URL(string: "https://example.com")!

    override func setUp() {
        super.setUp()
        URLProtocolStub.reset()
    }

    override func tearDown() {
        URLProtocolStub.reset()
        super.tearDown()
    }

    func testJSONThenSSECleanupsKeepRequestsIsolatedAndHistoryComplete() async throws {
        try await assertConsecutiveCleanups(modes: [false, true])
    }

    func testSSEThenJSONCleanupsKeepRequestsIsolatedAndHistoryComplete() async throws {
        try await assertConsecutiveCleanups(modes: [true, false])
    }

    private func assertConsecutiveCleanups(modes: [Bool]) async throws {
        let sources = ["FIRST INPUT", "SECOND INPUT"]
        let results = ["FIRST RESULT", "SECOND RESULT"]
        let recorder = IsolationRequestRecorder()
        URLProtocolStub.handler = isolationStubHandler(
            results: results,
            recorder: recorder
        )

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("RusifikatorTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let historyURL = directory.appendingPathComponent("history.json")
        let history = HistoryStore(fileURL: historyURL)
        await history.waitForInitialLoad()

        let model = EditorViewModel(
            apiClient: OpenAIEditorAPIClient(
                client: OpenAICompatibleClient(protocolClasses: [URLProtocolStub.self])
            ),
            credentials: FixedKeyCredentialStore(key: "test-key"),
            clipboard: AlwaysSuccessClipboard(),
            history: history
        )

        for index in 0..<2 {
            model.source = sources[index]
            model.submit(
                baseURL: baseURL,
                model: "model",
                partialPreviewEnabled: modes[index]
            )
            await waitForSuccess(model)
            XCTAssertEqual(model.result, results[index])
        }

        await history.flushPendingPersistence()
        XCTAssertEqual(history.entries.count, 2)
        XCTAssertEqual(history.entries.map(\.source), sources.reversed())
        XCTAssertEqual(history.entries.map(\.result), results.reversed())

        let persisted = try JSONDecoder().decode(
            [HistoryEntry].self,
            from: Data(contentsOf: historyURL)
        )
        XCTAssertEqual(persisted.map(\.source), sources.reversed())
        XCTAssertEqual(persisted.map(\.result), results.reversed())

        let expectedPromptURL = try XCTUnwrap(
            Bundle.module.url(
                forResource: "ExpectedSystemPrompt",
                withExtension: "txt",
                subdirectory: "Fixtures"
            )
        )
        let expectedPrompt = try Data(contentsOf: expectedPromptURL)
        let capturedBodies = recorder.bodies
        XCTAssertEqual(capturedBodies.count, 2)

        for (index, body) in capturedBodies.enumerated() {
            let json = try XCTUnwrap(
                JSONSerialization.jsonObject(with: body) as? [String: Any]
            )
            XCTAssertEqual(Set(json.keys), ["model", "messages", "stream"])
            XCTAssertEqual(json["model"] as? String, "model")
            XCTAssertEqual(json["stream"] as? Bool, modes[index])

            let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
            XCTAssertEqual(messages.count, 2)
            XCTAssertEqual(messages.map { $0["role"] as? String }, ["system", "user"])
            for message in messages {
                XCTAssertEqual(Set(message.keys), ["role", "content"])
            }

            let systemContent = try XCTUnwrap(messages[0]["content"] as? String)
            XCTAssertEqual(Data(systemContent.utf8), expectedPrompt)
            XCTAssertEqual(messages[1]["content"] as? String, sources[index])

            let bodyText = try XCTUnwrap(String(data: body, encoding: .utf8))
            let otherIndex = index == 0 ? 1 : 0
            XCTAssertFalse(bodyText.contains(sources[otherIndex]))
            XCTAssertFalse(bodyText.contains(results[otherIndex]))
        }
    }

    private func waitForSuccess(
        _ model: EditorViewModel,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while model.state != .success && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(1))
        }
        XCTAssertEqual(
            model.state,
            .success,
            model.errorMessage ?? "Unexpected state \(model.state)",
            file: file,
            line: line
        )
    }
}

private final class IsolationRequestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Data] = []

    var bodies: [Data] {
        lock.withLock { storage }
    }

    func append(_ body: Data) -> Int {
        lock.withLock {
            storage.append(body)
            return storage.count - 1
        }
    }
}

private func isolationStubHandler(
    results: [String],
    recorder: IsolationRequestRecorder
) -> URLProtocolStub.Handler {
    { request in
        let body = try requestBody(request)
        let json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: body) as? [String: Any]
        )
        let isStreaming = try XCTUnwrap(json["stream"] as? Bool)
        let index = recorder.append(body)

        if isStreaming {
            let event = "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"\(results[index])\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"
            return .init(
                headers: ["Content-Type": "text/event-stream; charset=utf-8"],
                body: Data(event.utf8),
                chunkSize: 1
            )
        }
        let data = try JSONSerialization.data(
            withJSONObject: [
                "choices": [[
                    "index": 0,
                    "finish_reason": "stop",
                    "message": ["content": results[index]]
                ]]
            ]
        )
        return .init(body: data)
    }
}

final class URLProtocolStub: URLProtocol, @unchecked Sendable {
    struct Stub {
        let statusCode: Int
        let headers: [String: String]
        let body: Data
        let chunkSize: Int?
        let redirectRequest: URLRequest?
        let errorAfterBody: (any Error)?
        let failAfterPreview: DispatchSemaphore?
        let finishAfterPreview: DispatchSemaphore?

        init(
            statusCode: Int = 200,
            headers: [String: String] = ["Content-Type": "application/json"],
            body: Data,
            chunkSize: Int? = nil,
            redirectRequest: URLRequest? = nil,
            errorAfterBody: (any Error)? = nil,
            failAfterPreview: DispatchSemaphore? = nil,
            finishAfterPreview: DispatchSemaphore? = nil
        ) {
            self.statusCode = statusCode
            self.headers = headers
            self.body = body
            self.chunkSize = chunkSize
            self.redirectRequest = redirectRequest
            self.errorAfterBody = errorAfterBody
            self.failAfterPreview = failAfterPreview
            self.finishAfterPreview = finishAfterPreview
        }

        static func json(_ value: String) -> Stub {
            Stub(body: Data(value.utf8))
        }
    }

    typealias Handler = (URLRequest) throws -> Stub

    private static let lock = NSLock()
    nonisolated(unsafe) private static var storedHandler: Handler?

    private let stopLock = NSLock()
    private var isStopped = false
    private var finishGate: DispatchSemaphore?

    static var handler: Handler? {
        get { lock.withLock { storedHandler } }
        set { lock.withLock { storedHandler = newValue } }
    }

    static func reset() {
        handler = nil
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(
                self,
                didFailWithError: URLError(.resourceUnavailable)
            )
            return
        }

        do {
            let stub = try handler(request)
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: stub.statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: stub.headers
            )!
            if let redirectRequest = stub.redirectRequest {
                client?.urlProtocol(
                    self,
                    wasRedirectedTo: redirectRequest,
                    redirectResponse: response
                )
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)

            if let chunkSize = stub.chunkSize {
                var offset = 0
                while offset < stub.body.count {
                    let end = min(offset + chunkSize, stub.body.count)
                    client?.urlProtocol(self, didLoad: stub.body[offset..<end])
                    offset = end
                }
            } else if !stub.body.isEmpty {
                client?.urlProtocol(self, didLoad: stub.body)
            }
            if let error = stub.errorAfterBody {
                if let gate = stub.failAfterPreview {
                    DispatchQueue.global().async { [self] in
                        _ = gate.wait(timeout: .now() + 2)
                        client?.urlProtocol(self, didFailWithError: error)
                    }
                } else {
                    client?.urlProtocol(self, didFailWithError: error)
                }
            } else if let gate = stub.finishAfterPreview {
                let alreadyStopped = stopLock.withLock {
                    finishGate = gate
                    return isStopped
                }
                if !alreadyStopped {
                    DispatchQueue.global().async { [self] in
                        _ = gate.wait(timeout: .now() + 2)
                        guard !stopLock.withLock({ isStopped }) else { return }
                        client?.urlProtocolDidFinishLoading(self)
                    }
                }
            } else {
                client?.urlProtocolDidFinishLoading(self)
            }
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {
        let gate = stopLock.withLock { () -> DispatchSemaphore? in
            isStopped = true
            return finishGate
        }
        gate?.signal()
    }
}

private func requestBody(_ request: URLRequest) throws -> Data {
    if let body = request.httpBody {
        return body
    }
    let stream = try XCTUnwrap(request.httpBodyStream)
    stream.open()
    defer { stream.close() }

    var body = Data()
    var bytes = [UInt8](repeating: 0, count: 4_096)
    while stream.hasBytesAvailable {
        let count = stream.read(&bytes, maxLength: bytes.count)
        if count < 0 {
            throw stream.streamError ?? URLError(.cannotDecodeContentData)
        }
        if count == 0 {
            break
        }
        body.append(bytes, count: count)
    }
    return body
}

private final class LockedMessages: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    var values: [String] {
        lock.withLock { storage }
    }

    func append(_ message: String) {
        lock.withLock {
            storage.append(message)
        }
    }
}

private final class LockedCancellationTask: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<String, any Error>?
    private var cancelled = false
    private var cancelledSynchronously = false

    var didCancelSynchronously: Bool {
        lock.withLock { cancelledSynchronously }
    }

    func store(_ task: Task<String, any Error>) {
        let shouldCancel = lock.withLock {
            self.task = task
            return cancelled
        }
        if shouldCancel {
            task.cancel()
        }
    }

    func cancel() {
        let task = lock.withLock {
            cancelled = true
            return self.task
        }
        guard let task else { return }
        task.cancel()
        lock.withLock { cancelledSynchronously = true }
    }
}
