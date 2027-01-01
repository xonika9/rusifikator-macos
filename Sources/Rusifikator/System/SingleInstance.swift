import CryptoKit
import Darwin
import Foundation

final class InstanceLock {
    enum Failure: Error, Equatable {
        case unavailableLockFile
    }

    private let url: URL
    private let flockOperation: @Sendable (Int32, Int32) -> Int32
    private var descriptor: Int32 = -1

    init(
        url: URL,
        flockOperation: @escaping @Sendable (Int32, Int32) -> Int32 = { descriptor, operation in
            flock(descriptor, operation)
        }
    ) {
        self.url = url
        self.flockOperation = flockOperation
    }

    deinit {
        if descriptor >= 0 {
            close(descriptor)
        }
    }

    var isHeld: Bool {
        descriptor >= 0
    }

    func acquire() throws -> Bool {
        guard descriptor < 0 else {
            return true
        }

        let directoryURL = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw Failure.unavailableLockFile
        }

        let opened = open(
            url.path,
            O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW,
            0o600
        )
        guard opened >= 0 else {
            throw Failure.unavailableLockFile
        }

        var fileStat = stat()
        guard fstat(opened, &fileStat) == 0,
              (fileStat.st_mode & S_IFMT) == S_IFREG else {
            close(opened)
            throw Failure.unavailableLockFile
        }

        var locked: Int32
        repeat {
            locked = flockOperation(opened, LOCK_EX | LOCK_NB)
        } while locked != 0 && errno == EINTR

        if locked != 0 {
            let error = errno
            close(opened)
            guard error == EWOULDBLOCK else {
                throw Failure.unavailableLockFile
            }
            return false
        }

        Self.tightenExistingDirectoryPermissionsIfOwned(at: directoryURL)
        _ = fchmod(opened, 0o600)
        descriptor = opened
        return true
    }

    private static func tightenExistingDirectoryPermissionsIfOwned(at directoryURL: URL) {
        let directoryDescriptor = open(
            directoryURL.path,
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        )
        guard directoryDescriptor >= 0 else {
            return
        }
        defer {
            close(directoryDescriptor)
        }

        var directoryStat = stat()
        guard fstat(directoryDescriptor, &directoryStat) == 0,
              (directoryStat.st_mode & S_IFMT) == S_IFDIR,
              directoryStat.st_uid == geteuid(),
              (directoryStat.st_mode & S_ISVTX) == 0 else {
            return
        }
        let currentPermissions = directoryStat.st_mode & 0o777
        guard (currentPermissions & 0o077) != 0 else {
            return
        }
        _ = fchmod(directoryDescriptor, currentPermissions & 0o700)
    }

    func release() {
        guard descriptor >= 0 else {
            return
        }
        flock(descriptor, LOCK_UN)
        close(descriptor)
        descriptor = -1
    }
}

enum InstanceIdentity {
    static let fallbackBundleIdentifier = "dev.gotacat.Rusifikator"

    static var bundleIdentifier: String {
        Bundle.main.bundleIdentifier ?? fallbackBundleIdentifier
    }

    static func lockURL(
        bundleIdentifier: String,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        AppStorageDirectory.url(environment: environment)
            .appendingPathComponent("\(bundleIdentifier).instance.lock")
    }

    static func activationNotificationName(
        bundleIdentifier: String,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Notification.Name {
        if let override = AppStorageDirectory.validatedOverrideDirectoryURL(
            from: environment[AppStorageDirectory.dataDirectoryEnvironmentKey]
        ) {
            let digest = SHA256.hash(data: Data(override.path.utf8))
            let suffix = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
            return Notification.Name("\(bundleIdentifier).activateRunningInstance.\(suffix)")
        }
        return Notification.Name("\(bundleIdentifier).activateRunningInstance")
    }
}

protocol InstanceActivationChannel: AnyObject {
    func observeActivationRequests(_ handler: @escaping @Sendable () -> Void)
    func postActivationRequest()
}

final class DistributedActivationChannel: InstanceActivationChannel {
    private let name: Notification.Name
    private let center: DistributedNotificationCenter
    private var observer: (any NSObjectProtocol)?

    init(
        name: Notification.Name,
        center: DistributedNotificationCenter = .default()
    ) {
        self.name = name
        self.center = center
    }

    deinit {
        if let observer {
            center.removeObserver(observer)
        }
    }

    func observeActivationRequests(_ handler: @escaping @Sendable () -> Void) {
        observer = center.addObserver(
            forName: name,
            object: nil,
            queue: .main
        ) { _ in
            handler()
        }
    }

    func postActivationRequest() {
        center.postNotificationName(
            name,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }
}

@MainActor
final class SingleInstanceGate {
    enum Claim: Equatable {
        case primary
        case secondary
        case failed
    }

    /// A copy that loses the race may reach the notification bus before the
    /// winner has finished subscribing, so the request is repeated over a short
    /// window. Showing the window twice is harmless; missing it is not.
    static let activationAttempts = 4
    static let activationRetryDelay: Duration = .milliseconds(120)

    static let shared = SingleInstanceGate(
        bundleIdentifier: InstanceIdentity.bundleIdentifier
    )

    private let lock: InstanceLock
    private let channel: any InstanceActivationChannel
    private let sleep: @Sendable (Duration) -> Void

    private(set) var claim: Claim?
    private var pendingActivationRequest = false

    var onActivationRequest: (() -> Void)? {
        didSet {
            guard let handler = onActivationRequest,
                  pendingActivationRequest else {
                return
            }
            pendingActivationRequest = false
            handler()
        }
    }

    convenience init(
        bundleIdentifier: String,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        let name = InstanceIdentity.activationNotificationName(
            bundleIdentifier: bundleIdentifier,
            environment: environment
        )
        self.init(
            lock: InstanceLock(
                url: InstanceIdentity.lockURL(
                    bundleIdentifier: bundleIdentifier,
                    environment: environment
                )
            ),
            channel: DistributedActivationChannel(name: name)
        )
    }

    init(
        lock: InstanceLock,
        channel: any InstanceActivationChannel,
        sleep: @escaping @Sendable (Duration) -> Void = { duration in
            var request = timespec(duration)
            nanosleep(&request, nil)
        }
    ) {
        self.lock = lock
        self.channel = channel
        self.sleep = sleep
    }

    @discardableResult
    func claimSession() -> Claim {
        if let claim {
            return claim
        }

        let acquired: Bool
        do {
            acquired = try lock.acquire()
        } catch {
            claim = .failed
            return .failed
        }

        guard acquired else {
            requestActivationOfRunningInstance()
            claim = .secondary
            return .secondary
        }

        channel.observeActivationRequests { [weak self] in
            MainActor.assumeIsolated {
                self?.handleActivationRequest()
            }
        }
        claim = .primary
        return .primary
    }

    private func handleActivationRequest() {
        guard let onActivationRequest else {
            pendingActivationRequest = true
            return
        }
        onActivationRequest()
    }

    private func requestActivationOfRunningInstance() {
        for attempt in 0..<Self.activationAttempts {
            if attempt > 0 {
                sleep(Self.activationRetryDelay)
            }
            channel.postActivationRequest()
        }
    }
}
