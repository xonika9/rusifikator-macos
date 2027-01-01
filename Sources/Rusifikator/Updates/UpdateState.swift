import Foundation

enum UpdateState: Equatable, Sendable {
    case preparing
    case idle
    case checking
    case upToDate
    case available(version: String, windowShown: Bool)
    case failed(String)
}

@MainActor
protocol UpdateChecking: AnyObject {
    var canCheckForUpdates: Bool { get }
    var isSessionInProgress: Bool { get }
    func checkForUpdates()
}

extension UpdateChecking {
    var isSessionInProgress: Bool { false }
}

@MainActor
protocol UpdateStarting: UpdateChecking {
    func start() throws
}

enum UpdateReport: Equatable, Sendable {
    case availabilityChanged(Bool)
    case foundUpdate(version: String, windowShown: Bool)
    case userAttentionReceived(version: String)
    case noUpdateFound
    case cancelledByUser
    case failed(message: String)
    case updateSessionFinished
    case updateCycleFinished
}
