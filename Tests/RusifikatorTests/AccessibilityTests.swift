import AppKit
import ApplicationServices
import SwiftUI
import XCTest
@testable import Rusifikator

@MainActor
final class AccessibilityTests: XCTestCase {
    func testHistoryDetailNamesSourceAndResultFieldsDistinctly() throws {
        let entry = HistoryEntry(
            source: "Синтетический исходник для озвучки",
            result: "Синтетический готовый результат"
        )
        let title = "AccessibilityHistory-\(UUID().uuidString)"
        let (window, host) = makeTestWindow(
            HistoryDetailView(entry: entry, close: {}),
            title: title
        )
        defer { closeTestWindow(window) }
        settle(host)

        let tree = try waitForAccessibilityTree(windowTitle: title) { tree in
            tree.allNodes().filter { $0.role == "AXTextArea" }.count == 2
        }
        let fields = tree.allNodes().filter { $0.role == "AXTextArea" }
        XCTAssertEqual(fields.count, 2)
        XCTAssertEqual(Set(fields.map(\.label)), ["Расшифровка", "Готовый текст"])
        let sourceField = try XCTUnwrap(fields.first { $0.label == "Расшифровка" })
        let resultField = try XCTUnwrap(fields.first { $0.label == "Готовый текст" })
        XCTAssertEqual(sourceField.value, entry.source)
        XCTAssertEqual(resultField.value, entry.result)
        XCTAssertFalse(sourceField.label.contains(entry.source))
        XCTAssertFalse(resultField.label.contains(entry.result))

        let copyButton = try XCTUnwrap(
            tree.allNodes().first {
                $0.role == "AXButton" && $0.label == "Скопировать готовый текст"
            }
        )
        XCTAssertTrue(copyButton.actions.contains("AXPress"))
    }

    func testSettingsURLFieldUsesStableLabelInsteadOfExampleURL() throws {
        let defaultsName = "rusifikator-accessibility-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsName))
        let credentials = AccessibilityCredentials()
        let settings = SettingsViewModel(
            store: SettingsStore(defaults: defaults),
            credentials: credentials,
            loginItem: LoginItemController(service: AccessibilityLoginItem())
        )
        let title = "AccessibilitySettings-\(UUID().uuidString)"
        let (window, host) = makeTestWindow(
            SettingsView(
                model: settings,
                updates: UpdateViewModel(),
                presentation: .init(id: UUID()),
                close: { _ in }
            ),
            title: title
        )
        defer {
            settings.beginShutdown()
            closeTestWindow(window)
            defaults.removePersistentDomain(forName: defaultsName)
        }
        settle(host)
        settings.draftProviderURL = ""
        settle(host)

        let tree = try waitForAccessibilityTree(windowTitle: title) { tree in
            tree.allNodes().contains {
                $0.role == "AXTextField"
                    && $0.placeholder == "https://example.com/v1"
                    && $0.label == "Адрес API"
            }
        }
        let urlField = try XCTUnwrap(
            tree.allNodes().first {
                $0.role == "AXTextField"
                    && $0.placeholder == "https://example.com/v1"
            }
        )
        XCTAssertEqual(urlField.label, "Адрес API")
        XCTAssertNotEqual(urlField.label, urlField.placeholder)
        XCTAssertEqual(urlField.help, "HTTPS-адрес OpenAI-совместимого сервера")

        settings.draftProviderURL = "https://synthetic.invalid/v1"
        settle(host)
        let updatedTree = try waitForAccessibilityTree(windowTitle: title) { tree in
            tree.allNodes().contains {
                $0.role == "AXTextField"
                    && $0.value == "https://synthetic.invalid/v1"
            }
        }
        let updatedField = try XCTUnwrap(
            updatedTree.allNodes().first {
                $0.role == "AXTextField"
                    && $0.value == "https://synthetic.invalid/v1"
            }
        )
        XCTAssertEqual(updatedField.label, "Адрес API")
    }

    func testPlaceholderIsAnnouncedOnceByTheTextField() throws {
        let placeholder = "Синтетическая подсказка для VoiceOver"
        let title = "AccessibilityPlaceholder-\(UUID().uuidString)"
        let (window, host) = makeTestWindow(
            AlignedTextView(text: .constant(""), placeholder: placeholder),
            title: title,
            size: NSSize(width: 420, height: 200)
        )
        defer { closeTestWindow(window) }
        settle(host)

        let container = try XCTUnwrap(
            allSubviews(host).compactMap { $0 as? AlignedTextContainer }.first
        )
        XCTAssertFalse(container.placeholderLabel.isHidden)
        XCTAssertEqual(container.placeholderLabel.stringValue, placeholder)
        XCTAssertFalse(container.placeholderLabel.isAccessibilityElement())

        let tree = try waitForAccessibilityTree(windowTitle: title) { tree in
            tree.allNodes().contains {
                $0.role == "AXTextArea" && $0.placeholder == placeholder
            }
        }
        let nodesMentioningPlaceholder = tree.allNodes().filter { node in
            [node.label, node.value, node.placeholder, node.help].contains {
                $0.contains(placeholder)
            }
        }
        XCTAssertEqual(nodesMentioningPlaceholder.count, 1)
        let field = try XCTUnwrap(nodesMentioningPlaceholder.first)
        XCTAssertEqual(field.role, "AXTextArea")
        XCTAssertEqual(field.placeholder, placeholder)
        XCTAssertEqual(field.value, "")
        XCTAssertFalse(
            tree.allNodes().contains {
                $0.role == "AXStaticText" && $0.value == placeholder
            }
        )
    }

    func testEditorErrorResultExposesSeparateSettingsButtonAndActivatesIt() throws {
        let title = "AccessibilityEditorError-\(UUID().uuidString)"
        let defaultsName = "rusifikator-accessibility-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsName))
        let credentials = AccessibilityCredentials()
        let clipboard = AccessibilityClipboard()
        let history = HistoryStore(persistence: AccessibilityHistory())
        let settings = SettingsViewModel(
            store: SettingsStore(defaults: defaults),
            credentials: credentials,
            loginItem: LoginItemController(service: AccessibilityLoginItem())
        )
        let editor = EditorViewModel(
            apiClient: AccessibilityFailingAPI(),
            credentials: credentials,
            clipboard: clipboard,
            history: history
        )
        let openedSettings = AccessibilityFlag()
        let (window, host) = makeTestWindow(
            EditorView(
                editor: editor,
                history: history,
                settings: settings,
                openHistory: {},
                openSettings: { openedSettings.value = true }
            ),
            title: title
        )
        defer {
            editor.cancel()
            settings.beginShutdown()
            closeTestWindow(window)
            defaults.removePersistentDomain(forName: defaultsName)
        }
        settle(host)
        editor.source = "Синтетический исходник для ошибки"
        editor.submit(
            baseURL: URL(string: "https://fixture.invalid")!,
            model: "fixture",
            partialPreviewEnabled: false
        )
        runRunLoop(until: { editor.state == .error }, timeout: 5)
        XCTAssertEqual(editor.state, .error)
        settle(host)

        let tree = try waitForAccessibilityTree(windowTitle: title) { tree in
            tree.allNodes().contains {
                $0.role == "AXButton" && $0.label == "Открыть настройки" && !$0.actions.isEmpty
            }
        }
        let errorTexts = tree.allNodes().filter {
            $0.role == "AXStaticText"
                && $0.value.contains("Не удалось обработать текст")
        }
        XCTAssertGreaterThanOrEqual(errorTexts.count, 2)
        XCTAssertFalse(
            tree.allNodes().contains {
                $0.role == "AXButton"
                    && $0.label.contains("Не удалось обработать текст")
            }
        )
        let settingsButton = try XCTUnwrap(
            tree.allNodes().first {
                $0.role == "AXButton" && $0.label == "Открыть настройки"
            }
        )
        XCTAssertTrue(settingsButton.actions.contains("AXPress"))

        XCTAssertTrue(
            try pressAccessibilityButton(windowTitle: title, label: "Открыть настройки")
        )
        runRunLoop(until: { openedSettings.value }, timeout: 3)
        XCTAssertTrue(openedSettings.value)
    }

    func testEditorResultCopyActionStaysSeparateAndActivatable() throws {
        let title = "AccessibilityEditorCopy-\(UUID().uuidString)"
        let defaultsName = "rusifikator-accessibility-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsName))
        let credentials = AccessibilityCredentials()
        let clipboard = AccessibilityClipboard()
        let history = HistoryStore(persistence: AccessibilityHistory())
        let settings = SettingsViewModel(
            store: SettingsStore(defaults: defaults),
            credentials: credentials,
            loginItem: LoginItemController(service: AccessibilityLoginItem())
        )
        let editor = EditorViewModel(
            apiClient: AccessibilitySuccessAPI(result: "Синтетический готовый результат"),
            credentials: credentials,
            clipboard: clipboard,
            history: history
        )
        let (window, host) = makeTestWindow(
            EditorView(
                editor: editor,
                history: history,
                settings: settings,
                openHistory: {},
                openSettings: {}
            ),
            title: title
        )
        defer {
            editor.cancel()
            settings.beginShutdown()
            closeTestWindow(window)
            defaults.removePersistentDomain(forName: defaultsName)
        }
        settle(host)
        editor.source = "Синтетический исходник для успеха"
        editor.submit(
            baseURL: URL(string: "https://fixture.invalid")!,
            model: "fixture",
            partialPreviewEnabled: false
        )
        runRunLoop(until: { editor.state == .success }, timeout: 5)
        XCTAssertEqual(editor.state, .success)
        settle(host)

        let tree = try waitForAccessibilityTree(windowTitle: title) { tree in
            tree.allNodes().contains {
                $0.role == "AXButton" && $0.label == "Скопировать готовый текст"
            }
        }
        let sourceField = try XCTUnwrap(
            tree.allNodes().first {
                $0.role == "AXTextArea" && $0.label == "Исходная расшифровка"
            }
        )
        XCTAssertEqual(sourceField.value, editor.source)
        let resultField = try XCTUnwrap(
            tree.allNodes().first {
                $0.role == "AXTextArea" && $0.label == "Готовый текст"
            }
        )
        XCTAssertEqual(resultField.value, "Синтетический готовый результат")
        let copyButton = try XCTUnwrap(
            tree.allNodes().first {
                $0.role == "AXButton" && $0.label == "Скопировать готовый текст"
            }
        )
        XCTAssertTrue(copyButton.actions.contains("AXPress"))

        XCTAssertTrue(
            try pressAccessibilityButton(windowTitle: title, label: "Скопировать готовый текст")
        )
        runRunLoop(until: { clipboard.values == ["Синтетический готовый результат"] }, timeout: 3)
        XCTAssertEqual(clipboard.values, ["Синтетический готовый результат"])
    }
}

// MARK: - Native accessibility tree helpers

private struct AXSnapshot: Sendable {
    let role: String
    let description: String
    let title: String
    let value: String
    let placeholder: String
    let help: String
    let identifier: String
    let actions: [String]
    let children: [AXSnapshot]

    var label: String { description.isEmpty ? title : description }

    func allNodes() -> [AXSnapshot] {
        [self] + children.flatMap { $0.allNodes() }
    }
}

private enum AXTestError: Error, CustomStringConvertible {
    case missingWindow(String)
    case timeout

    var description: String {
        switch self {
        case let .missingWindow(title):
            return "Native accessibility window \(title) did not appear"
        case .timeout:
            return "Native accessibility query timed out"
        }
    }
}



private func copyAXAttribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else {
        return nil
    }
    return value
}

private func axString(_ element: AXUIElement, _ name: String) -> String? {
    guard let value = copyAXAttribute(element, name) else { return nil }
    if let string = value as? String { return string }
    if let number = value as? NSNumber { return number.stringValue }
    return nil
}

private func axActions(_ element: AXUIElement) -> [String] {
    var actionsRef: CFArray?
    guard AXUIElementCopyActionNames(element, &actionsRef) == .success,
          let actions = actionsRef as? [String] else {
        return []
    }
    return actions
}

private func axSnapshot(of element: AXUIElement, depth: Int = 0) -> AXSnapshot {
    let children: [AXSnapshot]
    if depth >= 50 {
        children = []
    } else if let value = copyAXAttribute(element, kAXChildrenAttribute as String),
              let childElements = value as? [AXUIElement] {
        children = childElements.map { axSnapshot(of: $0, depth: depth + 1) }
    } else {
        children = []
    }
    return AXSnapshot(
        role: axString(element, kAXRoleAttribute as String) ?? "",
        description: axString(element, kAXDescriptionAttribute as String) ?? "",
        title: axString(element, kAXTitleAttribute as String) ?? "",
        value: axString(element, kAXValueAttribute as String) ?? "",
        placeholder: axString(element, "AXPlaceholderValue") ?? "",
        help: axString(element, kAXHelpAttribute as String) ?? "",
        identifier: axString(element, kAXIdentifierAttribute as String) ?? "",
        actions: axActions(element),
        children: children
    )
}

private func axWindows() throws -> [AXUIElement] {
    let app = AXUIElementCreateApplication(getpid())
    AXUIElementSetMessagingTimeout(app, 5)
    guard let value = copyAXAttribute(app, kAXWindowsAttribute as String),
          let windows = value as? [AXUIElement] else {
        throw AXTestError.timeout
    }
    return windows
}

private func fetchAccessibilityTree(windowTitle: String) throws -> AXSnapshot {
    for window in try axWindows() {
        let title = axString(window, kAXTitleAttribute as String) ?? ""
        if title == windowTitle {
            return axSnapshot(of: window)
        }
    }
    throw AXTestError.missingWindow(windowTitle)
}

private func findAXElement(
    in element: AXUIElement,
    role: String,
    label: String,
    depth: Int = 0
) -> AXUIElement? {
    guard depth < 50 else { return nil }
    let elementRole = axString(element, kAXRoleAttribute as String) ?? ""
    let description = axString(element, kAXDescriptionAttribute as String) ?? ""
    let title = axString(element, kAXTitleAttribute as String) ?? ""
    let elementLabel = description.isEmpty ? title : description
    if elementRole == role && elementLabel == label {
        return element
    }
    guard let value = copyAXAttribute(element, kAXChildrenAttribute as String),
          let children = value as? [AXUIElement] else {
        return nil
    }
    for child in children {
        if let match = findAXElement(
            in: child,
            role: role,
            label: label,
            depth: depth + 1
        ) {
            return match
        }
    }
    return nil
}

@MainActor
private func waitForAccessibilityTree(
    windowTitle: String,
    timeout: TimeInterval = 5,
    matching predicate: (AXSnapshot) -> Bool
) throws -> AXSnapshot {
    var lastTree: AXSnapshot?
    let deadline = Date().addingTimeInterval(timeout)
    repeat {
        if let tree = try? fetchAccessibilityTree(windowTitle: windowTitle) {
            lastTree = tree
            if predicate(tree) {
                return tree
            }
        }
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
    } while Date() < deadline
    if let lastTree {
        return lastTree
    }
    throw AXTestError.missingWindow(windowTitle)
}

@MainActor
private func pressAccessibilityButton(windowTitle: String, label: String) throws -> Bool {
    for window in try axWindows() {
        let title = axString(window, kAXTitleAttribute as String) ?? ""
        guard title == windowTitle else { continue }
        guard let button = findAXElement(in: window, role: "AXButton", label: label) else {
            return false
        }
        guard axActions(button).contains("AXPress") else {
            return false
        }
        return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
    }
    return false
}

// MARK: - Test fixtures

@MainActor
private enum AXTestApplication {
    static var didFinishLaunching = false
}

@MainActor
private func makeTestWindow<Content: View>(
    _ rootView: Content,
    title: String,
    size: NSSize = NSSize(width: 420, height: 500)
) -> (NSWindow, NSHostingView<Content>) {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    if !AXTestApplication.didFinishLaunching {
        AXTestApplication.didFinishLaunching = true
        app.finishLaunching()
    }
    app.activate(ignoringOtherApps: true)
    let host = NSHostingView(rootView: rootView)
    host.frame = NSRect(origin: .zero, size: size)
    let window = NSWindow(
        contentRect: NSRect(origin: .zero, size: size),
        styleMask: .titled,
        backing: .buffered,
        defer: false
    )
    window.title = title
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    window.layoutIfNeeded()
    host.layoutSubtreeIfNeeded()
    return (window, host)
}

@MainActor
private func closeTestWindow(_ window: NSWindow) {
    window.orderOut(nil)
    window.contentView = nil
}

@MainActor
private func settle(_ host: NSView) {
    let deadline = Date().addingTimeInterval(0.25)
    while Date() < deadline {
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
        host.layoutSubtreeIfNeeded()
    }
    host.layoutSubtreeIfNeeded()
}

@MainActor
@discardableResult
private func runRunLoop(until condition: () -> Bool, timeout: TimeInterval) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    repeat {
        if condition() { return true }
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
    } while Date() < deadline
    return condition()
}

@MainActor
private func allSubviews(_ view: NSView) -> [NSView] {
    view.subviews + view.subviews.flatMap { allSubviews($0) }
}

@MainActor
private final class AccessibilityFlag {
    var value = false
}

private struct AccessibilityCredentials: AsyncCredentialStoring {
    func apiKey(for providerURL: URL) async throws -> String? { "synthetic" }
    func saveAPIKey(_ apiKey: String, for providerURL: URL, operation: CredentialWriteOperation) async throws {}
    func deleteAPIKey(operation: CredentialWriteOperation) async throws {}
}

private struct AccessibilityHistory: HistoryPersisting {
    func load(maximumEntryCount: Int) async -> HistoryLoadResult { .loaded([]) }
    func persist(_ entries: [HistoryEntry], generation: Int) async throws {}
}

@MainActor
private final class AccessibilityClipboard: ClipboardService {
    var values: [String] = []
    func copy(_ text: String) -> Bool {
        values.append(text)
        return true
    }
}

@MainActor
private final class AccessibilityLoginItem: LoginItemServicing {
    var status: LoginItemController.Status { .unavailable }
    func register() throws {}
    func unregister() throws {}
    func openSystemSettings() {}
}

private struct AccessibilityFailingAPI: EditorAPIClient {
    func clean(_ request: EditorRequest) async throws -> String {
        throw AccessibilityProbeError.failed
    }

    func clean(
        _ request: EditorRequest,
        onPreview: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        throw AccessibilityProbeError.failed
    }
}

private struct AccessibilitySuccessAPI: EditorAPIClient {
    let result: String

    func clean(_ request: EditorRequest) async throws -> String { result }

    func clean(
        _ request: EditorRequest,
        onPreview: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        result
    }
}

private enum AccessibilityProbeError: Error {
    case failed
}
