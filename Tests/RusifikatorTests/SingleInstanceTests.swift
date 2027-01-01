import Darwin
import Foundation
import XCTest
@testable import Rusifikator

final class InstanceLockTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("rusifikator-lock-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
        try super.tearDownWithError()
    }

    private var lockURL: URL {
        directory.appendingPathComponent("instance.lock")
    }

    func testSecondClaimIsRefusedWhileTheFirstIsHeld() throws {
        let first = InstanceLock(url: lockURL)
        let second = InstanceLock(url: lockURL)

        XCTAssertTrue(try first.acquire())
        XCTAssertFalse(try second.acquire())
        XCTAssertTrue(first.isHeld)
        XCTAssertFalse(second.isHeld)

        first.release()
        XCTAssertTrue(try second.acquire())
        second.release()
    }

    func testConcurrentStartupLetsExactlyOneClaimSucceed() throws {
        let attempts = 32
        let url = lockURL
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )

        let results = Results()
        final class LockBox: @unchecked Sendable {
            private let guardLock = NSLock()
            private var locks: [InstanceLock] = []
            func append(_ lock: InstanceLock) {
                guardLock.lock()
                locks.append(lock)
                guardLock.unlock()
            }
            func releaseAll() {
                guardLock.lock()
                let snapshot = locks
                locks.removeAll()
                guardLock.unlock()
                snapshot.forEach { $0.release() }
            }
        }
        let heldLocks = LockBox()

        DispatchQueue.concurrentPerform(iterations: attempts) { _ in
            let lock = InstanceLock(url: url)
            let acquired = (try? lock.acquire()) ?? false
            if acquired {
                heldLocks.append(lock)
            }
            results.record(acquired)
        }

        XCTAssertEqual(results.successCount, 1)
        heldLocks.releaseAll()
    }

    func testFlockRetriesAfterInterruption() throws {
        let interrupter = InterruptOnce()
        let lock = InstanceLock(url: lockURL) { descriptor, operation in
            if interrupter.interruptOnce() {
                errno = EINTR
                return -1
            }
            return flock(descriptor, operation)
        }

        XCTAssertTrue(try lock.acquire())
        XCTAssertEqual(interrupter.interruptionCount, 1)
        XCTAssertTrue(lock.isHeld)
        lock.release()
    }

    func testFlockFailureIsReportedAsAnErrorRatherThanContention() throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        let lock = InstanceLock(url: lockURL) { _, _ in
            errno = EIO
            return -1
        }

        XCTAssertThrowsError(try lock.acquire()) { error in
            XCTAssertEqual(
                error as? InstanceLock.Failure,
                .unavailableLockFile
            )
        }
        XCTAssertFalse(lock.isHeld)
    }

    func testSymlinkLockPathIsRejectedWithoutTouchingTarget() throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        let target = directory.appendingPathComponent("target")
        try FileManager.default.createSymbolicLink(
            at: lockURL,
            withDestinationURL: target
        )
        let lock = InstanceLock(url: lockURL)

        XCTAssertThrowsError(try lock.acquire()) { error in
            XCTAssertEqual(
                error as? InstanceLock.Failure,
                .unavailableLockFile
            )
        }
        XCTAssertFalse(lock.isHeld)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(
                atPath: lockURL.path
            ),
            target.path
        )
    }

    func testFileInPlaceOfLockDirectoryIsRejected() throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        let blocker = directory.appendingPathComponent("blocker")
        try Data("not a directory".utf8).write(to: blocker)
        let lock = InstanceLock(
            url: blocker.appendingPathComponent("instance.lock")
        )

        XCTAssertThrowsError(try lock.acquire()) { error in
            XCTAssertEqual(
                error as? InstanceLock.Failure,
                .unavailableLockFile
            )
        }
        XCTAssertFalse(lock.isHeld)
    }

    func testAcquireCreatesLockDirectoryWithOwnerOnlyPermissions() throws {
        let lock = InstanceLock(url: lockURL)
        XCTAssertTrue(try lock.acquire())
        defer { lock.release() }

        XCTAssertEqual(try posixPermissions(of: directory), 0o700)
        XCTAssertEqual(try posixPermissions(of: lockURL), 0o600)
    }

    func testAcquireTightensExistingLockDirectoryPermissions() throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: directory.path
        )
        XCTAssertEqual(try posixPermissions(of: directory), 0o755)

        let lock = InstanceLock(url: lockURL)
        XCTAssertTrue(try lock.acquire())
        defer { lock.release() }

        XCTAssertEqual(try posixPermissions(of: directory), 0o700)
    }

    func testReadOnlyLockDirectoryIsNotWidenedAndFails() throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o500],
            ofItemAtPath: directory.path
        )
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: directory.path
            )
        }
        XCTAssertEqual(try posixPermissions(of: directory), 0o500)

        let lock = InstanceLock(url: lockURL)
        XCTAssertThrowsError(try lock.acquire()) { error in
            XCTAssertEqual(
                error as? InstanceLock.Failure,
                .unavailableLockFile
            )
        }
        XCTAssertFalse(lock.isHeld)
        XCTAssertEqual(try posixPermissions(of: directory), 0o500)
    }

    func testAcquireTightensExistingLockFilePermissions() throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        XCTAssertTrue(FileManager.default.createFile(atPath: lockURL.path, contents: Data()))
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644],
            ofItemAtPath: lockURL.path
        )
        XCTAssertEqual(try posixPermissions(of: lockURL), 0o644)

        let lock = InstanceLock(url: lockURL)
        XCTAssertTrue(try lock.acquire())
        defer { lock.release() }

        XCTAssertEqual(try posixPermissions(of: lockURL), 0o600)
    }

    func testNonRegularLockFileIsRejected() throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        XCTAssertEqual(mkfifo(lockURL.path, 0o644), 0)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644],
            ofItemAtPath: lockURL.path
        )

        let lock = InstanceLock(url: lockURL)
        XCTAssertThrowsError(try lock.acquire()) { error in
            XCTAssertEqual(
                error as? InstanceLock.Failure,
                .unavailableLockFile
            )
        }
        XCTAssertFalse(lock.isHeld)
        XCTAssertEqual(try posixPermissions(of: lockURL), 0o644)
    }

    private func posixPermissions(of url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try XCTUnwrap(attributes[.posixPermissions] as? Int)
    }

    func testAbnormalTerminationLeavesNoStaleClaim() throws {
        var crashed: InstanceLock? = InstanceLock(url: lockURL)
        XCTAssertTrue(try XCTUnwrap(crashed).acquire())

        let follower = InstanceLock(url: lockURL)
        XCTAssertFalse(try follower.acquire())

        crashed = nil

        XCTAssertTrue(try follower.acquire())
        XCTAssertTrue(FileManager.default.fileExists(atPath: lockURL.path))
        follower.release()
    }

    func testKilledProcessReleasesTheClaimWithoutManualCleanup() throws {
        guard let python = Self.pythonExecutable else {
            throw XCTSkip("python3 is unavailable, cross-process check skipped")
        }
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )

        let process = Process()
        process.executableURL = python
        process.arguments = [
            "-c",
            """
            import fcntl, sys, time
            handle = open(sys.argv[1], 'a+')
            fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
            print('locked', flush=True)
            time.sleep(120)
            """,
            lockURL.path
        ]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        defer {
            if process.isRunning {
                process.terminate()
            }
        }

        XCTAssertTrue(
            Self.waitForLockedMarker(on: pipe),
            "The helper process never took the lock"
        )

        let lock = InstanceLock(url: lockURL)
        XCTAssertFalse(try lock.acquire())

        kill(process.processIdentifier, SIGKILL)
        process.waitUntilExit()

        var acquired = false
        for _ in 0..<100 where !acquired {
            acquired = (try? lock.acquire()) ?? false
            if !acquired {
                usleep(50_000)
            }
        }
        XCTAssertTrue(acquired, "A killed owner must not leave a stale claim")
        lock.release()
    }

    private static var pythonExecutable: URL? {
        for path in ["/usr/bin/python3", "/opt/homebrew/bin/python3"]
        where FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    private static func waitForLockedMarker(on pipe: Pipe) -> Bool {
        let descriptor = pipe.fileHandleForReading.fileDescriptor
        let flags = fcntl(descriptor, F_GETFL)
        guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0 else {
            return false
        }
        var collected = Data()
        let deadline = Date().addingTimeInterval(20)
        var buffer = [UInt8](repeating: 0, count: 4096)

        while Date() < deadline {
            let remainingMilliseconds = Int32(
                min(max(deadline.timeIntervalSinceNow * 1000, 0), 1000)
            )
            var pollDescriptor = pollfd(
                fd: descriptor,
                events: Int16(POLLIN),
                revents: 0
            )
            let ready = poll(&pollDescriptor, 1, remainingMilliseconds)
            if ready < 0 {
                if errno == EINTR { continue }
                return false
            }
            if ready == 0 { continue }
            let count = buffer.withUnsafeMutableBytes { bytes in
                read(descriptor, bytes.baseAddress, bytes.count)
            }
            if count > 0 {
                collected.append(buffer, count: count)
                if String(decoding: collected, as: UTF8.self).contains("locked") {
                    return true
                }
            } else if count == 0 {
                return String(decoding: collected, as: UTF8.self).contains("locked")
            } else if errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR {
                return false
            }
        }
        return false
    }
}

private final class InterruptOnce: @unchecked Sendable {
    private let mutex = NSLock()
    private var interruptions = 0

    var interruptionCount: Int {
        mutex.lock()
        defer { mutex.unlock() }
        return interruptions
    }

    func interruptOnce() -> Bool {
        mutex.lock()
        defer { mutex.unlock() }
        guard interruptions == 0 else {
            return false
        }
        interruptions = 1
        return true
    }
}

private final class Results: @unchecked Sendable {
    private let mutex = NSLock()
    private var successes = 0

    func record(_ acquired: Bool) {
        guard acquired else {
            return
        }
        mutex.lock()
        successes += 1
        mutex.unlock()
    }

    var successCount: Int {
        mutex.lock()
        defer { mutex.unlock() }
        return successes
    }
}

final class AppStorageDirectoryTests: XCTestCase {
    func testUnsetDataDirPreservesDefaultApplicationSupportPath() {
        let expected = AppStorageDirectory.defaultURL()
        XCTAssertEqual(AppStorageDirectory.url(environment: [:]), expected)
        XCTAssertEqual(expected.lastPathComponent, "Rusifikator")
        XCTAssertTrue(expected.path.hasSuffix("/Application Support/Rusifikator"))
    }

    func testValidAbsoluteDataDirOverridesSupportAndLockDirectory() {
        let env = [AppStorageDirectory.dataDirectoryEnvironmentKey: "/tmp/rusifikator-isolated"]
        XCTAssertEqual(
            AppStorageDirectory.validatedOverrideDirectoryURL(from: "/tmp/rusifikator-isolated")?.path,
            "/tmp/rusifikator-isolated"
        )
        XCTAssertEqual(
            AppStorageDirectory.url(environment: env).path,
            "/tmp/rusifikator-isolated"
        )
        XCTAssertEqual(
            InstanceIdentity.lockURL(
                bundleIdentifier: "dev.gotacat.Rusifikator",
                environment: env
            ).path,
            "/tmp/rusifikator-isolated/dev.gotacat.Rusifikator.instance.lock"
        )

        let dotted = AppStorageDirectory.validatedOverrideDirectoryURL(
            from: "/tmp/rusifikator-a/../rusifikator-b"
        )
        XCTAssertEqual(dotted?.path, "/tmp/rusifikator-b")
    }

    func testInvalidDataDirValuesAreRejectedAndFallBackToDefault() {
        let invalidValues = [
            "",
            "relative/path",
            "./local",
            "../parent",
            "/",
            "///",
            "/..",
            "/nonexistent/..",
            "/tmp/rusifikator\0suffix"
        ]
        let defaultURL = AppStorageDirectory.defaultURL()

        for invalid in invalidValues {
            XCTAssertNil(
                AppStorageDirectory.validatedOverrideDirectoryURL(from: invalid),
                "Expected rejection for \(invalid.debugDescription)"
            )
            let env = [AppStorageDirectory.dataDirectoryEnvironmentKey: invalid]
            XCTAssertEqual(
                AppStorageDirectory.url(environment: env),
                defaultURL,
                "Expected default fallback for \(invalid.debugDescription)"
            )
            XCTAssertEqual(
                InstanceIdentity.lockURL(
                    bundleIdentifier: "dev.gotacat.Rusifikator",
                    environment: env
                ),
                defaultURL.appendingPathComponent("dev.gotacat.Rusifikator.instance.lock"),
                "Expected default lock URL for \(invalid.debugDescription)"
            )
            XCTAssertEqual(
                InstanceIdentity.activationNotificationName(
                    bundleIdentifier: "dev.gotacat.Rusifikator",
                    environment: env
                ),
                Notification.Name("dev.gotacat.Rusifikator.activateRunningInstance"),
                "Expected default activation channel for \(invalid.debugDescription)"
            )
        }
    }

    func testSymlinkToRootIsRejectedAndFallsBackToDefault() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rusifikator-root-link-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: tempDir,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let rootLink = tempDir.appendingPathComponent("to-root")
        try FileManager.default.createSymbolicLink(
            atPath: rootLink.path,
            withDestinationPath: "/"
        )

        let defaultURL = AppStorageDirectory.defaultURL()
        let invalidPaths = [
            rootLink.path,
            rootLink.path + "/",
            rootLink.path + "/.."
        ]

        for invalid in invalidPaths {
            XCTAssertNil(
                AppStorageDirectory.validatedOverrideDirectoryURL(from: invalid),
                "Expected rejection for symlink to root: \(invalid)"
            )
            let env = [AppStorageDirectory.dataDirectoryEnvironmentKey: invalid]
            XCTAssertEqual(
                AppStorageDirectory.url(environment: env),
                defaultURL,
                "Expected default fallback for symlink to root: \(invalid)"
            )
            XCTAssertEqual(
                InstanceIdentity.lockURL(
                    bundleIdentifier: "dev.gotacat.Rusifikator",
                    environment: env
                ),
                defaultURL.appendingPathComponent("dev.gotacat.Rusifikator.instance.lock"),
                "Expected default lock URL for symlink to root: \(invalid)"
            )
            XCTAssertEqual(
                InstanceIdentity.activationNotificationName(
                    bundleIdentifier: "dev.gotacat.Rusifikator",
                    environment: env
                ),
                Notification.Name("dev.gotacat.Rusifikator.activateRunningInstance"),
                "Expected default activation channel for symlink to root: \(invalid)"
            )
        }
    }

    func testValidDataDirScopesActivationChannelWithoutAffectingDefault() {
        let defaultName = InstanceIdentity.activationNotificationName(
            bundleIdentifier: "dev.gotacat.Rusifikator",
            environment: [:]
        )
        let isolatedA = InstanceIdentity.activationNotificationName(
            bundleIdentifier: "dev.gotacat.Rusifikator",
            environment: [AppStorageDirectory.dataDirectoryEnvironmentKey: "/tmp/rusifikator-a"]
        )
        let isolatedARepeat = InstanceIdentity.activationNotificationName(
            bundleIdentifier: "dev.gotacat.Rusifikator",
            environment: [AppStorageDirectory.dataDirectoryEnvironmentKey: "/tmp/rusifikator-a/"]
        )
        let isolatedB = InstanceIdentity.activationNotificationName(
            bundleIdentifier: "dev.gotacat.Rusifikator",
            environment: [AppStorageDirectory.dataDirectoryEnvironmentKey: "/tmp/rusifikator-b"]
        )

        XCTAssertEqual(defaultName, Notification.Name("dev.gotacat.Rusifikator.activateRunningInstance"))
        XCTAssertNotEqual(isolatedA, defaultName)
        XCTAssertEqual(isolatedA, isolatedARepeat)
        XCTAssertNotEqual(isolatedA, isolatedB)
    }
}

final class InstanceIdentityTests: XCTestCase {
    func testIdentityFollowsTheBundleAndNotTheLocationOnDisk() {
        let first = InstanceIdentity.lockURL(
            bundleIdentifier: "dev.gotacat.Rusifikator",
            environment: [:]
        )
        let second = InstanceIdentity.lockURL(
            bundleIdentifier: "dev.gotacat.Rusifikator",
            environment: [:]
        )
        let other = InstanceIdentity.lockURL(
            bundleIdentifier: "dev.gotacat.SomethingElse",
            environment: [:]
        )

        XCTAssertEqual(first, second)
        XCTAssertNotEqual(first, other)
        XCTAssertTrue(first.path.contains("dev.gotacat.Rusifikator"))
    }

    func testActivationChannelIsScopedToTheBundleIdentifier() {
        XCTAssertEqual(
            InstanceIdentity.activationNotificationName(
                bundleIdentifier: "dev.gotacat.Rusifikator",
                environment: [:]
            ),
            Notification.Name("dev.gotacat.Rusifikator.activateRunningInstance")
        )
    }
}

@MainActor
final class SingleInstanceGateTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        try await super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("rusifikator-gate-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
        try await super.tearDown()
    }

    func testFirstCopyBecomesPrimaryAndListensForActivation() {
        let channel = ActivationChannelSpy()
        let gate = makeGate(channel: channel)

        XCTAssertEqual(gate.claimSession(), .primary)
        XCTAssertEqual(channel.postedRequests, 0)
        XCTAssertTrue(channel.isObserving)

        var activations = 0
        gate.onActivationRequest = { activations += 1 }
        channel.deliverActivationRequest()

        XCTAssertEqual(activations, 1)
    }

    func testSecondCopyAsksTheRunningOneToComeForwardAndGivesUp() {
        let primaryChannel = ActivationChannelSpy()
        let primary = makeGate(channel: primaryChannel)
        XCTAssertEqual(primary.claimSession(), .primary)

        let secondaryChannel = ActivationChannelSpy()
        let sleeps = SleepRecorder()
        let secondary = makeGate(channel: secondaryChannel) { sleeps.record($0) }

        XCTAssertEqual(secondary.claimSession(), .secondary)
        XCTAssertEqual(
            secondaryChannel.postedRequests,
            SingleInstanceGate.activationAttempts
        )
        XCTAssertEqual(
            sleeps.durations,
            Array(
                repeating: SingleInstanceGate.activationRetryDelay,
                count: SingleInstanceGate.activationAttempts - 1
            )
        )
        XCTAssertFalse(
            secondaryChannel.isObserving,
            "A copy that is about to exit must not register observers"
        )
    }

    func testLockFailureDoesNotNotifyOrFallBack() throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        let blocker = directory.appendingPathComponent("blocker")
        try Data("not a directory".utf8).write(to: blocker)
        let channel = ActivationChannelSpy()
        let gate = SingleInstanceGate(
            lock: InstanceLock(
                url: blocker.appendingPathComponent("instance.lock")
            ),
            channel: channel,
            sleep: { _ in }
        )

        XCTAssertEqual(gate.claimSession(), .failed)
        XCTAssertEqual(channel.postedRequests, 0)
        XCTAssertFalse(channel.isObserving)
        XCTAssertEqual(gate.claimSession(), .failed)
        XCTAssertEqual(channel.postedRequests, 0)
    }

    func testEarlyActivationRequestsCoalesceIntoOneDelivery() {
        let channel = ActivationChannelSpy()
        let gate = makeGate(channel: channel)
        XCTAssertEqual(gate.claimSession(), .primary)

        for _ in 0..<4 {
            channel.deliverActivationRequest()
        }

        var activations = 0
        gate.onActivationRequest = { activations += 1 }
        XCTAssertEqual(activations, 1)

        gate.onActivationRequest = { activations += 1 }
        XCTAssertEqual(activations, 1, "Re-attaching must not replay a delivery")

        channel.deliverActivationRequest()
        XCTAssertEqual(activations, 2)
    }

    func testClaimIsStableWhenAskedAgain() {
        let channel = ActivationChannelSpy()
        let gate = makeGate(channel: channel)

        XCTAssertEqual(gate.claimSession(), .primary)
        XCTAssertEqual(gate.claimSession(), .primary)
        XCTAssertTrue(channel.observerCount == 1)
    }

    private func makeGate(
        channel: ActivationChannelSpy,
        sleep: @escaping @Sendable (Duration) -> Void = { _ in }
    ) -> SingleInstanceGate {
        SingleInstanceGate(
            lock: InstanceLock(
                url: directory.appendingPathComponent("instance.lock")
            ),
            channel: channel,
            sleep: sleep
        )
    }
}

private final class SleepRecorder: @unchecked Sendable {
    private let mutex = NSLock()
    private var recorded: [Duration] = []

    func record(_ duration: Duration) {
        mutex.lock()
        recorded.append(duration)
        mutex.unlock()
    }

    var durations: [Duration] {
        mutex.lock()
        defer { mutex.unlock() }
        return recorded
    }
}

private final class ActivationChannelSpy: InstanceActivationChannel,
    @unchecked Sendable
{
    private let mutex = NSLock()
    private var handlers: [() -> Void] = []
    private var posted = 0

    var isObserving: Bool {
        observerCount > 0
    }

    var observerCount: Int {
        mutex.lock()
        defer { mutex.unlock() }
        return handlers.count
    }

    var postedRequests: Int {
        mutex.lock()
        defer { mutex.unlock() }
        return posted
    }

    func observeActivationRequests(_ handler: @escaping @Sendable () -> Void) {
        mutex.lock()
        handlers.append(handler)
        mutex.unlock()
    }

    func postActivationRequest() {
        mutex.lock()
        posted += 1
        mutex.unlock()
    }

    func deliverActivationRequest() {
        mutex.lock()
        let current = handlers
        mutex.unlock()
        current.forEach { $0() }
    }
}
