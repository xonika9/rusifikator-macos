import AppKit
import SwiftUI
import XCTest
@testable import Rusifikator

@MainActor
final class EditorResultSurfaceTests: XCTestCase {
    func testCompletionKeepsTextPositionAndScrollWhileEnablingFinalSelection() async throws {
        _ = NSApplication.shared
        let api = ResultSurfaceAPI()
        let credentials = ResultSurfaceCredentials()
        let clipboard = ResultSurfaceClipboard()
        let history = HistoryStore(persistence: ResultSurfaceHistory())
        let defaultsName = "rusifikator-result-surface-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsName))
        let settings = SettingsViewModel(
            store: SettingsStore(defaults: defaults), credentials: credentials,
            loginItem: LoginItemController(service: ResultSurfaceLoginItem())
        )
        let editor = EditorViewModel(apiClient: api, credentials: credentials, clipboard: clipboard, history: history)
        let host = NSHostingView(rootView: EditorView(
            editor: editor, history: history, settings: settings, openHistory: {}, openSettings: {}
        ))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 500),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer {
            editor.cancel()
            settings.beginShutdown()
            window.contentView = nil
            defaults.removePersistentDomain(forName: defaultsName)
            Task { await api.finish("") }
        }
        await history.waitForInitialLoad()
        let readsOnEditorOpen = await credentials.readCount()
        XCTAssertEqual(readsOnEditorOpen, 0)
        let body = (1...60).map { "Синтетическая строка \($0) для проверки результата." }.joined(separator: "\n")
        editor.source = "Вымышленный исходник"
        editor.submit(baseURL: URL(string: "https://fixture.invalid")!, model: "fixture", partialPreviewEnabled: true)
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !(await api.isWaiting) && ContinuousClock.now < deadline { await Task.yield() }
        let waiting = await api.isWaiting
        XCTAssertTrue(waiting)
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
        _ = NSApplication.shared
        let credentials = ResultSurfaceCredentials()
        let history = HistoryStore(persistence: ResultSurfaceHistory())
        let defaultsName = "rusifikator-appearance-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsName))
        let settings = SettingsViewModel(
            store: SettingsStore(defaults: defaults), credentials: credentials,
            loginItem: LoginItemController(service: ResultSurfaceLoginItem())
        )
        await history.waitForInitialLoad()
        await settings.waitForInitialLoad()
        defer { defaults.removePersistentDomain(forName: defaultsName) }

        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let editor = EditorViewModel(apiClient: ResultSurfaceAPI(), credentials: credentials, history: history)
            let host = NSHostingView(rootView: EditorView(
                editor: editor, history: history, settings: settings, openHistory: {}, openSettings: {}
            ))
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 420, height: 500),
                styleMask: .borderless,
                backing: .buffered,
                defer: false
            )
            window.appearance = NSAppearance(named: name)
            window.contentView = host
            defer {
                window.contentView = nil
                settings.beginShutdown()
            }
            host.layoutSubtreeIfNeeded()

            let textView = try XCTUnwrap(textViews(in: host).first)
            let placeholder = try XCTUnwrap(labels(in: host).first)
            let appearance = textView.effectiveAppearance
            XCTAssertEqual(appearance.name, name, "Fixture must exercise \(name.rawValue)")

            let textColor = try resolve(textView.textColor, in: appearance)
            let placeholderColor = try resolve(placeholder.textColor, in: appearance)
            let caretColor = try resolve(textView.insertionPointColor, in: appearance)
            let raised = try resolve(NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1), in: appearance)
            let surface = try resolve(NSColor(srgbRed: 0.957, green: 0.961, blue: 0.953, alpha: 1), in: appearance)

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
        _ = NSApplication.shared
        let api = ResultSurfaceAPI()
        let credentials = ResultSurfaceCredentials()
        let clipboard = ResultSurfaceClipboard()
        let history = HistoryStore(persistence: ResultSurfaceHistory())
        let defaultsName = "rusifikator-editor-geometry-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsName))
        let settings = SettingsViewModel(
            store: SettingsStore(defaults: defaults), credentials: credentials,
            loginItem: LoginItemController(service: ResultSurfaceLoginItem())
        )
        let editor = EditorViewModel(apiClient: api, credentials: credentials, clipboard: clipboard, history: history)
        let host = NSHostingView(rootView: EditorView(
            editor: editor, history: history, settings: settings, openHistory: {}, openSettings: {}
        ))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 500),
                              styleMask: .borderless, backing: .buffered, defer: false)
        host.sizingOptions = []
        window.contentView = host
        window.setContentSize(NSSize(width: 420, height: 500))
        defer {
            editor.cancel()
            settings.beginShutdown()
            window.contentView = nil
            defaults.removePersistentDomain(forName: defaultsName)
            Task { await api.finish("") }
        }
        await history.waitForInitialLoad()
        await settings.waitForInitialLoad()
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

        // Empty editor: the clear-button slot and scroll padding already exist,
        // but the button is inactive and does not promise a click.
        XCTAssertEqual(editor.state, .empty)
        try verifyStableGeometry(cursor: .arrow, enabled: false)
        XCTAssertFalse(EditorView.primaryActionIsEnabled(
            canSubmit: editor.canSubmit,
            canCancel: editor.canCancel,
            canChangeAppliedSettings: settings.canChangeAppliedSettings
        ))

        // Typing enables both the primary action and the clear button.
        editor.source = "Вымышленный исходник"
        try await waitUntil(in: host) { container.trailingAccessoryButton?.isEnabled == true }
        XCTAssertEqual(editor.state, .ready)
        try verifyStableGeometry(cursor: .pointingHand, enabled: true)
        XCTAssertTrue(EditorView.primaryActionIsEnabled(
            canSubmit: editor.canSubmit,
            canCancel: editor.canCancel,
            canChangeAppliedSettings: settings.canChangeAppliedSettings
        ))

        // Loading hides clear without moving its slot or scroll inset; cancel stays available.
        editor.submit(baseURL: URL(string: "https://fixture.invalid")!, model: "fixture")
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !(await api.isWaiting) && ContinuousClock.now < deadline { await Task.yield() }
        let waiting = await api.isWaiting
        XCTAssertTrue(waiting)
        try await waitUntil(in: host) { editor.state == .loading && container.trailingAccessoryButton?.isEnabled == false }
        XCTAssertTrue(editor.canCancel)
        try verifyStableGeometry(cursor: .arrow, enabled: false)
        XCTAssertTrue(EditorView.primaryActionIsEnabled(
            canSubmit: editor.canSubmit,
            canCancel: editor.canCancel,
            canChangeAppliedSettings: settings.canChangeAppliedSettings
        ))

        // Cancelling restores the original text and re-enables clear in the same slot.
        editor.cancel()
        try await waitUntil(in: host) { editor.state == .cancelled && container.trailingAccessoryButton?.isEnabled == true }
        try verifyStableGeometry(cursor: .pointingHand, enabled: true)

        // Clearing returns to the empty state without changing the layout.
        editor.clear()
        try await waitUntil(in: host) { editor.state == .empty && editor.source.isEmpty && container.trailingAccessoryButton?.isEnabled == false }
        try verifyStableGeometry(cursor: .arrow, enabled: false)
        await history.flushPendingPersistence()
    }

    func testDisabledButtonStylesUseDesignPaletteAndIgnoreHover() {
        _ = NSApplication.shared

        assertColor(
            PrototypePrimaryButtonStyle.foreground(isEnabled: true, state: .ready),
            equals: .white
        )
        assertColor(
            PrototypePrimaryButtonStyle.background(
                isEnabled: true, state: .ready, isHovering: false, isPressed: false
            ),
            equals: AppTheme.accent
        )
        assertColor(
            PrototypePrimaryButtonStyle.background(
                isEnabled: true, state: .ready, isHovering: true, isPressed: false
            ),
            equals: AppTheme.accentHover
        )
        assertColor(
            PrototypePrimaryButtonStyle.background(
                isEnabled: true, state: .ready, isHovering: false, isPressed: true
            ),
            equals: AppTheme.accentHover
        )
        assertColor(
            PrototypePrimaryButtonStyle.foreground(isEnabled: false, state: .ready),
            equals: AppTheme.textFaint
        )
        assertColor(
            PrototypePrimaryButtonStyle.background(
                isEnabled: false, state: .ready, isHovering: true, isPressed: true
            ),
            equals: AppTheme.line
        )

        assertColor(
            PrototypePrimaryButtonStyle.foreground(isEnabled: true, state: .loading),
            equals: AppTheme.text
        )
        assertColor(
            PrototypePrimaryButtonStyle.background(
                isEnabled: true, state: .loading, isHovering: false, isPressed: false
            ),
            equals: AppTheme.surface
        )
        assertColor(
            PrototypePrimaryButtonStyle.background(
                isEnabled: true, state: .loading, isHovering: true, isPressed: false
            ),
            equals: AppTheme.line.opacity(0.55)
        )
        assertColor(
            PrototypePrimaryButtonStyle.background(
                isEnabled: true, state: .loading, isHovering: false, isPressed: true
            ),
            equals: AppTheme.line
        )

        assertColor(
            SettingsSecondaryButtonStyle.foreground(isEnabled: true),
            equals: AppTheme.text
        )
        assertColor(
            SettingsSecondaryButtonStyle.foreground(isEnabled: false),
            equals: AppTheme.textFaint
        )
        assertColor(
            SettingsSecondaryButtonStyle.background(
                isEnabled: true, isHovering: false, isPressed: false
            ),
            equals: AppTheme.raised
        )
        assertColor(
            SettingsSecondaryButtonStyle.background(
                isEnabled: true, isHovering: true, isPressed: false
            ),
            equals: AppTheme.surface
        )
        assertColor(
            SettingsSecondaryButtonStyle.background(
                isEnabled: false, isHovering: true, isPressed: true
            ),
            equals: AppTheme.surface
        )
        assertColor(
            SettingsSecondaryButtonStyle.border(isEnabled: true),
            equals: AppTheme.lineStrong
        )
        assertColor(
            SettingsSecondaryButtonStyle.border(isEnabled: false),
            equals: AppTheme.line
        )

        assertColor(
            SettingsSaveButtonStyle.foreground(isEnabled: true),
            equals: .white
        )
        assertColor(
            SettingsSaveButtonStyle.foreground(isEnabled: false),
            equals: AppTheme.textFaint
        )
        assertColor(
            SettingsSaveButtonStyle.background(
                isEnabled: true, isHovering: false, isPressed: false
            ),
            equals: AppTheme.accent
        )
        assertColor(
            SettingsSaveButtonStyle.background(
                isEnabled: true, isHovering: true, isPressed: false
            ),
            equals: AppTheme.accentHover
        )
        assertColor(
            SettingsSaveButtonStyle.background(
                isEnabled: false, isHovering: true, isPressed: true
            ),
            equals: AppTheme.line
        )
    }

    func testPrimaryActionDisabledWhileSettingsSaveButCancelRemainsAvailable() async throws {
        _ = NSApplication.shared
        let api = ResultSurfaceAPI()
        let credentials = ResultSurfaceSaveCredentials()
        let history = HistoryStore(persistence: ResultSurfaceHistory())
        let editor = EditorViewModel(
            apiClient: api,
            credentials: ResultSurfaceCredentials(),
            clipboard: ResultSurfaceClipboard(),
            history: history
        )
        let defaultsName = "rusifikator-settings-save-state-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsName))
        let settings = SettingsViewModel(
            store: SettingsStore(defaults: defaults),
            credentials: credentials,
            loginItem: LoginItemController(service: ResultSurfaceLoginItem())
        )
        defer {
            editor.cancel()
            settings.beginShutdown()
            defaults.removePersistentDomain(forName: defaultsName)
            Task {
                await credentials.finishWrite()
                await api.finish("")
            }
        }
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
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !(await api.isWaiting) && ContinuousClock.now < deadline { await Task.yield() }
        let waiting = await api.isWaiting
        XCTAssertTrue(waiting)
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

    private func assertColor(
        _ color: Color,
        equals expected: Color,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard let actual = NSColor(color).usingColorSpace(.sRGB),
              let target = NSColor(expected).usingColorSpace(.sRGB) else {
            XCTFail("Could not resolve colors in sRGB", file: file, line: line)
            return
        }
        XCTAssertEqual(actual.redComponent, target.redComponent, accuracy: 0.002, file: file, line: line)
        XCTAssertEqual(actual.greenComponent, target.greenComponent, accuracy: 0.002, file: file, line: line)
        XCTAssertEqual(actual.blueComponent, target.blueComponent, accuracy: 0.002, file: file, line: line)
        XCTAssertEqual(actual.alphaComponent, target.alphaComponent, accuracy: 0.002, file: file, line: line)
    }

    func testStreamingPreviewDropsSelectionFocusAndCopyCommandsAfterCompletedResult() async throws {
        _ = NSApplication.shared
        let api = ResultSurfaceAPI()
        let credentials = ResultSurfaceCredentials()
        let clipboard = ResultSurfaceClipboard()
        let history = HistoryStore(persistence: ResultSurfaceHistory())
        let defaultsName = "rusifikator-result-transition-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsName))
        let settings = SettingsViewModel(
            store: SettingsStore(defaults: defaults), credentials: credentials,
            loginItem: LoginItemController(service: ResultSurfaceLoginItem())
        )
        let editor = EditorViewModel(apiClient: api, credentials: credentials, clipboard: clipboard, history: history)
        let host = NSHostingView(rootView: EditorView(
            editor: editor, history: history, settings: settings, openHistory: {}, openSettings: {}
        ))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 500),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer {
            editor.cancel()
            settings.beginShutdown()
            window.contentView = nil
            defaults.removePersistentDomain(forName: defaultsName)
            Task { await api.finish("") }
        }
        await history.waitForInitialLoad()
        await settings.waitForInitialLoad()

        // A completed result is selectable and can take first responder.
        let firstResult = "Первый готовый результат."
        editor.source = "Первый исходник"
        editor.submit(baseURL: URL(string: "https://fixture.invalid")!, model: "fixture")
        let firstDeadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !(await api.isWaiting) && ContinuousClock.now < firstDeadline { await Task.yield() }
        let firstWaiting = await api.isWaiting
        XCTAssertTrue(firstWaiting)
        await api.finish(firstResult)
        try await waitUntil(in: host) { editor.state == .success && self.textViews(in: host).contains { $0.string == firstResult && $0.isSelectable } }
        let completed = try XCTUnwrap(textViews(in: host).first { $0.string == firstResult })
        XCTAssertTrue(window.makeFirstResponder(completed))
        completed.setSelectedRange(NSRange(location: 0, length: 6))
        XCTAssertEqual(completed.selectedRange().length, 6)

        // A new cleanup transitions the same surface into streaming preview.
        let previewBody = (1...60).map { "Потоковая строка \($0) предпросмотра." }.joined(separator: "\n")
        editor.submit(baseURL: URL(string: "https://fixture.invalid")!, model: "fixture", partialPreviewEnabled: true)
        let secondDeadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !(await api.isWaiting) && ContinuousClock.now < secondDeadline { await Task.yield() }
        let secondWaiting = await api.isWaiting
        XCTAssertTrue(secondWaiting)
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

        // Reading and scrolling remain enabled on the preview.
        let previewScroll = try XCTUnwrap(preview.enclosingScrollView)
        previewScroll.contentView.scroll(to: NSPoint(x: 0, y: 100))
        previewScroll.reflectScrolledClipView(previewScroll.contentView)
        XCTAssertGreaterThan(previewScroll.contentView.bounds.origin.y, 0, "Preview must remain scrollable")
        XCTAssertEqual(preview.string, previewBody)

        // The final result restores selection and copy.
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
        _ = NSApplication.shared
        let api = ResultSurfaceAPI()
        let credentials = ResultSurfaceCredentials()
        let clipboard = ResultSurfaceClipboard()
        let history = HistoryStore(persistence: ResultSurfaceHistory())
        let defaultsName = "rusifikator-result-surface-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsName))
        let settings = SettingsViewModel(
            store: SettingsStore(defaults: defaults), credentials: credentials,
            loginItem: LoginItemController(service: ResultSurfaceLoginItem())
        )
        let editor = EditorViewModel(apiClient: api, credentials: credentials, clipboard: clipboard, history: history)
        let host = NSHostingView(rootView: EditorView(
            editor: editor, history: history, settings: settings, openHistory: {}, openSettings: {}
        ))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 500),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer {
            editor.cancel()
            settings.beginShutdown()
            window.contentView = nil
            defaults.removePersistentDomain(forName: defaultsName)
            Task { await api.finish("") }
        }
        await history.waitForInitialLoad()
        await settings.waitForInitialLoad()
        editor.source = "Вымышленный исходник"
        editor.submit(baseURL: URL(string: "https://fixture.invalid")!, model: "fixture", partialPreviewEnabled: true)
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !(await api.isWaiting) && ContinuousClock.now < deadline { await Task.yield() }
        let waiting = await api.isWaiting
        XCTAssertTrue(waiting)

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
        var expected = ""
        for chunk in previewChunks {
            expected += chunk
            await api.preview(expected)
            let preview = try await waitForText(expected, in: host)
            XCTAssertEqual(Array(preview.string.utf16), Array(expected.utf16))
            XCTAssertFalse(preview.isSelectable)
            assertUniformAttributes(in: preview, expectedColor: NSColor(AppTheme.text))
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

    func testQuoteStrippedFinalizationKeepsMidScrollAndClampsBottomScroll() async throws {
        try await assertQuoteStrippedFinalization(scrollToBottom: false)
        try await assertQuoteStrippedFinalization(scrollToBottom: true)
    }

    private func assertQuoteStrippedFinalization(
        scrollToBottom: Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        _ = NSApplication.shared
        let api = ResultSurfaceAPI()
        let credentials = ResultSurfaceCredentials()
        let clipboard = ResultSurfaceClipboard()
        let history = HistoryStore(persistence: ResultSurfaceHistory())
        let defaultsName = "rusifikator-result-surface-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsName))
        let settings = SettingsViewModel(
            store: SettingsStore(defaults: defaults), credentials: credentials,
            loginItem: LoginItemController(service: ResultSurfaceLoginItem())
        )
        let editor = EditorViewModel(apiClient: api, credentials: credentials, clipboard: clipboard, history: history)
        let host = NSHostingView(rootView: EditorView(
            editor: editor, history: history, settings: settings, openHistory: {}, openSettings: {}
        ))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 500),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer {
            editor.cancel()
            settings.beginShutdown()
            window.contentView = nil
            defaults.removePersistentDomain(forName: defaultsName)
            Task { await api.finish("") }
        }
        await history.waitForInitialLoad()
        await settings.waitForInitialLoad()
        let body = (1...60).map { "Синтетическая строка \($0) для проверки результата." }.joined(separator: "\n")
            + "\nКонец с эмодзи 😀 и e\u{0301}."
        let previewText = "\"\(body)\"" + "\n\n\n\n"
        editor.source = "Вымышленный исходник"
        editor.submit(baseURL: URL(string: "https://fixture.invalid")!, model: "fixture", partialPreviewEnabled: true)
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !(await api.isWaiting) && ContinuousClock.now < deadline { await Task.yield() }
        let waiting = await api.isWaiting
        XCTAssertTrue(waiting, file: file, line: line)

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

private actor ResultSurfaceAPI: EditorAPIClient {
    private var continuation: CheckedContinuation<String, any Error>?
    private var deliver: (@Sendable (String) -> Void)?
    var isWaiting: Bool { continuation != nil }
    func clean(_ request: EditorRequest) async throws -> String { try await clean(request, onPreview: { _ in }) }
    func clean(_ request: EditorRequest, onPreview: @escaping @Sendable (String) -> Void) async throws -> String {
        deliver = onPreview
        return try await withCheckedThrowingContinuation { continuation = $0 }
    }
    func preview(_ text: String) { deliver?(text) }
    func finish(_ text: String) {
        continuation?.resume(returning: text)
        continuation = nil
        deliver = nil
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
    func apiKey(for providerURL: URL) async throws -> String? { nil }
    func saveAPIKey(_ apiKey: String, for providerURL: URL, operation: CredentialWriteOperation) async throws {
        operation.markStarted()
        try await withCheckedThrowingContinuation { write = $0 }
    }
    func deleteAPIKey(operation: CredentialWriteOperation) async throws {}
    func waitForWrite() async {
        for _ in 0..<500 {
            if write != nil { return }
            await Task.yield()
        }
        XCTFail("Expected a pending credential write")
    }
    func finishWrite() {
        write?.resume()
        write = nil
    }
}
private struct ResultSurfaceHistory: HistoryPersisting {
    func load(maximumEntryCount: Int) async -> HistoryLoadResult { .loaded([]) }
    func persist(_ entries: [HistoryEntry], generation: Int) async throws {}
}
@MainActor private final class ResultSurfaceClipboard: ClipboardService {
    var values: [String] = []
    var succeeds = true
    @discardableResult
    func copy(_ text: String) -> Bool {
        values.append(text)
        return succeeds
    }
}
@MainActor private final class ResultSurfaceLoginItem: LoginItemServicing {
    var status: LoginItemController.Status { .unavailable }
    func register() throws {}
    func unregister() throws {}
    func openSystemSettings() {}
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
