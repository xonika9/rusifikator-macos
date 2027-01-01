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
        XCTAssertNil(editor.copyErrorMessage)
        XCTAssertEqual(clipboard.values, ["Полный очищенный текст"])
        XCTAssertEqual(editor.result, "Полный очищенный текст")

        clipboard.succeeds = false
        editor.copyResult()
        XCTAssertFalse(editor.copiedConfirmationVisible)
        XCTAssertEqual(editor.copyErrorMessage, CopyConfirmation.failedCopyMessage)
        XCTAssertEqual(clipboard.values, ["Полный очищенный текст", "Полный очищенный текст"])
        XCTAssertEqual(editor.result, "Полный очищенный текст")

        clipboard.succeeds = true
        editor.copyResult()
        XCTAssertTrue(editor.copiedConfirmationVisible)
        XCTAssertNil(editor.copyErrorMessage)
        XCTAssertEqual(clipboard.values.count, 3)
    }

    func testEditorCopyFailureMessageClearsWhenSourceChanges() async {
        let clipboard = RecordingClipboard()
        let clock = ManualNetworkClock()
        let editor = makeEditor(clipboard: clipboard, clock: clock)
        await submitAndWaitForSuccess(editor)

        clipboard.succeeds = false
        editor.copyResult()
        XCTAssertEqual(editor.copyErrorMessage, CopyConfirmation.failedCopyMessage)

        editor.source = "Другой исходник"
        XCTAssertNil(editor.copyErrorMessage)
        XCTAssertFalse(editor.copiedConfirmationVisible)
    }

    func testEditorCopyConfirmationExpiresAfterOnePointFiveSeconds() async {
        let clipboard = RecordingClipboard()
        let clock = ManualNetworkClock()
        let editor = makeEditor(clipboard: clipboard, clock: clock)
        await submitAndWaitForSuccess(editor)

        await waitForTimer(on: clock) {
            editor.copyResult()
        }
        XCTAssertTrue(editor.copiedConfirmationVisible)
        clock.advance(by: .milliseconds(1499))
        await allowLateResultsToArrive()
        XCTAssertTrue(editor.copiedConfirmationVisible)
        clock.advance(by: .milliseconds(1))
        let expired = await waitUntil { !editor.copiedConfirmationVisible }
        XCTAssertTrue(expired)
    }

    func testEditorRestartedCopyIsNotClearedByOlderConfirmationTimer() async {
        let clipboard = RecordingClipboard()
        let clock = ManualNetworkClock()
        let editor = makeEditor(clipboard: clipboard, clock: clock)
        await submitAndWaitForSuccess(editor)

        await waitForTimer(on: clock) {
            editor.copyResult()
        }
        clock.advance(by: .milliseconds(500))
        await waitForTimer(on: clock) {
            editor.copyResult()
        }
        clock.advance(by: .milliseconds(1000))
        await allowLateResultsToArrive()
        XCTAssertTrue(editor.copiedConfirmationVisible)
        clock.advance(by: .milliseconds(500))
        let expired = await waitUntil { !editor.copiedConfirmationVisible }
        XCTAssertTrue(expired)
    }

    // MARK: - History list surface

    func testCopyFailureMessageExpiresAutomaticallyAndDoesNotBlockLaterCopy() async {
        let clipboard = RecordingClipboard()
        let clock = ManualNetworkClock()
        let confirmation = CopyConfirmation(clipboard: clipboard, clock: clock)

        clipboard.succeeds = false
        let firstFailureCopied = await waitForTimer(on: clock) {
            confirmation.copy("Текст")
        }
        XCTAssertFalse(firstFailureCopied)
        XCTAssertEqual(confirmation.failureMessage, CopyConfirmation.failedCopyMessage)
        clock.advance(by: .milliseconds(1499))
        await allowLateResultsToArrive()
        XCTAssertEqual(confirmation.failureMessage, CopyConfirmation.failedCopyMessage)
        clock.advance(by: .milliseconds(1))
        let expired = await waitUntil { confirmation.failureMessage == nil }
        XCTAssertTrue(expired)

        clipboard.succeeds = false
        let secondFailureCopied = await waitForTimer(on: clock) {
            confirmation.copy("Текст")
        }
        XCTAssertFalse(secondFailureCopied)
        XCTAssertEqual(confirmation.failureMessage, CopyConfirmation.failedCopyMessage)
        clock.advance(by: .milliseconds(500))
        clipboard.succeeds = true
        let recoveryCopied = await waitForTimer(on: clock) {
            confirmation.copy("Текст")
        }
        XCTAssertTrue(recoveryCopied)
        XCTAssertNil(confirmation.failureMessage)
        clock.advance(by: .milliseconds(1000))
        await allowLateResultsToArrive()
        XCTAssertNotNil(confirmation.copiedID)
        XCTAssertNil(confirmation.failureMessage)
    }

    func testHistoryListCopyConfirmationRequiresSuccessAndClearsPreviousOnFailure() {
        let clipboard = RecordingClipboard()
        let clock = ManualNetworkClock()
        let confirmation = CopyConfirmation(clipboard: clipboard, clock: clock)
        let first = HistoryEntry(source: "Первый исходник", result: "Первый результат")
        let second = HistoryEntry(source: "Второй исходник", result: "Второй результат")

        clipboard.succeeds = true
        let firstCopied = confirmation.copy(first.result, id: first.id)
        XCTAssertTrue(firstCopied)
        XCTAssertEqual(confirmation.copiedID, first.id)
        XCTAssertNil(confirmation.failureMessage)
        XCTAssertEqual(clipboard.values, ["Первый результат"])

        clipboard.succeeds = false
        let secondCopied = confirmation.copy(second.result, id: second.id)
        XCTAssertFalse(secondCopied)
        XCTAssertNil(confirmation.copiedID)
        XCTAssertEqual(confirmation.failureMessage, CopyConfirmation.failedCopyMessage)
        XCTAssertEqual(clipboard.values, ["Первый результат", "Второй результат"])

        clipboard.succeeds = true
        confirmation.copy(second.result, id: second.id)
        XCTAssertEqual(confirmation.copiedID, second.id)
        XCTAssertNil(confirmation.failureMessage)
        XCTAssertEqual(clipboard.values.count, 3)
    }

    func testCopyFailureMessageIsLocalizedAndClearedExplicitly() {
        let clipboard = RecordingClipboard()
        clipboard.succeeds = false
        let confirmation = CopyConfirmation(clipboard: clipboard, clock: ManualNetworkClock())

        let copied = confirmation.copy("Текст")
        XCTAssertFalse(copied)
        XCTAssertNil(confirmation.copiedID)
        XCTAssertEqual(
            confirmation.failureMessage,
            "Не удалось скопировать текст в буфер обмена. Попробуй ещё раз."
        )

        confirmation.clear()
        XCTAssertNil(confirmation.failureMessage)
        XCTAssertNil(confirmation.copiedID)
    }

    func testHistoryListSwitchingEntryKeepsLatestConfirmationUntilItsOwnExpiration() async {
        let clipboard = RecordingClipboard()
        let clock = ManualNetworkClock()
        let confirmation = CopyConfirmation(clipboard: clipboard, clock: clock)
        let first = HistoryEntry(source: "Первый исходник", result: "Первый результат")
        let second = HistoryEntry(source: "Второй исходник", result: "Второй результат")

        await waitForTimer(on: clock) {
            confirmation.copy(first.result, id: first.id)
        }
        XCTAssertEqual(confirmation.copiedID, first.id)
        clock.advance(by: .milliseconds(500))
        await waitForTimer(on: clock) {
            confirmation.copy(second.result, id: second.id)
        }
        XCTAssertEqual(confirmation.copiedID, second.id)

        clock.advance(by: .milliseconds(1000))
        await allowLateResultsToArrive()
        XCTAssertEqual(confirmation.copiedID, second.id)
        clock.advance(by: .milliseconds(500))
        let expired = await waitUntil { confirmation.copiedID == nil }
        XCTAssertTrue(expired)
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

    @discardableResult
    private func waitForTimer<T>(
        on clock: ManualNetworkClock,
        after action: () -> T
    ) async -> T {
        let timerStarted = expectation(description: "Confirmation timer started")
        clock.onSleep = { timerStarted.fulfill() }
        defer { clock.onSleep = nil }
        let value = action()
        let result = await XCTWaiter().fulfillment(of: [timerStarted], timeout: 2)
        XCTAssertEqual(result, .completed, "Timed out waiting for confirmation timer to start")
        return value
    }

    private func submitAndWaitForSuccess(_ editor: EditorViewModel) async {
        editor.source = "Исходный текст"
        editor.submit(
            baseURL: URL(string: "https://example.invalid")!,
            model: "fixture"
        )
        let reached = await waitUntil { editor.state == .success }
        XCTAssertTrue(reached, "Timed out waiting for editor success state")
        XCTAssertEqual(editor.state, .success)
    }
}
