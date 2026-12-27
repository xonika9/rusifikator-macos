import Foundation
import Observation

@Observable
@MainActor
final class CopyConfirmation {
    private static let displayDuration: Duration = .seconds(1.5)
    static let failedCopyMessage = "Не удалось скопировать текст в буфер обмена. Попробуй ещё раз."

    private(set) var copiedID: UUID?
    private(set) var failureMessage: String?

    @ObservationIgnored
    private let clipboard: any ClipboardService

    @ObservationIgnored
    private let clock: any NetworkClock

    @ObservationIgnored
    private var confirmationTask: Task<Void, Never>?

    @ObservationIgnored
    private var confirmationToken: UUID?

    init(
        clipboard: any ClipboardService = SystemClipboardService(),
        clock: any NetworkClock = ContinuousNetworkClock()
    ) {
        self.clipboard = clipboard
        self.clock = clock
    }

    @discardableResult
    func copy(_ text: String, id: UUID = UUID()) -> Bool {
        guard clipboard.copy(text) else {
            copiedID = nil
            failureMessage = Self.failedCopyMessage
            scheduleReset()
            return false
        }
        failureMessage = nil
        copiedID = id
        scheduleReset()
        return true
    }

    private func scheduleReset() {
        confirmationTask?.cancel()
        let token = UUID()
        confirmationToken = token
        let deadline = clock.now.advanced(by: Self.displayDuration)
        confirmationTask = Task { [weak self, clock] in
            try? await clock.sleep(until: deadline)
            guard !Task.isCancelled else {
                return
            }
            guard let self, self.confirmationToken == token else {
                return
            }
            self.copiedID = nil
            self.failureMessage = nil
            self.confirmationToken = nil
            self.confirmationTask = nil
        }
    }

    func clear() {
        confirmationTask?.cancel()
        confirmationTask = nil
        confirmationToken = nil
        copiedID = nil
        failureMessage = nil
    }
}
