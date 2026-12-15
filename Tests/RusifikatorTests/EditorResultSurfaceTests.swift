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
