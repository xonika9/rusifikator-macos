import AppKit
import SwiftUI
import Synchronization
import XCTest
@testable import Rusifikator

@MainActor
final class EditorResultSurfaceTests: XCTestCase {
    func testCompletionKeepsTextPositionAndScrollWhileEnablingFinalSelection() async throws {
        let api = ResultSurfaceAPI()
        let credentials = ResultSurfaceCredentials()
        let clipboard = RecordingClipboard()
        let surface = try await makeEditorSurface(api: api, credentials: credentials, clipboard: clipboard)
        defer {
            surface.tearDown()
            Task { await api.finish("") }
        }
        let editor = surface.editor
        let host = surface.host
        let window = surface.window
        let history = surface.history
        let readsOnEditorOpen = await credentials.readCount()
        XCTAssertEqual(readsOnEditorOpen, 0)
        let body = (1...60).map { "Синтетическая строка \($0) для проверки результата." }.joined(separator: "\n")
        editor.source = "Вымышленный исходник"
        editor.submit(baseURL: URL(string: "https://fixture.invalid")!, model: "fixture", partialPreviewEnabled: true)
        await waitForRequest(api)
        let readsAfterSubmit = await credentials.readCount()
        XCTAssertEqual(readsAfterSubmit, 1)
        await api.preview(body)
        let preview = try await waitForText(body, in: host)
        XCTAssertEqual(preview.accessibilityLabel(), "Предварительный текст, копирование недоступно")
        let previewScroll = try XCTUnwrap(preview.enclosingScrollView)
        let viewport = previewScroll.contentView.bounds.size
        XCTAssertFalse(preview.isSelectable)
        _ = window.makeFirstResponder(preview)
        XCTAssertFalse(window.firstResponder === preview, "Preview must not receive keyboard text actions")
        editor.copyResult()
        XCTAssertTrue(clipboard.values.isEmpty)
        XCTAssertTrue(history.entries.isEmpty)
        previewScroll.contentView.scroll(to: NSPoint(x: 0, y: 100))
        previewScroll.reflectScrolledClipView(previewScroll.contentView)
        let origin = previewScroll.contentView.bounds.origin
        let top = preview.convert(preview.textContainerOrigin, to: host)
        XCTAssertGreaterThan(origin.y, 0, "Fixture must actually scroll before completion")

        let confirmed = body + "\nПодтверждённое окончание."
        await api.finish(confirmed)
        try await waitUntil(in: host) { editor.state == .success && self.textViews(in: host).contains { $0.string == confirmed && $0.isSelectable } }
        let final = try XCTUnwrap(textViews(in: host).first { $0.string == confirmed })
        XCTAssertEqual(final.accessibilityLabel(), "Готовый текст")
        let finalScroll = try XCTUnwrap(final.enclosingScrollView)
        XCTAssertEqual(finalScroll.contentView.bounds.size, viewport, "Completion must not enlarge the text viewport")
        XCTAssertEqual(finalScroll.contentView.bounds.origin.y, origin.y, accuracy: 0.5, "Completion must retain the reader's scroll position")
        let finalTop = final.convert(final.textContainerOrigin, to: host)
        XCTAssertEqual(finalTop.x, top.x, accuracy: 0.5)
        XCTAssertEqual(finalTop.y, top.y, accuracy: 0.5, "Removing status must not move the text's starting position")
        XCTAssertTrue(window.makeFirstResponder(final))
        editor.copyResult()
        XCTAssertEqual(clipboard.values, [confirmed])
        XCTAssertEqual(history.entries.count, 1)
        await history.flushPendingPersistence()
    }

    func testEditorTextPlaceholderCaretAndSelectionMeetContrastInBothAppearances() async throws {
        let credentials = ResultSurfaceCredentials()
        let history = HistoryStore(persistence: EmptyHistoryPersistence())
        let environment = try makeSurfaceEnvironment(credentials: credentials)
        await history.waitForInitialLoad()
        await environment.settings.waitForInitialLoad()
        defer {
            environment.settings.beginShutdown()
            environment.defaults.removePersistentDomain(forName: environment.defaultsName)
        }

        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let fixture = try await makeEditorSurface(
                api: ResultSurfaceAPI(),
                credentials: credentials,
                history: history,
                environment: environment,
                waitForHistory: false,
                waitForSettings: false,
                appearance: NSAppearance(named: name)
            )
            defer { fixture.tearDown(removeDefaults: false, shutdownSettings: false) }
            let host = fixture.host
            host.layoutSubtreeIfNeeded()

            let textView = try XCTUnwrap(textViews(in: host).first)
            let placeholder = try XCTUnwrap(labels(in: host).first)
            let appearance = textView.effectiveAppearance
            XCTAssertEqual(appearance.name, name, "Fixture must exercise \(name.rawValue)")

            let textColor = try resolve(textView.textColor, in: appearance)
            let placeholderColor = try resolve(placeholder.textColor, in: appearance)
            let caretColor = try resolve(textView.insertionPointColor, in: appearance)
            let raised = try resolve(NSColor(AppTheme.raised), in: appearance)
            let surface = try resolve(NSColor(AppTheme.surface), in: appearance)

            XCTAssertGreaterThanOrEqual(
                contrast(textColor, over: raised), 4.5,
                "Primary text must reach 4.5:1 on raised under \(name.rawValue): \(describe(textColor)) on \(describe(raised))"
            )
            XCTAssertGreaterThanOrEqual(
                contrast(textColor, over: surface), 4.5,
                "Primary text must reach 4.5:1 on surface under \(name.rawValue): \(describe(textColor)) on \(describe(surface))"
            )
            XCTAssertGreaterThanOrEqual(
                contrast(placeholderColor, over: raised), 4.5,
                "Placeholder must reach 4.5:1 on raised under \(name.rawValue): \(describe(placeholderColor))"
            )
            XCTAssertGreaterThanOrEqual(
                contrast(placeholderColor, over: surface), 4.5,
                "Placeholder must reach 4.5:1 on surface under \(name.rawValue): \(describe(placeholderColor))"
            )
            XCTAssertGreaterThanOrEqual(
                contrast(caretColor, over: raised), 3.0,
                "Caret must reach 3:1 on raised under \(name.rawValue): \(describe(caretColor))"
            )
            XCTAssertGreaterThanOrEqual(
                contrast(caretColor, over: surface), 3.0,
                "Caret must reach 3:1 on surface under \(name.rawValue): \(describe(caretColor))"
            )

            let selectedForeground = try resolve(
                textView.selectedTextAttributes[.foregroundColor] as? NSColor, in: appearance
            )
            let selectedBackground = try resolve(
                textView.selectedTextAttributes[.backgroundColor] as? NSColor, in: appearance
            )
            XCTAssertGreaterThanOrEqual(
                contrast(selectedForeground, over: selectedBackground), 4.5,
                "Selected text must reach 4.5:1 under \(name.rawValue): \(describe(selectedForeground)) on \(describe(selectedBackground))"
            )
        }
    }

    func testEditorGeometryAndClearAccessoryStayStableAcrossStates() async throws {
        let api = ResultSurfaceAPI()
        let credentials = ResultSurfaceCredentials()
        let clipboard = RecordingClipboard()
        let surface = try await makeEditorSurface(
            api: api,
            credentials: credentials,
            clipboard: clipboard,
            emptySizingOptions: true
        )
        defer {
            surface.tearDown()
            Task { await api.finish("") }
        }
        let editor = surface.editor
        let host = surface.host
        let window = surface.window
        let settings = surface.settings
        let history = surface.history
        host.layoutSubtreeIfNeeded()

        let container = try XCTUnwrap(textContainers(in: host).first)
        let sourceInset = TextSurfaceAccessory.inset
        let sourceSize = TextSurfaceAccessory.size
        let clearTopInset = sourceInset * 2 + sourceSize

        func verifyStableGeometry(cursor: NSCursor, enabled: Bool, file: StaticString = #filePath, line: UInt = #line) throws {
            host.layoutSubtreeIfNeeded()
            container.layoutSubtreeIfNeeded()
            XCTAssertEqual(window.contentView?.bounds.size.width ?? 0, 420, accuracy: 0.5, file: file, line: line)
            XCTAssertEqual(window.contentView?.bounds.size.height ?? 0, 500, accuracy: 0.5, file: file, line: line)
            XCTAssertEqual(container.frame.width, 388, accuracy: 0.5, "Editor surface must keep the 16-point horizontal margins", file: file, line: line)
            XCTAssertEqual(container.frame.height, 149, accuracy: 0.5, file: file, line: line)
            let accessory = try XCTUnwrap(container.accessoryButtonFrame, file: file, line: line)
            XCTAssertEqual(accessory.size.width, sourceSize, accuracy: 0.5, file: file, line: line)
            XCTAssertEqual(accessory.size.height, sourceSize, accuracy: 0.5, file: file, line: line)
            XCTAssertEqual(accessory.maxX, container.bounds.maxX - sourceInset, accuracy: 0.5, file: file, line: line)
            XCTAssertEqual(accessory.maxY, container.bounds.maxY - sourceInset, accuracy: 0.5, file: file, line: line)
            XCTAssertEqual(container.scrollView.scrollerInsets.top, clearTopInset, accuracy: 0.5, file: file, line: line)
            XCTAssertEqual(container.scrollView.scrollerInsets.left, 0, accuracy: 0.5, file: file, line: line)
            XCTAssertEqual(container.scrollView.scrollerInsets.bottom, 0, accuracy: 0.5, file: file, line: line)
            XCTAssertEqual(container.scrollView.scrollerInsets.right, 0, accuracy: 0.5, file: file, line: line)
            XCTAssertEqual(container.scrollView.contentView.bounds.width, 388, accuracy: 0.5, file: file, line: line)
            XCTAssertEqual(container.scrollView.contentView.bounds.height, 149, accuracy: 0.5, file: file, line: line)
            XCTAssertEqual(container.trailingAccessoryButton?.isEnabled, enabled, file: file, line: line)
            XCTAssertTrue(container.accessoryCursor === cursor, file: file, line: line)
        }

        XCTAssertEqual(editor.state, .empty)
        try verifyStableGeometry(cursor: .arrow, enabled: false)
        XCTAssertFalse(EditorView.primaryActionIsEnabled(
            canSubmit: editor.canSubmit,
            canCancel: editor.canCancel,
            canChangeAppliedSettings: settings.canChangeAppliedSettings
        ))

        editor.source = "Вымышленный исходник"
        try await waitUntil(in: host) { container.trailingAccessoryButton?.isEnabled == true }
        XCTAssertEqual(editor.state, .ready)
        try verifyStableGeometry(cursor: .pointingHand, enabled: true)
        XCTAssertTrue(EditorView.primaryActionIsEnabled(
            canSubmit: editor.canSubmit,
            canCancel: editor.canCancel,
            canChangeAppliedSettings: settings.canChangeAppliedSettings
        ))

        editor.submit(baseURL: URL(string: "https://fixture.invalid")!, model: "fixture")
        await waitForRequest(api)
        try await waitUntil(in: host) { editor.state == .loading && container.trailingAccessoryButton?.isEnabled == false }
        XCTAssertTrue(editor.canCancel)
        try verifyStableGeometry(cursor: .arrow, enabled: false)
        XCTAssertTrue(EditorView.primaryActionIsEnabled(
            canSubmit: editor.canSubmit,
            canCancel: editor.canCancel,
            canChangeAppliedSettings: settings.canChangeAppliedSettings
        ))

        editor.cancel()
        try await waitUntil(in: host) { editor.state == .cancelled && container.trailingAccessoryButton?.isEnabled == true }
        try verifyStableGeometry(cursor: .pointingHand, enabled: true)

        editor.clear()
        try await waitUntil(in: host) { editor.state == .empty && editor.source.isEmpty && container.trailingAccessoryButton?.isEnabled == false }
        try verifyStableGeometry(cursor: .arrow, enabled: false)
        await history.flushPendingPersistence()
    }

    func testPrimaryActionDisabledWhileSettingsSaveButCancelRemainsAvailable() async throws {
        let api = ResultSurfaceAPI()
        let credentials = ResultSurfaceSaveCredentials()
        let environment = try makeSurfaceEnvironment(credentials: credentials)
        let editor = EditorViewModel(
            apiClient: api,
            credentials: ResultSurfaceCredentials(),
            clipboard: RecordingClipboard(),
            history: HistoryStore(persistence: EmptyHistoryPersistence())
        )
        defer {
            editor.cancel()
            environment.settings.beginShutdown()
            environment.defaults.removePersistentDomain(forName: environment.defaultsName)
            Task {
                await credentials.finishWrite()
                await api.finish("")
            }
        }
        let settings = environment.settings
        await settings.waitForInitialLoad()
        settings.draftAPIKey = "synthetic-key"
        let saveTask = Task { await settings.save() }
        await credentials.waitForWrite()
        XCTAssertTrue(settings.isSaving)
        XCTAssertFalse(settings.canChangeAppliedSettings)

        editor.source = "Вымышленный исходник"
        XCTAssertTrue(editor.canSubmit)
        XCTAssertFalse(EditorView.primaryActionIsEnabled(
            canSubmit: editor.canSubmit,
            canCancel: editor.canCancel,
            canChangeAppliedSettings: settings.canChangeAppliedSettings
        ), "Saving settings must disable a submit that cannot be cancelled")

        editor.submit(baseURL: URL(string: "https://fixture.invalid")!, model: "fixture")
        await waitForRequest(api)
        XCTAssertTrue(editor.canCancel)
        XCTAssertTrue(EditorView.primaryActionIsEnabled(
            canSubmit: editor.canSubmit,
            canCancel: editor.canCancel,
            canChangeAppliedSettings: settings.canChangeAppliedSettings
        ), "Cancel must stay available while settings are saving")
        editor.cancel()

        await credentials.finishWrite()
        let didSave = await saveTask.value
        XCTAssertTrue(didSave)
        XCTAssertFalse(settings.isSaving)
        XCTAssertTrue(settings.canChangeAppliedSettings)
    }

    func testStreamingPreviewDropsSelectionFocusAndCopyCommandsAfterCompletedResult() async throws {
        let api = ResultSurfaceAPI()
        let credentials = ResultSurfaceCredentials()
        let clipboard = RecordingClipboard()
        let surface = try await makeEditorSurface(api: api, credentials: credentials, clipboard: clipboard)
        defer {
            surface.tearDown()
            Task { await api.finish("") }
        }
        let editor = surface.editor
        let host = surface.host
        let window = surface.window
        let history = surface.history

        let firstResult = "Первый готовый результат."
        editor.source = "Первый исходник"
        editor.submit(baseURL: URL(string: "https://fixture.invalid")!, model: "fixture")
        await waitForRequest(api)
        await api.finish(firstResult)
        try await waitUntil(in: host) { editor.state == .success && self.textViews(in: host).contains { $0.string == firstResult && $0.isSelectable } }
        let completed = try XCTUnwrap(textViews(in: host).first { $0.string == firstResult })
        XCTAssertTrue(window.makeFirstResponder(completed))
        completed.setSelectedRange(NSRange(location: 0, length: 6))
        XCTAssertEqual(completed.selectedRange().length, 6)

        let previewBody = (1...60).map { "Потоковая строка \($0) предпросмотра." }.joined(separator: "\n")
        editor.submit(baseURL: URL(string: "https://fixture.invalid")!, model: "fixture", partialPreviewEnabled: true)
        await waitForRequest(api)
        await api.preview(previewBody)
        let preview = try await waitForText(previewBody, in: host)

        XCTAssertEqual(preview.selectedRange().length, 0, "Preview must not keep selection from the previous result")
        XCTAssertFalse(preview.isSelectable, "Preview must not be selectable")
        XCTAssertFalse(preview.isEditable)
        XCTAssertFalse(window.firstResponder === preview, "Preview must not keep first responder")
        _ = window.makeFirstResponder(preview)
        XCTAssertFalse(window.firstResponder === preview, "Preview must not become first responder")
        let selectAllItem = NSMenuItem(title: "", action: #selector(NSText.selectAll(_:)), keyEquivalent: "")
        let copyItem = NSMenuItem(title: "", action: #selector(NSText.copy(_:)), keyEquivalent: "")
        XCTAssertFalse(preview.validateUserInterfaceItem(selectAllItem), "selectAll: must be rejected on preview")
        XCTAssertFalse(preview.validateUserInterfaceItem(copyItem), "copy: must be rejected on preview")
        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .rightMouseDown, location: NSPoint(x: 20, y: 20), modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 0
        ))
        XCTAssertNil(preview.menu(for: event), "Preview must not offer a copy context menu")
        let pasteboardChangeCount = NSPasteboard.general.changeCount
        preview.selectAll(nil)
        XCTAssertEqual(preview.selectedRange().length, 0, "Direct selectAll: must not select preview text")
        preview.copy(nil)
        XCTAssertEqual(NSPasteboard.general.changeCount, pasteboardChangeCount, "Direct copy: must not write preview text")

        let previewScroll = try XCTUnwrap(preview.enclosingScrollView)
        previewScroll.contentView.scroll(to: NSPoint(x: 0, y: 100))
        previewScroll.reflectScrolledClipView(previewScroll.contentView)
        XCTAssertGreaterThan(previewScroll.contentView.bounds.origin.y, 0, "Preview must remain scrollable")
        XCTAssertEqual(preview.string, previewBody)

        let secondResult = previewBody + "\nВторое подтверждённое окончание."
        await api.finish(secondResult)
        try await waitUntil(in: host) { editor.state == .success && self.textViews(in: host).contains { $0.string == secondResult && $0.isSelectable } }
        let final = try XCTUnwrap(textViews(in: host).first { $0.string == secondResult })
        XCTAssertTrue(window.makeFirstResponder(final))
        final.setSelectedRange(NSRange(location: 0, length: 5))
        XCTAssertEqual(final.selectedRange().length, 5)
        XCTAssertTrue(final.validateUserInterfaceItem(selectAllItem))
        XCTAssertTrue(final.validateUserInterfaceItem(copyItem))
        editor.copyResult()
        XCTAssertEqual(clipboard.values, [secondResult])
        await history.flushPendingPersistence()
    }

    func testReusedTextViewSurfaceStripsSelectionAndFocusWhenSelectabilityTurnsOff() throws {
        _ = NSApplication.shared
        let model = SurfaceProbeModel(text: "Готовый результат", isSelectable: true)
        let host = NSHostingView(rootView: SurfaceProbeView(model: model))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 200),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer {
            window.contentView = nil
        }
        host.layoutSubtreeIfNeeded()
        let textView = try XCTUnwrap(textViews(in: host).first { $0.isEditable == false } as? AccessoryAwareTextView)
        XCTAssertTrue(window.makeFirstResponder(textView))
        textView.setSelectedRange(NSRange(location: 0, length: 6))
        XCTAssertEqual(textView.selectedRange().length, 6)

        model.text = "Потоковый предпросмотр"
        model.isSelectable = false
        host.layoutSubtreeIfNeeded()
        let reused = try XCTUnwrap(textViews(in: host).first { $0.string == "Потоковый предпросмотр" } as? AccessoryAwareTextView)
        XCTAssertTrue(reused === textView, "Probe must exercise the in-place update of the same text view")
        XCTAssertFalse(reused.isSelectable)
        XCTAssertEqual(reused.selectedRange().length, 0, "Turning selectability off must clear selection")
        XCTAssertFalse(window.firstResponder === reused, "Turning selectability off must resign first responder")
        XCTAssertFalse(reused.acceptsFirstResponder)
        _ = window.makeFirstResponder(reused)
        XCTAssertFalse(window.firstResponder === reused, "Preview must not regain first responder")
        let selectAllItem = NSMenuItem(title: "", action: #selector(NSText.selectAll(_:)), keyEquivalent: "")
        let copyItem = NSMenuItem(title: "", action: #selector(NSText.copy(_:)), keyEquivalent: "")
        XCTAssertFalse(reused.validateUserInterfaceItem(selectAllItem))
        XCTAssertFalse(reused.validateUserInterfaceItem(copyItem))
        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .rightMouseDown, location: NSPoint(x: 20, y: 20), modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 0
        ))
        XCTAssertNil(reused.menu(for: event))
        let pasteboardChangeCount = NSPasteboard.general.changeCount
        reused.selectAll(nil)
        reused.copy(nil)
        XCTAssertEqual(reused.selectedRange().length, 0)
        XCTAssertEqual(NSPasteboard.general.changeCount, pasteboardChangeCount)
    }

    func testStreamingUnicodeAppendsPreserveUTF16AttributesAndFinalSelection() async throws {
        let api = ResultSurfaceAPI()
        let credentials = ResultSurfaceCredentials()
        let clipboard = RecordingClipboard()
        let previewClock = ManualNetworkClock()
        let surface = try await makeEditorSurface(
            api: api,
            credentials: credentials,
            clipboard: clipboard,
            previewClock: previewClock
        )
        defer {
            surface.tearDown()
            Task { await api.finish("") }
        }
        let editor = surface.editor
        let host = surface.host
        let window = surface.window
        let history = surface.history
        editor.source = "Вымышленный исходник"
        editor.submit(baseURL: URL(string: "https://fixture.invalid")!, model: "fixture", partialPreviewEnabled: true)
        await waitForRequest(api)

        let bodyChunks = [
            "Начало: e",
            "\u{0301} и é 😀",
            " 👩\u{200D}🏽\u{200D}💻 🇷🇺",
            "\nСтрока 2: a\u{0301}\u{0323}",
            " и\u{0306} е\u{0308} ё",
            "\n" + (1...12).map { "Синтетическая строка \($0) для проверки потока." }.joined(separator: "\n"),
            "\nКонец."
        ]
        let body = bodyChunks.joined()
        let previewChunks = ["\""] + bodyChunks + ["\""]
        // Matches PreviewPublication.deliveryInterval (private in production code).
        let previewDeliveryInterval: Duration = .milliseconds(100)
        var expected = ""
        for (index, chunk) in previewChunks.enumerated() {
            expected += chunk
            await api.preview(expected)
            if index > 0 {
                previewClock.advance(by: previewDeliveryInterval)
            }
            let preview = try await waitForText(expected, in: host)
            XCTAssertEqual(Array(preview.string.utf16), Array(expected.utf16))
            XCTAssertFalse(preview.isSelectable)
            assertUniformAttributes(in: preview, expectedColor: NSColor(AppTheme.text))
            if index < previewChunks.count - 1 {
                try await waitUntil(in: host) { previewClock.sleepingCount == 1 }
            }
        }

        await api.finish(body)
        try await waitUntil(in: host) {
            editor.state == .success && self.textViews(in: host).contains { $0.string == body && $0.isSelectable }
        }
        let final = try XCTUnwrap(textViews(in: host).first { $0.string == body })
        XCTAssertEqual(Array(final.string.utf16), Array(body.utf16))
        XCTAssertTrue(final.isSelectable)
        assertUniformAttributes(in: final, expectedColor: NSColor(AppTheme.text))
        XCTAssertTrue(window.makeFirstResponder(final))
        editor.copyResult()
        XCTAssertEqual(clipboard.values, [body])
        await history.flushPendingPersistence()
    }

    func testEditableUndoAndRedoSynchronizeModelPlaceholderAndKeepUndoStack() async throws {
        let api = ResultSurfaceAPI()
        let credentials = ResultSurfaceCredentials()
        let surface = try await makeEditorSurface(api: api, credentials: credentials)
        defer {
            surface.tearDown()
            Task { await api.finish("") }
        }
        let editor = surface.editor
        let host = surface.host
        let window = surface.window
        host.layoutSubtreeIfNeeded()

        let container = try XCTUnwrap(textContainers(in: host).first)
        let textView = container.textView
        let placeholder = container.placeholderLabel

        XCTAssertTrue(textView.isEditable)
        XCTAssertTrue(window.makeFirstResponder(textView))
        let undoManager = try XCTUnwrap(textView.undoManager)

        XCTAssertEqual(editor.source, "")
        XCTAssertEqual(editor.state, .empty)
        XCTAssertFalse(placeholder.isHidden)

        // First edit group: "" -> "Привет"
        textView.insertText("Привет", replacementRange: NSRange(location: 0, length: 0))
        try await waitUntil(in: host) {
            undoManager.groupingLevel == 0 && container.trailingAccessoryButton?.isEnabled == true
        }

        XCTAssertEqual(textView.string, "Привет")
        XCTAssertEqual(editor.source, "Привет")
        XCTAssertEqual(editor.state, .ready)
        XCTAssertTrue(placeholder.isHidden)
        XCTAssertTrue(undoManager.canUndo)

        // Second edit group: "Привет" -> "Привет, мир"
        textView.breakUndoCoalescing()
        textView.insertText(
            ", мир",
            replacementRange: NSRange(location: (textView.string as NSString).length, length: 0)
        )
        try await waitUntil(in: host) { undoManager.groupingLevel == 0 }
        host.layoutSubtreeIfNeeded()

        XCTAssertEqual(textView.string, "Привет, мир")
        XCTAssertEqual(editor.source, "Привет, мир")
        XCTAssertEqual(editor.state, .ready)
        XCTAssertTrue(placeholder.isHidden)
        XCTAssertTrue(undoManager.canUndo)

        // Undo 1: "Привет, мир" -> "Привет"
        undoManager.undo()
        try await waitUntil(in: host) { undoManager.groupingLevel == 0 }
        host.layoutSubtreeIfNeeded()

        XCTAssertEqual(textView.string, "Привет")
        XCTAssertEqual(editor.source, "Привет")
        XCTAssertEqual(editor.state, .ready)
        XCTAssertTrue(placeholder.isHidden)
        XCTAssertTrue(undoManager.canUndo, "Synced SwiftUI update must not clear undo stack")
        XCTAssertTrue(undoManager.canRedo, "Synced SwiftUI update must not clear redo stack")

        // Undo 2: "Привет" -> ""
        undoManager.undo()
        try await waitUntil(in: host) {
            undoManager.groupingLevel == 0 && container.trailingAccessoryButton?.isEnabled == false
        }

        XCTAssertEqual(textView.string, "")
        XCTAssertEqual(editor.source, "")
        XCTAssertEqual(editor.state, .empty)
        XCTAssertFalse(placeholder.isHidden, "Placeholder must reappear when undo empties the editor")
        XCTAssertFalse(undoManager.canUndo)
        XCTAssertTrue(undoManager.canRedo, "Synced SwiftUI update must keep redo stack after undoing to empty")

        // Redo 1: "" -> "Привет"
        undoManager.redo()
        try await waitUntil(in: host) {
            undoManager.groupingLevel == 0 && container.trailingAccessoryButton?.isEnabled == true
        }

        XCTAssertEqual(textView.string, "Привет")
        XCTAssertEqual(editor.source, "Привет")
        XCTAssertEqual(editor.state, .ready)
        XCTAssertTrue(placeholder.isHidden, "Placeholder must hide again on redo")
        XCTAssertTrue(undoManager.canUndo)
        XCTAssertTrue(undoManager.canRedo)

        // Redo 2: "Привет" -> "Привет, мир"
        undoManager.redo()
        try await waitUntil(in: host) { undoManager.groupingLevel == 0 }
        host.layoutSubtreeIfNeeded()

        XCTAssertEqual(textView.string, "Привет, мир")
        XCTAssertEqual(editor.source, "Привет, мир")
        XCTAssertEqual(editor.state, .ready)
        XCTAssertTrue(placeholder.isHidden)
        XCTAssertTrue(undoManager.canUndo)
        XCTAssertFalse(undoManager.canRedo)

        // Undo once and submit: API must receive the reverted text, not the undone text.
        undoManager.undo()
        try await waitUntil(in: host) { undoManager.groupingLevel == 0 }
        editor.submit(baseURL: URL(string: "https://fixture.invalid")!, model: "fixture")
        await waitForRequest(api)
        let submittedSource = await api.lastSource
        XCTAssertEqual(submittedSource, "Привет")

        // Toggling editability off and back on (loading -> cancelled) must preserve
        // both undo observation and regular textDidChange synchronization.
        try await waitUntil(in: host) { !textView.isEditable }
        editor.cancel()
        try await waitUntil(in: host) { editor.state == .cancelled && textView.isEditable }

        undoManager.undo()
        try await waitUntil(in: host) {
            undoManager.groupingLevel == 0 && container.trailingAccessoryButton?.isEnabled == false
        }
        XCTAssertEqual(textView.string, "")
        XCTAssertEqual(editor.source, "")
        XCTAssertEqual(editor.state, .empty)
        XCTAssertFalse(placeholder.isHidden)

        textView.insertText("Новый текст", replacementRange: NSRange(location: 0, length: 0))
        try await waitUntil(in: host) { undoManager.groupingLevel == 0 }
        XCTAssertEqual(editor.source, "Новый текст")
        XCTAssertEqual(editor.state, .ready)
        XCTAssertTrue(placeholder.isHidden)
    }

    func testEditableUndoUpdatesDocumentLayoutAndDismantleStopsObserving() async throws {
        _ = NSApplication.shared
        let model = EditableProbeModel(text: "", isMounted: true)
        let host = NSHostingView(rootView: EditableProbeView(model: model))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 200),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        defer {
            window.contentView = nil
        }
        host.layoutSubtreeIfNeeded()

        let container = try XCTUnwrap(textContainers(in: host).first)
        let textView = container.textView
        let placeholder = container.placeholderLabel
        XCTAssertTrue(window.makeFirstResponder(textView))
        let undoManager = try XCTUnwrap(textView.undoManager)
        let emptyHeight = textView.frame.height

        let tallText = (1...40).map { "Строка \($0) для проверки раскладки после отмены." }.joined(separator: "\n")
        textView.insertText(tallText, replacementRange: NSRange(location: 0, length: 0))
        try await waitUntil(in: host) { undoManager.groupingLevel == 0 }
        host.layoutSubtreeIfNeeded()

        let tallHeight = textView.frame.height
        XCTAssertEqual(model.text, tallText)
        XCTAssertTrue(placeholder.isHidden)
        XCTAssertGreaterThan(tallHeight, emptyHeight + 100)

        undoManager.undo()
        try await waitUntil(in: host) { undoManager.groupingLevel == 0 }
        host.layoutSubtreeIfNeeded()

        XCTAssertEqual(textView.string, "")
        XCTAssertEqual(model.text, "")
        XCTAssertFalse(placeholder.isHidden)
        XCTAssertLessThan(textView.frame.height, tallHeight - 100, "Undo must re-lay out the document so scroller height shrinks")

        undoManager.redo()
        try await waitUntil(in: host) { undoManager.groupingLevel == 0 }
        host.layoutSubtreeIfNeeded()

        XCTAssertEqual(textView.string, tallText)
        XCTAssertEqual(model.text, tallText)
        XCTAssertTrue(placeholder.isHidden)
        XCTAssertEqual(textView.frame.height, tallHeight, accuracy: 2.0, "Redo must restore full document height")

        // Dismantle the view while the window and its UndoManager stay alive.
        model.isMounted = false
        try await waitUntil(in: host) { self.textContainers(in: host).isEmpty }

        XCTAssertNil(textView.delegate)
        XCTAssertNil(textView.onBecomeFirstResponder)
        XCTAssertNil(textView.onResignFirstResponder)
        XCTAssertNil(container.onWindowChange)

        undoManager.undo()
        try await waitUntil(in: host) { undoManager.groupingLevel == 0 }
        XCTAssertEqual(model.text, tallText, "Dismantled editor must stop observing window UndoManager notifications")
    }

    func testResigningFirstResponderWithoutEditingSyncsFocusAndPreventsFocusStealing() async throws {
        _ = NSApplication.shared
        let model = FocusTransferProbeModel(
            source: "Исходный текст",
            result: "Готовый очищенный текст"
        )
        let host = NSHostingView(rootView: FocusTransferProbeView(model: model))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 320),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        defer {
            window.contentView = nil
        }
        host.layoutSubtreeIfNeeded()

        let sourceTextView = try XCTUnwrap(
            textViews(in: host).first { $0.isEditable } as? AccessoryAwareTextView
        )
        let resultTextView = try XCTUnwrap(
            textViews(in: host).first { !$0.isEditable } as? AccessoryAwareTextView
        )
        XCTAssertNotNil(sourceTextView.onResignFirstResponder)

        // Focus the editable field via SwiftUI state without editing any text.
        model.isFocused = true
        try await waitUntil(in: host) { window.firstResponder === sourceTextView }
        XCTAssertTrue(model.isFocused)

        // Move first responder to the result surface and select a substring.
        XCTAssertTrue(window.makeFirstResponder(resultTextView))
        let selection = NSRange(location: 0, length: 7)
        resultTextView.setSelectedRange(selection)
        XCTAssertTrue(window.firstResponder === resultTextView)

        // Even a synchronous SwiftUI update before the async MainActor turn
        // must not steal focus back to the editable field.
        model.renderTick += 1
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(
            window.firstResponder === resultTextView,
            "Synchronous SwiftUI update right after resign must not steal focus back"
        )

        // The binding must sync to false even though no text was edited.
        try await waitUntil(in: host) { !model.isFocused }
        XCTAssertFalse(model.isFocused)

        // Subsequent SwiftUI re-renders must keep focus and selection on the result surface.
        model.renderTick += 1
        host.layoutSubtreeIfNeeded()
        XCTAssertFalse(model.isFocused)
        XCTAssertTrue(
            window.firstResponder === resultTextView,
            "SwiftUI re-render must not steal focus back from result surface"
        )
        XCTAssertEqual(
            resultTextView.selectedRange(),
            selection,
            "SwiftUI re-render must preserve result text selection"
        )

        // Refocusing the editable field via AppKit or SwiftUI must still work afterward.
        XCTAssertTrue(window.makeFirstResponder(sourceTextView))
        try await waitUntil(in: host) { model.isFocused }
        XCTAssertTrue(window.firstResponder === sourceTextView)

        XCTAssertTrue(window.makeFirstResponder(resultTextView))
        try await waitUntil(in: host) { !model.isFocused }
        XCTAssertTrue(window.firstResponder === resultTextView)

        model.isFocused = true
        try await waitUntil(in: host) { window.firstResponder === sourceTextView }
        XCTAssertTrue(model.isFocused)
    }

    func testEditorResultFocusAndSelectionSurviveCopyConfirmationWithoutEditingSource() async throws {
        let api = ResultSurfaceAPI()
        let credentials = ResultSurfaceCredentials()
        let clipboard = RecordingClipboard()
        let surface = try await makeEditorSurface(
            api: api,
            credentials: credentials,
            clipboard: clipboard
        )
        defer {
            surface.tearDown()
            Task { await api.finish("") }
        }
        let editor = surface.editor
        let host = surface.host
        let window = surface.window
        let history = surface.history
        host.layoutSubtreeIfNeeded()

        let sourceTextView = try XCTUnwrap(textViews(in: host).first { $0.isEditable })
        XCTAssertTrue(window.makeFirstResponder(sourceTextView))
        // Let handleBecomeFirstResponder() sync sourceIsFocused = true without editing.
        try await Task.sleep(for: .milliseconds(20))
        host.layoutSubtreeIfNeeded()

        let cleanedResult = "Готовый очищенный текст для копирования."
        editor.source = "Исходная расшифровка"
        editor.submit(baseURL: URL(string: "https://fixture.invalid")!, model: "fixture")
        await waitForRequest(api)
        await api.finish(cleanedResult)
        try await waitUntil(in: host) {
            editor.state == .success
                && sourceTextView.isEditable
                && self.textViews(in: host).contains { $0.string == cleanedResult && $0.isSelectable }
        }
        let resultTextView = try XCTUnwrap(textViews(in: host).first { $0.string == cleanedResult })

        // Source regains focus while sourceIsFocused is still true (no user typing happened).
        try await waitUntil(in: host) { window.firstResponder === sourceTextView }

        // User clicks into resultSurface to select part of the cleaned text.
        XCTAssertTrue(window.makeFirstResponder(resultTextView))
        let selection = NSRange(location: 0, length: 7)
        resultTextView.setSelectedRange(selection)
        XCTAssertTrue(window.firstResponder === resultTextView)

        // Allow MainActor focus sync to settle, then trigger an EditorView re-render via copyResult().
        try await Task.sleep(for: .milliseconds(20))
        editor.copyResult()
        try await waitUntil(in: host) { editor.copiedConfirmationVisible }
        host.layoutSubtreeIfNeeded()

        XCTAssertTrue(
            window.firstResponder === resultTextView,
            "EditorView re-render on copy confirmation must not steal focus back to sourceEditor"
        )
        XCTAssertEqual(
            resultTextView.selectedRange(),
            selection,
            "EditorView re-render must not wipe user selection in resultSurface"
        )
        await history.flushPendingPersistence()
    }

    func testAccessoryAwareTextViewNotifiesResignFirstResponderIndependentlyOfDelegate() throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 160),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 160))
        let source = AccessoryAwareTextView(frame: NSRect(x: 0, y: 0, width: 160, height: 160))
        let other = AccessoryAwareTextView(frame: NSRect(x: 160, y: 0, width: 160, height: 160))
        other.isEditable = false
        other.isSelectable = true
        root.addSubview(source)
        root.addSubview(other)
        window.contentView = root
        defer {
            window.contentView = nil
        }

        // No delegate attached, so NSTextDelegate.textDidEndEditing cannot fire.
        XCTAssertNil(source.delegate)
        var resignCount = 0
        source.onResignFirstResponder = {
            resignCount += 1
        }

        XCTAssertTrue(window.makeFirstResponder(source))
        XCTAssertEqual(resignCount, 0)
        XCTAssertTrue(window.makeFirstResponder(other))
        XCTAssertEqual(resignCount, 1)
    }

    func testDismantleClearsOnResignFirstResponderWithoutRetainCyclesOrLateMutations() async throws {
        _ = NSApplication.shared
        let model = FocusDismantleProbeModel(text: "Текст", isMounted: true)
        let host = NSHostingView(rootView: FocusDismantleProbeView(model: model))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 200),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        defer {
            window.contentView = nil
        }
        host.layoutSubtreeIfNeeded()

        let container = try XCTUnwrap(textContainers(in: host).first)
        let textView = container.textView
        weak let weakCoordinator: AnyObject? = textView.delegate as AnyObject?
        XCTAssertNotNil(weakCoordinator)
        XCTAssertNotNil(textView.onResignFirstResponder)

        model.isFocused = true
        try await waitUntil(in: host) { window.firstResponder === textView }
        XCTAssertTrue(model.isFocused)

        // Trigger a resign (which schedules an async MainActor focus sync) and
        // immediately dismantle the view before that Task runs.
        XCTAssertTrue(window.makeFirstResponder(nil))
        model.isMounted = false
        try await waitUntil(in: host) { self.textContainers(in: host).isEmpty }

        XCTAssertNil(textView.delegate)
        XCTAssertNil(textView.onBecomeFirstResponder)
        XCTAssertNil(textView.onResignFirstResponder)
        XCTAssertNil(container.onWindowChange)

        // Let any queued MainActor tasks flush and confirm no late state mutation occurred.
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertTrue(
            model.isFocused,
            "Dismantled view must cancel pending resign sync and avoid late focus mutations"
        )
        XCTAssertNil(
            weakCoordinator,
            "Dismantled view must not retain Coordinator via focus callbacks"
        )
    }

    func testNonEditableResultUpdatesPreserveSourceEditorUndoHistory() async throws {
        let api = ResultSurfaceAPI()
        let credentials = ResultSurfaceCredentials()
        let previewClock = ManualNetworkClock()
        let surface = try await makeEditorSurface(api: api, credentials: credentials, previewClock: previewClock)
        defer {
            surface.tearDown()
            Task { await api.finish("") }
        }
        let editor = surface.editor
        let host = surface.host
        let window = surface.window
        let history = surface.history
        host.layoutSubtreeIfNeeded()

        let sourceContainer = try XCTUnwrap(textContainers(in: host).first)
        let sourceTextView = sourceContainer.textView
        XCTAssertTrue(sourceTextView.isEditable)
        XCTAssertTrue(window.makeFirstResponder(sourceTextView))
        let undoManager = try XCTUnwrap(sourceTextView.undoManager)
        XCTAssertTrue(undoManager === window.undoManager, "Source editor must use the window UndoManager")

        // Create two distinct undo groups in sourceEditor.
        sourceTextView.insertText("Первая фраза", replacementRange: NSRange(location: 0, length: 0))
        try await waitUntil(in: host) {
            undoManager.groupingLevel == 0 && sourceContainer.trailingAccessoryButton?.isEnabled == true
        }
        sourceTextView.breakUndoCoalescing()
        sourceTextView.insertText(
            " и дополнение",
            replacementRange: NSRange(location: (sourceTextView.string as NSString).length, length: 0)
        )
        try await waitUntil(in: host) { undoManager.groupingLevel == 0 }
        XCTAssertEqual(editor.source, "Первая фраза и дополнение")
        XCTAssertTrue(undoManager.canUndo)

        // Submit with streaming preview enabled.
        editor.submit(
            baseURL: URL(string: "https://fixture.invalid")!,
            model: "fixture",
            partialPreviewEnabled: true
        )
        await waitForRequest(api)
        try await waitUntil(in: host) { !sourceTextView.isEditable }

        // First preview chunk mounts textResult and sets initial non-editable text.
        await api.preview("Черновик")
        let preview = try await waitForText("Черновик", in: host)
        try await waitUntil(in: host) { previewClock.sleepingCount == 1 }
        XCTAssertFalse(preview === sourceTextView)
        XCTAssertFalse(preview.isEditable)
        XCTAssertFalse(preview.allowsUndo, "Non-editable result surface must disable allowsUndo")
        XCTAssertTrue(undoManager.canUndo, "Initial streaming preview must not clear source undo history")

        // Incremental streaming append on textResult must also preserve source undo history.
        await api.preview("Черновик с продолжением.")
        previewClock.advance(by: .milliseconds(100))
        let appendedPreview = try await waitForText("Черновик с продолжением.", in: host)
        XCTAssertTrue(appendedPreview === preview)
        XCTAssertTrue(undoManager.canUndo, "Incremental streaming preview append must not clear source undo history")

        // Final result replacement on textResult must also preserve source undo history.
        let finalResult = "Готовый очищенный текст."
        await api.finish(finalResult)
        try await waitUntil(in: host) {
            editor.state == .success
                && sourceTextView.isEditable
                && self.textViews(in: host).contains { $0.string == finalResult && $0.isSelectable }
        }
        let finalResultView = try XCTUnwrap(textViews(in: host).first { $0.string == finalResult })
        XCTAssertFalse(finalResultView.allowsUndo, "Final non-editable result surface must disable allowsUndo")
        XCTAssertTrue(sourceTextView.allowsUndo, "Editable source surface must restore allowsUndo after completion")
        XCTAssertTrue(undoManager.canUndo, "Final result update must not clear source undo history")

        // Undoing in sourceEditor must cleanly undo both user edit groups and keep model in sync.
        XCTAssertTrue(window.makeFirstResponder(sourceTextView))
        undoManager.undo()
        try await waitUntil(in: host) { undoManager.groupingLevel == 0 }
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(sourceTextView.string, "Первая фраза")
        XCTAssertEqual(editor.source, "Первая фраза")
        XCTAssertEqual(editor.state, .ready)
        XCTAssertTrue(undoManager.canUndo)
        XCTAssertTrue(undoManager.canRedo)

        undoManager.undo()
        try await waitUntil(in: host) {
            undoManager.groupingLevel == 0 && sourceContainer.trailingAccessoryButton?.isEnabled == false
        }
        XCTAssertEqual(sourceTextView.string, "")
        XCTAssertEqual(editor.source, "")
        XCTAssertEqual(editor.state, .empty)
        XCTAssertFalse(sourceContainer.placeholderLabel.isHidden)
        XCTAssertFalse(undoManager.canUndo)
        XCTAssertTrue(undoManager.canRedo)

        undoManager.redo()
        try await waitUntil(in: host) {
            undoManager.groupingLevel == 0 && sourceContainer.trailingAccessoryButton?.isEnabled == true
        }
        XCTAssertEqual(sourceTextView.string, "Первая фраза")
        XCTAssertEqual(editor.source, "Первая фраза")
        await history.flushPendingPersistence()
    }

    func testProgrammaticSourceReplacementAndResetClearSourceUndoStack() async throws {
        let clock = MutableTestClock(Date(timeIntervalSince1970: 1_700_000_000))
        let api = ResultSurfaceAPI()
        let credentials = ResultSurfaceCredentials()
        let surface = try await makeEditorSurface(
            api: api,
            credentials: credentials,
            now: { clock.current }
        )
        defer {
            surface.tearDown()
            Task { await api.finish("") }
        }
        let editor = surface.editor
        let host = surface.host
        let window = surface.window
        host.layoutSubtreeIfNeeded()

        let sourceContainer = try XCTUnwrap(textContainers(in: host).first)
        let sourceTextView = sourceContainer.textView
        XCTAssertTrue(window.makeFirstResponder(sourceTextView))
        let undoManager = try XCTUnwrap(sourceTextView.undoManager)

        // 1. User edit followed by explicit clear() must clear the undo stack.
        sourceTextView.insertText("Текст для очистки", replacementRange: NSRange(location: 0, length: 0))
        try await waitUntil(in: host) {
            undoManager.groupingLevel == 0 && sourceContainer.trailingAccessoryButton?.isEnabled == true
        }
        XCTAssertTrue(undoManager.canUndo)

        editor.clear()
        try await waitUntil(in: host) {
            editor.state == .empty && sourceTextView.string.isEmpty
        }
        XCTAssertFalse(undoManager.canUndo, "editor.clear() must clear source undo history")
        XCTAssertFalse(undoManager.canRedo, "editor.clear() must clear source redo history")

        // 2. User edit followed by idle reset must clear the undo stack.
        sourceTextView.insertText("Текст до простоя", replacementRange: NSRange(location: 0, length: 0))
        try await waitUntil(in: host) {
            undoManager.groupingLevel == 0 && sourceContainer.trailingAccessoryButton?.isEnabled == true
        }
        XCTAssertTrue(undoManager.canUndo)

        editor.popoverDidHide()
        clock.advance(by: EditorViewModel.idleResetInterval)
        editor.popoverWillShow()
        try await waitUntil(in: host) {
            editor.state == .empty && sourceTextView.string.isEmpty
        }
        XCTAssertFalse(undoManager.canUndo, "Idle reset must clear source undo history")
        XCTAssertFalse(undoManager.canRedo, "Idle reset must clear source redo history")

        // 3. Direct programmatic replacement of source text must clear the undo stack.
        sourceTextView.insertText("Пользовательский ввод", replacementRange: NSRange(location: 0, length: 0))
        try await waitUntil(in: host) { undoManager.groupingLevel == 0 }
        XCTAssertTrue(undoManager.canUndo)

        editor.source = "Программная замена"
        try await waitUntil(in: host) { sourceTextView.string == "Программная замена" }
        XCTAssertFalse(undoManager.canUndo, "Programmatic source replacement must clear source undo history")
        XCTAssertFalse(undoManager.canRedo, "Programmatic source replacement must clear source redo history")
    }

    func testQuoteStrippedFinalizationKeepsMidScrollAndClampsBottomScroll() async throws {
        try await assertQuoteStrippedFinalization(scrollToBottom: false)
        try await assertQuoteStrippedFinalization(scrollToBottom: true)
    }

    private func assertQuoteStrippedFinalization(
        scrollToBottom: Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let api = ResultSurfaceAPI()
        let credentials = ResultSurfaceCredentials()
        let clipboard = RecordingClipboard()
        let surface = try await makeEditorSurface(api: api, credentials: credentials, clipboard: clipboard)
        defer {
            surface.tearDown()
            Task { await api.finish("") }
        }
        let editor = surface.editor
        let host = surface.host
        let body = (1...60).map { "Синтетическая строка \($0) для проверки результата." }.joined(separator: "\n")
            + "\nКонец с эмодзи 😀 и e\u{0301}."
        let previewText = "\"\(body)\"" + "\n\n\n\n"
        editor.source = "Вымышленный исходник"
        editor.submit(baseURL: URL(string: "https://fixture.invalid")!, model: "fixture", partialPreviewEnabled: true)
        await waitForRequest(api, file: file, line: line)

        await api.preview(previewText)
        let preview = try await waitForText(previewText, in: host)
        XCTAssertEqual(Array(preview.string.utf16), Array(previewText.utf16), file: file, line: line)
        XCTAssertFalse(preview.isSelectable, file: file, line: line)
        assertUniformAttributes(in: preview, expectedColor: NSColor(AppTheme.text), file: file, line: line)
        let previewScroll = try XCTUnwrap(preview.enclosingScrollView, file: file, line: line)
        let clip = previewScroll.contentView
        let viewport = clip.bounds.size
        let proposedY: CGFloat = scrollToBottom ? preview.frame.height : 120
        let proposed = NSRect(x: 0, y: proposedY, width: viewport.width, height: viewport.height)
        clip.scroll(to: clip.constrainBoundsRect(proposed).origin)
        previewScroll.reflectScrolledClipView(clip)
        let previousOrigin = clip.bounds.origin
        XCTAssertGreaterThan(previousOrigin.y, 0, file: file, line: line)
        let previewMaxY = max(0, preview.frame.height - clip.bounds.height)
        if scrollToBottom {
            XCTAssertEqual(previousOrigin.y, previewMaxY, accuracy: 0.5, file: file, line: line)
        } else {
            XCTAssertLessThan(previousOrigin.y, previewMaxY - 1, file: file, line: line)
        }

        await api.finish(body)
        try await waitUntil(in: host) {
            editor.state == .success && self.textViews(in: host).contains { $0.string == body && $0.isSelectable }
        }
        host.layoutSubtreeIfNeeded()
        let final = try XCTUnwrap(textViews(in: host).first { $0.string == body }, file: file, line: line)
        XCTAssertEqual(Array(final.string.utf16), Array(body.utf16), file: file, line: line)
        XCTAssertTrue(final.isSelectable, file: file, line: line)
        assertUniformAttributes(in: final, expectedColor: NSColor(AppTheme.text), file: file, line: line)
        let finalScroll = try XCTUnwrap(final.enclosingScrollView, file: file, line: line)
        let finalClip = finalScroll.contentView
        XCTAssertEqual(finalClip.bounds.size, viewport, file: file, line: line)
        let finalMaxY = max(0, final.frame.height - finalClip.bounds.height)
        XCTAssertLessThan(finalMaxY, previewMaxY - 1, "Fixture must shrink at finalization", file: file, line: line)
        let expectedY = min(previousOrigin.y, finalMaxY)
        XCTAssertEqual(finalClip.bounds.origin.y, expectedY, accuracy: 0.5, file: file, line: line)
        if scrollToBottom {
            XCTAssertLessThan(finalClip.bounds.origin.y, previousOrigin.y - 1,
                              "Bottom scroll must clamp to the new bottom bound", file: file, line: line)
        } else {
            XCTAssertEqual(finalClip.bounds.origin.y, previousOrigin.y, accuracy: 0.5,
                           "Mid scroll must stay at the prior offset", file: file, line: line)
        }
    }

    private func assertUniformAttributes(
        in textView: NSTextView,
        expectedColor: NSColor,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard let storage = textView.textStorage, storage.length > 0 else {
            XCTFail("Expected non-empty text storage", file: file, line: line)
            return
        }
        XCTAssertEqual(textView.font?.pointSize, 13, file: file, line: line)
        storage.enumerateAttributes(in: NSRange(location: 0, length: storage.length)) { attributes, range, _ in
            let font = attributes[.font] as? NSFont
            XCTAssertEqual(font?.pointSize, 13, "Unexpected font in \(range)", file: file, line: line)
            let color = attributes[.foregroundColor] as? NSColor
            XCTAssertEqual(color, expectedColor, "Unexpected text color in \(range)", file: file, line: line)
        }
    }

    private func makeEditorSurface(
        api: ResultSurfaceAPI,
        credentials: any AsyncCredentialStoring,
        editorCredentials: (any AsyncCredentialStoring)? = nil,
        clipboard: RecordingClipboard = RecordingClipboard(),
        history: HistoryStore = HistoryStore(persistence: EmptyHistoryPersistence()),
        environment: SurfaceEnvironment? = nil,
        waitForHistory: Bool = true,
        waitForSettings: Bool = true,
        emptySizingOptions: Bool = false,
        appearance: NSAppearance? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        previewClock: any NetworkClock = ContinuousNetworkClock()
    ) async throws -> EditorSurfaceFixture {
        _ = NSApplication.shared
        let resolved: SurfaceEnvironment
        if let environment {
            resolved = environment
        } else {
            resolved = try makeSurfaceEnvironment(credentials: credentials)
        }
        let editor = EditorViewModel(
            apiClient: api,
            credentials: editorCredentials ?? credentials,
            clipboard: clipboard,
            history: history,
            now: now,
            clock: previewClock
        )
        let host = NSHostingView(rootView: EditorView(
            editor: editor,
            history: history,
            settings: resolved.settings,
            openHistory: {},
            openSettings: {}
        ))
        if emptySizingOptions {
            host.sizingOptions = []
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 500),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.appearance = appearance
        window.contentView = host
        if emptySizingOptions {
            window.setContentSize(NSSize(width: 420, height: 500))
        }
        if waitForHistory {
            await history.waitForInitialLoad()
        }
        if waitForSettings {
            await resolved.settings.waitForInitialLoad()
        }
        return EditorSurfaceFixture(
            defaultsName: resolved.defaultsName,
            defaults: resolved.defaults,
            settings: resolved.settings,
            editor: editor,
            host: host,
            window: window,
            history: history
        )
    }

    private func makeSurfaceEnvironment(
        credentials: any AsyncCredentialStoring
    ) throws -> SurfaceEnvironment {
        let defaultsName = "rusifikator-surface-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsName))
        let settings = SettingsViewModel(
            store: SettingsStore(defaults: defaults),
            credentials: credentials,
            loginItem: LoginItemController(service: UnavailableLoginItemService())
        )
        return SurfaceEnvironment(
            defaultsName: defaultsName,
            defaults: defaults,
            settings: settings
        )
    }

    private func textViews(in view: NSView) -> [NSTextView] {
        (view as? NSTextView).map { [$0] } ?? view.subviews.flatMap { textViews(in: $0) }
    }

    private func labels(in view: NSView) -> [PassthroughLabel] {
        (view as? PassthroughLabel).map { [$0] } ?? view.subviews.flatMap { labels(in: $0) }
    }

    private func resolve(_ color: NSColor?, in appearance: NSAppearance) throws -> NSColor {
        let color = try XCTUnwrap(color, "Expected a resolved color")
        var resolved: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB)
        }
        return try XCTUnwrap(resolved, "Expected an sRGB color")
    }

    private func contrast(_ foreground: NSColor, over background: NSColor) -> Double {
        let alpha = foreground.alphaComponent
        let red = foreground.redComponent * alpha + background.redComponent * (1 - alpha)
        let green = foreground.greenComponent * alpha + background.greenComponent * (1 - alpha)
        let blue = foreground.blueComponent * alpha + background.blueComponent * (1 - alpha)
        let foregroundLuminance = luminance(red: red, green: green, blue: blue)
        let backgroundLuminance = luminance(
            red: background.redComponent,
            green: background.greenComponent,
            blue: background.blueComponent
        )
        return (max(foregroundLuminance, backgroundLuminance) + 0.05)
            / (min(foregroundLuminance, backgroundLuminance) + 0.05)
    }

    private func luminance(red: Double, green: Double, blue: Double) -> Double {
        func linear(_ component: Double) -> Double {
            component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    private func describe(_ color: NSColor) -> String {
        String(
            format: "#%02X%02X%02X a=%.2f",
            Int((color.redComponent * 255).rounded()),
            Int((color.greenComponent * 255).rounded()),
            Int((color.blueComponent * 255).rounded()),
            color.alphaComponent
        )
    }

    private func textContainers(in view: NSView) -> [AlignedTextContainer] {
        (view as? AlignedTextContainer).map { [$0] } ?? view.subviews.flatMap { textContainers(in: $0) }
    }

    private func waitForText(_ text: String, in host: NSView) async throws -> NSTextView {
        try await waitUntil(in: host) { self.textViews(in: host).contains { $0.string == text } }
        return try XCTUnwrap(textViews(in: host).first { $0.string == text })
    }

    private func waitUntil(in host: NSView, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        repeat {
            host.layoutSubtreeIfNeeded()
            if condition() { return }
            try await Task.sleep(for: .milliseconds(1))
        } while ContinuousClock.now < deadline
        XCTFail("Native result surface did not reach the expected state")
        throw CancellationError()
    }
}

@MainActor
private struct SurfaceEnvironment {
    let defaultsName: String
    let defaults: UserDefaults
    let settings: SettingsViewModel
}

@MainActor
private struct EditorSurfaceFixture {
    let defaultsName: String
    let defaults: UserDefaults
    let settings: SettingsViewModel
    let editor: EditorViewModel
    let host: NSHostingView<EditorView>
    let window: NSWindow
    let history: HistoryStore

    func tearDown(removeDefaults: Bool = true, shutdownSettings: Bool = true) {
        editor.cancel()
        if shutdownSettings {
            settings.beginShutdown()
        }
        window.contentView = nil
        if removeDefaults {
            defaults.removePersistentDomain(forName: defaultsName)
        }
    }
}

private final class CancellationFlag: Sendable {
    private let cancelled = Mutex(false)

    var isCancelled: Bool {
        cancelled.withLock { $0 }
    }

    func cancel() {
        cancelled.withLock { $0 = true }
    }
}

private actor ResultSurfaceAPI: EditorAPIClient {
    private struct PendingRequest {
        let continuation: CheckedContinuation<String, any Error>
        let deliver: @Sendable (String) -> Void
        let cancellation: CancellationFlag
    }

    private var pendingRequests: [UUID: PendingRequest] = [:]
    private var activeRequestID: UUID?
    private var requestWaiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
    private(set) var lastSource: String?

    var isWaiting: Bool {
        guard let activeRequestID, let pending = pendingRequests[activeRequestID] else {
            return false
        }
        return !pending.cancellation.isCancelled
    }

    func clean(_ request: EditorRequest, onPreview: @escaping @Sendable (String) -> Void) async throws -> String {
        lastSource = request.source
        let requestID = UUID()
        let cancellation = CancellationFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled || cancellation.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                pendingRequests[requestID] = PendingRequest(
                    continuation: continuation,
                    deliver: onPreview,
                    cancellation: cancellation
                )
                activeRequestID = requestID
                let waiters = requestWaiters.values
                requestWaiters.removeAll()
                for waiter in waiters {
                    waiter.resume(returning: true)
                }
            }
        } onCancel: {
            cancellation.cancel()
            Task { await self.cancelRequest(requestID) }
        }
    }

    func waitForRequest(timeout: Duration = .seconds(3)) async -> Bool {
        if isWaiting { return true }
        return await waitWithTimeout(
            timeout: timeout,
            timeoutValue: false,
            register: { id, continuation in
                if self.isWaiting {
                    continuation.resume(returning: true)
                } else {
                    self.requestWaiters[id] = continuation
                }
            },
            cancel: { id in
                await self.finishRequestWaiter(id, result: false)
            }
        )
    }

    private func finishRequestWaiter(_ id: UUID, result: Bool) {
        requestWaiters.removeValue(forKey: id)?.resume(returning: result)
    }

    private func cancelRequest(_ id: UUID) {
        guard let pending = pendingRequests.removeValue(forKey: id) else { return }
        if activeRequestID == id {
            activeRequestID = nil
        }
        pending.continuation.resume(throwing: CancellationError())
    }

    func preview(_ text: String) {
        guard let activeRequestID,
              let pending = pendingRequests[activeRequestID],
              !pending.cancellation.isCancelled
        else { return }
        pending.deliver(text)
    }

    func finish(_ text: String) {
        guard let activeRequestID,
              let pending = pendingRequests.removeValue(forKey: activeRequestID)
        else { return }
        self.activeRequestID = nil
        if pending.cancellation.isCancelled {
            pending.continuation.resume(throwing: CancellationError())
        } else {
            pending.continuation.resume(returning: text)
        }
    }
}

private actor ResultSurfaceCredentials: AsyncCredentialStoring {
    private var reads = 0
    func readCount() -> Int { reads }
    func apiKey(for providerURL: URL) async throws -> String? {
        reads += 1
        return "synthetic"
    }
    func saveAPIKey(_ apiKey: String, for providerURL: URL, operation: CredentialWriteOperation) async throws {}
    func deleteAPIKey(operation: CredentialWriteOperation) async throws {}
}

private actor ResultSurfaceSaveCredentials: AsyncCredentialStoring {
    private var write: CheckedContinuation<Void, any Error>?
    private var writeWaiters: [UUID: CheckedContinuation<Bool, Never>] = [:]

    func apiKey(for providerURL: URL) async throws -> String? { nil }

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

    func deleteAPIKey(operation: CredentialWriteOperation) async throws {}

    func waitForWrite(
        timeout: Duration = .seconds(2),
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        if write != nil { return }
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
            XCTFail("Expected a pending credential write", file: file, line: line)
        }
    }

    private func finishWriteWaiter(_ id: UUID, result: Bool) {
        writeWaiters.removeValue(forKey: id)?.resume(returning: result)
    }

    func finishWrite() {
        write?.resume()
        write = nil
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

extension EditorResultSurfaceTests {
    private func waitForRequest(
        _ api: ResultSurfaceAPI,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let waiting = await api.waitForRequest(timeout: .seconds(3))
        XCTAssertTrue(waiting, file: file, line: line)
    }
}

@MainActor
private final class SurfaceProbeModel: ObservableObject {
    @Published var text: String
    @Published var isSelectable: Bool

    init(text: String, isSelectable: Bool) {
        self.text = text
        self.isSelectable = isSelectable
    }
}

private struct SurfaceProbeView: View {
    @ObservedObject var model: SurfaceProbeModel

    var body: some View {
        AlignedTextView(
            text: .constant(model.text),
            isEditable: false,
            isSelectable: model.isSelectable
        )
    }
}

@MainActor
private final class EditableProbeModel: ObservableObject {
    @Published var text: String
    @Published var isMounted: Bool

    init(text: String, isMounted: Bool) {
        self.text = text
        self.isMounted = isMounted
    }
}

private final class MutableTestClock: @unchecked Sendable {
    private let mutex = NSLock()
    private var value: Date

    init(_ initial: Date) {
        self.value = initial
    }

    var current: Date {
        mutex.lock()
        defer { mutex.unlock() }
        return value
    }

    func advance(by seconds: TimeInterval) {
        mutex.lock()
        value = value.addingTimeInterval(seconds)
        mutex.unlock()
    }
}

private struct EditableProbeView: View {
    @ObservedObject var model: EditableProbeModel

    var body: some View {
        if model.isMounted {
            AlignedTextView(
                text: $model.text,
                placeholder: "Подсказка",
                isEditable: true
            )
        } else {
            Color.clear
        }
    }
}

@MainActor
private final class FocusTransferProbeModel: ObservableObject {
    @Published var source: String
    @Published var result: String
    @Published var isFocused = false
    @Published var renderTick = 0

    init(source: String, result: String) {
        self.source = source
        self.result = result
    }
}

private struct FocusTransferProbeView: View {
    @ObservedObject var model: FocusTransferProbeModel

    var body: some View {
        VStack(spacing: 8) {
            AlignedTextView(
                text: $model.source,
                isFocused: $model.isFocused,
                isEditable: true
            )
            AlignedTextView(
                text: .constant(model.result),
                isEditable: false,
                isSelectable: true
            )
            Text("\(model.renderTick)")
        }
    }
}

@MainActor
private final class FocusDismantleProbeModel: ObservableObject {
    @Published var text: String
    @Published var isMounted: Bool
    @Published var isFocused = false

    init(text: String, isMounted: Bool) {
        self.text = text
        self.isMounted = isMounted
    }
}

private struct FocusDismantleProbeView: View {
    @ObservedObject var model: FocusDismantleProbeModel

    var body: some View {
        if model.isMounted {
            AlignedTextView(
                text: $model.text,
                isFocused: $model.isFocused,
                placeholder: "Подсказка",
                isEditable: true
            )
        } else {
            Color.clear
        }
    }
}
