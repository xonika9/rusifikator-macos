import Foundation
import XCTest
@testable import Rusifikator

final class CoreUtilitiesTests: XCTestCase {
    private static let fallbackMessage = "Безопасное сообщение по умолчанию."

    private struct UnknownError: Error {}

    private struct SensitiveLocalizedError: LocalizedError {
        let errorDescription: String?
    }

    // MARK: - UserFacingError

    func testUserFacingErrorDispatchesAPIErrorDescriptions() {
        let errors: [APIError] = [
            .missingAPIKey,
            .invalidAPIKey,
            .invalidURL,
            .unauthorized,
            .forbidden,
            .notFound,
            .httpTimeout(requestCode: "req-1"),
            .clientTimeout(seconds: 30, requestCode: "req-2"),
            .networkTimeout(requestCode: "req-3"),
            .secureConnectionFailed(requestCode: "req-4"),
            .rateLimited,
            .serverError,
            .httpError(418),
            .transport(requestCode: "req-5"),
            .invalidResponse,
            .invalidStreamingResponse,
            .emptyResponse,
            .responseTooLarge,
            .unsafeRedirect,
            .cancelled
        ]

        for error in errors {
            let expected = error.errorDescription
            XCTAssertNotNil(expected)
            XCTAssertEqual(
                UserFacingError.message(for: error, fallback: Self.fallbackMessage),
                expected
            )
            XCTAssertNotEqual(
                UserFacingError.message(for: error, fallback: Self.fallbackMessage),
                Self.fallbackMessage
            )
        }
    }

    func testUserFacingErrorDispatchesCredentialStoreErrorDescriptions() {
        let errors: [CredentialStoreError] = [
            .invalidProviderOrigin,
            .providerOriginMismatch,
            .partialKeyDeletion,
            .keychainFailure(-25300)
        ]

        for error in errors {
            let expected = error.errorDescription
            XCTAssertNotNil(expected)
            XCTAssertEqual(
                UserFacingError.message(for: error, fallback: Self.fallbackMessage),
                expected
            )
        }
    }

    func testUserFacingErrorDispatchesSettingsValidationErrorDescriptions() {
        let error = SettingsValidationError.emptyModel
        let expected = error.errorDescription
        XCTAssertNotNil(expected)
        XCTAssertEqual(
            UserFacingError.message(for: error, fallback: Self.fallbackMessage),
            expected
        )
    }

    func testUserFacingErrorDispatchesLoginItemErrorDescriptions() {
        let errors: [LoginItemError] = [
            .applicationMustBeInstalled,
            .foreignLaunchAgent
        ]

        for error in errors {
            let expected = error.errorDescription
            XCTAssertNotNil(expected)
            XCTAssertEqual(
                UserFacingError.message(for: error, fallback: Self.fallbackMessage),
                expected
            )
        }
    }

    func testUserFacingErrorFallsBackForUnknownErrorsWithoutLeakingSecrets() {
        let secretToken = "synthetic-token-sentinel-9f3a"
        let secretURL = "https://internal.invalid/debug?payload=raw-body"
        let serverPayload = "upstream-raw-response-body"

        let errors: [any Error] = [
            UnknownError(),
            SensitiveLocalizedError(errorDescription: "token=\(secretToken) url=\(secretURL)"),
            SensitiveLocalizedError(errorDescription: nil),
            NSError(
                domain: "tests.rusifikator.synthetic",
                code: 99,
                userInfo: [
                    NSLocalizedDescriptionKey: "Failed with \(secretToken) and \(serverPayload)"
                ]
            )
        ]

        for error in errors {
            let message = UserFacingError.message(for: error, fallback: Self.fallbackMessage)
            XCTAssertEqual(message, Self.fallbackMessage)
            XCTAssertFalse(message.contains(secretToken))
            XCTAssertFalse(message.contains(secretURL))
            XCTAssertFalse(message.contains(serverPayload))
        }
    }

    // MARK: - APIKeyValidator

    func testAPIKeyValidatorTrimsLeadingAndTrailingWhitespaceAndNewlines() throws {
        let expected = "test-key-value-42"
        let inputs = [
            expected,
            "  \(expected)  ",
            "\t\(expected)\t",
            "\r\n\(expected)\n",
            " \t\r\n\(expected)\n\r\t ",
            "\u{0085}\(expected)\u{0085}",
            "\u{00A0}\(expected)\u{00A0}"
        ]

        for input in inputs {
            XCTAssertEqual(try APIKeyValidator.normalized(input), expected)
        }
    }

    func testAPIKeyValidatorReturnsEmptyStringForEmptyAndWhitespaceOnlyInput() throws {
        let inputs = [
            "",
            " ",
            "   \t  ",
            "\r\n\t\n",
            "\u{0085}\u{00A0}\u{2028}\u{2029}"
        ]

        for input in inputs {
            XCTAssertEqual(try APIKeyValidator.normalized(input), "")
        }
    }

    func testAPIKeyValidatorRejectsInternalControlCharacters() {
        let controlCharacters: [(name: String, value: String)] = [
            ("NUL", "\0"),
            ("TAB", "\t"),
            ("LF", "\n"),
            ("VT", "\u{000B}"),
            ("FF", "\u{000C}"),
            ("CR", "\r"),
            ("CRLF", "\r\n"),
            ("US", "\u{001F}"),
            ("DEL", "\u{007F}"),
            ("NEL", "\u{0085}"),
            ("C1_APC", "\u{009F}")
        ]

        for (name, control) in controlCharacters {
            let candidate = "left\(control)right"
            XCTAssertThrowsError(
                try APIKeyValidator.normalized(candidate),
                "Expected invalidAPIKey for internal \(name)"
            ) { error in
                XCTAssertEqual(error as? APIError, .invalidAPIKey)
            }
        }
    }

    func testAPIKeyValidatorRejectsStandaloneNonWhitespaceControlCharacters() {
        let candidates = ["\0", "\u{001F}", "\u{007F}", "\u{009F}"]

        for candidate in candidates {
            XCTAssertThrowsError(try APIKeyValidator.normalized(candidate)) { error in
                XCTAssertEqual(error as? APIError, .invalidAPIKey)
            }
        }
    }

    func testAPIKeyValidatorAllowsPunctuationAndUnicodeNonControlCharacters() throws {
        let validKeys = [
            "test-key_123.abc/def:ghi+jkl=mno",
            "prefix~part@host!v1$2",
            "пример-ключа-42",
            "ключ-αβγ-7"
        ]

        for key in validKeys {
            XCTAssertEqual(try APIKeyValidator.normalized("  \(key)\n"), key)
        }
    }
}
