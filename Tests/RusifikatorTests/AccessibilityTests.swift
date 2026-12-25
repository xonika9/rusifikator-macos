import AppKit
import ApplicationServices
import CoreGraphics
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
        let credentials = FixedKeyCredentialStore()
        let settings = SettingsViewModel(
            store: SettingsStore(defaults: defaults),
            credentials: credentials,
            loginItem: LoginItemController(service: UnavailableLoginItemService())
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
        let credentials = FixedKeyCredentialStore()
        let clipboard = RecordingClipboard()
        let history = HistoryStore(persistence: EmptyHistoryPersistence())
        let settings = SettingsViewModel(
            store: SettingsStore(defaults: defaults),
            credentials: credentials,
            loginItem: LoginItemController(service: UnavailableLoginItemService())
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
        let credentials = FixedKeyCredentialStore()
        let clipboard = RecordingClipboard()
        let history = HistoryStore(persistence: EmptyHistoryPersistence())
        let settings = SettingsViewModel(
            store: SettingsStore(defaults: defaults),
            credentials: credentials,
            loginItem: LoginItemController(service: UnavailableLoginItemService())
        )
        let editor = EditorViewModel(
            apiClient: ImmediateSuccessEditorAPI(result: "Синтетический готовый результат"),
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

    func testHistoryRowOpensEntryThroughAccessibilityPress() throws {
        let title = "AccessibilityHistoryRow-\(UUID().uuidString)"
        let history = HistoryStore(persistence: EmptyHistoryPersistence())
        runRunLoop(until: { !history.isLoading }, timeout: 3)
        history.record(source: "Синтетический исходник", result: "Синтетический результат")
        let entry = try XCTUnwrap(history.entries.first)
        let opened = AccessibilityFlag()
        let (window, host) = makeTestWindow(
            HistoryView(history: history, close: {}, openEntry: { opened.value = $0 == entry.id }),
            title: title
        )
        defer { closeTestWindow(window) }
        settle(host)

        let tree = try waitForAccessibilityTree(windowTitle: title) { tree in
            tree.allNodes().contains { $0.label.contains(entry.result) }
        }
        let row = try XCTUnwrap(tree.allNodes().first { $0.label.contains(entry.result) })
        XCTAssertEqual(row.role, "AXButton")

        XCTAssertTrue(try pressAccessibilityButton(windowTitle: title, label: row.label))
        runRunLoop(until: { opened.value }, timeout: 3)
        XCTAssertTrue(opened.value)
    }

    func testAccessibilitySkipPolicySkipsOnlyUnavailableEnvironmentUnlessRequired() {
        let interactiveTrusted = AXEnvironmentSnapshot(
            isTrusted: true,
            isInteractiveSession: true
        )
        let untrusted = AXEnvironmentSnapshot(
            isTrusted: false,
            isInteractiveSession: true
        )
        let headless = AXEnvironmentSnapshot(
            isTrusted: true,
            isInteractiveSession: false
        )

        XCTAssertNotNil(
            AXAvailabilityPolicy.skipMessage(
                for: .unavailable("Accessibility API is disabled"),
                axEnvironment: interactiveTrusted,
                environment: [:]
            )
        )
        XCTAssertNotNil(
            AXAvailabilityPolicy.skipMessage(
                for: .noAccessibleWindows("TestWindow"),
                axEnvironment: interactiveTrusted,
                environment: [:]
            )
        )
        XCTAssertNotNil(
            AXAvailabilityPolicy.skipMessage(
                for: .missingWindow("TestWindow"),
                axEnvironment: untrusted,
                environment: [:]
            )
        )
        XCTAssertNotNil(
            AXAvailabilityPolicy.skipMessage(
                for: .missingWindow("TestWindow"),
                axEnvironment: headless,
                environment: [:]
            )
        )

        // Never mask missing window or query failures when AX is available.
        XCTAssertNil(
            AXAvailabilityPolicy.skipMessage(
                for: .missingWindow("TestWindow"),
                axEnvironment: interactiveTrusted,
                environment: [:]
            )
        )
        XCTAssertNil(
            AXAvailabilityPolicy.skipMessage(
                for: .queryFailed(AXError.failure.rawValue),
                axEnvironment: interactiveTrusted,
                environment: [:]
            )
        )
        XCTAssertNil(
            AXAvailabilityPolicy.skipMessage(
                for: .timeout,
                axEnvironment: interactiveTrusted,
                environment: [:]
            )
        )

        // Explicit opt-in enforces strict failure even when AX is unavailable.
        let strictEnv = [AXAvailabilityPolicy.requireEnvironmentKey: "1"]
        XCTAssertNil(
            AXAvailabilityPolicy.skipMessage(
                for: .unavailable("Accessibility API is disabled"),
                axEnvironment: untrusted,
                environment: strictEnv
            )
        )
        XCTAssertNil(
            AXAvailabilityPolicy.skipMessage(
                for: .noAccessibleWindows("TestWindow"),
                axEnvironment: headless,
                environment: strictEnv
            )
        )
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

private enum AXTestError: Error, Equatable, CustomStringConvertible {
    case unavailable(String)
    case noAccessibleWindows(String)
    case missingWindow(String)
    case queryFailed(Int32)
    case timeout

    var description: String {
        switch self {
        case let .unavailable(reason):
            return reason
        case let .noAccessibleWindows(title):
            return "Native accessibility returned no windows while waiting for \(title)"
        case let .missingWindow(title):
            return "Native accessibility window \(title) did not appear"
        case let .queryFailed(code):
            return "Native accessibility query failed with AXError \(code)"
        case .timeout:
            return "Native accessibility query timed out"
        }
    }
}

private struct AXEnvironmentSnapshot: Equatable {
    let isTrusted: Bool
    let isInteractiveSession: Bool

    static func current() -> Self {
        Self(
            isTrusted: AXIsProcessTrusted(),
            isInteractiveSession: currentSessionIsInteractive()
        )
    }

    private static func currentSessionIsInteractive() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else {
            return false
        }
        let onConsole = (session[kCGSessionOnConsoleKey as String] as? NSNumber)?.boolValue ?? false
        let screenLocked = (session["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue ?? false
        return onConsole && !screenLocked
    }
}

private enum AXAvailabilityPolicy {
    static let requireEnvironmentKey = "RUSIFIKATOR_REQUIRE_AX_TESTS"

    static func requireAccessibilityTests(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        environment[requireEnvironmentKey] == "1"
    }

    static func skipMessage(
        for error: AXTestError,
        axEnvironment: AXEnvironmentSnapshot,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        guard !requireAccessibilityTests(environment: environment) else {
            return nil
        }
        let reason: String
        switch error {
        case let .unavailable(detail):
            reason = detail
        case .noAccessibleWindows:
            reason = "Native accessibility exposed no windows in this environment"
        case .missingWindow where !axEnvironment.isTrusted || !axEnvironment.isInteractiveSession:
            if !axEnvironment.isTrusted {
                reason = "Accessibility permission is not granted for the test runner"
            } else {
                reason = "No unlocked interactive GUI session is available for Accessibility tests"
            }
        case .missingWindow, .queryFailed, .timeout:
            return nil
        }
        return "\(reason). Set \(requireEnvironmentKey)=1 to fail instead of skipping."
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
    var value: CFTypeRef?
    let status = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
    switch status {
    case .success:
        guard let windows = value as? [AXUIElement] else {
            throw AXTestError.timeout
        }
        return windows
    case .apiDisabled:
        throw AXTestError.unavailable(
            "Accessibility API is disabled for this process (AXError.apiDisabled)"
        )
    case .cannotComplete:
        throw AXTestError.unavailable(
            "Accessibility server could not complete the request (AXError.cannotComplete)"
        )
    case .notImplemented:
        throw AXTestError.unavailable(
            "Accessibility server is unavailable in this session (AXError.notImplemented)"
        )
    default:
        throw AXTestError.queryFailed(status.rawValue)
    }
}

private func fetchAccessibilityTree(windowTitle: String) throws -> AXSnapshot {
    let windows = try axWindows()
    for window in windows {
        let title = axString(window, kAXTitleAttribute as String) ?? ""
        if title == windowTitle {
            return axSnapshot(of: window)
        }
    }
    if windows.isEmpty {
        throw AXTestError.noAccessibleWindows(windowTitle)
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
    var lastError: AXTestError?
    let started = Date()
    let deadline = started.addingTimeInterval(timeout)
    repeat {
        do {
            let tree = try fetchAccessibilityTree(windowTitle: windowTitle)
            lastTree = tree
            lastError = nil
            if predicate(tree) {
                return tree
            }
        } catch let error as AXTestError {
            lastError = error
            if case .unavailable = error {
                let axEnvironment = AXEnvironmentSnapshot.current()
                if !axEnvironment.isTrusted || !axEnvironment.isInteractiveSession
                    || Date().timeIntervalSince(started) >= 0.5
                {
                    break
                }
            }
        }
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
    } while Date() < deadline
    if let lastTree {
        return lastTree
    }
    let finalError = lastError ?? .missingWindow(windowTitle)
    if let skipReason = AXAvailabilityPolicy.skipMessage(
        for: finalError,
        axEnvironment: AXEnvironmentSnapshot.current()
    ) {
        throw XCTSkip(skipReason)
    }
    throw finalError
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

private struct AccessibilityFailingAPI: EditorAPIClient {
    func clean(_ request: EditorRequest, onPreview: @escaping @Sendable (String) -> Void) async throws -> String {
        throw AccessibilityProbeError.failed
    }
}

private enum AccessibilityProbeError: Error {
    case failed
}
