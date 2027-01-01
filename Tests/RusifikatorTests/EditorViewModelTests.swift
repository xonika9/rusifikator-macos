import Foundation
import Observation
import Synchronization
import XCTest
@testable import Rusifikator

@MainActor
final class EditorViewModelTests: XCTestCase {
    private let baseURL = URL(string: "https://example.com")!

    func testInitialAndWhitespaceOnlySourceStayEmptyAndCannotSubmit() {
        let client = ControlledEditorAPIClient()
        let model = makeModel(client: client)

        XCTAssertEqual(model.state, .empty)
        XCTAssertFalse(model.canSubmit)
        XCTAssertFalse(model.canCancel)
        XCTAssertFalse(model.canCopy)

        model.source = " \n\t "
        model.submit(
            baseURL: baseURL,
            model: "model",
            systemPrompt: "system"
        )

        XCTAssertEqual(model.state, .empty)
        XCTAssertFalse(model.canSubmit)
    }

    func testSourceTransitionsBetweenEmptyAndReady() {
        let model = makeModel(client: ControlledEditorAPIClient())

        model.source = "Расшифровка"
        XCTAssertEqual(model.state, .ready)
        XCTAssertTrue(model.canSubmit)

        model.source = ""
        XCTAssertEqual(model.state, .empty)
        XCTAssertFalse(model.canSubmit)
    }

    func testSubmitUsesImmutableSnapshotAndRejectsSecondSubmitWhileLoading() async {
        let client = ControlledEditorAPIClient()
        let model = makeModel(client: client, credentials: FixedKeyCredentialStore(key: "first-key"))
        model.source = "Первый текст"

        model.submit(
            baseURL: baseURL,
            model: "first-model",
            partialPreviewEnabled: true,
            systemPrompt: "first-system"
        )
        model.submit(
            baseURL: URL(string: "https://second.example")!,
            model: "second-model",
            systemPrompt: "second-system"
        )

        guard await waitForCallCount(1, client: client) else { return }
        let calls = await client.recordedCalls()

        XCTAssertEqual(model.state, .loading)
        XCTAssertFalse(model.canSubmit)
        XCTAssertTrue(model.canCancel)
        XCTAssertFalse(model.isSourceEditable)
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls[0].source, "Первый текст")
        XCTAssertEqual(calls[0].baseURL, baseURL)
        XCTAssertEqual(calls[0].model, "first-model")
        XCTAssertTrue(calls[0].partialPreviewEnabled)
        XCTAssertEqual(calls[0].apiKey, "first-key")
        XCTAssertEqual(calls[0].systemPrompt, "first-system")

        await client.succeed(call: 0, with: "Готово")
        guard await waitForState(.success, model: model) else { return }
    }

    func testSuccessPublishesOnlyCurrentResult() async {
        let client = ControlledEditorAPIClient()
        let history = HistoryRecorderSpy()
        let model = makeModel(client: client, history: history)
        model.source = "Исходник"

        model.submit(
            baseURL: baseURL,
            model: "model",
            systemPrompt: "system"
        )
        guard await waitForCallCount(1, client: client) else { return }
        await client.succeed(call: 0, with: "Готовый текст")
        guard await waitForState(.success, model: model) else { return }

        XCTAssertEqual(model.source, "Исходник")
        XCTAssertEqual(model.result, "Готовый текст")
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.canCopy)
        XCTAssertTrue(model.canSubmit)
        XCTAssertFalse(model.canCancel)
        XCTAssertTrue(model.isSourceEditable)
        XCTAssertEqual(history.entries, [
            .init(source: "Исходник", result: "Готовый текст")
        ])
    }

    func testErrorRetainsSourceAndEditingRemovesStaleError() async {
        let client = ControlledEditorAPIClient()
        let history = HistoryRecorderSpy()
        let model = makeModel(client: client, history: history)
        model.source = "Исходник"

        model.submit(
            baseURL: baseURL,
            model: "model",
            systemPrompt: "system"
        )
        guard await waitForCallCount(1, client: client) else { return }
        await client.fail(call: 0, with: APIError.rateLimited)
        guard await waitForState(.error, model: model) else { return }

        XCTAssertEqual(model.source, "Исходник")
        XCTAssertEqual(
            model.errorMessage,
            APIError.rateLimited.localizedDescription
        )
        XCTAssertNil(model.result)
        XCTAssertTrue(model.canSubmit)
        XCTAssertTrue(history.entries.isEmpty)

        model.source = "Исправленный исходник"

        XCTAssertEqual(model.state, .ready)
        XCTAssertNil(model.errorMessage)
        XCTAssertNil(model.result)
    }

    func testUnknownLocalizedErrorDoesNotReachUserMessage() async {
        let client = ControlledEditorAPIClient()
        let model = makeModel(client: client)
        model.source = "Исходник"

        model.submit(
            baseURL: baseURL,
            model: "model",
            systemPrompt: "system"
        )
        guard await waitForCallCount(1, client: client) else { return }
        await client.fail(call: 0, with: SecretLocalizedError())
        guard await waitForState(.error, model: model) else { return }

        XCTAssertEqual(
            model.errorMessage,
            "Не удалось обработать текст. Попробуй ещё раз."
        )
        XCTAssertFalse(model.errorMessage?.contains("must-not-leak") ?? true)
    }

    func testIncompleteJSONResponseNeverCopiesRecordsHistoryOrRetries() async {
        defer { URLProtocolStub.reset() }
        let cases = [
            ("length", #"{"choices":[{"index":0,"finish_reason":"length","message":{"content":"TRUNCATED RESULT"}}]}"#),
            ("content_filter", #"{"choices":[{"index":0,"finish_reason":"content_filter","message":{"content":"FILTERED RESULT"}}]}"#),
            ("max_tokens", #"{"choices":[{"index":0,"finish_reason":"max_tokens","message":{"content":"INCOMPLETE RESULT"}}]}"#),
            ("null-content", #"{"choices":[{"index":0,"finish_reason":"stop","message":{"content":null}}]}"#)
        ]
        for partialPreviewEnabled in [false, true] {
            let expectedError = partialPreviewEnabled ? APIError.invalidStreamingResponse : APIError.invalidResponse
            for (label, body) in cases {
                URLProtocolStub.reset()
                let counter = LockedRequestCounter()
                URLProtocolStub.handler = { @Sendable _ in
                    counter.increment()
                    return .json(body)
                }
                let clipboard = RecordingClipboard()
                let history = HistoryRecorderSpy()
                let client = OpenAICompatibleClient(protocolClasses: [URLProtocolStub.self])
                let model = EditorViewModel(
                    apiClient: OpenAIEditorAPIClient(client: client),
                    credentials: FixedKeyCredentialStore(key: "key"),
                    clipboard: clipboard,
                    history: history
                )
                model.source = "Исходник"
                model.submit(
                    baseURL: baseURL,
                    model: "model",
                    partialPreviewEnabled: partialPreviewEnabled
                )

                _ = await waitUntil { model.state == .error }
                XCTAssertEqual(model.state, .error, label)
                XCTAssertNil(model.result, label)
                XCTAssertFalse(model.canCopy, label)
                model.copyResult()
                XCTAssertTrue(clipboard.values.isEmpty, label)
                XCTAssertTrue(history.entries.isEmpty, label)
                XCTAssertEqual(counter.count, 1, label)
                XCTAssertEqual(model.errorMessage, expectedError.localizedDescription, label)
                XCTAssertFalse(model.errorMessage?.contains(label) ?? true, label)
                XCTAssertFalse(model.errorMessage?.contains("RESULT") ?? true, label)
            }
        }
    }

    func testEditingAfterSuccessRemovesStaleResult() async {
        let client = ControlledEditorAPIClient()
        let model = makeModel(client: client)
        model.source = "Исходник"

        model.submit(
            baseURL: baseURL,
            model: "model",
            systemPrompt: "system"
        )
        guard await waitForCallCount(1, client: client) else { return }
        await client.succeed(call: 0, with: "Результат")
        guard await waitForState(.success, model: model) else { return }

        model.source = "Новый исходник"

        XCTAssertEqual(model.state, .ready)
        XCTAssertNil(model.result)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.canCopy)
    }

    func testCancelRetainsSourceAndIgnoresLateSuccess() async {
        let client = ControlledEditorAPIClient()
        let history = HistoryRecorderSpy()
        let model = makeModel(client: client, history: history)
        model.source = "Не удалять"

        model.submit(
            baseURL: baseURL,
            model: "model",
            systemPrompt: "system"
        )
        guard await waitForCallCount(1, client: client) else { return }
        model.cancel()

        XCTAssertEqual(model.state, .cancelled)
        XCTAssertEqual(model.source, "Не удалять")
        XCTAssertNil(model.result)
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.canSubmit)

        await client.succeed(call: 0, with: "Запоздалый ответ")
        await allowLateResultsToArrive()

        XCTAssertEqual(model.state, .cancelled)
        XCTAssertNil(model.result)
        XCTAssertTrue(history.entries.isEmpty)
    }

    func testClearDuringLoadingStaysCompletelyEmptyAfterLateResponse() async {
        let client = ControlledEditorAPIClient()
        let model = makeModel(client: client)
        model.source = "Секретный исходник"

        model.submit(
            baseURL: baseURL,
            model: "model",
            systemPrompt: "system"
        )
        guard await waitForCallCount(1, client: client) else { return }
        model.clear()

        XCTAssertEqual(model.state, .empty)
        XCTAssertEqual(model.source, "")
        XCTAssertNil(model.result)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.copiedConfirmationVisible)

        await client.succeed(call: 0, with: "Запоздалый результат")
        await allowLateResultsToArrive()

        XCTAssertEqual(model.state, .empty)
        XCTAssertEqual(model.source, "")
        XCTAssertNil(model.result)
        XCTAssertNil(model.errorMessage)
    }

    func testRetryCreatesFreshIndependentRequest() async {
        let client = ControlledEditorAPIClient()
        let model = makeModel(client: client)
        model.source = "Первая версия"

        model.submit(
            baseURL: baseURL,
            model: "model-a",
            systemPrompt: "system-a"
        )
        guard await waitForCallCount(1, client: client) else { return }
        await client.fail(
            call: 0,
            with: APIError.transport(requestCode: "A1B2C3D4")
        )
        guard await waitForState(.error, model: model) else { return }

        model.source = "Вторая версия"
        model.submit(
            baseURL: URL(string: "https://other.example/v1")!,
            model: "model-b",
            systemPrompt: "system-b"
        )
        guard await waitForCallCount(2, client: client) else { return }
        await client.succeed(call: 1, with: "Второй результат")
        guard await waitForState(.success, model: model) else { return }

        let calls = await client.recordedCalls()
        XCTAssertEqual(calls.count, 2)
        XCTAssertNotEqual(calls[0].id, calls[1].id)
        XCTAssertEqual(calls.map(\.source), ["Первая версия", "Вторая версия"])
        XCTAssertEqual(calls[1].model, "model-b")
        XCTAssertEqual(model.result, "Второй результат")
        XCTAssertFalse(calls[1].source.contains("Первая версия"))
        XCTAssertFalse(calls[1].source.contains("Первый результат"))
    }

    func testLateFirstCallCannotOverwriteCompletedSecondCall() async {
        let client = ControlledEditorAPIClient()
        let model = makeModel(client: client)
        model.source = "Первый"

        model.submit(
            baseURL: baseURL,
            model: "model",
            systemPrompt: "system"
        )
        guard await waitForCallCount(1, client: client) else { return }
        model.cancel()

        model.source = "Второй"
        model.submit(
            baseURL: baseURL,
            model: "model",
            systemPrompt: "system"
        )
        guard await waitForCallCount(2, client: client) else { return }
        await client.succeed(call: 1, with: "Актуальный")
        guard await waitForState(.success, model: model) else { return }

        await client.succeed(call: 0, with: "Устаревший")
        await allowLateResultsToArrive()

        XCTAssertEqual(model.state, .success)
        XCTAssertEqual(model.source, "Второй")
        XCTAssertEqual(model.result, "Актуальный")
    }

    func testClearResetsSuccessAndCancelledStates() async {
        let client = ControlledEditorAPIClient()
        let model = makeModel(client: client)
        model.source = "Исходник"
        model.submit(
            baseURL: baseURL,
            model: "model",
            systemPrompt: "system"
        )
        guard await waitForCallCount(1, client: client) else { return }
        await client.succeed(call: 0, with: "Результат")
        guard await waitForState(.success, model: model) else { return }

        model.clear()

        XCTAssertEqual(model.state, .empty)
        XCTAssertEqual(model.source, "")
        XCTAssertNil(model.result)
        XCTAssertNil(model.errorMessage)

        model.source = "Ещё исходник"
        model.submit(
            baseURL: baseURL,
            model: "model",
            systemPrompt: "system"
        )
        guard await waitForCallCount(2, client: client) else { return }
        model.cancel()
        model.clear()

        XCTAssertEqual(model.state, .empty)
        XCTAssertEqual(model.source, "")

        await client.succeed(call: 1, with: "Запоздалый результат")
        await allowLateResultsToArrive()
        XCTAssertEqual(model.state, .empty)
    }

    // MARK: - Cleanup after two minutes of hidden time

    func testShortlyHiddenPopoverKeepsEditorContent() {
        let clock = TestClock()
        let model = makeModel(client: ControlledEditorAPIClient(), clock: clock)
        model.source = "Черновик"

        model.popoverDidHide()
        clock.advance(by: 119)
        model.popoverWillShow()

        XCTAssertEqual(model.source, "Черновик")
        XCTAssertEqual(model.state, .ready)
        XCTAssertFalse(model.idleResetIsPending)
    }

    func testTwoMinutesOfHiddenTimeClearEditorWithoutTouchingHistory() async {
        let client = ControlledEditorAPIClient()
        let history = HistoryRecorderSpy()
        let clock = TestClock()
        let clocked = makeModel(client: client, history: history, clock: clock)

        clocked.source = "Расшифровка"
        clocked.submit(
            baseURL: baseURL,
            model: "model",
            systemPrompt: "system"
        )
        guard await waitForCallCount(1, client: client) else { return }
        await client.succeed(call: 0, with: "Результат")
        guard await waitForState(.success, model: clocked) else { return }
        clocked.copyResult()

        clocked.popoverDidHide()
        clock.advance(by: 120)
        clocked.popoverWillShow()

        XCTAssertEqual(clocked.source, "")
        XCTAssertNil(clocked.result)
        XCTAssertNil(clocked.errorMessage)
        XCTAssertFalse(clocked.copiedConfirmationVisible)
        XCTAssertEqual(clocked.state, .empty)
        XCTAssertEqual(
            history.entries,
            [.init(source: "Расшифровка", result: "Результат")]
        )
    }

    func testErrorMarkerIsClearedTogetherWithTheText() async {
        let client = ControlledEditorAPIClient()
        let clock = TestClock()
        let model = makeModel(client: client, clock: clock)
        model.source = "Исходник"
        model.submit(
            baseURL: baseURL,
            model: "model",
            systemPrompt: "system"
        )
        guard await waitForCallCount(1, client: client) else { return }
        await client.fail(
            call: 0,
            with: APIError.transport(requestCode: "A1B2C3D4")
        )
        guard await waitForState(.error, model: model) else { return }

        model.popoverDidHide()
        clock.advance(by: 120)
        model.popoverWillShow()

        XCTAssertEqual(model.state, .empty)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.source, "")
    }

    func testWaitingPeriodRestartsAfterEachClosing() {
        let clock = TestClock()
        let model = makeModel(client: ControlledEditorAPIClient(), clock: clock)
        model.source = "Черновик"

        model.popoverDidHide()
        clock.advance(by: 150)
        model.popoverWillShow()
        XCTAssertEqual(model.source, "")

        model.source = "Следующий черновик"
        model.popoverDidHide()
        clock.advance(by: 30)
        model.popoverWillShow()

        XCTAssertEqual(model.source, "Следующий черновик")
    }

    func testRunningRequestSurvivesTheCleanupAndStillReachesHistory() async {
        let client = ControlledEditorAPIClient()
        let history = HistoryRecorderSpy()
        let clock = TestClock()
        let model = makeModel(client: client, history: history, clock: clock)
        model.source = "Длинная расшифровка"
        model.submit(
            baseURL: baseURL,
            model: "model",
            systemPrompt: "system"
        )
        guard await waitForCallCount(1, client: client) else { return }

        model.popoverDidHide()
        clock.advance(by: 120)
        model.popoverWillShow()

        XCTAssertEqual(model.state, .loading)
        XCTAssertEqual(model.source, "Длинная расшифровка")
        XCTAssertTrue(model.idleResetIsPending)

        await client.succeed(call: 0, with: "Готовый текст")
        guard await waitForState(.success, model: model) else { return }
        XCTAssertEqual(
            history.entries,
            [.init(source: "Длинная расшифровка", result: "Готовый текст")]
        )

        model.popoverDidHide()
        clock.advance(by: 1)
        model.popoverWillShow()

        XCTAssertEqual(model.source, "")
        XCTAssertEqual(model.state, .empty)
        XCTAssertFalse(model.idleResetIsPending)
        XCTAssertEqual(history.entries.count, 1)
    }

    func testManualClearDropsAPostponedCleanup() async {
        let client = ControlledEditorAPIClient()
        let clock = TestClock()
        let model = makeModel(client: client, clock: clock)
        model.source = "Расшифровка"
        model.submit(
            baseURL: baseURL,
            model: "model",
            systemPrompt: "system"
        )
        guard await waitForCallCount(1, client: client) else { return }

        model.popoverDidHide()
        clock.advance(by: 120)
        model.popoverWillShow()
        XCTAssertTrue(model.idleResetIsPending)

        model.clear()
        XCTAssertFalse(model.idleResetIsPending)

        model.source = "Свежий черновик"
        model.popoverDidHide()
        clock.advance(by: 1)
        model.popoverWillShow()

        XCTAssertEqual(model.source, "Свежий черновик")
    }

    func testEditingAfterAPostponedCleanupKeepsNewDraft() async {
        let client = ControlledEditorAPIClient()
        let history = HistoryRecorderSpy()
        let clock = TestClock()
        let model = makeModel(client: client, history: history, clock: clock)
        model.source = "Длинная расшифровка"
        model.submit(
            baseURL: baseURL,
            model: "model",
            systemPrompt: "system"
        )
        guard await waitForCallCount(1, client: client) else { return }

        model.popoverDidHide()
        clock.advance(by: 120)
        model.popoverWillShow()
        XCTAssertTrue(model.idleResetIsPending)

        await client.succeed(call: 0, with: "Готовый текст")
        guard await waitForState(.success, model: model) else { return }

        model.source = "Свежий черновик"
        XCTAssertFalse(model.idleResetIsPending)
        XCTAssertEqual(model.state, .ready)

        model.popoverDidHide()
        clock.advance(by: 1)
        model.popoverWillShow()

        XCTAssertEqual(model.source, "Свежий черновик")
        XCTAssertEqual(model.state, .ready)
        XCTAssertFalse(model.idleResetIsPending)
        XCTAssertEqual(history.entries.count, 1)

        model.popoverDidHide()
        clock.advance(by: 120)
        model.popoverWillShow()

        XCTAssertEqual(model.source, "")
        XCTAssertEqual(model.state, .empty)
        XCTAssertEqual(history.entries.count, 1)
    }

    func testCancelledPreparationCannotSendAfterLateKeyAndNewRequest() async {
        let client = ControlledEditorAPIClient()
        let credentials = ControlledEditorCredentials()
        let model = EditorViewModel(apiClient: client, credentials: credentials, clipboard: RecordingClipboard())
        model.source = "A"
        model.submit(baseURL: baseURL, model: "model-a")
        XCTAssertEqual(model.loadingPhase, .preparingCredentials)
        XCTAssertFalse(model.canSubmit)
        XCTAssertTrue(model.canCancel)
        guard await credentials.waitForReads(1) else { return }
        model.cancel()
        model.source = "B"
        let secondURL = URL(string: "https://second.example")!
        model.submit(baseURL: secondURL, model: "model-b")
        guard await credentials.waitForReads(2) else { return }
        await credentials.complete(read: 0, key: "old")
        await credentials.complete(read: 1, key: "fresh")
        guard await waitForCallCount(1, client: client) else { return }
        let calls = await client.recordedCalls()
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls.first?.source, "B")
        XCTAssertEqual(calls.first?.model, "model-b")
        XCTAssertEqual(calls.first?.baseURL, secondURL)
        XCTAssertEqual(calls.first?.apiKey, "fresh")
        await client.succeed(call: 0, with: "B final")
        guard await waitForState(.success, model: model) else { return }
        XCTAssertEqual(model.result, "B final")
    }

    func testPreparationFreezesSourceAndSurvivesHiddenIdlePeriod() async {
        let client = ControlledEditorAPIClient()
        let credentials = ControlledEditorCredentials()
        let clock = TestClock()
        let model = EditorViewModel(apiClient: client, credentials: credentials, clipboard: RecordingClipboard(), now: { clock.now })
        model.source = "Frozen"
        model.submit(baseURL: baseURL, model: "frozen-model")
        guard await credentials.waitForReads(1) else { return }
        model.source = "Later"
        model.popoverDidHide()
        clock.advance(by: 121)
        model.popoverWillShow()
        XCTAssertEqual(model.state, .loading)
        XCTAssertEqual(model.loadingPhase, .preparingCredentials)
        await credentials.complete(read: 0, key: "fresh")
        guard await waitForCallCount(1, client: client) else { return }
        let calls = await client.recordedCalls()
        XCTAssertEqual(calls.first?.source, "Frozen")
        XCTAssertEqual(calls.first?.model, "frozen-model")
        await client.succeed(call: 0, with: "Final")
        guard await waitForState(.success, model: model) else { return }
    }

    func testShutdownDuringPreparationForbidsLatePostAndNewSubmit() async {
        let client = ControlledEditorAPIClient()
        let credentials = ControlledEditorCredentials()
        let model = EditorViewModel(apiClient: client, credentials: credentials, clipboard: RecordingClipboard())
        model.source = "A"
        model.submit(baseURL: baseURL, model: "model")
        guard await credentials.waitForReads(1) else { return }
        model.beginShutdown()
        XCTAssertFalse(model.canSubmit)
        model.submit(baseURL: baseURL, model: "new")
        await credentials.complete(read: 0, key: "late")
        await allowLateResultsToArrive()
        let calls = await client.recordedCalls()
        XCTAssertTrue(calls.isEmpty)
        let reads = await credentials.readCount
        XCTAssertEqual(reads, 1)
    }

    func testShutdownDuringLoadingCancelsRequestAndClearsPreviewState() async {
        let client = ControlledEditorAPIClient()
        let model = makeModel(
            client: client,
            credentials: FixedKeyCredentialStore(key: "key")
        )
        model.source = "A"
        model.submit(baseURL: baseURL, model: "model", partialPreviewEnabled: true)
        guard await waitForCallCount(1, client: client) else { return }
        await client.preview(call: 0, text: "preview")
        guard await waitUntil({ model.previewText == "preview" }) else {
            XCTFail("Timed out waiting for preview")
            return
        }

        model.beginShutdown()

        XCTAssertTrue(model.isShuttingDown)
        XCTAssertEqual(model.state, .cancelled)
        XCTAssertNil(model.loadingPhase)
        XCTAssertEqual(model.previewText, "")
        XCTAssertFalse(model.canCancel)
        XCTAssertFalse(model.canSubmit)

        await client.succeed(call: 0, with: "late")
        await allowLateResultsToArrive()
        XCTAssertEqual(model.state, .cancelled)
        XCTAssertNil(model.result)
    }

    func testCanSubmitIsObservedWhenStateChanges() async {
        let client = ControlledEditorAPIClient()
        let model = makeModel(client: client)
        model.source = "Исходник"
        let changed = Mutex(false)
        withObservationTracking {
            _ = model.canSubmit
        } onChange: {
            changed.withLock { $0 = true }
        }

        model.submit(baseURL: baseURL, model: "model")
        XCTAssertEqual(model.state, .loading)
        guard await waitUntil({ changed.withLock { $0 } }) else {
            XCTFail("canSubmit change was not observed")
            return
        }
        XCTAssertFalse(model.canSubmit)

        model.cancel()
        XCTAssertTrue(model.canSubmit)
    }

    func testSubmitRejectsInvalidConfigurationBeforeCredentialReadOrClientCall() async {
        let cases: [(baseURL: URL, model: String, message: String)] = [
            (URL(string: "http://example.com")!, "model", APIError.invalidURL.localizedDescription),
            (URL(string: "https://example.com/v2")!, "model", APIError.invalidURL.localizedDescription),
            (URL(string: "https://example.com/v1")!, " \n\t ", "Укажи модель.")
        ]

        for testCase in cases {
            let client = ControlledEditorAPIClient()
            let credentials = ControlledEditorCredentials()
            let model = EditorViewModel(
                apiClient: client,
                credentials: credentials,
                clipboard: RecordingClipboard()
            )
            model.source = "Исходный текст"

            model.submit(baseURL: testCase.baseURL, model: testCase.model)
            await allowLateResultsToArrive()

            XCTAssertEqual(model.state, .error)
            XCTAssertEqual(model.errorMessage, testCase.message)
            XCTAssertEqual(model.source, "Исходный текст")
            let readCount = await credentials.readCount
            XCTAssertEqual(readCount, 0)
            let calls = await client.recordedCalls()
            XCTAssertTrue(calls.isEmpty)
        }
    }

    func testMissingOrFailedCredentialNeverReachesNetworkAndDoesNotExposeSecret() async {
        for credential in [FailedEditorCredentials(fail: false), FailedEditorCredentials(fail: true)] {
            let client = ControlledEditorAPIClient()
            let model = EditorViewModel(apiClient: client, credentials: credential, clipboard: RecordingClipboard())
            model.source = "Source"
            model.submit(baseURL: baseURL, model: "model")
            guard await waitForState(.error, model: model) else { return }
            let calls = await client.recordedCalls()
            XCTAssertTrue(calls.isEmpty)
            XCTAssertFalse(model.errorMessage?.contains("must-not-leak") ?? true)
        }
    }

    func testPreviewCannotCopyOrEnterHistoryAndConfirmedFinalIsSavedOnce() async {
        let client = ControlledEditorAPIClient()
        let history = HistoryRecorderSpy()
        let clipboard = RecordingClipboard()
        let model = makeModel(
            client: client,
            credentials: FixedKeyCredentialStore(key: "key"),
            clipboard: clipboard,
            history: history
        )
        model.source = "Исходник"
        model.submit(baseURL: baseURL, model: "model", partialPreviewEnabled: true)
        guard await waitForCallCount(1, client: client) else { return }
        await client.preview(call: 0, text: "сырой фрагмент")
        guard await waitUntil({ !model.previewText.isEmpty }) else {
            XCTFail("Timed out waiting for preview text")
            return
        }
        XCTAssertEqual(model.previewText, "сырой фрагмент")
        XCTAssertNil(model.result)
        XCTAssertFalse(model.canCopy)
        model.copyResult()
        XCTAssertTrue(clipboard.values.isEmpty)
        XCTAssertTrue(history.entries.isEmpty)
        for i in 0..<2000 { await client.preview(call: 0, text: "фрагмент \(i)") }
        await client.succeed(call: 0, with: "Полный результат")
        guard await waitForState(.success, model: model) else { return }
        XCTAssertEqual(model.previewText, "")
        XCTAssertEqual(model.result, "Полный результат")
        XCTAssertEqual(history.entries, [.init(source: "Исходник", result: "Полный результат")])
        XCTAssertTrue(model.canCopy)
    }

    func testPreviewPublicationUsesInjectedClock() async {
        let client = ControlledEditorAPIClient()
        let clock = ManualNetworkClock()
        let model = EditorViewModel(
            apiClient: client,
            credentials: FixedKeyCredentialStore(key: "key"),
            clipboard: RecordingClipboard(),
            clock: clock
        )
        model.source = "Исходник"
        model.submit(baseURL: baseURL, model: "model", partialPreviewEnabled: true)
        guard await waitForCallCount(1, client: client) else { return }
        await client.preview(call: 0, text: "first")
        guard await waitUntil({
            model.previewText == "first" && clock.sleepingCount == 1
        }) else {
            XCTFail("Timed out waiting for first preview")
            return
        }

        await client.preview(call: 0, text: "second")
        await client.preview(call: 0, text: "latest")
        XCTAssertEqual(model.previewText, "first")

        clock.advance(by: .milliseconds(100))
        guard await waitUntil({ model.previewText == "latest" }) else {
            XCTFail("Timed out waiting for coalesced preview")
            return
        }
        model.cancel()
    }

    func testCancelledPreviewAndLatePublicationCannotReplaceNewOperation() async {
        let client = ControlledEditorAPIClient()
        let model = makeModel(
            client: client,
            credentials: FixedKeyCredentialStore(key: "key")
        )
        model.source = "A"
        model.submit(baseURL: baseURL, model: "A", partialPreviewEnabled: true)
        guard await waitForCallCount(1, client: client) else { return }
        await client.preview(call: 0, text: "A")
        model.cancel()
        model.source = "B"
        model.submit(baseURL: baseURL, model: "B", partialPreviewEnabled: true)
        guard await waitForCallCount(2, client: client) else { return }
        await client.preview(call: 0, text: "late A")
        await client.succeed(call: 0, with: "late final A")
        await client.preview(call: 1, text: "B")
        guard await waitUntil({ model.previewText == "B" }) else {
            XCTFail("Timed out waiting for preview text \"B\", got \"\(model.previewText)\"")
            return
        }
        XCTAssertEqual(model.previewText, "B")
        XCTAssertNil(model.result)
        await client.fail(call: 1, with: APIError.invalidStreamingResponse)
        guard await waitForState(.error, model: model) else { return }
        XCTAssertEqual(model.previewText, "")
        XCTAssertNil(model.result)
    }

    private func makeModel(
        client: ControlledEditorAPIClient,
        credentials: any AsyncCredentialStoring = FixedKeyCredentialStore(key: "key"),
        clipboard: RecordingClipboard = RecordingClipboard(),
        history: (any HistoryRecording)? = nil,
        clock: TestClock? = nil
    ) -> EditorViewModel {
        let clock = clock ?? TestClock()
        return EditorViewModel(
            apiClient: client,
            credentials: credentials,
            clipboard: clipboard,
            history: history,
            now: { clock.now }
        )
    }

    private func waitForCallCount(
        _ expectedCount: Int,
        client: ControlledEditorAPIClient
    ) async -> Bool {
        let reached = await client.waitForCalls(expectedCount)
        if !reached {
            let count = await client.recordedCalls().count
            XCTFail("Timed out waiting for \(expectedCount) API call(s), got \(count)")
        }
        return reached
    }

    private func waitForState(
        _ expectedState: EditorState,
        model: EditorViewModel
    ) async -> Bool {
        let reached = await waitUntil { model.state == expectedState }
        if !reached {
            XCTFail("Timed out waiting for state \(expectedState), got \(model.state)")
        }
        return reached
    }
}

private actor ControlledEditorAPIClient: EditorAPIClient {
    private var calls: [EditorRequest] = []
    private var previews: [@Sendable (String) -> Void] = []
    private var continuations: [
        CheckedContinuation<String, any Error>
    ] = []
    private var callWaiters = CountWaiters()

    func clean(_ request: EditorRequest, onPreview: @escaping @Sendable (String) -> Void) async throws -> String {
        calls.append(request)
        previews.append(onPreview)
        return try await withCheckedThrowingContinuation { continuation in
            continuations.append(continuation)
            callWaiters.resume(matching: continuations.count)
        }
    }

    func waitForCalls(_ count: Int, timeout: Duration = .seconds(2)) async -> Bool {
        if continuations.count == count { return true }
        if continuations.count > count { return false }
        return await waitWithTimeout(
            timeout: timeout,
            timeoutValue: false,
            register: { id, continuation in
                if self.continuations.count == count {
                    continuation.resume(returning: true)
                } else if self.continuations.count > count {
                    continuation.resume(returning: false)
                } else {
                    self.callWaiters.register(id: id, expected: count, continuation: continuation)
                }
            },
            cancel: { id in
                await self.finishCallWaiter(id, result: false)
            }
        )
    }

    private func finishCallWaiter(_ id: UUID, result: Bool) {
        callWaiters.finish(id, result: result)
    }

    func preview(call index: Int, text: String) {
        guard previews.indices.contains(index) else {
            XCTFail("No preview handler for call \(index)")
            return
        }
        previews[index](text)
    }

    func recordedCalls() -> [EditorRequest] {
        calls
    }

    func succeed(call index: Int, with value: String) {
        guard continuations.indices.contains(index) else {
            XCTFail("No suspended API call at index \(index)")
            return
        }
        continuations[index].resume(returning: value)
    }

    func fail(call index: Int, with error: any Error) {
        guard continuations.indices.contains(index) else {
            XCTFail("No suspended API call at index \(index)")
            return
        }
        continuations[index].resume(throwing: error)
    }
}

private final class TestClock: @unchecked Sendable {
    private let mutex = NSLock()
    private var current = Date(timeIntervalSince1970: 1_800_000_000)

    var now: Date {
        mutex.lock()
        defer { mutex.unlock() }
        return current
    }

    func advance(by seconds: TimeInterval) {
        mutex.lock()
        current = current.addingTimeInterval(seconds)
        mutex.unlock()
    }
}

private struct SecretLocalizedError: LocalizedError {
    var errorDescription: String? {
        "must-not-leak"
    }
}

private final class LockedRequestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment() {
        lock.withLock { value += 1 }
    }

    var count: Int {
        lock.withLock { value }
    }
}

@MainActor
private final class HistoryRecorderSpy: HistoryRecording {
    struct Entry: Equatable {
        let source: String
        let result: String
    }

    private(set) var entries: [Entry] = []

    func record(source: String, result: String) {
        entries.append(.init(source: source, result: result))
    }
}

private actor ControlledEditorCredentials: AsyncCredentialStoring {
    private var continuations: [CheckedContinuation<String?, any Error>] = []
    private var readWaiters = CountWaiters()
    var readCount: Int { continuations.count }
    func apiKey(for providerURL: URL) async throws -> String? {
        try await withCheckedThrowingContinuation { continuation in
            continuations.append(continuation)
            readWaiters.resume(matching: continuations.count)
        }
    }
    func waitForReads(_ count: Int, timeout: Duration = .seconds(2)) async -> Bool {
        if continuations.count == count { return true }
        let reached: Bool
        if continuations.count > count {
            reached = false
        } else {
            reached = await waitWithTimeout(
                timeout: timeout,
                timeoutValue: false,
                register: { id, continuation in
                    if self.continuations.count == count {
                        continuation.resume(returning: true)
                    } else if self.continuations.count > count {
                        continuation.resume(returning: false)
                    } else {
                        self.readWaiters.register(id: id, expected: count, continuation: continuation)
                    }
                },
                cancel: { id in
                    await self.finishReadWaiter(id, result: false)
                }
            )
        }
        if !reached {
            XCTFail("Timed out waiting for \(count) credential read(s), got \(continuations.count)")
        }
        return reached
    }
    private func finishReadWaiter(_ id: UUID, result: Bool) {
        readWaiters.finish(id, result: result)
    }
    func complete(read: Int, key: String) {
        guard continuations.indices.contains(read) else {
            XCTFail("No suspended credential read at index \(read)")
            return
        }
        continuations[read].resume(returning: key)
    }
    func saveAPIKey(_ apiKey: String, for providerURL: URL, operation: CredentialWriteOperation) async throws {}
    func deleteAPIKey(operation: CredentialWriteOperation) async throws {}
}

private struct CountWaiters {
    private var waiters: [UUID: (expected: Int, continuation: CheckedContinuation<Bool, Never>)] = [:]

    mutating func register(id: UUID, expected: Int, continuation: CheckedContinuation<Bool, Never>) {
        waiters[id] = (expected, continuation)
    }

    mutating func resume(matching current: Int) {
        let matched = waiters.compactMap { id, waiter -> (UUID, Bool)? in
            if current == waiter.expected { return (id, true) }
            if current > waiter.expected { return (id, false) }
            return nil
        }
        for (id, result) in matched {
            waiters.removeValue(forKey: id)?.continuation.resume(returning: result)
        }
    }

    mutating func finish(_ id: UUID, result: Bool) {
        waiters.removeValue(forKey: id)?.continuation.resume(returning: result)
    }
}

private func waitWithTimeout<Value: Sendable>(
    timeout: Duration = .seconds(2),
    timeoutValue: Value,
    isolation: isolated (any Actor)? = #isolation,
    register: (UUID, CheckedContinuation<Value, Never>) -> Void,
    cancel: @escaping @Sendable (UUID) async -> Void
) async -> Value {
    let id = UUID()
    let timeoutTask = Task {
        try await Task.sleep(for: timeout)
        await cancel(id)
    }
    defer { timeoutTask.cancel() }
    return await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
            if Task.isCancelled {
                continuation.resume(returning: timeoutValue)
            } else {
                register(id, continuation)
            }
        }
    } onCancel: {
        Task { await cancel(id) }
    }
}

private struct FailedEditorCredentials: AsyncCredentialStoring {
    let fail: Bool
    func apiKey(for providerURL: URL) async throws -> String? {
        if fail { throw SecretLocalizedError() }
        return nil
    }
    func saveAPIKey(_ apiKey: String, for providerURL: URL, operation: CredentialWriteOperation) async throws {}
    func deleteAPIKey(operation: CredentialWriteOperation) async throws {}
}
