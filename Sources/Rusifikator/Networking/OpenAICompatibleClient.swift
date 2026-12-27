import Foundation
import OSLog

struct OpenAICompatibleClient: Sendable {
    static let maximumResponseBytes = 4 * 1_024 * 1_024
    static let processingTimeout: TimeInterval = 90
    static let connectionCheckTimeout: TimeInterval = 30
    private static let secureConnectionRetryDelay: TimeInterval = 0.5
    private static let logger = Logger(
        subsystem: "dev.gotacat.Rusifikator",
        category: "network"
    )

    private let sessionOwner: NetworkSessionOwner
    private let clock: any NetworkClock
    private let diagnosticSink: @Sendable (NetworkDiagnosticEvent) -> Void

    init(
        protocolClasses: [AnyClass]? = nil,
        sessionOwner: NetworkSessionOwner? = nil,
        clock: any NetworkClock = ContinuousNetworkClock(),
        diagnosticSink: @escaping @Sendable (NetworkDiagnosticEvent) -> Void = {
            OpenAICompatibleClient.log($0)
        }
    ) {
        self.sessionOwner = sessionOwner ?? NetworkSessionOwner(protocolClasses: protocolClasses)
        self.clock = clock
        self.diagnosticSink = diagnosticSink
    }

    func clean(
        text: String,
        baseURL: URL,
        model: String,
        apiKey: String,
        systemPrompt: String = FixedSystemPrompt.text,
        requestID: UUID = UUID(),
        partialPreviewEnabled: Bool = false,
        onPreview: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> String {
        try await clean(
            text: text,
            baseURL: baseURL,
            model: model,
            apiKey: apiKey,
            systemPrompt: systemPrompt,
            requestID: requestID,
            timeoutInterval: Self.processingTimeout,
            partialPreviewEnabled: partialPreviewEnabled,
            onPreview: onPreview
        )
    }

    func clean(
        text: String,
        baseURL: URL,
        model: String,
        apiKey: String,
        systemPrompt: String = FixedSystemPrompt.text,
        requestID: UUID = UUID(),
        partialPreviewEnabled: Bool = false,
        onPreviewDelta: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        try await clean(
            text: text,
            baseURL: baseURL,
            model: model,
            apiKey: apiKey,
            systemPrompt: systemPrompt,
            requestID: requestID,
            timeoutInterval: Self.processingTimeout,
            partialPreviewEnabled: partialPreviewEnabled,
            previewIsDelta: true,
            onPreview: onPreviewDelta
        )
    }

    private func clean(
        text: String,
        baseURL: URL,
        model: String,
        apiKey: String,
        systemPrompt: String,
        requestID: UUID,
        timeoutInterval: TimeInterval,
        partialPreviewEnabled: Bool = false,
        previewIsDelta: Bool = false,
        onPreview: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> String {
        let key = try APIKeyValidator.normalized(apiKey)
        guard !key.isEmpty else {
            throw APIError.missingAPIKey
        }

        let endpoint = try Self.endpoint(for: baseURL)
        let payload = ChatCompletionRequest(
            model: model,
            messages: [
                .init(role: .system, content: systemPrompt),
                .init(role: .user, content: text)
            ],
            stream: partialPreviewEnabled
        )

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue(requestID.uuidString, forHTTPHeaderField: "X-Request-ID")
        request.httpBody = try JSONEncoder().encode(payload)
        request.cachePolicy = .reloadIgnoringLocalCacheData

        let allowedOrigin: ProviderOrigin
        do {
            allowedOrigin = try ProviderOrigin(url: endpoint)
        } catch {
            throw APIError.invalidURL
        }
        let requestCode = Self.requestCode(for: requestID)
        let startedAt = clock.now
        diagnosticSink(
            .started(
                requestCode: requestCode,
                timeoutSeconds: Int(timeoutInterval),
                requestBodyBytes: request.httpBody?.count ?? 0
            )
        )

        do {
            let body: ResponseBody
            do {
                body = try await load(
                    request,
                    allowedOrigin: allowedOrigin,
                    requestCode: requestCode,
                    startedAt: startedAt,
                    timeoutInterval: timeoutInterval,
                    partialPreviewEnabled: partialPreviewEnabled,
                    previewIsDelta: previewIsDelta,
                    onPreview: onPreview
                )
            } catch is CancellationError {
                throw APIError.cancelled
            } catch let error as URLError where error.code == .secureConnectionFailed {
                throw APIError.secureConnectionFailed(requestCode: requestCode)
            }

            let content: String
            switch body {
            case let .streamed(text):
                content = text
            case let .json(data):
                let invalidError: APIError = partialPreviewEnabled
                    ? .invalidStreamingResponse
                    : .invalidResponse
                let response: ChatCompletionResponse
                do {
                    response = try JSONDecoder().decode(ChatCompletionResponse.self, from: data)
                } catch {
                    throw invalidError
                }
                guard let choice = response.choices.first else {
                    throw APIError.emptyResponse
                }
                guard response.choices.count == 1 else {
                    throw invalidError
                }
                try ChatCompletionValidation.validateFinalChoice(
                    index: choice.index,
                    finishReason: choice.finishReason,
                    hasToolCalls: choice.message.toolCalls?.isEmpty == false,
                    hasFunctionCall: choice.message.functionCall != nil,
                    error: invalidError
                )
                content = choice.message.content
            }

            let normalized = Self.normalizeContent(content)
            guard !normalized.isEmpty else {
                throw APIError.emptyResponse
            }
            emitOutcome(.success, requestCode: requestCode, startedAt: startedAt)
            return normalized
        } catch {
            let apiError = error as? APIError ?? .transport(requestCode: requestCode)
            emitOutcome(
                NetworkDiagnosticOutcome(apiError),
                requestCode: requestCode,
                startedAt: startedAt
            )
            throw apiError
        }
    }

    private func emitOutcome(
        _ outcome: NetworkDiagnosticOutcome,
        requestCode: String,
        startedAt: ContinuousClock.Instant
    ) {
        let elapsedMilliseconds = Self.elapsedMilliseconds(from: startedAt, to: clock.now)
        diagnosticSink(
            .finished(
                requestCode: requestCode,
                outcome: outcome,
                durationMilliseconds: elapsedMilliseconds
            )
        )
    }

    private func load(
        _ request: URLRequest,
        allowedOrigin: ProviderOrigin,
        requestCode: String,
        startedAt: ContinuousClock.Instant,
        timeoutInterval: TimeInterval,
        partialPreviewEnabled: Bool,
        previewIsDelta: Bool,
        onPreview: @escaping @Sendable (String) -> Void
    ) async throws -> ResponseBody {
        let clock = self.clock
        let deadline = startedAt.advanced(by: .seconds(timeoutInterval))
        return try await withThrowingTaskGroup(of: ResponseBody.self) { group in
            group.addTask {
                try await clock.sleep(until: deadline)
                throw APIError.clientTimeout(seconds: Int(timeoutInterval), requestCode: requestCode)
            }
            group.addTask {
                var canRetrySecureConnectionFailure = true
                while true {
                    try Task.checkCancellation()
                    let lease = try await sessionOwner.acquire(origin: allowedOrigin, timeout: timeoutInterval)
                    if Task.isCancelled {
                        lease.release()
                        throw CancellationError()
                    }
                    guard clock.now < deadline else {
                        lease.release()
                        throw APIError.clientTimeout(
                            seconds: Int(timeoutInterval),
                            requestCode: requestCode
                        )
                    }
                    let transfer = StreamingRequest(
                        request: request,
                        maximumBytes: Self.maximumResponseBytes,
                        allowedOrigin: allowedOrigin,
                        requestCode: requestCode,
                        timeoutSeconds: Int(timeoutInterval),
                        startedAt: startedAt,
                        clock: clock,
                        diagnosticSink: diagnosticSink,
                        partialPreviewEnabled: partialPreviewEnabled,
                        previewIsDelta: previewIsDelta,
                        onPreview: onPreview
                    )
                    do {
                        return try await transfer.load(lease: lease)
                    } catch let error as URLError where error.code == .secureConnectionFailed {
                        // Retry TLS handshake failure only when no transport progress was observed.
                        guard !transfer.hadTransportProgress else {
                            throw APIError.transport(requestCode: requestCode)
                        }
                        guard canRetrySecureConnectionFailure else {
                            throw error
                        }
                        guard clock.now.advanced(
                            by: .seconds(Self.secureConnectionRetryDelay)
                        ) < deadline else {
                            throw error
                        }
                        canRetrySecureConnectionFailure = false
                        diagnosticSink(.retryingTLS(
                            requestCode: requestCode,
                            delayMilliseconds: Int(Self.secureConnectionRetryDelay * 1_000)
                        ))
                        try await clock.sleep(until: clock.now.advanced(by: .seconds(Self.secureConnectionRetryDelay)))
                    }
                }
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    static func elapsedSeconds(
        from start: ContinuousClock.Instant,
        to end: ContinuousClock.Instant
    ) -> TimeInterval {
        let duration = start.duration(to: end)
        return TimeInterval(duration.components.seconds)
            + TimeInterval(duration.components.attoseconds) / 1e18
    }

    static func elapsedMilliseconds(
        from start: ContinuousClock.Instant,
        to end: ContinuousClock.Instant
    ) -> Int {
        Int(elapsedSeconds(from: start, to: end) * 1_000)
    }

    func checkConnection(
        baseURL: URL,
        model: String,
        apiKey: String,
        systemPrompt: String = FixedSystemPrompt.text
    ) async throws {
        _ = try await clean(
            text: "Проверка.",
            baseURL: baseURL,
            model: model,
            apiKey: apiKey,
            systemPrompt: systemPrompt,
            requestID: UUID(),
            timeoutInterval: Self.connectionCheckTimeout
        )
    }

    static func requestCode(for requestID: UUID) -> String {
        String(requestID.uuidString.prefix(8))
    }

    static func apiError(
        for urlError: URLError,
        elapsedSeconds: TimeInterval,
        timeoutSeconds: Int,
        requestCode: String
    ) -> APIError {
        guard urlError.code == .timedOut else {
            return .transport(requestCode: requestCode)
        }
        if elapsedSeconds >= max(0, TimeInterval(timeoutSeconds) - 1) {
            return .clientTimeout(
                seconds: timeoutSeconds,
                requestCode: requestCode
            )
        }
        return .networkTimeout(requestCode: requestCode)
    }

    private static func log(_ event: NetworkDiagnosticEvent) {
        switch event {
        case .completed(_, .some, _, _):
            logger.error("\(event.message, privacy: .public)")
        case let .finished(_, outcome, _):
            if outcome.isFailure {
                logger.error("\(event.message, privacy: .public)")
            } else {
                logger.info("\(event.message, privacy: .public)")
            }
        case .started, .response, .retryingTLS, .metrics:
            logger.info("\(event.message, privacy: .public)")
        case .completed:
            logger.debug("\(event.message, privacy: .public)")
        }
    }

    static func endpoint(for baseURL: URL) throws -> URL {
        do {
            _ = try ProviderOrigin(url: baseURL)
        } catch {
            throw APIError.invalidURL
        }

        guard var components = URLComponents(
            url: baseURL,
            resolvingAgainstBaseURL: false
        ),
        components.query == nil,
        components.fragment == nil
        else {
            throw APIError.invalidURL
        }

        let path = components.percentEncodedPath
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let acceptedPaths = [
            "",
            "v1",
            "chat/completions",
            "v1/chat/completions"
        ]
        guard acceptedPaths.contains(path) else {
            throw APIError.invalidURL
        }

        components.scheme = "https"
        components.percentEncodedPath = "/v1/chat/completions"
        guard let endpoint = components.url else {
            throw APIError.invalidURL
        }
        return endpoint
    }

    static func makeConfiguration(
        timeoutInterval: TimeInterval = processingTimeout,
        protocolClasses: [AnyClass]? = nil
    ) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = timeoutInterval
        configuration.timeoutIntervalForResource = timeoutInterval
        configuration.waitsForConnectivity = false
        configuration.httpShouldSetCookies = false
        if let protocolClasses {
            configuration.protocolClasses = protocolClasses
        }
        return configuration
    }

    private static func normalizeContent(_ content: String) -> String {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let firstIndex = trimmed.indices.first,
              let first = trimmed.first,
              let last = trimmed.last,
              trimmed.index(after: firstIndex) < trimmed.endIndex
        else {
            return trimmed
        }

        let stripped: String
        if first == "\"", last == "\"" {
            guard straightQuotesWrapWholeString(trimmed) else {
                return trimmed
            }
            stripped = String(trimmed.dropFirst().dropLast())
        } else if first == "“", last == "”" {
            guard typographicQuotesWrapWholeString(trimmed) else {
                return trimmed
            }
            stripped = String(trimmed.dropFirst().dropLast())
        } else {
            return trimmed
        }

        return stripped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? ""
            : stripped
    }

    private static func straightQuotesWrapWholeString(_ value: String) -> Bool {
        var depth = 0
        var index = value.startIndex
        var previous: Character?
        var previousWasOpeningQuote = false

        while index < value.endIndex {
            let character = value[index]
            let nextIndex = value.index(after: index)
            if character == "\"" {
                let isLast = nextIndex == value.endIndex
                let isOpening: Bool
                if isLast {
                    isOpening = false
                } else if let previous {
                    isOpening = previousWasOpeningQuote
                        || previous.isWhitespace
                        || isStraightQuoteOpeningBoundary(previous)
                } else {
                    isOpening = true
                }

                if isOpening {
                    depth += 1
                    previousWasOpeningQuote = true
                } else {
                    depth -= 1
                    previousWasOpeningQuote = false
                    if depth < 0 {
                        return false
                    }
                    if depth == 0 {
                        return isLast
                    }
                }
            } else {
                previousWasOpeningQuote = false
            }
            previous = character
            index = nextIndex
        }
        return false
    }

    private static func isStraightQuoteOpeningBoundary(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { scalar in
            CharacterSet.punctuationCharacters.contains(scalar)
                && (scalar.properties.generalCategory == .openPunctuation
                    || scalar.properties.generalCategory == .initialPunctuation)
        }
    }

    private static func typographicQuotesWrapWholeString(_ value: String) -> Bool {
        var depth = 0
        var index = value.startIndex
        while index < value.endIndex {
            switch value[index] {
            case "“":
                depth += 1
            case "”":
                depth -= 1
                if depth < 0 {
                    return false
                }
                if depth == 0 {
                    return value.index(after: index) == value.endIndex
                }
            default:
                break
            }
            index = value.index(after: index)
        }
        return false
    }
}

private enum ResponseBody: Sendable { case json(Data), streamed(String) }

private final class StreamingRequest: NSObject, @unchecked Sendable {
    private let originalRequest: URLRequest
    private let maximumBytes: Int
    private let allowedOrigin: ProviderOrigin
    private let requestCode: String
    private let timeoutSeconds: Int
    private let startedAt: ContinuousClock.Instant
    private let clock: any NetworkClock
    private let diagnosticSink: @Sendable (NetworkDiagnosticEvent) -> Void
    private let lock = NSLock()

    private var continuation: CheckedContinuation<ResponseBody, Error>?
    private var lease: NetworkSessionOwner.Lease?
    private var task: URLSessionDataTask?
    private var buffer = Data()
    private var receivedBytes = 0
    private var sentRequestBytes = false
    private var receivedResponseHeaders = false
    private var redirected = false
    private var decoder: StreamingResponseDecoder?
    private let partialPreviewEnabled: Bool
    private let previewIsDelta: Bool
    private let onPreview: @Sendable (String) -> Void
    private var isFinished = false
    private var cancellationRequested = false

    init(
        request: URLRequest,
        maximumBytes: Int,
        allowedOrigin: ProviderOrigin,
        requestCode: String,
        timeoutSeconds: Int,
        startedAt: ContinuousClock.Instant,
        clock: any NetworkClock,
        diagnosticSink: @escaping @Sendable (NetworkDiagnosticEvent) -> Void,
        partialPreviewEnabled: Bool,
        previewIsDelta: Bool,
        onPreview: @escaping @Sendable (String) -> Void
    ) {
        self.originalRequest = request
        self.partialPreviewEnabled = partialPreviewEnabled
        self.previewIsDelta = previewIsDelta
        self.onPreview = onPreview
        self.maximumBytes = maximumBytes
        self.allowedOrigin = allowedOrigin
        self.requestCode = requestCode
        self.timeoutSeconds = timeoutSeconds
        self.startedAt = startedAt
        self.clock = clock
        self.diagnosticSink = diagnosticSink
    }

    func load(
        lease: NetworkSessionOwner.Lease
    ) async throws -> ResponseBody {
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                do {
                    let task = try lock.withLock { () throws -> URLSessionDataTask? in
                        guard !cancellationRequested else { return nil }
                        let task = try lease.dataTask(with: originalRequest, delegate: self)
                        self.continuation = continuation
                        self.lease = lease
                        self.task = task
                        return task
                    }
                    guard let task else {
                        continuation.resume(throwing: APIError.cancelled)
                        return
                    }
                    task.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            self.cancel()
        }
    }

    var hadTransportProgress: Bool {
        lock.withLock {
            sentRequestBytes || receivedResponseHeaders || redirected || receivedBytes > 0
        }
    }

    private func cancel() {
        lock.withLock {
            cancellationRequested = true
        }
        finish(.failure(APIError.cancelled), cancelTask: true)
    }

    private func finish(
        _ result: Result<ResponseBody, Error>,
        cancelTask: Bool = false
    ) {
        let resources = lock.withLock {
            guard !isFinished else {
                return nil as (
                    CheckedContinuation<ResponseBody, Error>?,
                    URLSessionDataTask?
                )?
            }
            isFinished = true
            let resources = (continuation, task)
            continuation = nil
            task = nil
            return resources
        }
        guard let (continuation, task) = resources else {
            return
        }

        if cancelTask {
            task?.cancel()
        }
        continuation?.resume(with: result)
    }

    private func error(for statusCode: Int) -> APIError? {
        switch statusCode {
        case 200..<300:
            nil
        case 401:
            .unauthorized
        case 403:
            .forbidden
        case 404:
            .notFound
        case 408:
            .httpTimeout(requestCode: requestCode)
        case 429:
            .rateLimited
        case 500..<600:
            .serverError
        default:
            .httpError(statusCode)
        }
    }
}

extension StreamingRequest: URLSessionDataDelegate {
    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        lock.withLock { receivedResponseHeaders = true }
        guard let httpResponse = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            finish(.failure(APIError.invalidResponse), cancelTask: true)
            return
        }
        diagnosticSink(
            .response(
                requestCode: requestCode,
                statusCode: httpResponse.statusCode,
                expectedBodyBytes: httpResponse.expectedContentLength
            )
        )
        if (300..<400).contains(httpResponse.statusCode) {
            guard let responseURL = httpResponse.url,
                  allowedOrigin.permits(responseURL),
                  let location = httpResponse.value(forHTTPHeaderField: "Location"),
                  let redirectURL = URL(
                      string: location,
                      relativeTo: responseURL
                  )?.absoluteURL,
                  allowedOrigin.permits(redirectURL) else {
                completionHandler(.cancel)
                finish(.failure(APIError.unsafeRedirect), cancelTask: true)
                return
            }
        }
        if let error = error(for: httpResponse.statusCode) {
            completionHandler(.cancel)
            finish(.failure(error), cancelTask: true)
            return
        }
        if httpResponse.expectedContentLength > Int64(maximumBytes) {
            completionHandler(.cancel)
            finish(.failure(APIError.responseTooLarge), cancelTask: true)
            return
        }
        if partialPreviewEnabled {
            let type = httpResponse.value(forHTTPHeaderField: "Content-Type")?
                .split(separator: ";", maxSplits: 1).first?
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            switch type {
            case "text/event-stream":
                lock.withLock { decoder = StreamingResponseDecoder() }
            case "application/json": break
            default:
                completionHandler(.cancel)
                finish(.failure(APIError.invalidStreamingResponse), cancelTask: true)
                return
            }
        }
        completionHandler(.allow)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive data: Data
    ) {
        do {
            let preview = try lock.withLock { () throws -> String? in
                guard !isFinished else { return nil }
                guard data.count <= maximumBytes - receivedBytes else { throw APIError.responseTooLarge }
                receivedBytes += data.count
                if decoder != nil {
                    return previewIsDelta
                        ? try decoder!.appendDelta(data)
                        : try decoder!.append(data)
                }
                buffer.append(data)
                return nil
            }
            // User code can cancel/reenter; never invoke it under the request lock.
            if let preview { onPreview(preview) }
        } catch {
            finish(.failure(error), cancelTask: true)
        }
    }
}

extension StreamingRequest: URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        guard bytesSent > 0 || totalBytesSent > 0 else { return }
        lock.withLock { sentRequestBytes = true }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        diagnosticSink(
            .metrics(
                requestCode: requestCode,
                summary: NetworkMetricsFormatter.summary(for: metrics)
            )
        )
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        lock.withLock { redirected = true }
        let statusCode = response.statusCode
        guard statusCode == 307 || statusCode == 308,
              let responseURL = response.url,
              allowedOrigin.permits(responseURL),
              let url = request.url,
              allowedOrigin.permits(url),
              request.httpMethod == "POST" else {
            completionHandler(nil)
            finish(.failure(APIError.unsafeRedirect), cancelTask: true)
            return
        }
        var redirectedRequest = originalRequest
        redirectedRequest.url = url
        redirectedRequest.httpMethod = "POST"
        completionHandler(redirectedRequest)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: (any Error)?
    ) {
        let lease = lock.withLock { () -> NetworkSessionOwner.Lease? in
            // Task counters are a final guard if delegate callbacks race completion.
            if task.countOfBytesSent > 0 { sentRequestBytes = true }
            if task.countOfBytesReceived > 0 { receivedResponseHeaders = true }
            let lease = self.lease
            self.lease = nil
            return lease
        }
        lease?.release()
        let nsError = error as NSError?
        diagnosticSink(
            .completed(
                requestCode: requestCode,
                failure: nsError.map {
                    NetworkDiagnosticFailure(
                        domain: $0.domain == NSURLErrorDomain ? NSURLErrorDomain : "Transport",
                        code: $0.code,
                        description: "Transport failure"
                    )
                },
                bytesSent: task.countOfBytesSent,
                bytesReceived: task.countOfBytesReceived
            )
        )
        if let urlError = error as? URLError {
            if urlError.code == .cancelled {
                finish(.failure(APIError.cancelled))
            } else if urlError.code == .secureConnectionFailed {
                finish(.failure(urlError))
            } else {
                finish(
                    .failure(
                        OpenAICompatibleClient.apiError(
                            for: urlError,
                            elapsedSeconds: OpenAICompatibleClient.elapsedSeconds(
                                from: startedAt,
                                to: clock.now
                            ),
                            timeoutSeconds: timeoutSeconds,
                            requestCode: requestCode
                        )
                    )
                )
            }
            return
        }
        if error != nil {
            finish(.failure(APIError.transport(requestCode: requestCode)))
            return
        }

        do {
            let body = try lock.withLock { () throws -> ResponseBody in
                if decoder != nil { return .streamed(try decoder!.finish()) }
                return .json(buffer)
            }
            finish(.success(body))
        } catch { finish(.failure(error)) }
    }
}
