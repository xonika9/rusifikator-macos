import AppKit
import Foundation
import Observation
import SwiftUI
import Synchronization
import XCTest
@testable import Rusifikator

@MainActor
final class SettingsViewModelTests: XCTestCase {
    nonisolated(unsafe) private var defaults: UserDefaults!
    nonisolated(unsafe) private var suiteName = ""

    override func setUp() {
        super.setUp()
        suiteName = "dev.gotacat.Rusifikator.settings-view-model.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    func testCheckUsesDraftsWithoutSavingThem() async throws {
        let credentials = MemoryCredentialStore()
        let checker = RecordingConnectionChecker()
        let model = await loaded(makeModel(credentials: credentials, connectionChecker: checker))

        model.draftProviderURL = "https://draft.example/v1"
        model.draftModel = "draft/model"
        model.draftAPIKey = "draft-secret"
        model.checkConnection()

        guard await waitForConnectionState(.success, model: model) else { return }
        let call = await checker.recordedCall()
        XCTAssertEqual(call?.url.absoluteString, "https://draft.example/v1")
        XCTAssertEqual(call?.model, "draft/model")
        XCTAssertEqual(call?.apiKey, "draft-secret")
        XCTAssertEqual(model.connectionState, .success)

        let restored = SettingsStore(defaults: defaults)
        XCTAssertEqual(restored.providerURLString, SettingsStore.defaultProviderURLString)
        XCTAssertEqual(restored.model, SettingsStore.defaultModel)
        let key = try await credentials.apiKey(for: URL(string: "https://draft.example")!)
        XCTAssertNil(key)
    }

    func testSavePersistsDraftsAndKeyForMatchingOrigin() async throws {
        let credentials = MemoryCredentialStore()
        let model = await loaded(makeModel(credentials: credentials))

        model.draftProviderURL = "https://saved.example/v1"
        model.draftModel = "saved/model"
        model.draftAPIKey = "saved-secret"
        model.draftPartialPreviewEnabled = true
        await model.save()

        XCTAssertEqual(model.saveState, .success)
        XCTAssertEqual(SettingsStore(defaults: defaults).providerURLString, "https://saved.example/v1")
        XCTAssertEqual(SettingsStore(defaults: defaults).model, "saved/model")
        XCTAssertTrue(SettingsStore(defaults: defaults).partialPreviewEnabled)
        let savedKey = try await credentials.apiKey(for: URL(string: "https://saved.example/other")!)
        XCTAssertEqual(savedKey, "saved-secret")
    }

    func testSavingEmptyDraftKeepsExistingKeyForOriginalOrigin() async throws {
        let store = SettingsStore(defaults: defaults)
        let credentials = MemoryCredentialStore()
        let originalURL = URL(string: SettingsStore.defaultProviderURLString)!
        try await credentials.saveAPIKey("existing-secret", for: originalURL)
        let model = await loaded(makeModel(store: store, credentials: credentials))

        model.draftProviderURL = "https://other.example/v1"
        XCTAssertEqual(model.draftAPIKey, "existing-secret")
        model.draftProviderURL = SettingsStore.defaultProviderURLString
        XCTAssertEqual(model.draftAPIKey, "existing-secret")
        model.draftAPIKey = ""

        await model.save()

        XCTAssertEqual(model.saveState, .success)
        let existingKey = try await credentials.apiKey(for: originalURL)
        XCTAssertEqual(existingKey, "existing-secret")
        XCTAssertEqual(model.draftAPIKey, "existing-secret")
    }

    func testSaveFailureDoesNotPersistDraftSettings() async {
        let model = makeModel(credentials: FailingCredentialStore(failure: .save))
        model.draftProviderURL = "https://draft.example/v1"
        model.draftModel = "draft/model"
        model.draftAPIKey = "draft-secret"

        await model.save()

        guard case .failure = model.saveState else {
            return XCTFail("Expected save failure")
        }
        let restored = SettingsStore(defaults: defaults)
        XCTAssertEqual(restored.providerURLString, SettingsStore.defaultProviderURLString)
        XCTAssertEqual(restored.model, SettingsStore.defaultModel)
    }

    func testInitializationLoadsKeyOnlyForStoredOrigin() async throws {
        let store = SettingsStore(defaults: defaults)
        store.providerURLString = "https://current.example/"
        let credentials = MemoryCredentialStore()
        try await credentials.saveAPIKey(
            "other-secret",
            for: URL(string: "https://other.example/")!
        )

        let model = await loaded(makeModel(store: store, credentials: credentials))

        XCTAssertEqual(model.draftAPIKey, "")
        XCTAssertEqual(
            model.loadMessage,
            CredentialStoreError.providerOriginMismatch.localizedDescription
        )
    }

    func testCredentialReadIsDeferredUntilSettingsAppearsAndRunsOnce() async throws {
        let store = SettingsStore(defaults: defaults)
        let credentials = MemoryCredentialStore()
        try await credentials.saveAPIKey(
            "stored-secret",
            for: URL(string: SettingsStore.defaultProviderURLString)!
        )
        let model = makeModel(store: store, credentials: credentials)
        await allowLateResultsToArrive()
        let initialReads = await credentials.readCount
        XCTAssertEqual(initialReads, 0)
        XCTAssertEqual(model.draftAPIKey, "")

        model.settingsDidAppear()
        await model.waitForInitialLoad()

        let readsAfterAppear = await credentials.readCount
        XCTAssertEqual(readsAfterAppear, 1)
        XCTAssertEqual(model.draftAPIKey, "stored-secret")

        model.settingsDidAppear()
        await allowLateResultsToArrive()
        let readsAfterRepeatedAppear = await credentials.readCount
        XCTAssertEqual(readsAfterRepeatedAppear, 1)
    }

    func testRepeatedAppearanceDuringInitialLoadDoesNotDuplicateRead() async {
        let credentials = ControlledSettingsCredentials()
        let model = makeModel(credentials: credentials)
        await allowLateResultsToArrive()
        let initialReads = await credentials.readCount
        XCTAssertEqual(initialReads, 0)

        model.settingsDidAppear()
        guard await credentials.waitForReads(1) else { return }
        model.settingsDidAppear()
        model.settingsDidAppear()
        await allowLateResultsToArrive()
        let readsDuringLoad = await credentials.readCount
        XCTAssertEqual(readsDuringLoad, 1)

        await credentials.finishRead(0, key: "stored-key")
        await model.waitForInitialLoad()
        XCTAssertEqual(model.draftAPIKey, "stored-key")

        model.settingsDidAppear()
        await allowLateResultsToArrive()
        let readsAfterLoad = await credentials.readCount
        XCTAssertEqual(readsAfterLoad, 1)
    }

    func testSubmitWithoutSettingsAppearancePerformsIndependentCredentialRead() async throws {
        let store = SettingsStore(defaults: defaults)
        let credentials = MemoryCredentialStore()
        try await credentials.saveAPIKey(
            "stored-secret",
            for: URL(string: SettingsStore.defaultProviderURLString)!
        )
        let model = makeModel(store: store, credentials: credentials)
        let editorClient = RecordingEditorAPIClient()
        let editor = EditorViewModel(apiClient: editorClient, credentials: credentials, clipboard: AlwaysSuccessClipboard())
        editor.source = "Расшифровка"
        await allowLateResultsToArrive()
        let readsBeforeSubmit = await credentials.readCount
        XCTAssertEqual(readsBeforeSubmit, 0)

        model.submit(editor)

        guard await waitForEditorCallCount(1, client: editorClient) else { return }
        let readsAfterSubmit = await credentials.readCount
        XCTAssertEqual(readsAfterSubmit, 1)
        let request = await editorClient.recordedCalls().first
        XCTAssertEqual(request?.apiKey, "stored-secret")
        XCTAssertEqual(model.draftAPIKey, "")
    }

    func testIncrementalProviderURLTypingPreservesKeyBoundToOriginalOrigin() async throws {
        let store = SettingsStore(defaults: defaults)
        let credentials = MemoryCredentialStore()
        try await credentials.saveAPIKey(
            "current-secret",
            for: URL(string: SettingsStore.defaultProviderURLString)!
        )
        let model = await loaded(makeModel(store: store, credentials: credentials))

        model.draftProviderURL = "https://liteapi.gotacat.dev/v1"
        XCTAssertEqual(model.draftAPIKey, "current-secret")

        model.draftProviderURL = "https://other.example"
        XCTAssertEqual(model.draftAPIKey, "current-secret")

        model.draftProviderURL = "https://other.example/v1"
        XCTAssertEqual(model.draftAPIKey, "current-secret")
    }

    func testCheckRejectsKeyBoundToDifferentProviderOrigin() async {
        let checker = RecordingConnectionChecker()
        let model = await loaded(makeModel(connectionChecker: checker))

        model.draftAPIKey = "draft-secret"
        model.draftProviderURL = "https://other.example/v1"
        model.checkConnection()

        XCTAssertEqual(
            model.connectionState,
            .failure(CredentialStoreError.providerOriginMismatch.localizedDescription)
        )
        let call = await checker.recordedCall()
        XCTAssertNil(call)
    }

    func testSaveAndCheckRejectAPIKeysWithInternalControlCharactersBeforeStoringOrSending() async throws {
        let store = SettingsStore(defaults: defaults)
        let credentials = MemoryCredentialStore()
        let checker = RecordingConnectionChecker()
        let model = await loaded(makeModel(store: store, credentials: credentials, connectionChecker: checker))

        let invalidKeys = [
            "  sk-" + "SYNTHETIC-CR-KEY\u{000D}TAIL  ",
            "  sk-" + "SYNTHETIC-LF-KEY\u{000A}TAIL  ",
            "  sk-" + "SYNTHETIC-NUL-KEY\u{0000}TAIL  "
        ]
        for invalidKey in invalidKeys {
            model.draftProviderURL = "https://saved.example/v1"
            model.draftModel = "saved/model"
            model.draftAPIKey = invalidKey

            let close = await model.save()
            XCTAssertFalse(close)
            XCTAssertEqual(
                model.saveState,
                .failure(APIError.invalidAPIKey.localizedDescription)
            )
            if case let .failure(message) = model.saveState {
                XCTAssertFalse(message.contains("SYNTHETIC"))
            }
            let savedKey = try await credentials.apiKey(
                for: URL(string: "https://saved.example/v1")!
            )
            XCTAssertNil(savedKey)
            let saveCount = await credentials.recordedSaveCount()
            XCTAssertEqual(saveCount, 0)
            XCTAssertEqual(store.providerURLString, SettingsStore.defaultProviderURLString)
            XCTAssertEqual(store.model, SettingsStore.defaultModel)

            model.checkConnection()
            XCTAssertEqual(
                model.connectionState,
                .failure(APIError.invalidAPIKey.localizedDescription)
            )
            if case let .failure(message) = model.connectionState {
                XCTAssertFalse(message.contains("SYNTHETIC"))
            }
            let call = await checker.recordedCall()
            XCTAssertNil(call)
        }
    }

    func testSaveAndCheckAcceptValidAPIKeyWithSurroundingWhitespace() async throws {
        let credentials = MemoryCredentialStore()
        let checker = RecordingConnectionChecker()
        let model = await loaded(makeModel(credentials: credentials, connectionChecker: checker))

        model.draftProviderURL = "https://saved.example/v1"
        model.draftModel = "saved/model"
        model.draftAPIKey = " \n\t sk-valid-key \r\n "
        let close = await model.save()
        XCTAssertTrue(close)
        XCTAssertEqual(model.saveState, .success)
        let savedKey = try await credentials.apiKey(
            for: URL(string: "https://saved.example/v1")!
        )
        XCTAssertEqual(savedKey, "sk-valid-key")
        let saveCount = await credentials.recordedSaveCount()
        XCTAssertEqual(saveCount, 1)

        model.draftAPIKey = " \n\t sk-valid-check-key \r\n "
        model.checkConnection()
        guard await waitForConnectionState(.success, model: model) else { return }
        let call = await checker.recordedCall()
        XCTAssertEqual(call?.apiKey, "sk-valid-check-key")
        XCTAssertEqual(model.connectionState, .success)
    }

    func testEditingCarriedKeyDoesNotRebindItToDifferentProviderOrigin() async throws {
        let credentials = MemoryCredentialStore()
        try await credentials.saveAPIKey(
            "original-secret",
            for: URL(string: SettingsStore.defaultProviderURLString)!
        )
        let checker = RecordingConnectionChecker()
        let model = await loaded(makeModel(credentials: credentials, connectionChecker: checker))

        model.draftProviderURL = "https://other.example/v1"
        model.draftAPIKey += "x"
        model.checkConnection()

        XCTAssertEqual(
            model.connectionState,
            .failure(CredentialStoreError.providerOriginMismatch.localizedDescription)
        )
        let call = await checker.recordedCall()
        XCTAssertNil(call)

        model.draftAPIKey = ""
        model.draftAPIKey = "new-secret"
        model.checkConnection()
        guard let reboundCall = await waitForRecordedCall(checker: checker) else { return }
        XCTAssertEqual(reboundCall.url.absoluteString, "https://other.example/v1")
        XCTAssertEqual(reboundCall.apiKey, "new-secret")
    }

    func testReplacingLoadedKeyDirectlyAfterChangingProviderURLRebindsOrigin() async throws {
        let store = SettingsStore(defaults: defaults)
        let credentials = MemoryCredentialStore()
        let checker = RecordingConnectionChecker()
        try await credentials.saveAPIKey(
            "existing-secret",
            for: URL(string: SettingsStore.defaultProviderURLString)!
        )
        let model = await loaded(makeModel(store: store, credentials: credentials, connectionChecker: checker))

        model.draftProviderURL = "https://other.example/v1"
        model.draftAPIKey = "existing-secre"
        model.checkConnection()
        XCTAssertEqual(
            model.connectionState,
            .failure(CredentialStoreError.providerOriginMismatch.localizedDescription)
        )

        model.draftAPIKey = "brand-new-secret"
        model.checkConnection()
        guard let call = await waitForRecordedCall(checker: checker) else { return }
        XCTAssertEqual(call.url.absoluteString, "https://other.example/v1")
        XCTAssertEqual(call.apiKey, "brand-new-secret")

        let saved = await model.save()
        XCTAssertTrue(saved)
        XCTAssertEqual(store.providerURLString, "https://other.example/v1")
        let storedKey = try await credentials.apiKey(for: URL(string: "https://other.example/v1")!)
        XCTAssertEqual(storedKey, "brand-new-secret")
    }

    func testSelectAllAndIncrementalTypingAfterProviderURLChangeRebindsOrigin() async throws {
        let store = SettingsStore(defaults: defaults)
        let credentials = MemoryCredentialStore()
        let checker = RecordingConnectionChecker()
        try await credentials.saveAPIKey(
            "sk-old-secret",
            for: URL(string: SettingsStore.defaultProviderURLString)!
        )
        let model = await loaded(makeModel(store: store, credentials: credentials, connectionChecker: checker))

        model.draftProviderURL = "https://other.example/v1"
        let newKey = "sk-new-secret"
        var typed = ""
        for character in newKey {
            typed.append(character)
            model.draftAPIKey = typed
        }

        model.checkConnection()
        guard await waitForConnectionState(.success, model: model) else { return }
        let call = await checker.recordedCall()
        XCTAssertEqual(call?.url.absoluteString, "https://other.example/v1")
        XCTAssertEqual(call?.apiKey, newKey)

        let saved = await model.save()
        XCTAssertTrue(saved)
        XCTAssertEqual(store.providerURLString, "https://other.example/v1")
        let storedKey = try await credentials.apiKey(for: URL(string: "https://other.example/v1")!)
        XCTAssertEqual(storedKey, newKey)
    }

    func testSingleCharacterEditsKeepCarriedKeyBoundToOriginalOrigin() async throws {
        let cases: [(name: String, initial: String, edits: [String])] = [
            ("two-char key trailing delete", "ab", ["a"]),
            ("two-char key leading delete", "ab", ["b"]),
            ("three-char key stepwise delete", "abc", ["ab", "a"]),
            ("append one char", "original-secret", ["original-secretx"]),
            ("prepend one char", "original-secret", ["xoriginal-secret"]),
            ("delete last char", "original-secret", ["original-secre"]),
            ("delete first char", "original-secret", ["riginal-secret"])
        ]

        for testCase in cases {
            let (defaults, suiteName) = makeDefaults()
            defer { defaults.removePersistentDomain(forName: suiteName) }
            let store = SettingsStore(defaults: defaults)
            let credentials = MemoryCredentialStore()
            let checker = RecordingConnectionChecker()
            try await credentials.saveAPIKey(
                testCase.initial,
                for: URL(string: SettingsStore.defaultProviderURLString)!
            )
            let model = await loaded(makeModel(store: store, credentials: credentials, connectionChecker: checker))

            model.draftProviderURL = "https://other.example/v1"
            for edit in testCase.edits {
                model.draftAPIKey = edit
            }

            model.checkConnection()
            XCTAssertEqual(
                model.connectionState,
                .failure(CredentialStoreError.providerOriginMismatch.localizedDescription),
                testCase.name
            )
            let call = await checker.recordedCall()
            XCTAssertNil(call, testCase.name)

            let saved = await model.save()
            XCTAssertFalse(saved, testCase.name)
            XCTAssertEqual(
                model.saveState,
                .failure(CredentialStoreError.providerOriginMismatch.localizedDescription),
                testCase.name
            )
            XCTAssertEqual(store.providerURLString, SettingsStore.defaultProviderURLString, testCase.name)
        }
    }

    func testSaveRejectsKeyBoundToDifferentProviderOrigin() async {
        let store = SettingsStore(defaults: defaults)
        let model = await loaded(makeModel(store: store))

        model.draftAPIKey = "draft-secret"
        model.draftProviderURL = "https://other.example/v1"
        await model.save()

        XCTAssertEqual(
            model.saveState,
            .failure(CredentialStoreError.providerOriginMismatch.localizedDescription)
        )
        XCTAssertEqual(store.providerURLString, SettingsStore.defaultProviderURLString)
    }

    func testSavingEmptyKeyForChangedProviderRejectsOldOriginCredential() async throws {
        let store = SettingsStore(defaults: defaults)
        let credentials = MemoryCredentialStore()
        try await credentials.saveAPIKey(
            "existing-secret",
            for: URL(string: SettingsStore.defaultProviderURLString)!
        )
        let model = await loaded(makeModel(store: store, credentials: credentials))

        model.draftProviderURL = "https://other.example/v1"
        model.draftAPIKey = ""
        await model.save()

        XCTAssertEqual(
            model.saveState,
            .failure(CredentialStoreError.providerOriginMismatch.localizedDescription)
        )
        XCTAssertEqual(store.providerURLString, SettingsStore.defaultProviderURLString)
        let existingKey = try await credentials.apiKey(for: URL(string: SettingsStore.defaultProviderURLString)!)
        XCTAssertEqual(existingKey, "existing-secret")
    }

    func testSubmitReloadsKeyForCurrentStoredOrigin() async throws {
        let store = SettingsStore(defaults: defaults)
        let credentials = MemoryCredentialStore()
        try await credentials.saveAPIKey(
            "original-secret",
            for: URL(string: SettingsStore.defaultProviderURLString)!
        )
        let model = makeModel(store: store, credentials: credentials)
        let editorClient = RecordingEditorAPIClient()
        let editor = EditorViewModel(apiClient: editorClient, credentials: credentials, clipboard: AlwaysSuccessClipboard())
        editor.source = "Расшифровка"

        let replacementURL = URL(string: "https://replacement.example/v1")!
        try await credentials.saveAPIKey("replacement-secret", for: replacementURL)
        store.providerURLString = replacementURL.absoluteString
        model.submit(editor)

        guard await waitForEditorCallCount(1, client: editorClient) else { return }
        let request = await editorClient.recordedCalls().first
        XCTAssertEqual(request?.baseURL, replacementURL)
        XCTAssertEqual(request?.apiKey, "replacement-secret")
    }

    func testSubmitWithInvalidAppliedSettingsEntersErrorWithoutReadsOrRequestAndRecovers() async throws {
        let cases: [(name: String, url: String, model: String, message: String)] = [
            ("malformed URL", "https://exa mple/v1", "valid/model", APIError.invalidURL.localizedDescription),
            ("HTTP URL", "http://example.com/v1", "valid/model", APIError.invalidURL.localizedDescription),
            ("unsupported path", "https://example.com/v2", "valid/model", APIError.invalidURL.localizedDescription),
            ("whitespace-only model", "https://example.com/v1", " \n\t ", "Укажи модель.")
        ]

        for testCase in cases {
            let (defaults, suiteName) = makeDefaults()
            defer { defaults.removePersistentDomain(forName: suiteName) }
            let store = SettingsStore(defaults: defaults)
            store.providerURLString = "https://initial.example/v1"
            store.model = "initial/model"
            let credentials = ControlledSettingsCredentials()
            let model = makeModel(store: store, credentials: credentials)
            model.settingsDidAppear()
            guard await credentials.waitForReads(1) else { return }
            await credentials.finishRead(0, key: "stored-key")
            await model.waitForInitialLoad()

            let editorClient = RecordingEditorAPIClient()
            let editor = EditorViewModel(apiClient: editorClient, credentials: credentials, clipboard: AlwaysSuccessClipboard())
            editor.source = "Исходный текст"

            store.providerURLString = testCase.url
            store.model = testCase.model
            model.draftProviderURL = "https://draft.example/v1"
            model.draftModel = "draft/model"

            model.submit(editor)
            await allowLateResultsToArrive()

            XCTAssertEqual(editor.state, .error, testCase.name)
            XCTAssertEqual(editor.errorMessage, testCase.message, testCase.name)
            XCTAssertEqual(editor.source, "Исходный текст", testCase.name)
            let rejectedReads = await credentials.readCount
            XCTAssertEqual(rejectedReads, 1, testCase.name)
            let rejectedCalls = await editorClient.recordedCalls()
            XCTAssertTrue(rejectedCalls.isEmpty, testCase.name)

            store.providerURLString = " https://fixed.example/v1 "
            store.model = " fixed/model "
            model.submit(editor)
            guard await credentials.waitForReads(2) else { return }
            let callsBeforeKey = await editorClient.recordedCalls()
            XCTAssertTrue(callsBeforeKey.isEmpty, testCase.name)
            await credentials.finishRead(1, key: "fixed-key")
            guard await waitForEditorCallCount(1, client: editorClient) else { return }
            guard await waitForEditorState(.success, model: editor) else { return }

            let calls = await editorClient.recordedCalls()
            XCTAssertEqual(calls.count, 1, testCase.name)
            XCTAssertEqual(calls.first?.source, "Исходный текст", testCase.name)
            XCTAssertEqual(calls.first?.baseURL, URL(string: "https://fixed.example/v1"), testCase.name)
            XCTAssertEqual(calls.first?.model, "fixed/model", testCase.name)
            XCTAssertEqual(calls.first?.apiKey, "fixed-key", testCase.name)
            XCTAssertEqual(editor.result, "Готово", testCase.name)
        }
    }

    func testInvalidAppliedSettingsDoNotInterruptActiveRequest() async {
        let store = SettingsStore(defaults: defaults)
        store.providerURLString = "https://initial.example/v1"
        store.model = "initial/model"
        let credentials = MemoryCredentialStore()
        try? await credentials.saveAPIKey(
            "active-secret",
            for: URL(string: "https://initial.example/v1")!
        )
        let model = await loaded(makeModel(store: store, credentials: credentials))
        let editorClient = PausedEditorAPIClient()
        let editor = EditorViewModel(apiClient: editorClient, credentials: credentials, clipboard: AlwaysSuccessClipboard())
        editor.source = "Активный текст"

        model.submit(editor)
        guard await waitForPausedCallCount(1, client: editorClient) else { return }
        XCTAssertEqual(editor.state, .loading)

        store.providerURLString = "http://example.com/v1"
        store.model = " "
        model.submit(editor)
        await allowLateResultsToArrive()

        XCTAssertEqual(editor.state, .loading)
        XCTAssertEqual(editor.source, "Активный текст")
        let callsWhileActive = await editorClient.recordedCalls()
        XCTAssertEqual(callsWhileActive.count, 1)

        await editorClient.succeed(call: 0, with: "Готово")
        guard await waitForEditorState(.success, model: editor) else { return }
        XCTAssertEqual(editor.result, "Готово")
    }

    func testSubmitDoesNotSendKeyBoundToDifferentOrigin() async throws {
        let store = SettingsStore(defaults: defaults)
        let credentials = MemoryCredentialStore()
        try await credentials.saveAPIKey(
            "must-not-leak",
            for: URL(string: SettingsStore.defaultProviderURLString)!
        )
        let model = makeModel(store: store, credentials: credentials)
        let editorClient = RecordingEditorAPIClient()
        let editor = EditorViewModel(apiClient: editorClient, credentials: credentials, clipboard: AlwaysSuccessClipboard())
        editor.source = "Расшифровка"

        store.providerURLString = "https://attacker.example/v1"
        model.submit(editor)

        guard await waitForEditorState(.error, model: editor) else { return }
        let calls = await editorClient.recordedCalls()
        XCTAssertTrue(calls.isEmpty)
        XCTAssertEqual(editor.state, .error)
        XCTAssertFalse(editor.errorMessage?.contains("must-not-leak") ?? true)
    }

    func testChangingDraftInvalidatesActiveCheckAndIgnoresLateResult() async {
        let checker = ControlledConnectionChecker()
        let model = makeModel(connectionChecker: checker)
        model.draftAPIKey = "first-key"
        model.checkConnection()
        guard await waitForConnectionCallCount(1, checker: checker) else { return }

        model.draftModel = "second/model"

        XCTAssertEqual(model.connectionState, .idle)
        XCTAssertTrue(model.canCheckConnection)

        model.checkConnection()
        guard await waitForConnectionCallCount(2, checker: checker) else { return }

        await checker.succeed(call: 0)
        await allowLateResultsToArrive()
        XCTAssertEqual(model.connectionState, .checking)

        await checker.succeed(call: 1)
        guard await waitForConnectionState(.success, model: model) else { return }
        XCTAssertEqual(model.connectionState, .success)

        model.draftAPIKey = "third-key"
        XCTAssertEqual(model.connectionState, .idle)
    }

    func testEachDraftFieldCancelsActiveConnectionCheck() async {
        let checker = ControlledConnectionChecker()
        let model = makeModel(connectionChecker: checker)
        model.draftAPIKey = "initial-key"

        model.checkConnection()
        guard await waitForConnectionCallCount(1, checker: checker) else { return }
        model.draftProviderURL = "https://other.example/v1"
        XCTAssertEqual(model.connectionState, .idle)
        await checker.succeed(call: 0)
        await allowLateResultsToArrive()

        model.draftAPIKey = ""
        model.draftAPIKey = "key-for-other-origin"
        model.checkConnection()
        guard await waitForConnectionCallCount(2, checker: checker) else { return }
        model.draftModel = "other/model"
        XCTAssertEqual(model.connectionState, .idle)
        await checker.succeed(call: 1)
        await allowLateResultsToArrive()

        model.checkConnection()
        guard await waitForConnectionCallCount(3, checker: checker) else { return }
        model.draftAPIKey = "replacement-key"
        XCTAssertEqual(model.connectionState, .idle)
        await checker.succeed(call: 2)
        await allowLateResultsToArrive()
    }

    func testFailedConnectionCheckCanBeRetried() async {
        let checker = ControlledConnectionChecker()
        let model = makeModel(connectionChecker: checker)
        model.draftAPIKey = "key"

        model.checkConnection()
        guard await waitForConnectionCallCount(1, checker: checker) else { return }
        await checker.fail(call: 0, with: APIError.unauthorized)
        guard await waitForConnectionState(
            .failure(APIError.unauthorized.localizedDescription),
            model: model
        ) else { return }

        model.checkConnection()
        guard await waitForConnectionCallCount(2, checker: checker) else { return }
        await checker.succeed(call: 1)
        guard await waitForConnectionState(.success, model: model) else { return }

        XCTAssertEqual(model.connectionState, .success)
    }

    func testUnknownConnectionErrorDoesNotExposeSensitiveDescription() async {
        let checker = ControlledConnectionChecker()
        let model = makeModel(connectionChecker: checker)
        model.draftAPIKey = "key"

        model.checkConnection()
        guard await waitForConnectionCallCount(1, checker: checker) else { return }
        await checker.fail(call: 0, with: SensitiveConnectionError())

        guard await waitForConnectionState(
            .failure("Не удалось выполнить действие. Попробуй ещё раз."),
            model: model
        ) else { return }
        XCTAssertEqual(model.feedback?.text, "Не удалось выполнить действие. Попробуй ещё раз.")
        XCTAssertFalse(model.feedback?.text.contains("SECRET_API_KEY") ?? true)
        XCTAssertFalse(model.feedback?.text.contains("SECRET_SOURCE_TEXT") ?? true)
    }

    func testMostRecentSettingsErrorIsShownAndRecoveredWarningsClear() async {
        let loginService = FakeSettingsLoginItemService()
        loginService.registerError = NSError(
            domain: "com.apple.ServiceManagement",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "RAW_SYSTEM_ERROR_SECRET"]
        )
        let checker = ControlledConnectionChecker()
        let model = await loaded(makeModel(connectionChecker: checker, loginItem: LoginItemController(service: loginService)))

        model.setLoginItemEnabled(true)
        XCTAssertEqual(model.loginItemStatus, .disabled)
        XCTAssertEqual(model.feedback?.text, "Не удалось выполнить действие. Попробуй ещё раз.")
        XCTAssertEqual(model.feedback?.isError, true)
        XCTAssertFalse(model.feedback?.text.contains("RAW_SYSTEM_ERROR_SECRET") ?? true)

        model.draftModel = ""
        let close = await model.save()
        XCTAssertFalse(close)
        XCTAssertEqual(model.saveState, .failure("Укажи модель."))
        XCTAssertEqual(model.feedback?.text, "Укажи модель.")
        XCTAssertFalse(model.feedback?.text.contains("RAW_SYSTEM_ERROR_SECRET") ?? true)

        model.draftModel = "valid/model"
        model.draftAPIKey = "draft-key"
        model.checkConnection()
        guard await waitForConnectionCallCount(1, checker: checker) else { return }
        await checker.fail(call: 0, with: APIError.unauthorized)
        guard await waitForConnectionState(
            .failure(APIError.unauthorized.localizedDescription),
            model: model
        ) else { return }
        XCTAssertEqual(model.feedback?.text, APIError.unauthorized.localizedDescription)
        XCTAssertEqual(model.feedback?.isError, true)
        XCTAssertFalse(model.feedback?.text.contains("RAW_SYSTEM_ERROR_SECRET") ?? true)

        model.checkConnection()
        guard await waitForConnectionCallCount(2, checker: checker) else { return }
        await checker.succeed(call: 1)
        guard await waitForConnectionState(.success, model: model) else { return }
        XCTAssertEqual(model.feedback?.text, "Не удалось выполнить действие. Попробуй ещё раз.")
        XCTAssertFalse(model.feedback?.text.contains("RAW_SYSTEM_ERROR_SECRET") ?? true)

        loginService.status = .enabled
        model.refreshLoginItemStatus()
        XCTAssertEqual(model.loginItemStatus, .enabled)
        XCTAssertNil(model.loginItemMessage)
        XCTAssertNil(model.feedback)
    }

    func testActiveCredentialWarningStaysVisibleUntilReadRecovers() async {
        let model = await loaded(makeModel(credentials: FailingCredentialStore(failure: .initialRead)))
        let keychainMessage = CredentialStoreError.keychainFailure(-25293).localizedDescription
        XCTAssertEqual(model.feedback?.text, keychainMessage)
        XCTAssertEqual(model.feedback?.isError, true)

        model.draftModel = ""
        await model.save()
        XCTAssertEqual(model.feedback?.text, "Укажи модель.")

        model.draftModel = "corrected/model"
        XCTAssertEqual(model.feedback?.text, keychainMessage)

        model.discardDraftChanges()
        await model.waitForInitialLoad()
        XCTAssertNil(model.loadMessage)
        XCTAssertNil(model.feedback)
    }

    func testRequiresApprovalIsShownAsEnabledAndCanBeDisabled() async {
        let loginService = FakeSettingsLoginItemService()
        loginService.status = .requiresApproval
        let model = await loaded(makeModel(loginItem: LoginItemController(service: loginService)))

        XCTAssertTrue(model.loginItemIsEnabled)
        model.setLoginItemEnabled(false)
        XCTAssertEqual(loginService.status, .disabled)
        XCTAssertFalse(model.loginItemIsEnabled)
    }

    func testResetClearsCredentialsAndRestoresDraftDefaults() async throws {
        let credentials = MemoryCredentialStore()
        let model = makeModel(credentials: credentials)
        model.draftProviderURL = "https://saved.example/"
        model.draftModel = "saved/model"
        model.draftAPIKey = "saved-secret"
        model.draftPartialPreviewEnabled = true
        await model.save()
        model.showsAPIKey = true

        await model.reset()

        XCTAssertFalse(model.showsAPIKey)

        XCTAssertEqual(model.draftProviderURL, SettingsStore.defaultProviderURLString)
        XCTAssertEqual(model.draftModel, SettingsStore.defaultModel)
        XCTAssertEqual(model.draftAPIKey, "")
        XCTAssertFalse(model.draftPartialPreviewEnabled)
        let key = try await credentials.apiKey(for: URL(string: "https://saved.example/")!)
        XCTAssertNil(key)
    }

    func testEditingModelDuringResetDoesNotResurrectDeletedKey() async throws {
        let store = SettingsStore(defaults: defaults)
        let credentials = RecordingResetCredentials(
            key: "old-secret",
            for: URL(string: SettingsStore.defaultProviderURLString)!
        )
        let model = await loaded(makeModel(store: store, credentials: credentials))
        XCTAssertEqual(model.draftAPIKey, "old-secret")

        let reset = Task { await model.reset() }
        guard await credentials.waitForDelete() else { return }
        XCTAssertTrue(model.isSaving)
        model.draftModel = "edited/model"
        XCTAssertEqual(model.saveState, .idle)
        await credentials.finishDelete()
        await reset.value

        XCTAssertFalse(model.isSaving)
        XCTAssertEqual(model.draftModel, "edited/model")
        XCTAssertEqual(model.draftProviderURL, SettingsStore.defaultProviderURLString)
        XCTAssertEqual(model.draftAPIKey, "")
        XCTAssertEqual(model.saveState, .idle)
        XCTAssertEqual(store.model, SettingsStore.defaultModel)
        let storedAfterReset = await credentials.storedKey()
        XCTAssertNil(storedAfterReset)

        let close = await model.save()
        XCTAssertTrue(close)
        XCTAssertEqual(store.model, "edited/model")
        XCTAssertEqual(model.draftAPIKey, "")
        let saves = await credentials.recordedSaves()
        XCTAssertTrue(saves.isEmpty)
        let storedAfterSave = await credentials.storedKey()
        XCTAssertNil(storedAfterSave)
    }

    func testEditingAPIKeyDuringResetKeepsNewKeyBoundToDraftOrigin() async throws {
        let store = SettingsStore(defaults: defaults)
        let defaultURL = URL(string: SettingsStore.defaultProviderURLString)!
        let credentials = RecordingResetCredentials(key: "old-secret", for: defaultURL)
        let model = await loaded(makeModel(store: store, credentials: credentials))

        let reset = Task { await model.reset() }
        guard await credentials.waitForDelete() else { return }
        model.draftAPIKey = "new-secret"
        await credentials.finishDelete()
        await reset.value

        XCTAssertEqual(model.draftAPIKey, "new-secret")
        XCTAssertEqual(model.draftProviderURL, SettingsStore.defaultProviderURLString)
        XCTAssertEqual(model.saveState, .idle)
        let storedAfterReset = await credentials.storedKey()
        XCTAssertNil(storedAfterReset)

        let close = await model.save()
        XCTAssertTrue(close)
        let saves = await credentials.recordedSaves()
        XCTAssertEqual(saves.count, 1)
        XCTAssertEqual(saves.first?.apiKey, "new-secret")
        XCTAssertEqual(saves.first?.origin, try ProviderOrigin.canonicalString(for: defaultURL))
        let storedAfterSave = await credentials.storedKey()
        XCTAssertEqual(storedAfterSave, "new-secret")
    }

    func testEditingProviderURLDuringResetDoesNotResurrectDeletedKey() async throws {
        let store = SettingsStore(defaults: defaults)
        let credentials = RecordingResetCredentials(
            key: "old-secret",
            for: URL(string: SettingsStore.defaultProviderURLString)!
        )
        let model = await loaded(makeModel(store: store, credentials: credentials))

        let reset = Task { await model.reset() }
        guard await credentials.waitForDelete() else { return }
        model.draftProviderURL = "https://other.example/v1"
        await credentials.finishDelete()
        await reset.value

        XCTAssertEqual(model.draftProviderURL, "https://other.example/v1")
        XCTAssertEqual(model.draftAPIKey, "")
        XCTAssertEqual(model.saveState, .idle)
        XCTAssertEqual(store.providerURLString, SettingsStore.defaultProviderURLString)

        let close = await model.save()
        XCTAssertTrue(close)
        XCTAssertEqual(store.providerURLString, "https://other.example/v1")
        let saves = await credentials.recordedSaves()
        XCTAssertTrue(saves.isEmpty)
        let storedKey = await credentials.storedKey()
        XCTAssertNil(storedKey)
    }

    func testNewKeyTypedDuringResetWithChangedURLOnlyBindsToDraftOrigin() async throws {
        let store = SettingsStore(defaults: defaults)
        let credentials = RecordingResetCredentials(
            key: "old-secret",
            for: URL(string: SettingsStore.defaultProviderURLString)!
        )
        let model = await loaded(makeModel(store: store, credentials: credentials))

        let reset = Task { await model.reset() }
        guard await credentials.waitForDelete() else { return }
        model.draftProviderURL = "https://other.example/v1"
        model.draftAPIKey = ""
        model.draftAPIKey = "new-secret"
        await credentials.finishDelete()
        await reset.value

        XCTAssertEqual(model.draftProviderURL, "https://other.example/v1")
        XCTAssertEqual(model.draftAPIKey, "new-secret")
        XCTAssertEqual(store.providerURLString, SettingsStore.defaultProviderURLString)

        model.draftProviderURL = SettingsStore.defaultProviderURLString
        await model.save()
        XCTAssertEqual(
            model.saveState,
            .failure(CredentialStoreError.providerOriginMismatch.localizedDescription)
        )
        let savesAfterMismatch = await credentials.recordedSaves()
        XCTAssertTrue(savesAfterMismatch.isEmpty)
        let storedAfterMismatch = await credentials.storedKey()
        XCTAssertNil(storedAfterMismatch)

        model.draftProviderURL = "https://other.example/v1"
        await model.save()
        XCTAssertEqual(model.saveState, .success)
        let saves = await credentials.recordedSaves()
        XCTAssertEqual(saves.count, 1)
        XCTAssertEqual(saves.first?.apiKey, "new-secret")
        XCTAssertEqual(
            saves.first?.origin,
            try ProviderOrigin.canonicalString(for: URL(string: "https://other.example/v1")!)
        )
    }

    func testResetDeletionFailurePreservesSettingsAndDraftKey() async throws {
        let store = SettingsStore(defaults: defaults)
        store.providerURLString = "https://saved.example/v1"
        store.model = "saved/model"
        let savedURL = URL(string: "https://saved.example/v1")!
        let credentials = RecordingResetCredentials(key: "saved-secret", for: savedURL)
        let model = await loaded(makeModel(store: store, credentials: credentials))
        XCTAssertEqual(model.draftAPIKey, "saved-secret")

        let reset = Task { await model.reset() }
        guard await credentials.waitForDelete() else { return }
        await credentials.failDelete(with: SensitiveConnectionError())
        await reset.value

        XCTAssertFalse(model.isSaving)
        XCTAssertEqual(
            model.saveState,
            .failure("Не удалось выполнить действие. Попробуй ещё раз.")
        )
        XCTAssertEqual(store.providerURLString, "https://saved.example/v1")
        XCTAssertEqual(store.model, "saved/model")
        XCTAssertEqual(model.draftProviderURL, "https://saved.example/v1")
        XCTAssertEqual(model.draftModel, "saved/model")
        XCTAssertEqual(model.draftAPIKey, "saved-secret")
        let storedKey = await credentials.storedKey()
        XCTAssertEqual(storedKey, "saved-secret")
    }

    func testPartialResetDeletionClearsStaleDraftKeyAndShowsRetryMessage() async throws {
        let store = SettingsStore(defaults: defaults)
        store.providerURLString = "https://saved.example/v1"
        store.model = "saved/model"
        let savedURL = URL(string: "https://saved.example/v1")!
        let credentials = RecordingResetCredentials(key: "saved-secret", for: savedURL)
        let model = await loaded(makeModel(store: store, credentials: credentials))
        XCTAssertEqual(model.draftAPIKey, "saved-secret")

        let reset = Task { await model.reset() }
        guard await credentials.waitForDelete() else { return }
        await credentials.failDelete(with: CredentialStoreError.partialKeyDeletion)
        await reset.value

        XCTAssertEqual(model.draftAPIKey, "")
        XCTAssertEqual(
            model.saveState,
            .failure(CredentialStoreError.partialKeyDeletion.localizedDescription)
        )
        XCTAssertEqual(store.providerURLString, "https://saved.example/v1")
    }

    func testDiscardRestoresAppliedSettingsAndCredential() async throws {
        let store = SettingsStore(defaults: defaults)
        store.providerURLString = "https://saved.example/v1"
        store.model = "saved/model"
        store.partialPreviewEnabled = true
        let credentials = MemoryCredentialStore()
        try await credentials.saveAPIKey(
            "saved-secret",
            for: URL(string: "https://saved.example/v1")!
        )
        let model = await loaded(makeModel(store: store, credentials: credentials))

        model.draftProviderURL = "https://other.example/v1"
        model.draftModel = "other/model"
        model.draftPartialPreviewEnabled = false
        model.draftAPIKey = "other-secret"
        model.discardDraftChanges()
        XCTAssertTrue(model.draftPartialPreviewEnabled)
        await model.waitForInitialLoad()

        XCTAssertEqual(model.draftProviderURL, "https://saved.example/v1")
        XCTAssertEqual(model.draftModel, "saved/model")
        XCTAssertEqual(model.draftAPIKey, "saved-secret")
        XCTAssertEqual(model.connectionState, .idle)
        XCTAssertEqual(model.saveState, .idle)
    }

    func testSuccessfulSaveAppliesSnapshotPreservesNewDraftAndBlocksDependentActions() async {
        let store = SettingsStore(defaults: defaults)
        let credentials = ControlledSettingsCredentials()
        let model = makeModel(store: store, credentials: credentials)
        model.settingsDidAppear()
        guard await credentials.waitForReads(1) else { return }
        await credentials.finishRead(0, key: nil)
        await model.waitForInitialLoad()
        model.draftProviderURL = "https://saved.example/v1"
        model.draftModel = "saved/model"
        model.draftAPIKey = "saved-key"
        model.draftPartialPreviewEnabled = true
        let save = Task { await model.save() }
        guard await credentials.waitForWrite() else { return }
        XCTAssertTrue(model.isSaving)
        XCTAssertFalse(model.canCheckConnection)
        let editorClient = RecordingEditorAPIClient()
        let editor = EditorViewModel(apiClient: editorClient, credentials: credentials, clipboard: AlwaysSuccessClipboard())
        editor.source = "Source"
        model.submit(editor)
        model.discardDraftChanges()
        await model.reset()
        let secondSave = await model.save()
        XCTAssertFalse(secondSave)
        XCTAssertEqual(store.providerURLString, SettingsStore.defaultProviderURLString)
        model.draftProviderURL = "https://new.example/v1"
        model.draftModel = "new/model"
        model.draftAPIKey = ""
        model.draftAPIKey = "new-key"
        model.draftPartialPreviewEnabled = false
        await credentials.finishWrite()
        let close = await save.value
        XCTAssertFalse(close)
        XCTAssertFalse(model.isSaving)
        XCTAssertEqual(model.saveState, .idle, "Changed visible drafts must not be reported as saved")
        XCTAssertEqual(store.providerURLString, "https://saved.example/v1")
        XCTAssertEqual(store.model, "saved/model")
        XCTAssertTrue(store.partialPreviewEnabled)
        XCTAssertEqual(model.draftProviderURL, "https://new.example/v1")
        XCTAssertEqual(model.draftModel, "new/model")
        XCTAssertFalse(model.draftPartialPreviewEnabled)
        XCTAssertEqual(model.draftAPIKey, "new-key")
        let calls = await editorClient.recordedCalls()
        XCTAssertTrue(calls.isEmpty)
        let deletes = await credentials.deletes
        XCTAssertEqual(deletes, 0)
    }

    func testDiscardDuringInFlightSaveClearsLaterDraftEditsAfterCommit() async {
        let store = SettingsStore(defaults: defaults)
        let credentials = ControlledSettingsCredentials()
        let model = makeModel(store: store, credentials: credentials)
        model.settingsDidAppear()
        guard await credentials.waitForReads(1) else { return }
        await credentials.finishRead(0, key: nil)
        await model.waitForInitialLoad()

        model.draftProviderURL = "https://saved.example/v1"
        model.draftModel = "saved/model"
        model.draftAPIKey = "saved-key"
        model.draftPartialPreviewEnabled = true
        let save = Task { await model.save() }
        guard await credentials.waitForWrite() else { return }
        XCTAssertTrue(model.isSaving)

        model.draftModel = "late/edit"
        model.draftAPIKey = "late-key"
        model.discardDraftChanges()
        XCTAssertTrue(model.isSaving)
        XCTAssertEqual(model.draftModel, "late/edit")

        await credentials.finishWrite()
        let close = await save.value
        guard await credentials.waitForReads(2) else { return }
        await credentials.finishRead(1, key: "saved-key")
        await model.waitForInitialLoad()

        XCTAssertFalse(close)
        XCTAssertFalse(model.isSaving)
        XCTAssertEqual(store.providerURLString, "https://saved.example/v1")
        XCTAssertEqual(store.model, "saved/model")
        XCTAssertTrue(store.partialPreviewEnabled)
        XCTAssertEqual(model.draftProviderURL, "https://saved.example/v1")
        XCTAssertEqual(model.draftModel, "saved/model")
        XCTAssertTrue(model.draftPartialPreviewEnabled)
        XCTAssertEqual(model.draftAPIKey, "saved-key")
        XCTAssertEqual(model.saveState, .idle)
    }

    func testLateInitialAndDiscardLoadsCannotReplaceNewDraft() async {
        let credentials = ControlledSettingsCredentials()
        let model = makeModel(credentials: credentials)
        model.settingsDidAppear()
        guard await credentials.waitForReads(1) else { return }
        model.draftAPIKey = "new-draft"
        await credentials.finishRead(0, key: "old-applied")
        await model.waitForInitialLoad()
        XCTAssertEqual(model.draftAPIKey, "new-draft")
        model.discardDraftChanges()
        guard await credentials.waitForReads(2) else { return }
        model.draftAPIKey = "after-discard"
        await credentials.finishRead(1, key: "old-applied")
        await model.waitForInitialLoad()
        XCTAssertEqual(model.draftAPIKey, "after-discard")
    }

    func testInvalidSaveKeepsPendingCredentialLoadAvailableAfterModelCorrection() async {
        let store = SettingsStore(defaults: defaults)
        let credentials = ControlledSettingsCredentials()
        let checker = RecordingConnectionChecker()
        let model = makeModel(store: store, credentials: credentials, connectionChecker: checker)
        model.settingsDidAppear()
        guard await credentials.waitForReads(1) else { return }
        model.draftModel = ""
        let close = await model.save()
        XCTAssertFalse(close)
        XCTAssertEqual(model.saveState, .failure("Укажи модель."))
        XCTAssertEqual(store.model, SettingsStore.defaultModel)
        model.draftModel = "corrected/model"
        await credentials.finishRead(0, key: "stored-key")
        await model.waitForInitialLoad()

        XCTAssertEqual(model.draftAPIKey, "stored-key")
        model.checkConnection()
        guard await waitForConnectionState(.success, model: model) else { return }
        let call = await checker.recordedCall()
        XCTAssertEqual(call?.apiKey, "stored-key")
        XCTAssertEqual(call?.model, "corrected/model")
    }

    func testInitialAndDiscardLoadsSurviveUnrelatedDraftEditsForSameOrigin() async {
        let store = SettingsStore(defaults: defaults)
        let credentials = ControlledSettingsCredentials()
        let checker = RecordingConnectionChecker()
        let model = makeModel(store: store, credentials: credentials, connectionChecker: checker)
        model.settingsDidAppear()
        for read in 0..<2 {
            guard await credentials.waitForReads(read + 1) else { return }
            model.draftModel = "edited/model"
            model.draftPartialPreviewEnabled = true
            model.draftProviderURL = "https://liteapi.gotacat.dev/v1"
            await credentials.finishRead(read, key: "fresh-key")
            await model.waitForInitialLoad()

            XCTAssertEqual(model.draftAPIKey, "fresh-key")
            XCTAssertEqual(model.draftModel, "edited/model")
            XCTAssertTrue(model.draftPartialPreviewEnabled)
            XCTAssertEqual(store.model, SettingsStore.defaultModel)
            XCTAssertFalse(store.partialPreviewEnabled)
            model.checkConnection()
            guard await waitForConnectionState(.success, model: model) else { return }
            let call = await checker.recordedCall()
            XCTAssertEqual(call?.url.absoluteString, "https://liteapi.gotacat.dev/v1")
            XCTAssertEqual(call?.apiKey, "fresh-key")
            if read == 0 { model.discardDraftChanges() }
        }
    }

    func testPendingCredentialLoadDoesNotRestoreExplicitlyClearedDraftKey() async {
        let credentials = ControlledSettingsCredentials()
        let model = makeModel(credentials: credentials)
        model.settingsDidAppear()
        guard await credentials.waitForReads(1) else { return }
        model.draftAPIKey = "typed-key"
        model.draftAPIKey = ""
        await credentials.finishRead(0, key: "stored-key")
        await model.waitForInitialLoad()

        XCTAssertEqual(model.draftAPIKey, "")
    }

    func testBeginShutdownCancelsActiveConnectionCheckAndDisablesNewChecks() async {
        let checker = ControlledConnectionChecker()
        let model = makeModel(connectionChecker: checker)
        model.draftAPIKey = "key"
        model.checkConnection()
        guard await waitForConnectionCallCount(1, checker: checker) else { return }
        XCTAssertEqual(model.connectionState, .checking)

        model.beginShutdown()

        XCTAssertEqual(model.connectionState, .idle)
        XCTAssertFalse(model.canCheckConnection)
        model.checkConnection()
        await checker.succeed(call: 0)
        await allowLateResultsToArrive()
        let calls = await checker.callCount()
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(model.connectionState, .idle)
    }

    func testNoOpDraftAssignmentsAndSavePreserveConnectionState() async {
        let store = SettingsStore(defaults: defaults)
        let checker = RecordingConnectionChecker()
        let model = await loaded(makeModel(store: store, connectionChecker: checker))

        model.draftProviderURL = "https://saved.example/v1"
        model.draftModel = "saved/model"
        model.draftAPIKey = "saved-key"
        model.draftPartialPreviewEnabled = true
        model.checkConnection()
        guard await waitForConnectionState(.success, model: model) else { return }

        model.draftProviderURL = "https://saved.example/v1"
        model.draftModel = "saved/model"
        model.draftAPIKey = "saved-key"
        model.draftPartialPreviewEnabled = true
        XCTAssertEqual(model.connectionState, .success)

        let saved = await model.save()
        XCTAssertTrue(saved)
        XCTAssertEqual(model.saveState, .success)
        XCTAssertEqual(model.connectionState, .success)
    }

    func testProviderURLChangeBindsUnboundKeyButNotBoundOrigin() async {
        let checker = RecordingConnectionChecker()
        let model = makeModel(connectionChecker: checker)
        model.draftProviderURL = "not a url"
        model.draftAPIKey = "draft-secret"
        model.draftProviderURL = "https://saved.example/v1"
        model.draftModel = "saved/model"
        model.checkConnection()
        guard await waitForConnectionState(.success, model: model) else { return }
        let call = await checker.recordedCall()
        XCTAssertEqual(call?.url.absoluteString, "https://saved.example/v1")
        XCTAssertEqual(call?.apiKey, "draft-secret")

        model.draftProviderURL = "https://other.example/v1"
        model.checkConnection()
        XCTAssertEqual(
            model.connectionState,
            .failure(CredentialStoreError.providerOriginMismatch.localizedDescription)
        )
    }

    func testCheckConnectionWaitsForInFlightCredentialLoad() async {
        let credentials = ControlledSettingsCredentials()
        let checker = RecordingConnectionChecker()
        let model = makeModel(credentials: credentials, connectionChecker: checker)
        model.settingsDidAppear()
        guard await credentials.waitForReads(1) else { return }

        model.checkConnection()
        XCTAssertEqual(model.connectionState, .checking)
        XCTAssertFalse(model.canCheckConnection)
        let earlyCall = await checker.recordedCall()
        XCTAssertNil(earlyCall)

        await credentials.finishRead(0, key: "loaded-secret")
        guard await waitForConnectionState(.success, model: model) else { return }
        let call = await checker.recordedCall()
        XCTAssertEqual(call?.url.absoluteString, SettingsStore.defaultProviderURLString)
        XCTAssertEqual(call?.apiKey, "loaded-secret")
    }

    func testCheckConnectionWaitingOnFailedKeychainLoadPreservesLoadError() async {
        let credentials = ControlledSettingsCredentials()
        let checker = RecordingConnectionChecker()
        let model = makeModel(credentials: credentials, connectionChecker: checker)
        model.settingsDidAppear()
        guard await credentials.waitForReads(1) else { return }

        model.checkConnection()
        XCTAssertEqual(model.connectionState, .checking)
        XCTAssertFalse(model.canCheckConnection)

        let error = CredentialStoreError.keychainFailure(-25293)
        await credentials.failRead(0, with: error)
        await model.waitForInitialLoad()
        guard await waitForConnectionState(.idle, model: model) else { return }

        XCTAssertTrue(model.canCheckConnection)
        XCTAssertEqual(model.loadMessage, error.localizedDescription)
        XCTAssertEqual(
            model.feedback,
            SettingsViewModel.Feedback(text: error.localizedDescription, isError: true)
        )
        let call = await checker.recordedCall()
        XCTAssertNil(call)
    }

    func testCheckConnectionWaitingOnOriginMismatchDiscardLoadPreservesLoadError() async {
        let credentials = ControlledSettingsCredentials()
        let checker = RecordingConnectionChecker()
        let model = makeModel(credentials: credentials, connectionChecker: checker)
        model.settingsDidAppear()
        guard await credentials.waitForReads(1) else { return }
        await credentials.finishRead(0, key: "stored-secret")
        await model.waitForInitialLoad()

        model.discardDraftChanges()
        guard await credentials.waitForReads(2) else { return }
        XCTAssertEqual(model.draftAPIKey, "")

        model.checkConnection()
        XCTAssertEqual(model.connectionState, .checking)

        let error = CredentialStoreError.providerOriginMismatch
        await credentials.failRead(1, with: error)
        await model.waitForInitialLoad()
        guard await waitForConnectionState(.idle, model: model) else { return }

        XCTAssertTrue(model.canCheckConnection)
        XCTAssertEqual(model.loadMessage, error.localizedDescription)
        XCTAssertEqual(
            model.feedback,
            SettingsViewModel.Feedback(text: error.localizedDescription, isError: true)
        )
        let call = await checker.recordedCall()
        XCTAssertNil(call)
    }

    func testTypingKeyDuringInFlightLoadAllowsImmediateConnectionCheck() async {
        let credentials = ControlledSettingsCredentials()
        let checker = RecordingConnectionChecker()
        let model = makeModel(credentials: credentials, connectionChecker: checker)
        model.settingsDidAppear()
        guard await credentials.waitForReads(1) else { return }

        model.checkConnection()
        XCTAssertEqual(model.connectionState, .checking)

        model.draftAPIKey = "typed-secret"
        XCTAssertEqual(model.connectionState, .idle)

        model.checkConnection()
        guard await waitForConnectionState(.success, model: model) else { return }
        let call = await checker.recordedCall()
        XCTAssertEqual(call?.apiKey, "typed-secret")

        await credentials.failRead(0, with: CredentialStoreError.keychainFailure(-25293))
        await model.waitForInitialLoad()
        XCTAssertEqual(model.draftAPIKey, "typed-secret")
        XCTAssertEqual(model.connectionState, .success)
    }

    func testDraftChangeWhileWaitingForLoadCancelsConnectionCheck() async {
        let credentials = ControlledSettingsCredentials()
        let checker = RecordingConnectionChecker()
        let model = makeModel(credentials: credentials, connectionChecker: checker)
        model.settingsDidAppear()
        guard await credentials.waitForReads(1) else { return }

        model.checkConnection()
        XCTAssertEqual(model.connectionState, .checking)
        model.draftModel = "edited/model"
        XCTAssertEqual(model.connectionState, .idle)

        await credentials.finishRead(0, key: "loaded-secret")
        await allowLateResultsToArrive()
        let call = await checker.recordedCall()
        XCTAssertNil(call)
        XCTAssertEqual(model.connectionState, .idle)
    }

    func testCanCheckConnectionIsObservedWhenConnectionStateChanges() async {
        let checker = ControlledConnectionChecker()
        let model = makeModel(connectionChecker: checker)
        model.draftAPIKey = "key"
        let changed = Mutex(false)
        withObservationTracking {
            _ = model.canCheckConnection
        } onChange: {
            changed.withLock { $0 = true }
        }

        model.checkConnection()
        XCTAssertEqual(model.connectionState, .checking)
        guard await waitUntil({ changed.withLock { $0 } }) else {
            XCTFail("canCheckConnection change was not observed")
            return
        }
        XCTAssertFalse(model.canCheckConnection)
        guard await waitForConnectionCallCount(1, checker: checker) else { return }

        await checker.succeed(call: 0)
        guard await waitForConnectionState(.success, model: model) else { return }
        XCTAssertTrue(model.canCheckConnection)
    }

    func testPendingCredentialLoadDoesNotFillKeyIntoDifferentProviderOrigin() async {
        let credentials = ControlledSettingsCredentials()
        let checker = RecordingConnectionChecker()
        let model = makeModel(credentials: credentials, connectionChecker: checker)
        model.settingsDidAppear()
        guard await credentials.waitForReads(1) else { return }
        model.draftProviderURL = "https://other.example/v1"
        await credentials.finishRead(0, key: "original-key")
        await model.waitForInitialLoad()

        XCTAssertEqual(model.draftAPIKey, "")
        model.checkConnection()
        guard await waitForConnectionState(.success, model: model) else { return }
        let call = await checker.recordedCall()
        XCTAssertEqual(call?.url.absoluteString, "https://other.example/v1")
        XCTAssertEqual(call?.apiKey, "")
    }

    func testShutdownAndCancellationWaitForStartedSaveSnapshotApplication() async {
        let store = SettingsStore(defaults: defaults)
        let credentials = ControlledSettingsCredentials()
        let model = makeModel(store: store, credentials: credentials)
        model.settingsDidAppear()
        guard await credentials.waitForReads(1) else { return }
        await credentials.finishRead(0, key: nil)
        await model.waitForInitialLoad()
        model.draftModel = "saved/model"
        model.draftAPIKey = "saved-key"
        let save = Task { await model.save() }
        guard await credentials.waitForWrite() else { return }
        save.cancel()
        model.beginShutdown()
        var waiting = false
        var finished = false
        let flush = Task { waiting = true; await model.flushStartedSave(); finished = true }
        guard await waitUntil({ waiting }) else {
            XCTFail("Timed out waiting for flush task to start")
            return
        }
        XCTAssertFalse(finished)
        await credentials.finishWrite()
        let close = await save.value
        await flush.value
        XCTAssertFalse(close)
        XCTAssertEqual(store.model, "saved/model")
        XCTAssertEqual(model.draftAPIKey, "saved-key")
        XCTAssertTrue(finished)
    }

    func testDiscardInvalidatesStillPendingInitialLoad() async {
        let credentials = ControlledSettingsCredentials()
        let model = makeModel(credentials: credentials)
        model.settingsDidAppear()
        guard await credentials.waitForReads(1) else { return }
        model.discardDraftChanges()
        guard await credentials.waitForReads(2) else { return }
        await credentials.finishRead(0, key: "obsolete")
        await credentials.finishRead(1, key: "fresh")
        await model.waitForInitialLoad()
        XCTAssertEqual(model.draftAPIKey, "fresh")
    }

    func testReadOnlySaveCannotApplyAfterShutdownOrCancellation() async {
        for shutdown in [true, false] {
            let (defaults, suiteName) = makeDefaults()
            defer { defaults.removePersistentDomain(forName: suiteName) }
            let store = SettingsStore(defaults: defaults)
            let credentials = ControlledSettingsCredentials()
            let model = makeModel(store: store, credentials: credentials)
            model.settingsDidAppear()
            guard await credentials.waitForReads(1) else { return }
            await credentials.finishRead(0, key: "original-key")
            await model.waitForInitialLoad()
            model.draftProviderURL = "https://liteapi.gotacat.dev/v1"
            model.draftModel = "unstarted/model"
            model.draftAPIKey = ""
            let save = Task { await model.save() }
            guard await credentials.waitForReads(2) else { return }
            XCTAssertTrue(model.isSaving)
            if shutdown {
                model.beginShutdown()
                await model.flushStartedSave()
                XCTAssertTrue(model.isSaving)
            } else {
                save.cancel()
            }
            await credentials.finishRead(1, key: "late-key")
            let close = await save.value
            XCTAssertFalse(close)
            XCTAssertEqual(store.providerURLString, SettingsStore.defaultProviderURLString)
            XCTAssertEqual(store.model, SettingsStore.defaultModel)
            XCTAssertEqual(model.draftProviderURL, "https://liteapi.gotacat.dev/v1")
            XCTAssertEqual(model.draftModel, "unstarted/model")
            XCTAssertEqual(model.draftAPIKey, "")
            XCTAssertNotEqual(model.saveState, .success)
            XCTAssertFalse(model.isSaving)
        }
    }

    func testDelayedInitialReadDoesNotRevealKeyAfterLeavingAndReturningToSettings() async {
        enum LeaveMethod {
            case popoverClose
            case navigateToHistory
        }

        for leaveMethod in [LeaveMethod.popoverClose, .navigateToHistory] {
            let (defaults, suiteName) = makeDefaults()
            defer { defaults.removePersistentDomain(forName: suiteName) }
            let credentials = ControlledSettingsCredentials()
            let model = makeModel(suite: defaults, credentials: credentials)
            let coordinator = PopoverCoordinator()
            bindPresentationLifecycle(coordinator, to: model)
            coordinator.page = .settings
            let first = coordinator.settingsPresentation
            XCTAssertNotNil(first)
            model.settingsDidAppear()
            guard await credentials.waitForReads(1) else { return }
            model.showsAPIKey = true

            switch leaveMethod {
            case .popoverClose:
                coordinator.endSettingsPresentation()
                assertSecureFieldShown(model)
            case .navigateToHistory:
                coordinator.page = .history
                XCTAssertNil(coordinator.settingsPresentation)
                assertSecureFieldShown(model)
                guard case .history = coordinator.page else {
                    return XCTFail("Expected history page")
                }
            }

            coordinator.page = .settings
            let reopened = coordinator.settingsPresentation
            XCTAssertNotNil(reopened)
            XCTAssertNotEqual(first, reopened)
            assertSecureFieldShown(model)

            await credentials.finishRead(0, key: "stored-secret")
            await model.waitForInitialLoad()

            XCTAssertEqual(model.draftAPIKey, "stored-secret")
            assertSecureFieldShown(model)
        }
    }

    func testDelayedDiscardReadDoesNotRevealKeyAfterCancelAndReturn() async throws {
        let credentials = ControlledSettingsCredentials()
        let model = makeModel(credentials: credentials)
        model.settingsDidAppear()
        guard await credentials.waitForReads(1) else { return }
        await credentials.finishRead(0, key: "saved-secret")
        await model.waitForInitialLoad()
        let coordinator = PopoverCoordinator()
        bindPresentationLifecycle(coordinator, to: model)
        coordinator.page = .settings
        let presentation = try XCTUnwrap(coordinator.settingsPresentation)
        model.showsAPIKey = true

        model.discardDraftChanges()
        guard await credentials.waitForReads(2) else { return }
        assertSecureFieldShown(model)
        XCTAssertTrue(coordinator.closeSettings(presentation))
        guard case .editor = coordinator.page else {
            return XCTFail("Expected cancel to return to editor")
        }
        assertSecureFieldShown(model)

        coordinator.page = .settings
        XCTAssertNotEqual(coordinator.settingsPresentation, presentation)
        await credentials.finishRead(1, key: "saved-secret")
        await model.waitForInitialLoad()

        XCTAssertEqual(model.draftAPIKey, "saved-secret")
        assertSecureFieldShown(model)
    }

    func testDelayedSaveResetsVisibilityAndStaleCompletionLeavesReopenedSettingsIntact() async throws {
        let credentials = ControlledSettingsCredentials()
        let model = makeModel(credentials: credentials)
        model.settingsDidAppear()
        guard await credentials.waitForReads(1) else { return }
        await credentials.finishRead(0, key: nil)
        await model.waitForInitialLoad()
        let coordinator = PopoverCoordinator()
        bindPresentationLifecycle(coordinator, to: model)
        coordinator.page = .settings
        let first = try XCTUnwrap(coordinator.settingsPresentation)
        model.draftModel = "saved/model"
        model.draftAPIKey = "saved-key"
        model.showsAPIKey = true
        let save = Task { @MainActor in
            guard await model.save() else { return false }
            return coordinator.closeSettings(first)
        }
        guard await credentials.waitForWrite() else { return }
        XCTAssertTrue(model.isSaving)
        assertSecureFieldShown(model)

        model.showsAPIKey = true
        coordinator.endSettingsPresentation()
        assertSecureFieldShown(model)
        XCTAssertNil(coordinator.settingsPresentation)

        coordinator.page = .settings
        let reopened = try XCTUnwrap(coordinator.settingsPresentation)
        XCTAssertNotEqual(first, reopened)
        assertSecureFieldShown(model)
        model.showsAPIKey = true
        await credentials.finishWrite()
        let closed = await save.value

        XCTAssertFalse(closed)
        XCTAssertEqual(coordinator.page, .settings)
        XCTAssertEqual(coordinator.settingsPresentation, reopened)
        XCTAssertEqual(SettingsStore(defaults: defaults).model, "saved/model")
        XCTAssertEqual(model.draftModel, "saved/model")
        XCTAssertEqual(model.draftAPIKey, "saved-key")
        assertSecureFieldShown(model)
    }

    func testStaleSaveCompletionLeavesHistoryIntact() async throws {
        let credentials = ControlledSettingsCredentials()
        let model = makeModel(credentials: credentials)
        model.settingsDidAppear()
        guard await credentials.waitForReads(1) else { return }
        await credentials.finishRead(0, key: nil)
        await model.waitForInitialLoad()
        let coordinator = PopoverCoordinator()
        bindPresentationLifecycle(coordinator, to: model)
        coordinator.page = .settings
        let first = try XCTUnwrap(coordinator.settingsPresentation)
        model.draftModel = "saved/model"
        model.draftAPIKey = "saved-key"
        let save = Task { @MainActor in
            guard await model.save() else { return false }
            return coordinator.closeSettings(first)
        }
        guard await credentials.waitForWrite() else { return }

        coordinator.page = .history
        XCTAssertNil(coordinator.settingsPresentation)
        assertSecureFieldShown(model)
        await credentials.finishWrite()
        let closed = await save.value

        XCTAssertFalse(closed)
        guard case .history = coordinator.page else {
            return XCTFail("Stale save must leave history open")
        }
        XCTAssertNil(coordinator.settingsPresentation)
        assertSecureFieldShown(model)
    }

    func testContinuousSettingsPresentationClosesAfterSave() async throws {
        let credentials = ControlledSettingsCredentials()
        let model = makeModel(credentials: credentials)
        model.settingsDidAppear()
        guard await credentials.waitForReads(1) else { return }
        await credentials.finishRead(0, key: nil)
        await model.waitForInitialLoad()
        let coordinator = PopoverCoordinator()
        bindPresentationLifecycle(coordinator, to: model)
        coordinator.page = .settings
        let presentation = try XCTUnwrap(coordinator.settingsPresentation)
        model.draftModel = "saved/model"
        model.draftAPIKey = "saved-key"
        model.showsAPIKey = true
        let save = Task { @MainActor in
            guard await model.save() else { return false }
            return coordinator.closeSettings(presentation)
        }
        guard await credentials.waitForWrite() else { return }
        XCTAssertEqual(coordinator.settingsPresentation, presentation)
        assertSecureFieldShown(model)
        await credentials.finishWrite()
        let closed = await save.value

        XCTAssertTrue(closed)
        guard case .editor = coordinator.page else {
            return XCTFail("Continuous settings presentation must return to editor after save")
        }
        XCTAssertNil(coordinator.settingsPresentation)
        assertSecureFieldShown(model)
        XCTAssertEqual(model.draftAPIKey, "saved-key")
    }

    func testReturningToSettingsAfterDelayedReadRendersSecureAPIKeyField() async throws {
        let credentials = ControlledSettingsCredentials()
        let model = makeModel(credentials: credentials)
        model.settingsDidAppear()
        guard await credentials.waitForReads(1) else { return }
        let coordinator = PopoverCoordinator()
        bindPresentationLifecycle(coordinator, to: model)
        coordinator.page = .settings
        let first = try XCTUnwrap(coordinator.settingsPresentation)
        let updates = UpdateViewModel()
        let host = NSHostingView(rootView: SettingsView(
            model: model,
            updates: updates,
            presentation: first,
            close: { _ in }
        ))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 500),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        defer {
            model.beginShutdown()
            window.contentView = nil
        }
        model.showsAPIKey = true
        try await waitForAPIKeyField(in: host) { !($0 is NSSecureTextField) }

        coordinator.endSettingsPresentation()
        coordinator.page = .settings
        let reopened = try XCTUnwrap(coordinator.settingsPresentation)
        host.rootView = SettingsView(
            model: model,
            updates: updates,
            presentation: reopened,
            close: { _ in }
        )
        try await waitForAPIKeyField(in: host) { $0 is NSSecureTextField }

        await credentials.finishRead(0, key: "stored-secret")
        await model.waitForInitialLoad()

        XCTAssertEqual(model.draftAPIKey, "stored-secret")
        try await waitForAPIKeyField(in: host) { $0 is NSSecureTextField }
        let fields = apiKeyFields(in: host)
        XCTAssertEqual(fields.count, 1)
        XCTAssertTrue(fields.first is NSSecureTextField)
    }

    func testLoginItemErrorDescriptionReachesFeedbackWhileUnknownErrorsStayRedacted() {
        let service = FakeSettingsLoginItemService()
        service.registerError = LoginItemError.foreignLaunchAgent
        let model = makeModel(connectionChecker: ControlledConnectionChecker(), loginItem: LoginItemController(service: service))

        model.setLoginItemEnabled(true)
        XCTAssertEqual(
            model.loginItemMessage,
            "Файл автозапуска уже принадлежит другому приложению."
        )

        service.registerError = NSError(domain: "PrivateSystemError", code: 99)
        model.setLoginItemEnabled(true)
        XCTAssertEqual(
            model.loginItemMessage,
            "Не удалось выполнить действие. Попробуй ещё раз."
        )
    }

    func testEndingSettingsPresentationClearsStaleSaveSuccessState() async {
        let model = makeModel(connectionChecker: ControlledConnectionChecker())
        model.hideAPIKey()
        model.draftAPIKey = "fresh-secret"
        let saved = await model.save()
        XCTAssertTrue(saved)
        XCTAssertEqual(model.saveState, .success)

        model.endSettingsPresentation()
        XCTAssertEqual(model.saveState, .idle)
    }

    func testSaveAndEndSettingsPresentationCancelInFlightConnectionCheckAndIgnoreLateResults() async {
        for shouldFailLate in [true, false] {
            let (defaults, suiteName) = makeDefaults()
            defer { defaults.removePersistentDomain(forName: suiteName) }
            let checker = ControlledConnectionChecker()
            let model = await loaded(
                makeModel(suite: defaults, connectionChecker: checker)
            )
            model.draftProviderURL = "https://saved.example/v1"
            model.draftModel = "saved/model"
            model.draftAPIKey = "saved-key"

            model.checkConnection()
            guard await waitForConnectionCallCount(1, checker: checker) else { return }
            XCTAssertEqual(model.connectionState, .checking)

            let saved = await model.save()
            XCTAssertTrue(saved)
            XCTAssertEqual(checker.cancellationCount(), 1)
            XCTAssertEqual(model.connectionState, .idle)
            XCTAssertEqual(model.saveState, .success)

            model.endSettingsPresentation()
            XCTAssertEqual(model.connectionState, .idle)
            XCTAssertEqual(model.saveState, .idle)

            if shouldFailLate {
                await checker.fail(call: 0, with: APIError.unauthorized)
            } else {
                await checker.succeed(call: 0)
            }
            await allowLateResultsToArrive()

            XCTAssertEqual(model.connectionState, .idle)
            XCTAssertNil(model.feedback)
        }
    }

    func testEndSettingsPresentationCancelsInFlightCheckAndPreservesCompletedConnectionStates() async {
        let checker = ControlledConnectionChecker()
        let model = await loaded(makeModel(connectionChecker: checker))
        model.draftAPIKey = "saved-key"

        // In-flight check is cancelled and late failure is ignored.
        model.checkConnection()
        guard await waitForConnectionCallCount(1, checker: checker) else { return }
        XCTAssertEqual(model.connectionState, .checking)

        model.endSettingsPresentation()
        XCTAssertEqual(checker.cancellationCount(), 1)
        XCTAssertEqual(model.connectionState, .idle)

        await checker.fail(call: 0, with: APIError.unauthorized)
        await allowLateResultsToArrive()
        XCTAssertEqual(model.connectionState, .idle)
        XCTAssertNil(model.feedback)

        // Completed success survives endSettingsPresentation().
        model.checkConnection()
        guard await waitForConnectionCallCount(2, checker: checker) else { return }
        await checker.succeed(call: 1)
        guard await waitForConnectionState(.success, model: model) else { return }
        model.endSettingsPresentation()
        XCTAssertEqual(model.connectionState, .success)

        // Completed failure survives both no-op save() and endSettingsPresentation().
        model.checkConnection()
        guard await waitForConnectionCallCount(3, checker: checker) else { return }
        await checker.fail(call: 2, with: APIError.unauthorized)
        guard await waitForConnectionState(
            .failure(APIError.unauthorized.localizedDescription),
            model: model
        ) else { return }
        let saved = await model.save()
        XCTAssertTrue(saved)
        XCTAssertEqual(
            model.connectionState,
            .failure(APIError.unauthorized.localizedDescription)
        )
        model.endSettingsPresentation()
        XCTAssertEqual(
            model.connectionState,
            .failure(APIError.unauthorized.localizedDescription)
        )
    }

    func testSaveKeychainFailureCancelsPendingLoadConnectionCheckAndPreservesFeedback() async {
        let credentials = ControlledSettingsCredentials()
        let checker = ControlledConnectionChecker()
        let model = makeModel(credentials: credentials, connectionChecker: checker)

        model.settingsDidAppear()
        guard await credentials.waitForReads(1) else { return }

        model.checkConnection()
        XCTAssertEqual(model.connectionState, .checking)

        let saveTask = Task { await model.save() }
        guard await credentials.waitForReads(2) else { return }
        XCTAssertEqual(model.connectionState, .idle)

        let keychainError = CredentialStoreError.keychainFailure(-25293)
        await credentials.failRead(1, with: keychainError)
        let saved = await saveTask.value
        XCTAssertFalse(saved)

        await credentials.finishRead(0, key: nil)
        await allowLateResultsToArrive()

        let callCount = await checker.callCount()
        XCTAssertEqual(callCount, 0)
        XCTAssertEqual(model.connectionState, .idle)
        XCTAssertEqual(model.saveState, .failure(keychainError.localizedDescription))
        XCTAssertEqual(
            model.feedback,
            SettingsViewModel.Feedback(text: keychainError.localizedDescription, isError: true)
        )
    }

    func testSaveSuccessAndEndPresentationCancelPendingLoadConnectionCheck() async {
        let credentials = ControlledSettingsCredentials()
        let checker = ControlledConnectionChecker()
        let model = makeModel(credentials: credentials, connectionChecker: checker)

        model.settingsDidAppear()
        guard await credentials.waitForReads(1) else { return }

        model.checkConnection()
        XCTAssertEqual(model.connectionState, .checking)

        let saveTask = Task { await model.save() }
        guard await credentials.waitForReads(2) else { return }
        XCTAssertEqual(model.connectionState, .idle)

        await credentials.finishRead(1, key: nil)
        let saved = await saveTask.value
        XCTAssertTrue(saved)

        model.endSettingsPresentation()
        XCTAssertEqual(model.saveState, .idle)
        XCTAssertEqual(model.connectionState, .idle)

        await credentials.finishRead(0, key: "stored-key")
        await allowLateResultsToArrive()

        let callCount = await checker.callCount()
        XCTAssertEqual(callCount, 0)
        XCTAssertEqual(model.connectionState, .idle)
    }

    func testEndSettingsPresentationCancelsPendingLoadConnectionCheck() async {
        let credentials = ControlledSettingsCredentials()
        let checker = ControlledConnectionChecker()
        let model = makeModel(credentials: credentials, connectionChecker: checker)

        model.settingsDidAppear()
        guard await credentials.waitForReads(1) else { return }

        model.checkConnection()
        XCTAssertEqual(model.connectionState, .checking)

        model.endSettingsPresentation()
        XCTAssertEqual(model.connectionState, .idle)

        await credentials.finishRead(0, key: "stored-key")
        await model.waitForInitialLoad()
        await allowLateResultsToArrive()

        let callCount = await checker.callCount()
        XCTAssertEqual(callCount, 0)
        XCTAssertEqual(model.connectionState, .idle)
    }

    func testSettingsReappearRetriesFailedInitialCredentialLoadAfterPopoverClose() async {
        let credentials = ControlledSettingsCredentials()
        let model = makeModel(credentials: credentials)

        model.settingsDidAppear()
        guard await credentials.waitForReads(1) else { return }
        await credentials.failRead(0, with: CredentialStoreError.keychainFailure(-25293))
        await model.waitForInitialLoad()

        XCTAssertEqual(
            model.loadMessage,
            CredentialStoreError.keychainFailure(-25293).localizedDescription
        )
        XCTAssertEqual(model.draftAPIKey, "")

        // Transient popover dismissal only ends presentation and hides the key.
        model.endSettingsPresentation()
        model.hideAPIKey()

        // Reopening settings retries the failed Keychain load and recovers.
        model.settingsDidAppear()
        guard await credentials.waitForReads(2) else { return }
        await credentials.finishRead(1, key: "recovered-key")
        await model.waitForInitialLoad()

        XCTAssertNil(model.loadMessage)
        XCTAssertNil(model.feedback)
        XCTAssertEqual(model.draftAPIKey, "recovered-key")

        // Subsequent opens do not re-read Keychain once recovered.
        model.endSettingsPresentation()
        model.settingsDidAppear()
        await allowLateResultsToArrive()
        let finalReadCount = await credentials.readCount
        XCTAssertEqual(finalReadCount, 2)
    }

    func testReloadingKeyAfterLoadErrorClearsStaleConnectionFailure() async {
        let credentials = ControlledSettingsCredentials()
        let checker = ControlledConnectionChecker()
        let model = makeModel(credentials: credentials, connectionChecker: checker)
        model.settingsDidAppear()
        guard await credentials.waitForReads(1) else { return }
        await credentials.failRead(0, with: CredentialStoreError.keychainFailure(-25293))
        await model.waitForInitialLoad()
        XCTAssertNotNil(model.loadMessage)

        model.checkConnection()
        guard await waitForConnectionCallCount(1, checker: checker) else { return }
        await checker.fail(call: 0, with: APIError.unauthorized)
        guard await waitForConnectionState(
            .failure(APIError.unauthorized.localizedDescription),
            model: model
        ) else { return }

        model.settingsDidAppear()
        guard await credentials.waitForReads(2) else { return }
        await credentials.finishRead(1, key: "recovered-key")
        await model.waitForInitialLoad()

        XCTAssertEqual(model.draftAPIKey, "recovered-key")
        XCTAssertNil(model.loadMessage)
        XCTAssertEqual(model.connectionState, .idle)
        XCTAssertNil(model.feedback)
    }

    func testSettingsReappearAfterLoadErrorDoesNotOverwriteUserDraft() async {
        let credentials = ControlledSettingsCredentials()
        let model = makeModel(credentials: credentials)

        model.settingsDidAppear()
        guard await credentials.waitForReads(1) else { return }
        await credentials.failRead(0, with: CredentialStoreError.keychainFailure(-25293))
        await model.waitForInitialLoad()
        XCTAssertNotNil(model.loadMessage)

        model.draftAPIKey = "user-typed-draft"
        model.endSettingsPresentation()
        model.hideAPIKey()

        model.settingsDidAppear()
        await allowLateResultsToArrive()

        let readCount = await credentials.readCount
        XCTAssertEqual(readCount, 1)
        XCTAssertEqual(model.draftAPIKey, "user-typed-draft")
    }

    func testSettingsReappearDoesNotDuplicateRetryWhileLoadOrSaveIsInFlight() async {
        let credentials = ControlledSettingsCredentials()
        let model = makeModel(credentials: credentials)

        model.settingsDidAppear()
        guard await credentials.waitForReads(1) else { return }
        await credentials.failRead(0, with: CredentialStoreError.keychainFailure(-25293))
        await model.waitForInitialLoad()

        // Retry starts on reopen; repeated appear while in flight must not duplicate.
        model.settingsDidAppear()
        guard await credentials.waitForReads(2) else { return }
        model.settingsDidAppear()
        await allowLateResultsToArrive()
        let readsDuringRetry = await credentials.readCount
        XCTAssertEqual(readsDuringRetry, 2)

        await credentials.failRead(1, with: CredentialStoreError.keychainFailure(-25293))
        await model.waitForInitialLoad()
        XCTAssertNotNil(model.loadMessage)

        // While a save is in flight, settingsDidAppear must not kick off a concurrent load.
        let saveTask = Task { await model.save() }
        guard await credentials.waitForReads(3) else { return }
        XCTAssertTrue(model.isSaving)
        model.settingsDidAppear()
        await allowLateResultsToArrive()
        let readsDuringSave = await credentials.readCount
        XCTAssertEqual(readsDuringSave, 3)

        await credentials.finishRead(2, key: "saved-existing-key")
        let saved = await saveTask.value
        XCTAssertTrue(saved)
        XCTAssertNil(model.loadMessage)
        XCTAssertEqual(model.draftAPIKey, "saved-existing-key")
    }

    private func apiKeyFields(in view: NSView) -> [NSTextField] {
        let own: [NSTextField] = (view as? NSTextField).map { field in
            field.placeholderString == "API-ключ" ? [field] : []
        } ?? []
        return own + view.subviews.flatMap { apiKeyFields(in: $0) }
    }

    private func waitForAPIKeyField(
        in host: NSView,
        matching predicate: (NSTextField) -> Bool
    ) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        repeat {
            host.layoutSubtreeIfNeeded()
            if let field = apiKeyFields(in: host).first, predicate(field) { return }
            try await Task.sleep(for: .milliseconds(2))
        } while ContinuousClock.now < deadline
        XCTFail("API key field did not reach the expected secure/plain state")
        throw CancellationError()
    }

    private func bindPresentationLifecycle(
        _ coordinator: PopoverCoordinator,
        to model: SettingsViewModel
    ) {
        coordinator.onSettingsPresentationBegan = { [weak model] in
            model?.hideAPIKey()
        }
        coordinator.onSettingsPresentationEnded = { [weak model] in
            model?.endSettingsPresentation()
        }
    }

    private func assertSecureFieldShown(
        _ model: SettingsViewModel,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertFalse(
            model.showsAPIKey,
            "SecureField is shown for the API key while showsAPIKey is false",
            file: file,
            line: line
        )
    }

    private func loaded(_ model: SettingsViewModel) async -> SettingsViewModel {
        model.settingsDidAppear()
        await model.waitForInitialLoad()
        return model
    }

    private func makeModel(
        store: SettingsStore? = nil,
        suite: UserDefaults? = nil,
        credentials: any AsyncCredentialStoring = MemoryCredentialStore(),
        connectionChecker: any ConnectionChecking = RecordingConnectionChecker(),
        loginItem: LoginItemController = LoginItemController(service: FakeSettingsLoginItemService())
    ) -> SettingsViewModel {
        SettingsViewModel(
            store: store ?? SettingsStore(defaults: suite ?? defaults),
            credentials: credentials,
            connectionChecker: connectionChecker,
            loginItem: loginItem
        )
    }

    private func makeDefaults() -> (UserDefaults, String) {
        let suiteName = "dev.gotacat.Rusifikator.settings-view-model.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    private func waitForConnectionCallCount(
        _ expected: Int,
        checker: ControlledConnectionChecker
    ) async -> Bool {
        let reached = await checker.waitForCalls(expected)
        if !reached {
            let count = await checker.callCount()
            XCTFail("Timed out waiting for \(expected) connection call(s), got \(count)")
        }
        return reached
    }

    private func waitForConnectionState(
        _ expected: SettingsViewModel.ConnectionState,
        model: SettingsViewModel
    ) async -> Bool {
        let reached = await waitUntil { model.connectionState == expected }
        if !reached {
            XCTFail(
                "Timed out waiting for connection state \(expected), got \(model.connectionState)"
            )
        }
        return reached
    }

    private func waitForEditorCallCount(
        _ expected: Int,
        client: RecordingEditorAPIClient
    ) async -> Bool {
        let reached = await client.waitForCalls(expected)
        if !reached {
            let count = await client.recordedCalls().count
            XCTFail("Timed out waiting for \(expected) editor call(s), got \(count)")
        }
        return reached
    }

    private func waitForPausedCallCount(
        _ expected: Int,
        client: PausedEditorAPIClient
    ) async -> Bool {
        let reached = await client.waitForCalls(expected)
        if !reached {
            XCTFail("Timed out waiting for paused editor call")
        }
        return reached
    }

    private func waitForEditorState(
        _ expected: EditorState,
        model: EditorViewModel
    ) async -> Bool {
        let reached = await waitUntil { model.state == expected }
        if !reached {
            XCTFail("Timed out waiting for editor state \(expected), got \(model.state)")
        }
        return reached
    }

    private func waitForRecordedCall(
        checker: RecordingConnectionChecker
    ) async -> RecordingConnectionChecker.Call? {
        let call = await checker.waitForCall()
        if call == nil {
            XCTFail("Timed out waiting for a recorded connection check call")
        }
        return call
    }
}

private actor MemoryCredentialStore: AsyncCredentialStoring {
    private var key: String?
    private var origin: String?
    private var saveCount = 0
    private(set) var readCount = 0

    func saveAPIKey(_ apiKey: String, for providerURL: URL, operation: CredentialWriteOperation) throws {
        operation.markStarted()
        saveCount += 1
        key = apiKey
        origin = try ProviderOrigin.canonicalString(for: providerURL)
    }

    func recordedSaveCount() -> Int {
        saveCount
    }

    func apiKey(for providerURL: URL) throws -> String? {
        readCount += 1
        guard let key else { return nil }
        guard origin == (try ProviderOrigin.canonicalString(for: providerURL)) else {
            throw CredentialStoreError.providerOriginMismatch
        }
        return key
    }

    func deleteAPIKey(operation: CredentialWriteOperation) throws {
        key = nil
        origin = nil
    }
}

private actor RecordingConnectionChecker: ConnectionChecking {
    struct Call: Sendable {
        let url: URL
        let model: String
        let apiKey: String
    }

    private var call: Call?
    private var callWaiters: [UUID: CheckedContinuation<Call?, Never>] = [:]

    func checkConnection(baseURL: URL, model: String, apiKey: String) async throws {
        let recorded = Call(url: baseURL, model: model, apiKey: apiKey)
        call = recorded
        let waiters = callWaiters.values
        callWaiters.removeAll()
        for waiter in waiters {
            waiter.resume(returning: recorded)
        }
    }

    func recordedCall() -> Call? {
        call
    }

    func waitForCall(timeout: Duration = .seconds(2)) async -> Call? {
        if let call { return call }
        return await waitWithTimeout(
            timeout: timeout,
            timeoutValue: nil,
            register: { id, continuation in
                if let call = self.call {
                    continuation.resume(returning: call)
                } else {
                    self.callWaiters[id] = continuation
                }
            },
            cancel: { id in
                await self.finishCallWaiter(id)
            }
        )
    }

    private func finishCallWaiter(_ id: UUID) {
        callWaiters.removeValue(forKey: id)?.resume(returning: nil)
    }
}

private actor ControlledConnectionChecker: ConnectionChecking {
    private var calls: [(url: URL, model: String, apiKey: String)] = []
    private var continuations: [CheckedContinuation<Void, any Error>] = []
    private var callWaiters = CountWaiters()
    private nonisolated let cancelledCalls = Mutex(0)

    func checkConnection(baseURL: URL, model: String, apiKey: String) async throws {
        calls.append((baseURL, model, apiKey))
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                continuations.append(continuation)
                callWaiters.resume(matching: continuations.count)
            }
        } onCancel: {
            self.cancelledCalls.withLock { $0 += 1 }
        }
    }

    func callCount() -> Int {
        calls.count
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

    nonisolated func cancellationCount() -> Int {
        cancelledCalls.withLock { $0 }
    }

    func succeed(call index: Int) {
        guard continuations.indices.contains(index) else {
            XCTFail("No suspended connection check at index \(index)")
            return
        }
        continuations[index].resume()
    }

    func fail(call index: Int, with error: any Error) {
        guard continuations.indices.contains(index) else {
            XCTFail("No suspended connection check at index \(index)")
            return
        }
        continuations[index].resume(throwing: error)
    }
}

private actor RecordingEditorAPIClient: EditorAPIClient {
    private var calls: [EditorRequest] = []
    private var callWaiters = CountWaiters()

    func clean(_ request: EditorRequest, onPreview: @escaping @Sendable (String) -> Void) async throws -> String {
        calls.append(request)
        callWaiters.resume(matching: calls.count)
        return "Готово"
    }

    func recordedCalls() -> [EditorRequest] {
        calls
    }

    func waitForCalls(_ count: Int, timeout: Duration = .seconds(2)) async -> Bool {
        if calls.count == count { return true }
        if calls.count > count { return false }
        return await waitWithTimeout(
            timeout: timeout,
            timeoutValue: false,
            register: { id, continuation in
                if self.calls.count == count {
                    continuation.resume(returning: true)
                } else if self.calls.count > count {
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
}

private actor FailingCredentialStore: AsyncCredentialStoring {
    enum Failure: Sendable {
        case save
        case initialRead
    }

    private let failure: Failure
    private var failedOnce = false

    init(failure: Failure) {
        self.failure = failure
    }

    func saveAPIKey(_ apiKey: String, for providerURL: URL, operation: CredentialWriteOperation) throws {
        if failure == .save {
            throw APIError.transport(requestCode: "A1B2C3D4")
        }
        operation.markStarted()
    }

    func apiKey(for providerURL: URL) async throws -> String? {
        switch failure {
        case .save:
            return nil
        case .initialRead:
            if !failedOnce {
                failedOnce = true
                throw CredentialStoreError.keychainFailure(-25293)
            }
            return "stored-key"
        }
    }

    func deleteAPIKey(operation: CredentialWriteOperation) throws {}
}

private actor PausedEditorAPIClient: EditorAPIClient {
    private var calls: [EditorRequest] = []
    private var continuations: [CheckedContinuation<String, any Error>] = []
    private var callWaiters = CountWaiters()

    func clean(_ request: EditorRequest, onPreview: @escaping @Sendable (String) -> Void) async throws -> String {
        calls.append(request)
        return try await withCheckedThrowingContinuation { continuation in
            continuations.append(continuation)
            callWaiters.resume(matching: continuations.count)
        }
    }

    func recordedCalls() -> [EditorRequest] {
        calls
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

    func succeed(call index: Int, with value: String) {
        continuations[index].resume(returning: value)
    }
}

private struct SensitiveConnectionError: LocalizedError {
    var errorDescription: String? {
        "SECRET_API_KEY SECRET_SOURCE_TEXT"
    }
}

@MainActor
private final class FakeSettingsLoginItemService: LoginItemServicing {
    var status: LoginItemController.Status = .disabled
    var registerError: (any Error)?
    var unregisterError: (any Error)?

    func register() throws {
        if let registerError {
            throw registerError
        }
        status = .enabled
    }

    func unregister() throws {
        if let unregisterError {
            throw unregisterError
        }
        status = .disabled
    }

    func openSystemSettings() {}
}

private actor RecordingResetCredentials: AsyncCredentialStoring {
    struct SaveCall: Equatable, Sendable {
        let apiKey: String
        let origin: String
    }

    private var key: String?
    private var origin: String?
    private var deleteContinuation: CheckedContinuation<Void, any Error>?
    private var deleteWaiters = CountWaiters()
    private var deleteCount = 0
    private var saves: [SaveCall] = []

    init(key: String? = nil, for originURL: URL? = nil) {
        self.key = key
        origin = originURL.flatMap { try? ProviderOrigin.canonicalString(for: $0) }
    }

    func saveAPIKey(_ apiKey: String, for providerURL: URL, operation: CredentialWriteOperation) throws {
        operation.markStarted()
        let canonical = try ProviderOrigin.canonicalString(for: providerURL)
        saves.append(SaveCall(apiKey: apiKey, origin: canonical))
        key = apiKey
        origin = canonical
    }

    func apiKey(for providerURL: URL) throws -> String? {
        guard let key else { return nil }
        guard origin == (try ProviderOrigin.canonicalString(for: providerURL)) else {
            throw CredentialStoreError.providerOriginMismatch
        }
        return key
    }

    func deleteAPIKey(operation: CredentialWriteOperation) async throws {
        operation.markStarted()
        deleteCount += 1
        try await withCheckedThrowingContinuation { continuation in
            deleteContinuation = continuation
            deleteWaiters.resume(matching: deleteCount)
        }
        key = nil
        origin = nil
    }

    func waitForDelete(_ count: Int = 1, timeout: Duration = .seconds(2)) async -> Bool {
        if deleteCount == count && deleteContinuation != nil { return true }
        let reached: Bool
        if deleteCount > count {
            reached = false
        } else {
            reached = await waitWithTimeout(
                timeout: timeout,
                timeoutValue: false,
                register: { id, continuation in
                    if self.deleteCount == count && self.deleteContinuation != nil {
                        continuation.resume(returning: true)
                    } else if self.deleteCount > count {
                        continuation.resume(returning: false)
                    } else {
                        self.deleteWaiters.register(id: id, expected: count, continuation: continuation)
                    }
                },
                cancel: { id in
                    await self.finishDeleteWaiter(id, result: false)
                }
            )
        }
        if !reached {
            XCTFail("Timed out waiting for credential deletion")
        }
        return reached
    }

    private func finishDeleteWaiter(_ id: UUID, result: Bool) {
        deleteWaiters.finish(id, result: result)
    }

    func finishDelete() {
        deleteContinuation?.resume()
        deleteContinuation = nil
    }

    func failDelete(with error: any Error) {
        deleteContinuation?.resume(throwing: error)
        deleteContinuation = nil
    }

    func storedKey() -> String? {
        key
    }

    func recordedSaves() -> [SaveCall] {
        saves
    }
}

private actor ControlledSettingsCredentials: AsyncCredentialStoring {
    private var reads: [CheckedContinuation<String?, any Error>] = []
    private var readWaiters = CountWaiters()
    private var write: CheckedContinuation<Void, any Error>?
    private var writeWaiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
    private(set) var deletes = 0
    private(set) var readCount = 0
    func apiKey(for providerURL: URL) async throws -> String? {
        readCount += 1
        return try await withCheckedThrowingContinuation { continuation in
            reads.append(continuation)
            readWaiters.resume(matching: reads.count)
        }
    }
    func saveAPIKey(_ apiKey: String, for providerURL: URL, operation: CredentialWriteOperation) async throws {
        operation.markStarted()
        try await withCheckedThrowingContinuation { continuation in
            write = continuation
            let waiters = writeWaiters.values
            writeWaiters.removeAll()
            for waiter in waiters {
                waiter.resume(returning: true)
            }
        }
    }
    func deleteAPIKey(operation: CredentialWriteOperation) async throws { deletes += 1 }
    func waitForReads(_ count: Int, timeout: Duration = .seconds(2)) async -> Bool {
        if reads.count == count { return true }
        let reached: Bool
        if reads.count > count {
            reached = false
        } else {
            reached = await waitWithTimeout(
                timeout: timeout,
                timeoutValue: false,
                register: { id, continuation in
                    if self.reads.count == count {
                        continuation.resume(returning: true)
                    } else if self.reads.count > count {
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
            XCTFail("Timed out waiting for \(count) credential read(s), got \(reads.count)")
        }
        return reached
    }
    func waitForWrite(timeout: Duration = .seconds(2)) async -> Bool {
        if write != nil { return true }
        let reached = await waitWithTimeout(
            timeout: timeout,
            timeoutValue: false,
            register: { id, continuation in
                if self.write != nil {
                    continuation.resume(returning: true)
                } else {
                    self.writeWaiters[id] = continuation
                }
            },
            cancel: { id in
                await self.finishWriteWaiter(id, result: false)
            }
        )
        if !reached {
            XCTFail("Timed out waiting for credential write to start")
        }
        return reached
    }
    private func finishReadWaiter(_ id: UUID, result: Bool) {
        readWaiters.finish(id, result: result)
    }
    private func finishWriteWaiter(_ id: UUID, result: Bool) {
        writeWaiters.removeValue(forKey: id)?.resume(returning: result)
    }
    func finishRead(_ index: Int, key: String?) {
        guard reads.indices.contains(index) else {
            XCTFail("No suspended credential read at index \(index)")
            return
        }
        reads[index].resume(returning: key)
    }
    func failRead(_ index: Int, with error: any Error) {
        guard reads.indices.contains(index) else {
            XCTFail("No suspended credential read at index \(index)")
            return
        }
        reads[index].resume(throwing: error)
    }
    func finishWrite() { write?.resume(); write = nil }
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
