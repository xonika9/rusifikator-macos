import Foundation
import XCTest
@testable import Rusifikator

@MainActor
final class HistoryClipboardTests: XCTestCase {
    // MARK: - Editor surface

    func testEditorCopyConfirmationAppearsOnlyAfterSuccessfulWriteAndClearsOnFailure() async {
        let clipboard = HistoryClipboardFake()
        let clock = ManualNetworkClock()
        let editor = makeEditor(clipboard: clipboard, clock: clock)
        await submitAndWaitForSuccess(editor)

        clipboard.succeeds = true
        editor.copyResult()
        XCTAssertTrue(editor.copiedConfirmationVisible)
        XCTAssertEqual(clipboard.copiedTexts, ["Полный очищенный текст"])
        XCTAssertEqual(editor.result, "Полный очищенный текст")

        clipboard.succeeds = false
        editor.copyResult()
        XCTAssertFalse(editor.copiedConfirmationVisible)
        XCTAssertEqual(clipboard.copiedTexts, ["Полный очищенный текст", "Полный очищенный текст"])
        XCTAssertEqual(editor.result, "Полный очищенный текст")

        clipboard.succeeds = true
        editor.copyResult()
        XCTAssertTrue(editor.copiedConfirmationVisible)
        XCTAssertEqual(clipboard.copiedTexts.count, 3)
    }

    func testEditorCopyConfirmationExpiresAfterOnePointFiveSeconds() async {
        let clipboard = HistoryClipboardFake()
        let clock = ManualNetworkClock()
        let editor = makeEditor(clipboard: clipboard, clock: clock)
        await submitAndWaitForSuccess(editor)

        editor.copyResult()
        XCTAssertTrue(editor.copiedConfirmationVisible)
        clock.advance(by: .milliseconds(1499))
        await Task.yield()
        XCTAssertTrue(editor.copiedConfirmationVisible)
        clock.advance(by: .milliseconds(1))
        await waitUntil { !editor.copiedConfirmationVisible }
    }

    func testEditorRestartedCopyIsNotClearedByOlderConfirmationTimer() async {
        let clipboard = HistoryClipboardFake()
        let clock = ManualNetworkClock()
        let editor = makeEditor(clipboard: clipboard, clock: clock)
        await submitAndWaitForSuccess(editor)

        editor.copyResult()
        clock.advance(by: .milliseconds(500))
        editor.copyResult()
        clock.advance(by: .milliseconds(1000))
        await Task.yield()
        XCTAssertTrue(editor.copiedConfirmationVisible)
        clock.advance(by: .milliseconds(500))
        await waitUntil { !editor.copiedConfirmationVisible }
    }

    // MARK: - History list surface

    func testHistoryListCopyConfirmationRequiresSuccessAndClearsPreviousOnFailure() {
        let clipboard = HistoryClipboardFake()
        let clock = ManualNetworkClock()
        let confirmation = HistoryCopyConfirmation(clipboard: clipboard, clock: clock)
        let first = HistoryEntry(source: "Первый исходник", result: "Первый результат")
        let second = HistoryEntry(source: "Второй исходник", result: "Второй результат")

        clipboard.succeeds = true
        confirmation.copy(first)
        XCTAssertEqual(confirmation.copiedEntryID, first.id)
        XCTAssertEqual(clipboard.copiedTexts, ["Первый результат"])

        clipboard.succeeds = false
        confirmation.copy(second)
        XCTAssertNil(confirmation.copiedEntryID)
        XCTAssertEqual(clipboard.copiedTexts, ["Первый результат", "Второй результат"])

        clipboard.succeeds = true
        confirmation.copy(second)
        XCTAssertEqual(confirmation.copiedEntryID, second.id)
        XCTAssertEqual(clipboard.copiedTexts.count, 3)
    }

    func testHistoryListSwitchingEntryKeepsLatestConfirmationUntilItsOwnExpiration() async {
        let clipboard = HistoryClipboardFake()
        let clock = ManualNetworkClock()
        let confirmation = HistoryCopyConfirmation(clipboard: clipboard, clock: clock)
        let first = HistoryEntry(source: "Первый исходник", result: "Первый результат")
        let second = HistoryEntry(source: "Второй исходник", result: "Второй результат")

        confirmation.copy(first)
        XCTAssertEqual(confirmation.copiedEntryID, first.id)
        clock.advance(by: .milliseconds(500))
        confirmation.copy(second)
        XCTAssertEqual(confirmation.copiedEntryID, second.id)

        clock.advance(by: .milliseconds(1000))
        await Task.yield()
        XCTAssertEqual(confirmation.copiedEntryID, second.id)
        clock.advance(by: .milliseconds(500))
        await waitUntil { confirmation.copiedEntryID == nil }
    }

    func testHistoryListSwitchingEntryThenFailingClearsLatestConfirmation() {
        let clipboard = HistoryClipboardFake()
        let confirmation = HistoryCopyConfirmation(clipboard: clipboard)
        let first = HistoryEntry(source: "Первый исходник", result: "Первый результат")
        let second = HistoryEntry(source: "Второй исходник", result: "Второй результат")

        clipboard.succeeds = true
        confirmation.copy(first)
        clipboard.succeeds = true
        confirmation.copy(second)
        XCTAssertEqual(confirmation.copiedEntryID, second.id)

        clipboard.succeeds = false
        confirmation.copy(first)
        XCTAssertNil(confirmation.copiedEntryID)
    }

    // MARK: - History detail surface

    func testHistoryDetailCopyConfirmationRequiresSuccessAndClearsPreviousOnFailure() {
        let clipboard = HistoryClipboardFake()
        let clock = ManualNetworkClock()
        let confirmation = HistoryCopyConfirmation(clipboard: clipboard, clock: clock)
        let entry = HistoryEntry(source: "Исходник", result: "Готовый результат")

        clipboard.succeeds = true
        confirmation.copy(entry)
        XCTAssertEqual(confirmation.copiedEntryID, entry.id)
        XCTAssertEqual(clipboard.copiedTexts, ["Готовый результат"])

        clipboard.succeeds = false
        confirmation.copy(entry)
        XCTAssertNil(confirmation.copiedEntryID)
        XCTAssertEqual(clipboard.copiedTexts, ["Готовый результат", "Готовый результат"])

        clipboard.succeeds = true
        confirmation.copy(entry)
        XCTAssertEqual(confirmation.copiedEntryID, entry.id)
        XCTAssertEqual(clipboard.copiedTexts.count, 3)
    }

    func testHistoryDetailCopyConfirmationExpiresAndIgnoresOlderTimer() async {
        let clipboard = HistoryClipboardFake()
        let clock = ManualNetworkClock()
        let confirmation = HistoryCopyConfirmation(clipboard: clipboard, clock: clock)
        let entry = HistoryEntry(source: "Исходник", result: "Готовый результат")

        confirmation.copy(entry)
        clock.advance(by: .milliseconds(1499))
        await Task.yield()
        XCTAssertEqual(confirmation.copiedEntryID, entry.id)
        clock.advance(by: .milliseconds(1))
        await waitUntil { confirmation.copiedEntryID == nil }

        confirmation.copy(entry)
        clock.advance(by: .milliseconds(500))
        confirmation.copy(entry)
        clock.advance(by: .milliseconds(1000))
        await Task.yield()
        XCTAssertEqual(confirmation.copiedEntryID, entry.id)
        clock.advance(by: .milliseconds(500))
        await waitUntil { confirmation.copiedEntryID == nil }
    }

    private func makeEditor(
        clipboard: HistoryClipboardFake,
        clock: ManualNetworkClock
    ) -> EditorViewModel {
        EditorViewModel(
            apiClient: ImmediateEditorAPI(result: "Полный очищенный текст"),
            credentials: ImmediateEditorCredentials(),
            clipboard: clipboard,
            clock: clock
        )
    }

    private func submitAndWaitForSuccess(_ editor: EditorViewModel) async {
        editor.source = "Исходный текст"
        editor.submit(
            baseURL: URL(string: "https://example.invalid")!,
            model: "fixture",
            credentials: ImmediateEditorCredentials()
        )
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while editor.state != .success && ContinuousClock.now < deadline {
            await Task.yield()
        }
        XCTAssertEqual(editor.state, .success)
    }

    private func waitUntil(
        _ condition: @MainActor () -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !condition() && ContinuousClock.now < deadline {
            await Task.yield()
        }
        XCTAssertTrue(
            condition(),
            "Timed out waiting for expected copy confirmation state",
            file: file,
            line: line
        )
    }
}

private struct ImmediateEditorAPI: EditorAPIClient {
    let result: String

    func clean(_ request: EditorRequest) async throws -> String {
        result
    }

    func clean(
        _ request: EditorRequest,
        onPreview: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        result
    }
}

private struct ImmediateEditorCredentials: AsyncCredentialStoring {
    func apiKey(for providerURL: URL) async throws -> String? { "synthetic" }
    func saveAPIKey(_ apiKey: String, for providerURL: URL, operation: CredentialWriteOperation) async throws {}
    func deleteAPIKey(operation: CredentialWriteOperation) async throws {}
}

@MainActor
private final class HistoryClipboardFake: ClipboardService {
    var succeeds = true
    private(set) var copiedTexts: [String] = []

    @discardableResult
    func copy(_ string: String) -> Bool {
        copiedTexts.append(string)
        return succeeds
    }
}
