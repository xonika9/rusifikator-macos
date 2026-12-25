import Foundation
import Security
import XCTest
@testable import Rusifikator

final class CredentialStoreTests: XCTestCase {
    private var store: KeychainCredentialStore!

    static func shouldUseLiveKeychain(environment: [String: String]) -> Bool {
        environment["RUSIFIKATOR_TEST_LIVE_KEYCHAIN"] == "1"
            && environment["RUSIFIKATOR_TEST_IN_MEMORY_KEYCHAIN"] != "1"
    }

    override func setUpWithError() throws {
        guard Self.shouldUseLiveKeychain(environment: ProcessInfo.processInfo.environment) else {
            store = makeStore(FailingKeychainBackend())
            return
        }
        let suffix = UUID().uuidString
        store = KeychainCredentialStore(
            service: "dev.gotacat.Rusifikator.tests.\(suffix)",
            apiKeyAccount: "provider-api-key-\(suffix)",
            originAccount: "provider-origin-\(suffix)"
        )
        try store.deleteAPIKey()
    }

    override func tearDownWithError() throws {
        try store.deleteAPIKey()
        store = nil
    }

    func testKeychainSelectionDefaultsToInMemoryAndKeepsInMemoryOverridePrecedence() {
        XCTAssertFalse(Self.shouldUseLiveKeychain(environment: [:]))
        XCTAssertFalse(
            Self.shouldUseLiveKeychain(
                environment: ["RUSIFIKATOR_TEST_IN_MEMORY_KEYCHAIN": "1"]
            )
        )
        XCTAssertTrue(
            Self.shouldUseLiveKeychain(
                environment: ["RUSIFIKATOR_TEST_LIVE_KEYCHAIN": "1"]
            )
        )
        XCTAssertFalse(
            Self.shouldUseLiveKeychain(
                environment: [
                    "RUSIFIKATOR_TEST_LIVE_KEYCHAIN": "1",
                    "RUSIFIKATOR_TEST_IN_MEMORY_KEYCHAIN": "1"
                ]
            )
        )
    }

    func testKeychainCreatesReadsUpdatesAndDeletesKey() throws {
        let providerURL = try XCTUnwrap(URL(string: "https://liteapi.gotacat.dev/v1"))

        XCTAssertNil(try store.apiKey(for: providerURL))

        try store.saveAPIKey("first-secret", for: providerURL)
        XCTAssertEqual(try store.apiKey(for: providerURL), "first-secret")

        try store.saveAPIKey("updated-secret", for: providerURL)
        XCTAssertEqual(try store.apiKey(for: providerURL), "updated-secret")

        try store.deleteAPIKey()
        XCTAssertNil(try store.apiKey(for: providerURL))
    }

    func testDifferentOriginCannotReadSavedKey() throws {
        let trustedURL = try XCTUnwrap(URL(string: "https://liteapi.gotacat.dev/v1"))
        let substitutedURL = try XCTUnwrap(URL(string: "https://attacker.example/v1"))
        try store.saveAPIKey("must-not-leak", for: trustedURL)

        XCTAssertThrowsError(try store.apiKey(for: substitutedURL)) { error in
            XCTAssertEqual(error as? CredentialStoreError, .providerOriginMismatch)
            XCTAssertFalse(error.localizedDescription.contains("must-not-leak"))
        }
    }

    func testPathChangesWithinSameOriginKeepKeyAvailable() throws {
        let savedURL = try XCTUnwrap(URL(string: "https://liteapi.gotacat.dev/"))
        let changedPathURL = try XCTUnwrap(URL(string: "https://liteapi.gotacat.dev/v1/chat/completions"))
        try store.saveAPIKey("same-origin-secret", for: savedURL)

        XCTAssertEqual(try store.apiKey(for: changedPathURL), "same-origin-secret")
    }

    func testInvalidProviderOriginsAreRejectedWithoutExposingSecret() throws {
        let invalidURLs = [
            "http://liteapi.gotacat.dev/",
            "https://example.com:0/v1",
            "https://example.com:65536/v1",
            "https://example.com:999999999999999999999/v1",
            "https://example.com:/v1",
            "https://@example.com/v1",
            "https://example.com%00.evil/v1",
            "https://example.com%2f.evil/v1",
            "https://[not-an-ip]/v1"
        ]

        for raw in invalidURLs {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertThrowsError(
                try store.saveAPIKey("private-value", for: url),
                raw
            ) { error in
                XCTAssertEqual(error as? CredentialStoreError, .invalidProviderOrigin, raw)
                XCTAssertFalse(error.localizedDescription.contains("private-value"), raw)
            }
            XCTAssertThrowsError(try store.apiKey(for: url), raw) { error in
                XCTAssertEqual(error as? CredentialStoreError, .invalidProviderOrigin, raw)
            }
        }
    }

    func testIPv6ProviderOriginKeepsSavedKeyBoundToSameOrigin() throws {
        let implicit = try XCTUnwrap(URL(string: "https://[2001:db8::1]/v1"))
        let explicit = try XCTUnwrap(
            URL(string: "https://[2001:DB8::1]:443/chat/completions")
        )
        let otherPort = try XCTUnwrap(URL(string: "https://[2001:db8::1]:8443/v1"))
        try store.saveAPIKey("ipv6-secret", for: implicit)

        XCTAssertEqual(try store.apiKey(for: explicit), "ipv6-secret")
        XCTAssertThrowsError(try store.apiKey(for: otherPort)) { error in
            XCTAssertEqual(error as? CredentialStoreError, .providerOriginMismatch)
        }
    }

    func testPartialSaveFailureRestoresPreviousKeyAndOrigin() throws {
        let backend = FailingKeychainBackend()
        let store = KeychainCredentialStore(
            service: "test-service",
            apiKeyAccount: "test-key",
            originAccount: "test-origin",
            backend: backend
        )
        let previousURL = try XCTUnwrap(URL(string: "https://trusted.example/v1"))
        let replacementURL = try XCTUnwrap(URL(string: "https://replacement.example/v1"))
        try store.saveAPIKey("previous-secret", for: previousURL)

        backend.failNextUpsert(for: "test-origin")

        XCTAssertThrowsError(
            try store.saveAPIKey("replacement-secret", for: replacementURL)
        ) { error in
            XCTAssertEqual(
                error as? FailingKeychainBackend.Failure,
                .injected
            )
        }
        XCTAssertEqual(try store.apiKey(for: previousURL), "previous-secret")
        XCTAssertThrowsError(try store.apiKey(for: replacementURL)) { error in
            XCTAssertEqual(error as? CredentialStoreError, .providerOriginMismatch)
        }

        let fresh = KeychainCredentialStore(
            service: "test-service",
            apiKeyAccount: "test-key",
            originAccount: "test-origin",
            backend: backend
        )
        XCTAssertEqual(try fresh.apiKey(for: previousURL), "previous-secret")
    }

    func testDoubleWriteFailureNeverReturnsCrossOriginKeyAtAnyStep() throws {
        let backend = FailingKeychainBackend()
        let previousURL = try XCTUnwrap(URL(string: "https://trusted.example/v1"))
        let replacementURL = try XCTUnwrap(URL(string: "https://replacement.example/v1"))
        let store = makeStore(backend)
        try store.saveAPIKey("previous-secret", for: previousURL)
        backend.resetSnapshots()

        backend.failUpserts(for: ["test-origin", "test-key"])

        XCTAssertThrowsError(
            try store.saveAPIKey("replacement-secret", for: replacementURL)
        )
        XCTAssertFalse(backend.snapshots.isEmpty)

        for (index, snapshot) in backend.snapshots.enumerated() {
            let fresh = makeStore(FailingKeychainBackend(values: snapshot))
            assertOnlyConsistentKey(
                fresh,
                previousURL: previousURL,
                replacementURL: replacementURL,
                context: "snapshot \(index)"
            )
        }

        let finalStore = makeStore(FailingKeychainBackend(values: backend.snapshot))
        XCTAssertThrowsError(try finalStore.apiKey(for: previousURL)) { error in
            XCTAssertEqual(error as? CredentialStoreError, .providerOriginMismatch)
        }
        XCTAssertThrowsError(try finalStore.apiKey(for: replacementURL)) { error in
            XCTAssertEqual(error as? CredentialStoreError, .providerOriginMismatch)
        }
    }

    func testLegacyRawKeyAndOriginPairRemainsReadable() throws {
        let backend = FailingKeychainBackend()
        let providerURL = try XCTUnwrap(URL(string: "https://legacy.example/v1"))
        backend.seed(
            "legacy-secret",
            account: "test-key",
            service: "test-service"
        )
        backend.seed(
            "https://legacy.example",
            account: "test-origin",
            service: "test-service"
        )

        XCTAssertEqual(try makeStore(backend).apiKey(for: providerURL), "legacy-secret")
    }

    func testDeleteKeyFailureKeepsOriginBindingIntact() throws {
        let backend = FailingKeychainBackend()
        let store = makeStore(backend)
        let providerURL = try XCTUnwrap(URL(string: "https://trusted.example/v1"))
        let otherURL = try XCTUnwrap(URL(string: "https://other.example/v1"))
        try store.saveAPIKey("bound-secret", for: providerURL)

        backend.failNextDelete(for: "test-key")

        XCTAssertThrowsError(try store.deleteAPIKey()) { error in
            XCTAssertEqual(error as? FailingKeychainBackend.Failure, .injected)
        }
        XCTAssertEqual(try store.apiKey(for: providerURL), "bound-secret")
        XCTAssertThrowsError(try store.apiKey(for: otherURL)) { error in
            XCTAssertEqual(error as? CredentialStoreError, .providerOriginMismatch)
        }
    }

    func testOriginDeletionFailureAfterKeyDeletionThrowsPartialKeyDeletionAndAllowsRetry() throws {
        let backend = FailingKeychainBackend()
        let store = makeStore(backend)
        let providerURL = try XCTUnwrap(URL(string: "https://trusted.example/v1"))
        try store.saveAPIKey("bound-secret", for: providerURL)

        backend.failNextDelete(for: "test-origin")

        XCTAssertThrowsError(try store.deleteAPIKey()) { error in
            XCTAssertEqual(error as? CredentialStoreError, .partialKeyDeletion)
        }
        XCTAssertNil(try store.apiKey(for: providerURL))

        XCTAssertNoThrow(try store.deleteAPIKey())
        XCTAssertTrue(backend.snapshot.isEmpty)
    }

    func testIDNProviderHostsAcceptLettersAndRejectSymbols() throws {
        let backend = FailingKeychainBackend()
        let store = makeStore(backend)
        let cyrillicURL = try XCTUnwrap(URL(string: "https://пример.рф/v1"))
        try store.saveAPIKey("idn-secret", for: cyrillicURL)
        XCTAssertEqual(try store.apiKey(for: cyrillicURL), "idn-secret")

        let symbolURL = try XCTUnwrap(URL(string: "https://тест★.рф/v1"))
        XCTAssertThrowsError(try store.saveAPIKey("idn-secret", for: symbolURL)) { error in
            XCTAssertEqual(error as? CredentialStoreError, .invalidProviderOrigin)
        }
    }

    private func makeStore(_ backend: FailingKeychainBackend) -> KeychainCredentialStore {
        KeychainCredentialStore(
            service: "test-service",
            apiKeyAccount: "test-key",
            originAccount: "test-origin",
            backend: backend
        )
    }

    private func assertOnlyConsistentKey(
        _ store: KeychainCredentialStore,
        previousURL: URL,
        replacementURL: URL,
        context: String
    ) {
        if let key = try? store.apiKey(for: previousURL) {
            XCTAssertEqual(key, "previous-secret", context)
        }
        if let key = try? store.apiKey(for: replacementURL) {
            XCTAssertEqual(key, "replacement-secret", context)
        }
    }
}

private final class FailingKeychainBackend: KeychainBackend {
    enum Failure: Error, Equatable {
        case injected
    }

    private var values: [String: Data]
    private var failingUpserts: [String] = []
    private var failingDeletes: [String] = []
    private var recordedSnapshots: [[String: Data]] = []

    init(values: [String: Data] = [:]) {
        self.values = values
    }

    var snapshot: [String: Data] { values }
    var snapshots: [[String: Data]] { recordedSnapshots }

    func resetSnapshots() {
        recordedSnapshots = []
    }

    func seed(_ value: String, account: String, service: String) {
        values[key(service: service, account: account)] = Data(value.utf8)
    }

    func failNextUpsert(for account: String) {
        failingUpserts.append(account)
    }

    func failUpserts(for accounts: [String]) {
        failingUpserts.append(contentsOf: accounts)
    }

    func failNextDelete(for account: String) {
        failingDeletes.append(account)
    }

    func readValue(service: String, account: String) throws -> Data? {
        values[key(service: service, account: account)]
    }

    func upsert(_ data: Data, service: String, account: String) throws {
        recordedSnapshots.append(values)
        if failingUpserts.first == account {
            failingUpserts.removeFirst()
            throw Failure.injected
        }
        values[key(service: service, account: account)] = data
        recordedSnapshots.append(values)
    }

    func deleteValue(service: String, account: String) throws {
        recordedSnapshots.append(values)
        if failingDeletes.first == account {
            failingDeletes.removeFirst()
            throw Failure.injected
        }
        values.removeValue(forKey: key(service: service, account: account))
        recordedSnapshots.append(values)
    }

    private func key(service: String, account: String) -> String {
        "\(service)\u{0}\(account)"
    }
}
