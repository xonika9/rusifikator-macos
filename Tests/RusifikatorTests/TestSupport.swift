import Foundation
import XCTest
@testable import Rusifikator

@MainActor
extension XCTestCase {
    func waitUntil(
        timeout: Duration = .seconds(2),
        _ condition: () async -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while true {
            if await condition() {
                return true
            }
            if ContinuousClock.now >= deadline {
                return false
            }
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    func allowLateResultsToArrive() async {
        try? await Task.sleep(for: .milliseconds(10))
    }
}

struct EmptyHistoryPersistence: HistoryPersisting {
    func load(maximumEntryCount: Int) async -> HistoryLoadResult { .loaded([]) }
    func persist(_ entries: [HistoryEntry], generation: Int) async throws {}
}

@MainActor
final class UnavailableLoginItemService: LoginItemServicing {
    var status: LoginItemController.Status { .unavailable }
    func register() throws {}
    func unregister() throws {}
    func openSystemSettings() {}
}

struct FixedKeyCredentialStore: AsyncCredentialStoring {
    let key: String

    init(key: String = "synthetic") {
        self.key = key
    }

    func apiKey(for providerURL: URL) async throws -> String? { key }
    func saveAPIKey(_ apiKey: String, for providerURL: URL, operation: CredentialWriteOperation) async throws {}
    func deleteAPIKey(operation: CredentialWriteOperation) async throws {}
}

@MainActor
final class RecordingClipboard: ClipboardService {
    var succeeds = true
    private(set) var values: [String] = []

    @discardableResult
    func copy(_ string: String) -> Bool {
        values.append(string)
        return succeeds
    }
}

@MainActor
struct AlwaysSuccessClipboard: ClipboardService {
    @discardableResult
    func copy(_ string: String) -> Bool { true }
}

struct ImmediateSuccessEditorAPI: EditorAPIClient {
    let result: String

    func clean(_ request: EditorRequest, onPreview: @escaping @Sendable (String) -> Void) async throws -> String {
        result
    }
}

final class RecordedNetworkDiagnostics: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [NetworkDiagnosticEvent] = []

    var events: [NetworkDiagnosticEvent] {
        lock.withLock { storage }
    }

    var messages: [String] {
        events.map(\.message)
    }

    func append(_ event: NetworkDiagnosticEvent) {
        lock.withLock {
            storage.append(event)
        }
    }
}
