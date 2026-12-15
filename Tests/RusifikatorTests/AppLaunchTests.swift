import AppKit
import Synchronization
import XCTest
import SwiftUI
@testable import Rusifikator

@MainActor
final class AppLaunchTests: XCTestCase {
    func testLaunchKeepsModelsAvailableWithoutCreatingPopoverContent() throws {
        let delegate = makeDelegate()
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        defer { delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification)) }

        XCTAssertNil(try popover(of: delegate).contentViewController)
        XCTAssertEqual(delegate.editor.state, .empty)
        XCTAssertEqual(delegate.settings.currentAPIKey, "")
        XCTAssertNotNil(SingleInstanceGate.shared.onActivationRequest)
    }

    func testLaunchAndEditorOpenReadCredentialZeroTimes() async throws {
        let credentials = LaunchCredentials()
        let delegate = makeDelegate(credentials: credentials)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let popover = try popover(of: delegate)
        defer {
            popover.performClose(nil)
            delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        }

        XCTAssertEqual(credentials.readCount, 0)
        delegate.perform(NSSelectorFromString("statusItemClicked:"), with: nil)
        guard case .editor = delegate.coordinator.page else { return XCTFail("Activation must open editor") }
        XCTAssertNotNil(popover.contentViewController)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(credentials.readCount, 0)
    }

    func testFirstSettingsOpeningCreatesAndRetainsOneNativeRootAcrossAllEntrances() throws {
        let app = NSApplication.shared
        let delegate = makeDelegate()
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let popover = try popover(of: delegate)
        defer {
            popover.performClose(nil)
            delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        }
        XCTAssertNil(popover.contentViewController)
        delegate.openSettings()
        let controller = try XCTUnwrap(popover.contentViewController)
        guard case .settings = delegate.coordinator.page else { return XCTFail("Settings must be the first page") }
        XCTAssertEqual(popover.contentSize, NSSize(width: 420, height: 500))
        XCTAssertTrue(controller is NSHostingController<PopoverRootView>)
        delegate.editor.source = "Синтетический текст"
        popover.performClose(nil)
        XCTAssertTrue(delegate.applicationShouldHandleReopen(app, hasVisibleWindows: false))
        XCTAssertTrue(popover.contentViewController === controller)
        guard case .editor = delegate.coordinator.page else { return XCTFail("Reopen must show the editor") }
        SingleInstanceGate.shared.onActivationRequest?()
        XCTAssertTrue(popover.contentViewController === controller)
        XCTAssertEqual(delegate.editor.source, "Синтетический текст")
        delegate.perform(NSSelectorFromString("statusItemClicked:"), with: nil)
        XCTAssertTrue(popover.contentViewController === controller)
    }

    func testClickReopenAndSecondaryActivationCanEachCreateTheFirstRoot() throws {
        for entrance in [0, 1, 2] {
            let delegate = makeDelegate()
            delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
            let popover = try popover(of: delegate)
            XCTAssertNil(popover.contentViewController)
            if entrance == 0 { delegate.perform(NSSelectorFromString("statusItemClicked:"), with: nil) }
            else if entrance == 1 { SingleInstanceGate.shared.onActivationRequest?() }
            else { _ = delegate.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: false) }
            XCTAssertNotNil(popover.contentViewController)
            guard case .editor = delegate.coordinator.page else { return XCTFail("Activation must open editor") }
            popover.performClose(nil)
            delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        }
    }

    func testStatusItemClickRoutingTreatsControlLeftClickAsContextMenu() throws {
        let cases: [(String, NSEvent?, AppDelegate.StatusItemClickAction)] = [
            ("plain left click", try mouseUpEvent(.leftMouseUp, modifiers: []), .togglePopover),
            ("right click", try mouseUpEvent(.rightMouseUp, modifiers: []), .showContextMenu),
            ("Control+left click", try mouseUpEvent(.leftMouseUp, modifiers: [.control]), .showContextMenu),
            ("Option+left click", try mouseUpEvent(.leftMouseUp, modifiers: [.option]), .togglePopover),
            ("missing event", nil, .togglePopover),
        ]
        for (name, event, expected) in cases {
            XCTAssertEqual(AppDelegate.statusItemClickAction(for: event), expected, name)
        }
    }

    func testUpdaterStartsInFirstScheduledStageWithoutOpeningWindow() throws {
        let scheduler = LaunchScheduler()
        let service = LaunchUpdater()
        var created = 0
        let delegate = makeDelegate(makeUpdater: { _ in created += 1; return service }, scheduler: scheduler)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        defer { delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification)) }
        XCTAssertEqual(created, 0)
        XCTAssertEqual(service.startCount, 0)
        XCTAssertEqual(delegate.updates.state, .preparing)
        XCTAssertFalse(delegate.updates.canCheck)
        delegate.updates.checkForUpdates()
        XCTAssertEqual(delegate.updates.state, .preparing)
        XCTAssertNil(try popover(of: delegate).contentViewController)
        scheduler.run()
        XCTAssertEqual(created, 1)
        XCTAssertEqual(service.startCount, 1)
        XCTAssertEqual(delegate.updates.state, .idle)
        XCTAssertTrue(delegate.updates.isAvailable)
        XCTAssertNil(try popover(of: delegate).contentViewController)
        delegate.openSettings()
        delegate.openSettings()
        SingleInstanceGate.shared.onActivationRequest?()
        scheduler.run()
        XCTAssertEqual(service.startCount, 1)
        XCTAssertEqual(created, 1)
        XCTAssertEqual(service.checkCount, 0)
        try popover(of: delegate).performClose(nil)
    }

    func testDefaultSchedulerStartsAfterLaunchWithoutWindow() async throws {
        var created = 0
        let service = LaunchUpdater()
        let delegate = makeDelegate(makeUpdater: { _ in created += 1; return service })
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        XCTAssertEqual(created, 0)
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while created == 0 && ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertEqual(created, 1)
        XCTAssertEqual(service.startCount, 1)
        XCTAssertTrue(delegate.updates.isAvailable)
        XCTAssertNil(try popover(of: delegate).contentViewController)
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
    }

    func testTerminationCancelsPendingUpdaterEvenIfSchedulerDeliversLate() async {
        let scheduler = LaunchScheduler()
        var created = 0
        let replied = expectation(description: "Termination reply received by isolated sink")
        var replies = 0
        var writeCompleted = false
        let premature = expectation(description: "Reply must wait for pending history write")
        premature.isInverted = true
        let persistence = TerminationHistory()
        let history = HistoryStore(persistence: persistence)
        await history.waitForInitialLoad()
        history.record(source: "synthetic", result: "synthetic")
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !(await persistence.isWriting) && ContinuousClock.now < deadline { await Task.yield() }
        let writing = await persistence.isWriting
        XCTAssertTrue(writing)
        let delegate = makeDelegate(makeUpdater: { _ in created += 1; return LaunchUpdater() },
                                    scheduler: scheduler, history: history,
                                    replyToTermination: { sender, allowed in
            XCTAssertTrue(sender === NSApplication.shared)
            XCTAssertTrue(allowed)
            replies += 1
            if !writeCompleted { premature.fulfill() }
            replied.fulfill()
        })
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApplication.shared), .terminateLater)
        scheduler.run()
        XCTAssertEqual(created, 0)
        XCTAssertFalse(delegate.updates.isAvailable)
        XCTAssertTrue(delegate.editor.isShuttingDown)
        await fulfillment(of: [premature], timeout: 0.05)
        XCTAssertEqual(replies, 0, "Reply must await the pending history write")
        writeCompleted = true
        await persistence.complete()
        await fulfillment(of: [replied], timeout: 2)
        XCTAssertEqual(replies, 1)
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
    }

    func testDuplicateTerminationBlocksUIEntriesAndRepliesOnceAfterPersistenceCompletes() async throws {
        let scheduler = LaunchScheduler()
        var created = 0
        let replied = expectation(description: "Termination reply received by isolated sink")
        let premature = expectation(description: "Reply must wait for pending history write")
        premature.isInverted = true
        var replies = 0
        var writeCompleted = false
        let persistence = TerminationHistory()
        let history = HistoryStore(persistence: persistence)
        await history.waitForInitialLoad()
        history.record(source: "synthetic", result: "synthetic")
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !(await persistence.isWriting) && ContinuousClock.now < deadline { await Task.yield() }
        let writing = await persistence.isWriting
        XCTAssertTrue(writing)
        let delegate = makeDelegate(makeUpdater: { _ in created += 1; return LaunchUpdater() },
                                    scheduler: scheduler, history: history,
                                    replyToTermination: { sender, allowed in
            XCTAssertTrue(sender === NSApplication.shared)
            XCTAssertTrue(allowed)
            replies += 1
            if !writeCompleted { premature.fulfill() }
            replied.fulfill()
        })
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let app = NSApplication.shared
        let popover = try popover(of: delegate)
        XCTAssertNil(popover.contentViewController)
        XCTAssertEqual(delegate.applicationShouldTerminate(app), .terminateLater)
        XCTAssertEqual(delegate.applicationShouldTerminate(app), .terminateLater)
        delegate.coordinator.page = .history

        delegate.openSettings()
        XCTAssertFalse(delegate.applicationShouldHandleReopen(app, hasVisibleWindows: false))
        SingleInstanceGate.shared.onActivationRequest?()
        delegate.perform(NSSelectorFromString("statusItemClicked:"), with: nil)
        scheduler.run()

        XCTAssertNil(popover.contentViewController)
        XCTAssertFalse(popover.isShown)
        XCTAssertEqual(created, 0)
        guard case .history = delegate.coordinator.page else {
            return XCTFail("Blocked shutdown must not change the page")
        }
        await fulfillment(of: [premature], timeout: 0.05)
        XCTAssertEqual(replies, 0, "Duplicate termination must not reply early")
        writeCompleted = true
        await persistence.complete()
        await fulfillment(of: [replied], timeout: 2)
        XCTAssertEqual(replies, 1)

        XCTAssertEqual(delegate.applicationShouldTerminate(app), .terminateLater)
        delegate.openSettings()
        XCTAssertFalse(delegate.applicationShouldHandleReopen(app, hasVisibleWindows: false))
        SingleInstanceGate.shared.onActivationRequest?()
        delegate.perform(NSSelectorFromString("statusItemClicked:"), with: nil)
        scheduler.run()
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(replies, 1, "Duplicate termination must not send a second reply")
        XCTAssertEqual(created, 0)
        XCTAssertNil(popover.contentViewController)
        XCTAssertFalse(popover.isShown)
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
    }

    func testStartupFailureNeverAttachesCheckerOrExposesErrorDetail() {
        let scheduler = LaunchScheduler()
        let service = LaunchUpdater()
        service.startFails = true
        let delegate = makeDelegate(makeUpdater: { _ in service }, scheduler: scheduler)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        scheduler.run()
        XCTAssertEqual(service.startCount, 1)
        XCTAssertFalse(delegate.updates.isAvailable)
        XCTAssertFalse(delegate.updates.canCheck)
        XCTAssertEqual(delegate.updates.state, .failed("Не удалось подготовить обновления. Перезапусти приложение."))
        delegate.updates.checkForUpdates()
        XCTAssertEqual(delegate.updates.state, .failed("Не удалось подготовить обновления. Перезапусти приложение."))
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
    }

    func testPopoverCloseAndNavigationHideAPIKeyAndReopenCreatesNewPresentation() throws {
        let app = NSApplication.shared
        let delegate = makeDelegate()
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let popover = try popover(of: delegate)
        defer {
            popover.performClose(nil)
            delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        }
        delegate.openSettings()
        guard case .settings = delegate.coordinator.page else {
            return XCTFail("Settings must be opened")
        }
        let first = try XCTUnwrap(delegate.coordinator.settingsPresentation)
        delegate.settings.showsAPIKey = true

        delegate.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: popover))
        XCTAssertFalse(delegate.settings.showsAPIKey)
        XCTAssertNil(delegate.coordinator.settingsPresentation)

        delegate.openSettings()
        let reopened = try XCTUnwrap(delegate.coordinator.settingsPresentation)
        XCTAssertNotEqual(first, reopened)
        XCTAssertFalse(delegate.settings.showsAPIKey)
        XCTAssertFalse(
            delegate.coordinator.closeSettings(first),
            "A stale save completion must not close reopened settings"
        )
        guard case .settings = delegate.coordinator.page else {
            return XCTFail("Reopened settings must stay open")
        }
        XCTAssertEqual(delegate.coordinator.settingsPresentation, reopened)

        delegate.settings.showsAPIKey = true
        delegate.coordinator.page = .history
        XCTAssertFalse(delegate.settings.showsAPIKey)
        XCTAssertNil(delegate.coordinator.settingsPresentation)
        XCTAssertFalse(
            delegate.coordinator.closeSettings(reopened),
            "A stale save completion must not close history"
        )
        guard case .history = delegate.coordinator.page else {
            return XCTFail("History must stay open")
        }
        _ = app
    }

    func testPopoverStaysLightAquaInDarkModeWithoutChangingGeometryOrSystemAppearance() throws {
        let app = NSApplication.shared
        let previousAppearance = app.appearance
        app.appearance = NSAppearance(named: .darkAqua)
        let delegate = makeDelegate()
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let popover = try popover(of: delegate)
        defer {
            popover.performClose(nil)
            delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            app.appearance = previousAppearance
        }

        XCTAssertEqual(popover.appearance?.name, .aqua)
        XCTAssertEqual(popover.contentSize, NSSize(width: 420, height: 500))

        delegate.openSettings()
        let controller = try XCTUnwrap(popover.contentViewController)
        let root = controller.view
        XCTAssertEqual(root.effectiveAppearance.name, .aqua)
        XCTAssertEqual(app.effectiveAppearance.name, .darkAqua, "Fix must stay scoped to the popover")

        let label = try XCTUnwrap(resolve(NSColor.labelColor, in: root.effectiveAppearance))
        let raised = try XCTUnwrap(resolve(NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1), in: root.effectiveAppearance))
        let surface = try XCTUnwrap(resolve(NSColor(srgbRed: 0.957, green: 0.961, blue: 0.953, alpha: 1), in: root.effectiveAppearance))
        XCTAssertGreaterThanOrEqual(contrast(label, over: raised), 4.5)
        XCTAssertGreaterThanOrEqual(contrast(label, over: surface), 4.5)
    }

    private func resolve(_ color: NSColor, in appearance: NSAppearance) -> NSColor? {
        var resolved: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB)
        }
        return resolved
    }

    private func contrast(_ foreground: NSColor, over background: NSColor) -> Double {
        let alpha = foreground.alphaComponent
        let red = foreground.redComponent * alpha + background.redComponent * (1 - alpha)
        let green = foreground.greenComponent * alpha + background.greenComponent * (1 - alpha)
        let blue = foreground.blueComponent * alpha + background.blueComponent * (1 - alpha)
        func linear(_ component: Double) -> Double {
            component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
        }
        let foregroundLuminance = 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        let backgroundLuminance = 0.2126 * linear(background.redComponent)
            + 0.7152 * linear(background.greenComponent)
            + 0.0722 * linear(background.blueComponent)
        return (max(foregroundLuminance, backgroundLuminance) + 0.05)
            / (min(foregroundLuminance, backgroundLuminance) + 0.05)
    }

    private func mouseUpEvent(
        _ type: NSEvent.EventType,
        modifiers: NSEvent.ModifierFlags
    ) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(
            with: type,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        ))
    }

    // Inspect the actual native object without shipping a testing-only accessor.
    private func popover(of delegate: AppDelegate) throws -> NSPopover {
        try XCTUnwrap(Mirror(reflecting: delegate).children.first { $0.label == "popover" }?.value as? NSPopover)
    }

    private func makeDelegate(
        credentials suppliedCredentials: LaunchCredentials = LaunchCredentials(),
        makeUpdater: @escaping (@escaping (UpdateReport) -> Void) -> any UpdateStarting = { _ in LaunchUpdater() },
        scheduler: LaunchScheduler? = nil,
        history suppliedHistory: HistoryStore? = nil,
        replyToTermination: @escaping (NSApplication, Bool) -> Void = { _, _ in
            XCTFail("Unexpected termination reply")
        }
    ) -> AppDelegate {
        _ = NSApplication.shared
        let credentials = AsyncCredentialStore(makeStore: { suppliedCredentials })
        let defaults = UserDefaults(suiteName: "rusifikator-launch-\(UUID().uuidString)")!
        let history = suppliedHistory ?? HistoryStore(persistence: LaunchHistory())
        let settingsStore = SettingsStore(defaults: defaults)
        let loginItem = LoginItemController(service: LaunchLoginItem())
        if let scheduler {
            return AppDelegate(
                credentials: credentials,
                history: history,
                settingsStore: settingsStore,
                loginItem: loginItem,
                makeUpdater: makeUpdater,
                scheduleUpdater: scheduler.schedule,
                replyToTermination: replyToTermination
            )
        }
        return AppDelegate(
            credentials: credentials,
            history: history,
            settingsStore: settingsStore,
            loginItem: loginItem,
            makeUpdater: makeUpdater,
            replyToTermination: replyToTermination
        )
    }
}

private final class LaunchCredentials: CredentialStore, @unchecked Sendable {
    private let reads = Mutex(0)
    var readCount: Int { reads.withLock { $0 } }
    func apiKey(for providerURL: URL) throws -> String? {
        reads.withLock { $0 += 1 }
        return nil
    }
    func saveAPIKey(_ apiKey: String, for providerURL: URL) throws {}
    func deleteAPIKey() throws {}
}
private struct LaunchHistory: HistoryPersisting {
    func load(maximumEntryCount: Int) async -> HistoryLoadResult { .loaded([]) }
    func persist(_ entries: [HistoryEntry], generation: Int) async throws {}
}
@MainActor private final class LaunchUpdater: UpdateStarting {
    var canCheckForUpdates = true
    var startCount = 0
    var checkCount = 0
    var startFails = false
    func start() throws {
        startCount += 1
        if startFails { throw NSError(domain: "SyntheticPrivateDetail", code: 42) }
    }
    func checkForUpdates() { checkCount += 1 }
}
@MainActor private final class LaunchLoginItem: LoginItemServicing {
    var status: LoginItemController.Status { .unavailable }
    func register() throws {}
    func unregister() throws {}
    func openSystemSettings() {}
}

@MainActor private final class LaunchScheduler {
    var operations: [@MainActor () -> Void] = []
    func schedule(_ operation: @escaping @MainActor () -> Void) -> Task<Void, Never> {
        operations.append(operation)
        return Task {}
    }
    func run() {
        let pending = operations
        operations = []
        pending.forEach { $0() }
    }
}

private actor TerminationHistory: HistoryPersisting {
    private var continuation: CheckedContinuation<Void, Never>?
    var isWriting: Bool { continuation != nil }
    func load(maximumEntryCount: Int) async -> HistoryLoadResult { .loaded([]) }
    func persist(_ entries: [HistoryEntry], generation: Int) async throws {
        await withCheckedContinuation { continuation = $0 }
    }
    func complete() {
        continuation?.resume()
        continuation = nil
    }
}
