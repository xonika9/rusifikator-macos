import AppKit
import Foundation
import Sparkle

@MainActor
final class SparkleUpdaterService: UpdateStarting {
    private let controller: SPUStandardUpdaterController
    private let bridge: SparkleDelegateBridge
    private let report: (UpdateReport) -> Void
    private var availabilityObservation: NSKeyValueObservation?
    private var started = false

    init(report: @escaping (UpdateReport) -> Void) {
        self.report = report
        bridge = SparkleDelegateBridge(report: report)
        controller = SPUStandardUpdaterController(
            startingUpdater: false,
            updaterDelegate: bridge,
            userDriverDelegate: bridge
        )
    }

    func start() throws {
        guard !started else { return }
        try controller.updater.start()
        started = true
        availabilityObservation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.report(.availabilityChanged(self.controller.updater.canCheckForUpdates))
            }
        }
    }

    var canCheckForUpdates: Bool {
        controller.updater.canCheckForUpdates
    }

    var isSessionInProgress: Bool {
        controller.updater.sessionInProgress
    }

    func checkForUpdates() {
        NSApplication.shared.activate()
        controller.updater.checkForUpdates()
    }
}

@MainActor
private final class SparkleDelegateBridge: NSObject, SPUUpdaterDelegate,
    SPUStandardUserDriverDelegate
{
    private let report: (UpdateReport) -> Void

    init(report: @escaping (UpdateReport) -> Void) {
        self.report = report
        super.init()
    }

    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem,
        andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        false
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        guard !handleShowingUpdate else { return }
        let version = update.displayVersionString
        Task { @MainActor in
            self.report(.foundUpdate(version: version))
        }
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        report(.foundUpdate(version: item.displayVersionString))
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        report(.noUpdateFound)
    }

    func updater(
        _ updater: SPUUpdater,
        didFinishUpdateCycleFor updateCheck: SPUUpdateCheck,
        error: (any Error)?
    ) {
        guard let error = error as NSError? else {
            report(.updateCycleFinished)
            return
        }
        report(UpdateErrorMapping.report(forError: error))
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        report(UpdateErrorMapping.report(forError: error as NSError))
    }
}
