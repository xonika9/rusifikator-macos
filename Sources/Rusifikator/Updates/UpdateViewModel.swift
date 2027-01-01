import Foundation
import Observation

@Observable
@MainActor
final class UpdateViewModel {
    private(set) var state: UpdateState = .idle

    let installedVersion: String
    let canonicalVersion: String

    private(set) var isAvailable = false
    private var mechanismCanCheck = false

    @ObservationIgnored
    private weak var checker: (any UpdateChecking)?

    init(
        installedVersion: String = AppMetadata.displayVersion,
        canonicalVersion: String = AppMetadata.canonicalVersion
    ) {
        self.installedVersion = installedVersion
        self.canonicalVersion = canonicalVersion
    }

    func attach(_ checker: any UpdateChecking) {
        self.checker = checker
        isAvailable = true
        mechanismCanCheck = checker.canCheckForUpdates
        state = .idle
    }

    func beginPreparing() { state = .preparing }

    func startupFailed() {
        checker = nil
        isAvailable = false
        mechanismCanCheck = false
        state = .failed("Не удалось подготовить обновления. Перезапусти приложение.")
    }

    var canCheck: Bool {
        guard checker != nil, isAvailable else {
            return false
        }
        return state != .checking && state != .preparing && mechanismCanCheck
    }

    var installedVersionDescription: String {
        installedVersion == canonicalVersion
            ? "Установлена версия \(installedVersion)"
            : "Установлена версия \(installedVersion) (\(canonicalVersion))"
    }

    var statusDetail: String {
        if state == .preparing {
            return "Проверка станет доступна после подготовки."
        }
        if case let .failed(message) = state {
            return message
        }
        if !isAvailable {
            return "Обновления недоступны в этой сборке."
        }
        if case let .available(_, windowShown) = state {
            return windowShown
                ? "Подтверди установку в окне обновления."
                : "Нажми «Проверить обновления», чтобы открыть окно."
        }
        return installedVersionDescription
    }

    func checkForUpdates() {
        guard let checker, canCheck else {
            if checker == nil && state == .idle {
                state = .failed("Обновления недоступны в этой сборке.")
            }
            return
        }

        if !checker.isSessionInProgress {
            state = .checking
        }
        checker.checkForUpdates()
    }

    func handle(_ report: UpdateReport) {
        switch report {
        case let .availabilityChanged(available):
            mechanismCanCheck = available
        case let .foundUpdate(version, windowShown):
            if case let .available(currentVersion, true) = state,
               currentVersion == version,
               !windowShown {
                return
            }
            state = .available(version: version, windowShown: windowShown)
        case let .userAttentionReceived(version):
            // Sparkle can deliver user-attention after reply(.dismiss/.skip) and
            // session finish; only promote an active deferred update of the same version.
            guard case let .available(currentVersion, false) = state,
                  currentVersion == version
            else {
                return
            }
            state = .available(version: currentVersion, windowShown: true)
        case .noUpdateFound:
            state = .upToDate
        case .cancelledByUser:
            state = .idle
        case let .failed(message):
            state = .failed(message)
        case .updateSessionFinished:
            switch state {
            case .checking, .available:
                state = .idle
            case .preparing, .idle, .upToDate, .failed:
                break
            }
        case .updateCycleFinished:
            if state == .checking {
                state = .idle
            }
        }
    }
}
