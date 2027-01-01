import AppKit
import Synchronization
import XCTest
import SwiftUI
@testable import Rusifikator

@MainActor
final class AppLaunchTests: XCTestCase {
    nonisolated(unsafe) private var temporaryDefaults: [(defaults: UserDefaults, suiteName: String)] = []

    override func tearDown() {
        let entries = temporaryDefaults
        temporaryDefaults.removeAll()
        for (defaults, suiteName) in entries {
            defaults.removePersistentDomain(forName: suiteName)
        }
        super.tearDown()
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
        let updaterCreated = expectation(description: "Default scheduler creates updater after launch")
        let service = LaunchUpdater()
        let delegate = makeDelegate(makeUpdater: { _ in
            created += 1
            if created == 1 { updaterCreated.fulfill() }
            return service
        })
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        XCTAssertEqual(created, 0)
        await fulfillment(of: [updaterCreated], timeout: 1)
        XCTAssertEqual(created, 1)
        XCTAssertEqual(service.startCount, 1)
        XCTAssertTrue(delegate.updates.isAvailable)
        XCTAssertNil(try popover(of: delegate).contentViewController)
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
        let writing = await persistence.waitForWriteStart()
        XCTAssertTrue(writing, "Expected history persistence write to start before deadline")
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
        XCTAssertTrue(delegate.editor.isShuttingDown)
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
        await allowLateResultsToArrive()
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

    func testTerminationShutsDownHistoryBeforeReplying() async throws {
        let replied = expectation(description: "Termination reply received")
        let delegate = makeDelegate(
            replyToTermination: { _, allowed in
                XCTAssertTrue(allowed)
                replied.fulfill()
            }
        )
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))

        XCTAssertEqual(delegate.applicationShouldTerminate(NSApplication.shared), .terminateLater)
        XCTAssertTrue(delegate.history.isShuttingDown)
        await fulfillment(of: [replied], timeout: 2)
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
    }

    func testTerminationWaitsForStartedCredentialSaveBeforeReplying() async throws {
        let scheduler = LaunchScheduler()
        let credentials = BlockingSaveCredentials()
        let replied = expectation(description: "Termination waits for started credential write")
        let premature = expectation(description: "Termination must not reply while credential save is running")
        premature.isInverted = true
        var replies = 0
        var writeReleased = false

        let delegate = makeDelegate(
            credentials: credentials,
            makeUpdater: { _ in LaunchUpdater() },
            scheduler: scheduler,
            replyToTermination: { sender, allowed in
                XCTAssertTrue(sender === NSApplication.shared)
                XCTAssertTrue(allowed)
                replies += 1
                if !writeReleased { premature.fulfill() }
                replied.fulfill()
            }
        )
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        delegate.settings.draftAPIKey = "pending-secret"
        let saveTask = Task { await delegate.settings.save() }
        await credentials.waitForSaveStart()

        XCTAssertEqual(delegate.applicationShouldTerminate(NSApplication.shared), .terminateLater)
        XCTAssertFalse(delegate.settings.canChangeAppliedSettings)
        await fulfillment(of: [premature], timeout: 0.05)
        XCTAssertEqual(replies, 0)

        writeReleased = true
        credentials.finishSave()
        _ = await saveTask.value
        await fulfillment(of: [replied], timeout: 2)
        XCTAssertEqual(replies, 1)
        XCTAssertEqual(credentials.savedKey, "pending-secret")
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
    }

    func testPopoverIdleResetWiringClearsEditorAfterTwoMinutes() {
        let clock = Mutex(Date(timeIntervalSince1970: 1_000))
        let delegate = makeDelegate(editorNow: { clock.withLock { $0 } })
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        delegate.editor.source = "Старая расшифровка"

        delegate.popoverDidClose(Notification(name: NSPopover.didCloseNotification))
        clock.withLock { $0 = $0.addingTimeInterval(121) }
        delegate.popoverWillShow(Notification(name: NSPopover.willShowNotification))

        XCTAssertEqual(delegate.editor.source, "")
        XCTAssertEqual(delegate.editor.state, .empty)
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
    }

    func testPopoverCloseDiscardsUnsavedSettingsDraftsAndKeepsSavedSettings() async {
        let delegate = makeDelegate()
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        defer { delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification)) }
        delegate.openSettings()
        delegate.settings.settingsDidAppear()
        await delegate.settings.waitForInitialLoad()

        delegate.settings.draftProviderURL = "https://saved.example/v1"
        delegate.settings.draftModel = "saved/model"
        delegate.settings.draftPartialPreviewEnabled = true
        let saved = await delegate.settings.save()
        XCTAssertTrue(saved)

        delegate.settings.showsAPIKey = true
        delegate.settings.draftProviderURL = "https://draft.example/v1"
        delegate.settings.draftModel = "draft/model"
        delegate.settings.draftAPIKey = "draft-secret"
        delegate.settings.draftPartialPreviewEnabled = false

        delegate.popoverDidClose(Notification(name: NSPopover.didCloseNotification))

        XCTAssertFalse(delegate.settings.showsAPIKey)
        XCTAssertNil(delegate.coordinator.settingsPresentation)
        XCTAssertEqual(delegate.settings.draftProviderURL, "https://saved.example/v1")
        XCTAssertEqual(delegate.settings.draftModel, "saved/model")
        XCTAssertTrue(delegate.settings.draftPartialPreviewEnabled)
        XCTAssertEqual(delegate.settings.draftAPIKey, "")
        XCTAssertEqual(delegate.settings.saveState, .idle)

        delegate.openSettings()
        delegate.settings.settingsDidAppear()
        await delegate.settings.waitForInitialLoad()
        XCTAssertEqual(delegate.settings.draftProviderURL, "https://saved.example/v1")
        XCTAssertEqual(delegate.settings.draftModel, "saved/model")
        XCTAssertTrue(delegate.settings.draftPartialPreviewEnabled)
    }

    func testPopoverCloseDuringShutdownKeepsUnsavedSettingsDraft() {
        let delegate = makeDelegate()
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        defer { delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification)) }
        delegate.openSettings()
        delegate.settings.draftProviderURL = "https://draft.example/v1"
        delegate.settings.draftModel = "draft/model"
        delegate.settings.draftAPIKey = "draft-secret"
        let savedPreview = delegate.settings.draftPartialPreviewEnabled
        delegate.settings.draftPartialPreviewEnabled = !savedPreview
        delegate.settings.beginShutdown()

        delegate.popoverDidClose(Notification(name: NSPopover.didCloseNotification))

        XCTAssertEqual(delegate.settings.draftProviderURL, "https://draft.example/v1")
        XCTAssertEqual(delegate.settings.draftModel, "draft/model")
        XCTAssertEqual(delegate.settings.draftAPIKey, "draft-secret")
        XCTAssertEqual(delegate.settings.draftPartialPreviewEnabled, !savedPreview)
        XCTAssertNil(delegate.coordinator.settingsPresentation)
    }

    func testReopenAndSecondaryActivationDiscardSettingsDraftsAndCancelConnectionCheck() async throws {
        enum Entrance: String, CaseIterable {
            case reopen
            case secondaryActivation
        }

        for entrance in Entrance.allCases {
            let credentials = StoredLaunchCredentials()
            let checker = BlockingConnectionChecker()
            let delegate = makeDelegate(credentials: credentials, connectionChecker: checker)
            delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
            let popover = try popover(of: delegate)
            defer {
                popover.performClose(nil)
                delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            }

            delegate.openSettings()
            delegate.settings.settingsDidAppear()
            await delegate.settings.waitForInitialLoad()
            let controller = try XCTUnwrap(popover.contentViewController)
            XCTAssertEqual(delegate.coordinator.page, .settings, entrance.rawValue)
            XCTAssertNotNil(delegate.coordinator.settingsPresentation, entrance.rawValue)

            delegate.settings.draftProviderURL = "https://saved.example/v1"
            delegate.settings.draftModel = "saved/model"
            delegate.settings.draftAPIKey = "saved-secret"
            delegate.settings.draftPartialPreviewEnabled = true
            let saved = await delegate.settings.save()
            XCTAssertTrue(saved, entrance.rawValue)

            delegate.settings.draftProviderURL = "https://draft.example/v1"
            delegate.settings.draftModel = "draft/model"
            delegate.settings.draftAPIKey = "draft-secret"
            delegate.settings.draftPartialPreviewEnabled = false
            delegate.settings.showsAPIKey = true

            delegate.settings.checkConnection()
            XCTAssertEqual(delegate.settings.connectionState, .checking, entrance.rawValue)
            await checker.waitForStart()
            XCTAssertNotNil(delegate.coordinator.settingsPresentation, entrance.rawValue)

            switch entrance {
            case .reopen:
                XCTAssertTrue(delegate.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: false))
            case .secondaryActivation:
                SingleInstanceGate.shared.onActivationRequest?()
            }

            await checker.waitForCancel()
            await delegate.settings.waitForInitialLoad()

            XCTAssertTrue(popover.contentViewController === controller, entrance.rawValue)
            XCTAssertEqual(delegate.coordinator.page, .editor, entrance.rawValue)
            XCTAssertNil(delegate.coordinator.settingsPresentation, entrance.rawValue)
            XCTAssertFalse(delegate.settings.showsAPIKey, entrance.rawValue)
            XCTAssertEqual(delegate.settings.connectionState, .idle, entrance.rawValue)
            XCTAssertEqual(delegate.settings.saveState, .idle, entrance.rawValue)
            XCTAssertEqual(checker.cancelCount, 1, entrance.rawValue)
            XCTAssertEqual(delegate.settings.draftProviderURL, "https://saved.example/v1", entrance.rawValue)
            XCTAssertEqual(delegate.settings.draftModel, "saved/model", entrance.rawValue)
            XCTAssertTrue(delegate.settings.draftPartialPreviewEnabled, entrance.rawValue)
            XCTAssertEqual(delegate.settings.draftAPIKey, "saved-secret", entrance.rawValue)

            delegate.openSettings()
            delegate.settings.settingsDidAppear()
            await delegate.settings.waitForInitialLoad()
            XCTAssertEqual(delegate.settings.draftProviderURL, "https://saved.example/v1", entrance.rawValue)
            XCTAssertEqual(delegate.settings.draftModel, "saved/model", entrance.rawValue)
            XCTAssertTrue(delegate.settings.draftPartialPreviewEnabled, entrance.rawValue)
            XCTAssertEqual(delegate.settings.draftAPIKey, "saved-secret", entrance.rawValue)
            XCTAssertEqual(delegate.settings.connectionState, .idle, entrance.rawValue)
            XCTAssertFalse(delegate.settings.showsAPIKey, entrance.rawValue)
        }
    }

    func testReopenDuringInFlightSaveDiscardsLateDraftAfterSaveCompletes() async throws {
        let credentials = BlockingSaveCredentials()
        let delegate = makeDelegate(credentials: credentials)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let popover = try popover(of: delegate)
        defer {
            popover.performClose(nil)
            delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        }

        delegate.openSettings()
        delegate.settings.settingsDidAppear()
        await delegate.settings.waitForInitialLoad()
        delegate.settings.draftProviderURL = "https://saved.example/v1"
        delegate.settings.draftModel = "saved/model"
        delegate.settings.draftAPIKey = "saved-secret"
        delegate.settings.showsAPIKey = true

        let saveTask = Task { await delegate.settings.save() }
        await credentials.waitForSaveStart()
        XCTAssertTrue(delegate.settings.isSaving)

        delegate.settings.draftModel = "late/edit"
        delegate.settings.showsAPIKey = true
        XCTAssertTrue(delegate.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: false))
        XCTAssertEqual(delegate.coordinator.page, .editor)
        XCTAssertNil(delegate.coordinator.settingsPresentation)
        XCTAssertFalse(delegate.settings.showsAPIKey)
        XCTAssertTrue(delegate.settings.isSaving)

        credentials.finishSave()
        let saved = await saveTask.value
        await delegate.settings.waitForInitialLoad()

        XCTAssertFalse(saved)
        XCTAssertFalse(delegate.settings.isSaving)
        XCTAssertEqual(delegate.settings.draftProviderURL, "https://saved.example/v1")
        XCTAssertEqual(delegate.settings.draftModel, "saved/model")
        XCTAssertEqual(delegate.settings.draftAPIKey, "saved-secret")
        XCTAssertEqual(delegate.settings.saveState, .idle)
    }

    func testUpdaterReportsForwardToViewModelAndStopAfterTermination() {
        let scheduler = LaunchScheduler()
        var deliverReport: ((UpdateReport) -> Void)?
        let delegate = makeDelegate(
            makeUpdater: { report in
                deliverReport = report
                return LaunchUpdater()
            },
            scheduler: scheduler
        )
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        scheduler.run()

        deliverReport?(.foundUpdate(version: "26.12.23.1", windowShown: false))
        XCTAssertEqual(delegate.updates.state, .available(version: "26.12.23.1", windowShown: false))

        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        deliverReport?(.noUpdateFound)
        XCTAssertEqual(delegate.updates.state, .available(version: "26.12.23.1", windowShown: false))
    }

    func testStatusItemContextMenuHasSettingsAndQuitWired() {
        let delegate = makeDelegate()
        let menu = delegate.makeContextMenu()

        let settingsItem = menu.items.first { $0.title == "Настройки…" }
        XCTAssertNotNil(settingsItem)
        XCTAssertTrue(settingsItem?.isEnabled == true)
        XCTAssertTrue(settingsItem?.target === delegate)
        XCTAssertEqual(settingsItem?.action, NSSelectorFromString("contextSettings"))

        let quitItem = menu.items.first { $0.title == "Выход" }
        XCTAssertNotNil(quitItem)
        XCTAssertTrue(quitItem?.isEnabled == true)
        XCTAssertTrue(quitItem?.target === delegate)
        XCTAssertEqual(quitItem?.action, NSSelectorFromString("contextQuit"))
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

    func testPopoverFollowsSystemAppearanceWithoutChangingGeometry() throws {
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

        XCTAssertEqual(popover.appearance?.name, .darkAqua)
        XCTAssertEqual(popover.contentSize, NSSize(width: 420, height: 500))

        delegate.openSettings()
        let controller = try XCTUnwrap(popover.contentViewController)
        let root = controller.view
        XCTAssertNil(root.appearance)
        XCTAssertEqual(root.effectiveAppearance.name, .darkAqua)

        app.appearance = NSAppearance(named: .aqua)
        XCTAssertEqual(popover.appearance?.name, .aqua)
    }

    func testPopoverRespectsReduceMotionPreferenceAndUpdatesOnDisplayOptionsChange() throws {
        var reduceMotion = true
        let center = NotificationCenter()
        let delegate = makeDelegate(
            shouldReduceMotion: { reduceMotion },
            workspaceNotificationCenter: center
        )
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let popover = try popover(of: delegate)
        defer {
            popover.performClose(nil)
            delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        }

        XCTAssertFalse(popover.animates)

        reduceMotion = false
        center.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        XCTAssertTrue(popover.animates)

        reduceMotion = true
        center.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        XCTAssertFalse(popover.animates)

        // Refresh before showing picks up changes even without an intervening notification.
        reduceMotion = false
        delegate.popoverWillShow(Notification(name: NSPopover.willShowNotification, object: popover))
        XCTAssertTrue(popover.animates)

        reduceMotion = true
        delegate.openSettings()
        XCTAssertFalse(popover.animates)

        // Termination removes the workspace notification observer.
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        reduceMotion = false
        center.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        XCTAssertFalse(popover.animates)
    }

    func testPopoverReduceMotionObserverIsCleanedUpOnDeinit() {
        var queryCount = 0
        let center = NotificationCenter()
        do {
            let delegate = makeDelegate(
                shouldReduceMotion: {
                    queryCount += 1
                    return false
                },
                workspaceNotificationCenter: center
            )
            delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
            XCTAssertEqual(queryCount, 1)
            center.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
            XCTAssertEqual(queryCount, 2)
        }

        center.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        XCTAssertEqual(queryCount, 2)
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

    private func popover(of delegate: AppDelegate) throws -> NSPopover {
        try XCTUnwrap(Mirror(reflecting: delegate).children.first { $0.label == "popover" }?.value as? NSPopover)
    }

    private func makeDelegate(
        credentials suppliedCredentials: any CredentialStore & Sendable = LaunchCredentials(),
        makeUpdater: @escaping (@escaping (UpdateReport) -> Void) -> any UpdateStarting = { _ in LaunchUpdater() },
        connectionChecker: (any ConnectionChecking)? = nil,
        scheduler: LaunchScheduler? = nil,
        editorNow: @escaping @Sendable () -> Date = { Date() },
        shouldReduceMotion: @escaping () -> Bool = { false },
        workspaceNotificationCenter: NotificationCenter = NotificationCenter(),
        history suppliedHistory: HistoryStore? = nil,
        replyToTermination: @escaping (NSApplication, Bool) -> Void = { _, _ in
            XCTFail("Unexpected termination reply")
        }
    ) -> AppDelegate {
        _ = NSApplication.shared
        let credentials = AsyncCredentialStore(makeStore: { suppliedCredentials })
        let defaultsSuiteName = "rusifikator-launch-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsSuiteName)!
        temporaryDefaults.append((defaults, defaultsSuiteName))
        let history = suppliedHistory ?? HistoryStore(persistence: EmptyHistoryPersistence())
        let settingsStore = SettingsStore(defaults: defaults)
        let loginItem = LoginItemController(service: UnavailableLoginItemService())
        if let scheduler {
            return AppDelegate(
                credentials: credentials,
                history: history,
                settingsStore: settingsStore,
                loginItem: loginItem,
                makeUpdater: makeUpdater,
                connectionChecker: connectionChecker,
                scheduleUpdater: scheduler.schedule,
                editorNow: editorNow,
                shouldReduceMotion: shouldReduceMotion,
                workspaceNotificationCenter: workspaceNotificationCenter,
                replyToTermination: replyToTermination
            )
        }
        return AppDelegate(
            credentials: credentials,
            history: history,
            settingsStore: settingsStore,
            loginItem: loginItem,
            makeUpdater: makeUpdater,
            connectionChecker: connectionChecker,
            editorNow: editorNow,
            shouldReduceMotion: shouldReduceMotion,
            workspaceNotificationCenter: workspaceNotificationCenter,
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

private final class StoredLaunchCredentials: CredentialStore, @unchecked Sendable {
    private let stored = Mutex<[String: String]>([:])
    func apiKey(for providerURL: URL) throws -> String? {
        guard let origin = try? ProviderOrigin(url: providerURL) else { return nil }
        return stored.withLock { $0[origin.canonicalString] }
    }
    func saveAPIKey(_ apiKey: String, for providerURL: URL) throws {
        guard let origin = try? ProviderOrigin(url: providerURL) else { return }
        stored.withLock { $0[origin.canonicalString] = apiKey }
    }
    func deleteAPIKey() throws {
        stored.withLock { $0.removeAll() }
    }
}

private final class BlockingConnectionChecker: ConnectionChecking, @unchecked Sendable {
    private struct State {
        var startCount = 0
        var cancelledIDs: Set<UUID> = []
        var startWaiters: [CheckedContinuation<Void, Never>] = []
        var cancelWaiters: [CheckedContinuation<Void, Never>] = []
        var checkContinuations: [UUID: CheckedContinuation<Void, any Error>] = [:]
    }

    private let state = Mutex(State())

    var cancelCount: Int { state.withLock { $0.cancelledIDs.count } }

    func checkConnection(baseURL: URL, model: String, apiKey: String) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                enum Action {
                    case suspend([CheckedContinuation<Void, Never>])
                    case cancel([CheckedContinuation<Void, Never>], CheckedContinuation<Void, any Error>)
                }
                let action = state.withLock { state -> Action in
                    state.startCount += 1
                    let startWaiters = state.startWaiters
                    state.startWaiters.removeAll()
                    if Task.isCancelled || state.cancelledIDs.contains(id) {
                        state.cancelledIDs.insert(id)
                        let cancelWaiters = state.cancelWaiters
                        state.cancelWaiters.removeAll()
                        return .cancel(startWaiters + cancelWaiters, continuation)
                    }
                    state.checkContinuations[id] = continuation
                    return .suspend(startWaiters)
                }
                switch action {
                case let .suspend(waiters):
                    waiters.forEach { $0.resume() }
                case let .cancel(waiters, cont):
                    waiters.forEach { $0.resume() }
                    cont.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            let (cont, waiters) = state.withLock { state -> (CheckedContinuation<Void, any Error>?, [CheckedContinuation<Void, Never>]) in
                state.cancelledIDs.insert(id)
                let cancelWaiters = state.cancelWaiters
                state.cancelWaiters.removeAll()
                return (state.checkContinuations.removeValue(forKey: id), cancelWaiters)
            }
            cont?.resume(throwing: CancellationError())
            waiters.forEach { $0.resume() }
        }
    }

    func waitForStart() async {
        await withCheckedContinuation { continuation in
            let shouldResume = state.withLock { state -> Bool in
                if state.startCount > 0 { return true }
                state.startWaiters.append(continuation)
                return false
            }
            if shouldResume { continuation.resume() }
        }
    }

    func waitForCancel() async {
        await withCheckedContinuation { continuation in
            let shouldResume = state.withLock { state -> Bool in
                if !state.cancelledIDs.isEmpty { return true }
                state.cancelWaiters.append(continuation)
                return false
            }
            if shouldResume { continuation.resume() }
        }
    }
}

private final class BlockingSaveCredentials: CredentialStore, @unchecked Sendable {
    private let started = DispatchSemaphore(value: 0)
    private let release = DispatchSemaphore(value: 0)
    private let stored = Mutex<String?>(nil)

    var savedKey: String? { stored.withLock { $0 } }

    func apiKey(for providerURL: URL) throws -> String? { savedKey }

    func saveAPIKey(_ apiKey: String, for providerURL: URL) throws {
        started.signal()
        _ = release.wait(timeout: .now() + 5)
        stored.withLock { $0 = apiKey }
    }

    func deleteAPIKey() throws {}

    func waitForSaveStart() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { [started] in
                _ = started.wait(timeout: .now() + 5)
                continuation.resume()
            }
        }
    }

    func finishSave() {
        release.signal()
    }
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
    private var writeStartWaiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
    var isWriting: Bool { continuation != nil }
    func load(maximumEntryCount: Int) async -> HistoryLoadResult { .loaded([]) }
    func persist(_ entries: [HistoryEntry], generation: Int) async throws {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            let waiters = writeStartWaiters.values
            writeStartWaiters.removeAll()
            for waiter in waiters {
                waiter.resume(returning: true)
            }
        }
    }
    func waitForWriteStart(timeout: Duration = .seconds(2)) async -> Bool {
        if continuation != nil { return true }
        let id = UUID()
        let timeoutTask = Task {
            try await Task.sleep(for: timeout)
            self.finishWriteStartWaiter(id, result: false)
        }
        defer { timeoutTask.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { waiter in
                if Task.isCancelled {
                    waiter.resume(returning: false)
                } else if continuation != nil {
                    waiter.resume(returning: true)
                } else {
                    writeStartWaiters[id] = waiter
                }
            }
        } onCancel: {
            Task { await self.finishWriteStartWaiter(id, result: false) }
        }
    }
    private func finishWriteStartWaiter(_ id: UUID, result: Bool) {
        writeStartWaiters.removeValue(forKey: id)?.resume(returning: result)
    }
    func complete() {
        continuation?.resume()
        continuation = nil
    }
}
