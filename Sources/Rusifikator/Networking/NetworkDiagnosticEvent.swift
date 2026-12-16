import Foundation

enum NetworkDiagnosticEvent: Equatable, Sendable {
    case started(
        requestCode: String,
        timeoutSeconds: Int,
        requestBodyBytes: Int
    )
    case response(
        requestCode: String,
        statusCode: Int,
        expectedBodyBytes: Int64
    )
    case retryingTLS(requestCode: String, delayMilliseconds: Int)
    case metrics(requestCode: String, summary: String)
    case completed(
        requestCode: String,
        failure: NetworkDiagnosticFailure?,
        bytesSent: Int64,
        bytesReceived: Int64
    )
    case finished(
        requestCode: String,
        outcome: NetworkDiagnosticOutcome,
        durationMilliseconds: Int
    )

    var message: String {
        switch self {
        case let .started(
            requestCode,
            timeoutSeconds,
            requestBodyBytes
        ):
            "Request \(requestCode) started; timeout=\(timeoutSeconds)s; "
                + "requestBody=\(requestBodyBytes)B"
        case let .response(requestCode, statusCode, expectedBodyBytes):
            "Request \(requestCode) received HTTP \(statusCode); "
                + "expectedBody=\(expectedBodyBytes)B"
        case let .retryingTLS(requestCode, delayMilliseconds):
            "Request \(requestCode) retrying once after TLS handshake failure; "
                + "delay=\(delayMilliseconds)ms"
        case let .metrics(requestCode, summary):
            "Request \(requestCode) metrics; \(Self.singleLine(summary))"
        case let .completed(requestCode, failure, bytesSent, bytesReceived):
            if let failure {
                "Request \(requestCode) transport failed; "
                    + "errorDomain=\(Self.singleLine(failure.domain)); "
                    + "errorCode=\(failure.code); "
                    + "error=\(Self.singleLine(failure.description)); "
                    + "sent=\(bytesSent)B; received=\(bytesReceived)B"
            } else {
                "Request \(requestCode) transport completed; "
                    + "sent=\(bytesSent)B; received=\(bytesReceived)B"
            }
        case let .finished(requestCode, outcome, durationMilliseconds):
            "Request \(requestCode) finished; outcome=\(outcome.label); "
                + "duration=\(durationMilliseconds)ms"
        }
    }

    private static func singleLine(_ value: String) -> String {
        var sanitized = ""
        sanitized.reserveCapacity(min(value.utf8.count, 240))
        for scalar in value.unicodeScalars.prefix(240) {
            sanitized.unicodeScalars.append(
                CharacterSet.controlCharacters.contains(scalar) ? " " : scalar
            )
        }
        return sanitized.trimmingCharacters(in: .whitespaces)
    }
}

struct NetworkDiagnosticFailure: Equatable, Sendable {
    let domain: String
    let code: Int
    let description: String
}

enum NetworkDiagnosticOutcome: Equatable, Sendable {
    case success
    case missingAPIKey
    case invalidAPIKey
    case invalidURL
    case unauthorized
    case forbidden
    case notFound
    case httpTimeout
    case clientTimeout
    case networkTimeout
    case secureConnectionFailed
    case rateLimited
    case serverError
    case httpError(Int)
    case transport
    case invalidResponse
    case invalidStreamingResponse
    case emptyResponse
    case responseTooLarge
    case unsafeRedirect
    case cancelled

    init(_ error: APIError) {
        switch error {
        case .missingAPIKey: self = .missingAPIKey
        case .invalidAPIKey: self = .invalidAPIKey
        case .invalidURL: self = .invalidURL
        case .unauthorized: self = .unauthorized
        case .forbidden: self = .forbidden
        case .notFound: self = .notFound
        case .httpTimeout: self = .httpTimeout
        case .clientTimeout: self = .clientTimeout
        case .networkTimeout: self = .networkTimeout
        case .secureConnectionFailed: self = .secureConnectionFailed
        case .rateLimited: self = .rateLimited
        case .serverError: self = .serverError
        case let .httpError(statusCode): self = .httpError(statusCode)
        case .transport: self = .transport
        case .invalidResponse: self = .invalidResponse
        case .invalidStreamingResponse: self = .invalidStreamingResponse
        case .emptyResponse: self = .emptyResponse
        case .responseTooLarge: self = .responseTooLarge
        case .unsafeRedirect: self = .unsafeRedirect
        case .cancelled: self = .cancelled
        }
    }

    var isFailure: Bool { self != .success }

    var label: String {
        switch self {
        case .success: "success"
        case .missingAPIKey: "missingAPIKey"
        case .invalidAPIKey: "invalidAPIKey"
        case .invalidURL: "invalidURL"
        case .unauthorized: "unauthorized"
        case .forbidden: "forbidden"
        case .notFound: "notFound"
        case .httpTimeout: "httpTimeout"
        case .clientTimeout: "clientTimeout"
        case .networkTimeout: "networkTimeout"
        case .secureConnectionFailed: "secureConnectionFailed"
        case .rateLimited: "rateLimited"
        case .serverError: "serverError"
        case let .httpError(statusCode): "httpError(\(statusCode))"
        case .transport: "transport"
        case .invalidResponse: "invalidResponse"
        case .invalidStreamingResponse: "invalidStreamingResponse"
        case .emptyResponse: "emptyResponse"
        case .responseTooLarge: "responseTooLarge"
        case .unsafeRedirect: "unsafeRedirect"
        case .cancelled: "cancelled"
        }
    }
}

enum NetworkMetricsFormatter {
    static func summary(for metrics: URLSessionTaskMetrics) -> String {
        let transaction = metrics.transactionMetrics.last
        let total = milliseconds(
            from: metrics.taskInterval.start,
            to: metrics.taskInterval.end
        )
        let dns = milliseconds(
            from: transaction?.domainLookupStartDate,
            to: transaction?.domainLookupEndDate
        )
        let connect = milliseconds(
            from: transaction?.connectStartDate,
            to: transaction?.connectEndDate
        )
        let tls = milliseconds(
            from: transaction?.secureConnectionStartDate,
            to: transaction?.secureConnectionEndDate
        )
        let request = milliseconds(
            from: transaction?.requestStartDate,
            to: transaction?.requestEndDate
        )
        let serverWait = milliseconds(
            from: transaction?.requestEndDate,
            to: transaction?.responseStartDate
        )
        let response = milliseconds(
            from: transaction?.responseStartDate,
            to: transaction?.responseEndDate
        )

        return [
            "total=\(total)",
            "dns=\(dns)",
            "connect=\(connect)",
            "tls=\(tls)",
            "request=\(request)",
            "serverWait=\(serverWait)",
            "response=\(response)",
            "protocol=\(transaction?.networkProtocolName ?? "-")",
            "proxy=\(transaction?.isProxyConnection ?? false)",
            "reused=\(transaction?.isReusedConnection ?? false)",
            "redirects=\(metrics.redirectCount)",
            "transactions=\(metrics.transactionMetrics.count)"
        ].joined(separator: "; ")
    }

    private static func milliseconds(from start: Date?, to end: Date?) -> String {
        guard let start, let end else {
            return "-"
        }
        return "\(max(0, Int(end.timeIntervalSince(start) * 1_000)))ms"
    }
}
