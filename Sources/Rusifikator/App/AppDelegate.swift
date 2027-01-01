import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    let history: HistoryStore
    let editor: EditorViewModel
    let settings: SettingsViewModel
    let updates: UpdateViewModel
    let coordinator: PopoverCoordinator

    private let credentials: AsyncCredentialStore
    private let networkSessions = NetworkSessionOwner()
    private let popover = NSPopover()
    private var appearanceObservation: NSKeyValueObservation?
    private var accessibilityOptionsObservation: NSObjectProtocol?
    private var statusItem: NSStatusItem?
    private var updater: (any UpdateStarting)?
    private var updaterStartup: Task<Void, Never>?
    private var updaterStartupID: UUID?
    private var isTerminating = false
    private let scheduleUpdater: (@escaping @MainActor () -> Void) -> Task<Void, Never>
    private let shouldReduceMotion: () -> Bool
    private let workspaceNotificationCenter: NotificationCenter
    private let replyToTermination: (NSApplication, Bool) -> Void
    private let makeUpdater: (@escaping (UpdateReport) -> Void) -> any UpdateStarting

    override convenience init() {
        self.init(
            credentials: AsyncCredentialStore(),
            history: HistoryStore(),
            settingsStore: SettingsStore(),
            loginItem: LoginItemController(),
            makeUpdater: { SparkleUpdaterService(report: $0) }
        )
    }

    init(
        credentials: AsyncCredentialStore,
        history: HistoryStore,
        settingsStore: SettingsStore,
        loginItem: LoginItemController,
        makeUpdater: @escaping (@escaping (UpdateReport) -> Void) -> any UpdateStarting,
        connectionChecker: (any ConnectionChecking)? = nil,
        scheduleUpdater: @escaping (@escaping @MainActor () -> Void) -> Task<Void, Never> = { operation in
            Task { @MainActor in operation() }
        },
        editorNow: @escaping @Sendable () -> Date = { Date() },
        shouldReduceMotion: @escaping () -> Bool = {
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        },
        workspaceNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        replyToTermination: @escaping (NSApplication, Bool) -> Void = { sender, allowed in
            sender.reply(toApplicationShouldTerminate: allowed)
        }
    ) {
        self.credentials = credentials
        self.makeUpdater = makeUpdater
        self.scheduleUpdater = scheduleUpdater
        self.shouldReduceMotion = shouldReduceMotion
        self.workspaceNotificationCenter = workspaceNotificationCenter
        self.replyToTermination = replyToTermination
        self.history = history
        let client = OpenAICompatibleClient(sessionOwner: networkSessions)
        editor = EditorViewModel(
            apiClient: OpenAIEditorAPIClient(client: client),
            credentials: credentials,
            history: history,
            now: editorNow
        )
        settings = SettingsViewModel(
            store: settingsStore,
            credentials: credentials,
            connectionChecker: connectionChecker ?? client,
            loginItem: loginItem
        )
        updates = UpdateViewModel()
        coordinator = PopoverCoordinator()
        super.init()
        coordinator.onSettingsPresentationBegan = { [weak self] in
            self?.settings.hideAPIKey()
        }
        coordinator.onSettingsPresentationEnded = { [weak self] in
            self?.settings.endSettingsPresentation()
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        configurePopover()
        configureStatusItem()

        SingleInstanceGate.shared.onActivationRequest = { [weak self] in
            self?.activateFromAnotherInstance()
        }
        scheduleUpdaterStartup()
    }

    isolated deinit {
        stopObservingAccessibilityOptions()
    }

    func applicationWillTerminate(_ notification: Notification) {
        cancelUpdaterStartup()
        stopObservingAccessibilityOptions()
        statusItem = nil
    }

    func applicationShouldTerminate(
        _ sender: NSApplication
    ) -> NSApplication.TerminateReply {
        guard !isTerminating else { return .terminateLater }
        cancelUpdaterStartup()
        popover.performClose(nil)
        credentials.beginShutdown()
        settings.beginShutdown()
        editor.beginShutdown()
        history.beginShutdown()
        networkSessions.close()
        Task {
            await credentials.flushStartedWrites()
            await settings.flushStartedSave()
            await history.flushPendingPersistence()
            await networkSessions.drain()
            replyToTermination(sender, true)
        }
        return .terminateLater
    }

    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        guard !isTerminating else { return false }
        showEditor()
        return true
    }

    func openSettings() {
        guard !isTerminating else { return }
        coordinator.page = .settings
        showPopover()
    }

    func quit() {
        NSApplication.shared.terminate(nil)
    }

    private func activateFromAnotherInstance() {
        guard !isTerminating else { return }
        NSApplication.shared.activate()
        showEditor()
    }

    private func showEditor() {
        if coordinator.page == .settings, coordinator.settingsPresentation != nil {
            settings.discardDraftChanges()
        }
        coordinator.page = .editor
        showPopover()
    }

    func popoverWillShow(_ notification: Notification) {
        syncPopoverMotionPreference()
        editor.popoverWillShow()
    }

    func popoverDidClose(_ notification: Notification) {
        if !isTerminating, coordinator.page == .settings {
            settings.discardDraftChanges()
        }
        coordinator.endSettingsPresentation()
        settings.hideAPIKey()
        editor.popoverDidHide()
    }

    private func configurePopover() {
        // Иначе поповер наследует оформление строки меню, а оно зависит от обоев,
        // а не от темы системы.
        appearanceObservation = NSApplication.shared.observe(
            \.effectiveAppearance,
            options: [.initial]
        ) { [weak self] application, _ in
            MainActor.assumeIsolated {
                self?.popover.appearance = application.effectiveAppearance
            }
        }
        popover.behavior = .transient
        syncPopoverMotionPreference()
        stopObservingAccessibilityOptions()
        accessibilityOptionsObservation = workspaceNotificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.syncPopoverMotionPreference()
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.syncPopoverMotionPreference()
                }
            }
        }
        popover.delegate = self
        popover.contentSize = NSSize(
            width: PopoverLayout.width,
            height: PopoverLayout.height
        )
    }

    private func syncPopoverMotionPreference() {
        popover.animates = !shouldReduceMotion()
    }

    private func stopObservingAccessibilityOptions() {
        guard let observation = accessibilityOptionsObservation else { return }
        workspaceNotificationCenter.removeObserver(observation)
        accessibilityOptionsObservation = nil
    }

    private func installPopoverContentIfNeeded() {
        guard popover.contentViewController == nil else { return }
        let controller = NSHostingController(
            rootView: PopoverRootView(
                coordinator: coordinator,
                editor: editor,
                history: history,
                settings: settings,
                updates: updates
            )
        )
        popover.contentViewController = controller
    }

    private func scheduleUpdaterStartup() {
        guard !isTerminating, updater == nil, updaterStartupID == nil else { return }
        updates.beginPreparing()
        let id = UUID()
        updaterStartupID = id
        updaterStartup = scheduleUpdater { [weak self] in
            guard let self, !self.isTerminating, self.updaterStartupID == id else { return }
            self.updaterStartupID = nil
            self.updaterStartup = nil
            let service = self.makeUpdater { [weak self] report in
                guard let self, !self.isTerminating else { return }
                self.updates.handle(report)
            }
            do {
                try service.start()
                self.updater = service
                self.updates.attach(service)
            } catch {
                self.updates.startupFailed()
            }
        }
    }

    private func cancelUpdaterStartup() {
        isTerminating = true
        updaterStartupID = nil
        updaterStartup?.cancel()
        updaterStartup = nil
    }

    private func configureStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = item.button else {
            return
        }

        let image = NSImage(
            systemSymbolName: "character.cursor.ibeam",
            accessibilityDescription: "Русификатор"
        )
        image?.isTemplate = true
        button.image = image
        button.imagePosition = .imageOnly
        button.toolTip = "Русификатор — чистый текст из расшифровки"
        button.target = self
        button.action = #selector(statusItemClicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        statusItem = item
    }

    enum StatusItemClickAction: Equatable {
        case togglePopover
        case showContextMenu
    }

    static func statusItemClickAction(for event: NSEvent?) -> StatusItemClickAction {
        guard let event else {
            return .togglePopover
        }

        switch event.type {
        case .rightMouseUp:
            return .showContextMenu
        case .leftMouseUp where event.modifierFlags.contains(.control):
            return .showContextMenu
        default:
            return .togglePopover
        }
    }

    @objc
    private func statusItemClicked(_ sender: Any?) {
        guard !isTerminating else { return }
        switch Self.statusItemClickAction(for: NSApplication.shared.currentEvent) {
        case .showContextMenu:
            showContextMenu()
        case .togglePopover:
            togglePopover()
        }
    }

    @objc
    private func contextSettings() {
        openSettings()
    }

    @objc
    private func contextQuit() {
        quit()
    }

    private func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            coordinator.page = .editor
            showPopover()
        }
    }

    private func showPopover() {
        guard !isTerminating, let button = statusItem?.button else {
            return
        }

        installPopoverContentIfNeeded()
        syncPopoverMotionPreference()

        if !popover.isShown {
            popover.show(
                relativeTo: button.bounds,
                of: button,
                preferredEdge: .minY
            )
        }
        popover.contentViewController?.view.window?.makeKey()
    }

    private func showContextMenu() {
        popover.performClose(nil)
        guard let statusItem, let button = statusItem.button else {
            return
        }

        let menu = makeContextMenu()
        statusItem.menu = menu
        button.performClick(nil)
        statusItem.menu = nil
    }

    func makeContextMenu() -> NSMenu {
        let menu = NSMenu()

        let header = NSMenuItem(
            title: AppMetadata.menuHeader,
            action: nil,
            keyEquivalent: ""
        )
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        let settingsItem = NSMenuItem(
            title: "Настройки…",
            action: #selector(contextSettings),
            keyEquivalent: ","
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Выход",
            action: #selector(contextQuit),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }
}
