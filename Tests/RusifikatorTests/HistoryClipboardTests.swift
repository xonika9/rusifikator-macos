import Foundation
import XCTest
@testable import Rusifikator

@MainActor
final class HistoryClipboardTests: XCTestCase {
    // MARK: - Editor surface

    func testEditorCopyConfirmationAppearsOnlyAfterSuccessfulWriteAndClearsOnFailure() async {
        let clipboard = RecordingClipboard()
        let clock = ManualNetworkClock()
        let editor = makeEditor(clipboard: clipboard, clock: clock)
        await submitAndWaitForSuccess(editor)

        clipboard.succeeds = true
        editor.copyResult()
        XCTAssertTrue(editor.copiedConfirmationVisible)
        XCTAssertEqual(clipboard.values, ["Полный очищенный текст"])
        XCTAssertEqual(editor.result, "Полный очищенный текст")

        clipboard.succeeds = false
        editor.copyResult()
        XCTAssertFalse(editor.copiedConfirmationVisible)
        XCTAssertEqual(clipboard.values, ["Полный очищенный текст", "Полный очищенный текст"])
        XCTAssertEqual(editor.result, "Полный очищенный текст")

        clipboard.succeeds = true
        editor.copyResult()
        XCTAssertTrue(editor.copiedConfirmationVisible)
        XCTAssertEqual(clipboard.values.count, 3)
    }

    func testEditorCopyConfirmationExpiresAfterOnePointFiveSeconds() async {
        let clipboard = RecordingClipboard()
        let clock = ManualNetworkClock()
        let editor = makeEditor(clipboard: clipboard, clock: clock)
        await submitAndWaitForSuccess(editor)

        editor.copyResult()
        XCTAssertTrue(editor.copiedConfirmationVisible)
        clock.advance(by: .milliseconds(1499))
        await Task.yield()
        XCTAssertTrue(editor.copiedConfirmationVisible)
        clock.advance(by: .milliseconds(1))
        await waitUntilConfirmation { !editor.copiedConfirmationVisible }
    }

    func testEditorRestartedCopyIsNotClearedByOlderConfirmationTimer() async {
        let clipboard = RecordingClipboard()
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
        await waitUntilConfirmation { !editor.copiedConfirmationVisible }
    }

    // MARK: - History list surface

    func testHistoryListCopyConfirmationRequiresSuccessAndClearsPreviousOnFailure() {
        let clipboard = RecordingClipboard()
        let clock = ManualNetworkClock()
        let confirmation = CopyConfirmation(clipboard: clipboard, clock: clock)
        let first = HistoryEntry(source: "Первый исходник", result: "Первый результат")
        let second = HistoryEntry(source: "Второй исходник", result: "Второй результат")

        clipboard.succeeds = true
        confirmation.copy(first.result, id: first.id)
        XCTAssertEqual(confirmation.copiedID, first.id)
        XCTAssertEqual(clipboard.values, ["Первый результат"])

        clipboard.succeeds = false
        confirmation.copy(second.result, id: second.id)
        XCTAssertNil(confirmation.copiedID)
        XCTAssertEqual(clipboard.values, ["Первый результат", "Второй результат"])

        clipboard.succeeds = true
        confirmation.copy(second.result, id: second.id)
        XCTAssertEqual(confirmation.copiedID, second.id)
        XCTAssertEqual(clipboard.values.count, 3)
    }

    func testHistoryListSwitchingEntryKeepsLatestConfirmationUntilItsOwnExpiration() async {
        let clipboard = RecordingClipboard()
        let clock = ManualNetworkClock()
        let confirmation = CopyConfirmation(clipboard: clipboard, clock: clock)
        let first = HistoryEntry(source: "Первый исходник", result: "Первый результат")
        let second = HistoryEntry(source: "Второй исходник", result: "Второй результат")

        confirmation.copy(first.result, id: first.id)
        XCTAssertEqual(confirmation.copiedID, first.id)
        clock.advance(by: .milliseconds(500))
        confirmation.copy(second.result, id: second.id)
        XCTAssertEqual(confirmation.copiedID, second.id)

        clock.advance(by: .milliseconds(1000))
        await Task.yield()
        XCTAssertEqual(confirmation.copiedID, second.id)
        clock.advance(by: .milliseconds(500))
        await waitUntilConfirmation { confirmation.copiedID == nil }
    }

    // MARK: - History detail surface

    func testHistoryDetailCopyConfirmationExpiresAndIgnoresOlderTimer() async {
        let clipboard = RecordingClipboard()
        let clock = ManualNetworkClock()
        let confirmation = CopyConfirmation(clipboard: clipboard, clock: clock)
        let entry = HistoryEntry(source: "Исходник", result: "Готовый результат")

        confirmation.copy(entry.result, id: entry.id)
        clock.advance(by: .milliseconds(1499))
        await Task.yield()
        XCTAssertEqual(confirmation.copiedID, entry.id)
        clock.advance(by: .milliseconds(1))
        await waitUntilConfirmation { confirmation.copiedID == nil }

        confirmation.copy(entry.result, id: entry.id)
        clock.advance(by: .milliseconds(500))
        confirmation.copy(entry.result, id: entry.id)
        clock.advance(by: .milliseconds(1000))
        await Task.yield()
        XCTAssertEqual(confirmation.copiedID, entry.id)
        clock.advance(by: .milliseconds(500))
        await waitUntilConfirmation { confirmation.copiedID == nil }
    }

    private func makeEditor(
        clipboard: RecordingClipboard,
        clock: ManualNetworkClock
    ) -> EditorViewModel {
        EditorViewModel(
            apiClient: ImmediateSuccessEditorAPI(result: "Полный очищенный текст"),
            credentials: FixedKeyCredentialStore(),
            clipboard: clipboard,
            clock: clock
        )
    }

    private func submitAndWaitForSuccess(_ editor: EditorViewModel) async {
        editor.source = "Исходный текст"
        editor.submit(
            baseURL: URL(string: "https://example.invalid")!,
            model: "fixture"
        )
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while editor.state != .success && ContinuousClock.now < deadline {
            await Task.yield()
        }
        XCTAssertEqual(editor.state, .success)
    }

    private func waitUntilConfirmation(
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
