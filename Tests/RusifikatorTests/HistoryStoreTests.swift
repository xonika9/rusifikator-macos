import Darwin
import Foundation
import Observation
import Synchronization
import XCTest
@testable import Rusifikator

@MainActor
final class HistoryStoreTests: XCTestCase {
    nonisolated(unsafe) private var temporaryDirectories: [URL] = []

    override func tearDown() {
        for directory in temporaryDirectories {
            try? FileManager.default.removeItem(at: directory)
        }
        temporaryDirectories.removeAll()
        super.tearDown()
    }

    func testRecordsOnlyFiveNewestEntriesAndPersistsThem() async throws {
        let fileURL = temporaryFileURL()
        let store = HistoryStore(fileURL: fileURL)

        for index in 1...6 {
            store.record(
                source: "Исходник \(index)",
                result: "Результат \(index)",
                createdAt: Date(timeIntervalSince1970: TimeInterval(index))
            )
        }

        XCTAssertEqual(store.entries.map(\.source), [
            "Исходник 6",
            "Исходник 5",
            "Исходник 4",
            "Исходник 3",
            "Исходник 2"
        ])

        await store.flushPendingPersistence()
        let restored = HistoryStore(fileURL: fileURL)
        await restored.waitForInitialLoad()
        XCTAssertEqual(restored.entries, store.entries)
    }

    func testClearRemovesEntriesFromMemoryAndDisk() async throws {
        let fileURL = temporaryFileURL()
        let store = HistoryStore(fileURL: fileURL)
        store.record(source: "Исходник", result: "Результат")
        await store.flushPendingPersistence()

        try await store.clear()

        XCTAssertTrue(store.entries.isEmpty)
        let restored = HistoryStore(fileURL: fileURL)
        await restored.waitForInitialLoad()
        XCTAssertTrue(restored.entries.isEmpty)
    }

    func testCorruptedFileLoadsAsEmptyAndCanBeReplaced() async throws {
        let fileURL = temporaryFileURL()
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("not-json".utf8).write(to: fileURL)

        let store = HistoryStore(fileURL: fileURL)
        await store.waitForInitialLoad()

        XCTAssertFalse(store.isLoading)
        XCTAssertNil(store.persistenceErrorMessage)
        XCTAssertTrue(store.entries.isEmpty)
        store.record(source: "Исходник", result: "Результат")
        await store.flushPendingPersistence()
        let restored = HistoryStore(fileURL: fileURL)
        await restored.waitForInitialLoad()
        XCTAssertEqual(
            restored.entries.map(\.source),
            ["Исходник"]
        )
    }

    func testMissingFileFinishesLoadWithoutErrorAndPersistsNewEntry() async throws {
        let fileURL = temporaryFileURL()
        let store = HistoryStore(fileURL: fileURL)
        await store.waitForInitialLoad()

        XCTAssertFalse(store.isLoading)
        XCTAssertNil(store.persistenceErrorMessage)
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))

        store.record(source: "Исходник", result: "Результат")
        await store.flushPendingPersistence()

        XCTAssertNil(store.persistenceErrorMessage)
        let restored = HistoryStore(fileURL: fileURL)
        await restored.waitForInitialLoad()
        XCTAssertEqual(restored.entries, store.entries)
    }

    func testTransientLoadFailureKeepsNewEntriesAndRetriesWithoutWriting() async throws {
        let olderEntry1 = entry("Старый исходник 1", "Старый результат 1", at: 1)
        let olderEntries = [
            olderEntry1,
            entry("Старый исходник 2", "Старый результат 2", at: 2),
            olderEntry1,
            entry("Старый исходник 3", "Старый результат 3", at: 3),
            entry("Старый исходник 4", "Старый результат 4", at: 4)
        ]
        let persistence = ControlledHistoryPersistence(entries: olderEntries)
        await persistence.failLoadCalls([1, 2])
        let store = HistoryStore(persistence: persistence)
        await store.waitForInitialLoad()

        XCTAssertFalse(store.isLoading)
        XCTAssertNotNil(store.persistenceErrorMessage)
        XCTAssertTrue(store.entries.isEmpty)

        store.record(
            source: "Новый исходник",
            result: "Новый результат",
            createdAt: Date(timeIntervalSince1970: 1)
        )
        await store.flushPendingPersistence()

        XCTAssertEqual(store.entries.map(\.source), ["Новый исходник"])
        let persistCallsBeforeRecovery = await persistence.persistCallCount()
        XCTAssertEqual(persistCallsBeforeRecovery, 0)
        let persistedBeforeRecovery = await persistence.persistedEntries()
        XCTAssertEqual(persistedBeforeRecovery, olderEntries)

        do {
            try await store.clear()
            XCTFail("Expected clear to fail while initial load is unresolved")
        } catch {
            XCTAssertEqual(store.entries.map(\.source), ["Новый исходник"])
        }
        let persistCallsAfterBlockedClear = await persistence.persistCallCount()
        XCTAssertEqual(persistCallsAfterBlockedClear, 0)
        let persistedAfterBlockedClear = await persistence.persistedEntries()
        XCTAssertEqual(persistedAfterBlockedClear, olderEntries)

        store.retryPersistence()
        await store.flushPendingPersistence()

        XCTAssertFalse(store.isRetryingPersistence)
        XCTAssertNotNil(store.persistenceErrorMessage)
        XCTAssertEqual(store.entries.map(\.source), ["Новый исходник"])
        let persistCallsAfterFailedRetry = await persistence.persistCallCount()
        XCTAssertEqual(persistCallsAfterFailedRetry, 0)
        let persistedAfterFailedRetry = await persistence.persistedEntries()
        XCTAssertEqual(persistedAfterFailedRetry, olderEntries)

        store.retryPersistence()
        await store.flushPendingPersistence()

        XCTAssertFalse(store.isRetryingPersistence)
        XCTAssertNil(store.persistenceErrorMessage)
        XCTAssertEqual(store.entries.map(\.source), [
            "Новый исходник",
            "Старый исходник 1",
            "Старый исходник 2",
            "Старый исходник 3",
            "Старый исходник 4"
        ])
        XCTAssertEqual(Set(store.entries.map(\.id)).count, store.entries.count)
        XCTAssertEqual(store.entries.count, HistoryStore.maximumEntryCount)
        let persistedAfterRecovery = await persistence.persistedEntries()
        XCTAssertEqual(persistedAfterRecovery, store.entries)
        let persistCallsAfterRecovery = await persistence.persistCallCount()
        XCTAssertGreaterThanOrEqual(persistCallsAfterRecovery, 1)

        let reloadedStore = HistoryStore(
            persistence: ControlledHistoryPersistence(
                entries: persistedAfterRecovery
            )
        )
        await reloadedStore.waitForInitialLoad()
        XCTAssertEqual(reloadedStore.entries, store.entries)
    }

    func testRecordDuringInitialLoadMergesWithExistingHistory() async throws {
        let fileURL = temporaryFileURL()
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let existing = entry("Старый исходник", "Старый результат", at: 1)
        try JSONEncoder().encode([existing]).write(to: fileURL)

        let store = HistoryStore(fileURL: fileURL)
        store.record(
            source: "Новый исходник",
            result: "Новый результат",
            createdAt: Date(timeIntervalSince1970: 2)
        )
        await store.flushPendingPersistence()

        XCTAssertEqual(
            store.entries.map(\.source),
            ["Новый исходник", "Старый исходник"]
        )
        let restored = HistoryStore(fileURL: fileURL)
        await restored.waitForInitialLoad()
        XCTAssertEqual(restored.entries, store.entries)
    }

    func testClearPreservesEntriesRecordedWhileDiskWriteIsPending() async throws {
        let oldEntry = entry("Старый исходник", "Старый результат", at: 1)
        let persistence = ControlledHistoryPersistence(entries: [oldEntry])
        await persistence.blockPersistCalls([1])
        let store = HistoryStore(persistence: persistence)
        await store.waitForInitialLoad()

        let clearTask = Task {
            try await store.clear()
        }
        await persistence.waitForPersistCallCount(1)
        store.record(
            source: "Новый исходник",
            result: "Новый результат",
            createdAt: Date(timeIntervalSince1970: 2)
        )
        await persistence.releasePersistCall(1)
        try await clearTask.value
        await store.flushPendingPersistence()

        XCTAssertEqual(store.entries.map(\.source), ["Новый исходник"])
        let persistedSources = await persistence.persistedEntries().map(\.source)
        XCTAssertEqual(persistedSources, ["Новый исходник"])
    }

    func testFlushWaitsForTaskThatReplacesPendingPersistence() async {
        let persistence = ControlledHistoryPersistence()
        await persistence.blockPersistCalls([1, 2])
        let store = HistoryStore(persistence: persistence)
        await store.waitForInitialLoad()

        store.record(source: "Первый", result: "Результат")
        await persistence.waitForPersistCallCount(1)

        let flushCompleted = expectation(description: "Flush completed")
        var flushStarted = false
        let flushTask = Task {
            flushStarted = true
            await store.flushPendingPersistence()
            flushCompleted.fulfill()
        }
        let flushDidStart = await waitUntil { flushStarted }
        XCTAssertTrue(flushDidStart, "Timed out waiting for flush task to start")
        await allowLateResultsToArrive()

        store.record(source: "Второй", result: "Результат")
        await persistence.waitForPersistCallCount(2)
        await persistence.releasePersistCall(1)

        let earlyResult = await XCTWaiter().fulfillment(
            of: [flushCompleted],
            timeout: 0.05
        )
        XCTAssertEqual(earlyResult, .timedOut)

        await persistence.releasePersistCall(2)
        await flushTask.value
    }

    func testFailedClearRetryPersistsEmptySnapshotAndCompletesClear() async {
        let oldEntry = entry("Старый исходник", "Старый результат", at: 1)
        let persistence = ControlledHistoryPersistence(entries: [oldEntry])
        await persistence.failPersistCalls([1])
        let store = HistoryStore(persistence: persistence)
        await store.waitForInitialLoad()

        do {
            try await store.clear()
            XCTFail("Expected the clear write to fail")
        } catch {
            XCTAssertEqual(store.entries, [oldEntry])
        }

        await persistence.blockPersistCalls([2])
        store.retryPersistence()
        await persistence.waitForPersistCallCount(2)

        XCTAssertTrue(store.isRetryingPersistence)
        let retrySnapshot = await persistence.persistedSnapshot(forCall: 2)
        XCTAssertEqual(retrySnapshot, [])

        await persistence.releasePersistCall(2)
        await store.flushPendingPersistence()

        XCTAssertFalse(store.isRetryingPersistence)
        XCTAssertNil(store.persistenceErrorMessage)
        XCTAssertTrue(store.entries.isEmpty)
        let persistedEntries = await persistence.persistedEntries()
        XCTAssertTrue(persistedEntries.isEmpty)
    }

    func testSuccessfulRecordPersistencePreservesFailedClearRetry() async {
        let oldEntry = entry("Старый исходник", "Старый результат", at: 1)
        let persistence = ControlledHistoryPersistence(entries: [oldEntry])
        await persistence.failPersistCalls([1])
        let store = HistoryStore(persistence: persistence)
        await store.waitForInitialLoad()

        do {
            try await store.clear()
            XCTFail("Expected the clear write to fail")
        } catch {
            XCTAssertEqual(store.entries, [oldEntry])
        }

        store.record(
            source: "Новый исходник",
            result: "Новый результат",
            createdAt: Date(timeIntervalSince1970: 2)
        )
        await store.flushPendingPersistence()
        XCTAssertNotNil(store.persistenceErrorMessage)

        store.retryPersistence()
        await store.flushPendingPersistence()

        let retrySnapshot = await persistence.persistedSnapshot(forCall: 3)
        XCTAssertEqual(retrySnapshot.map(\.source), ["Новый исходник"])
        XCTAssertEqual(store.entries.map(\.source), ["Новый исходник"])
        let persistedSources = await persistence.persistedEntries().map(\.source)
        XCTAssertEqual(persistedSources, ["Новый исходник"])
        XCTAssertNil(store.persistenceErrorMessage)
    }

    func testFailedClearRetryPreservesEntryRecordedWhileClearWriteIsPending() async throws {
        let oldEntry = entry("Старый исходник", "Старый результат", at: 1)
        let newEntry = entry("Новый исходник", "Новый результат", at: 2)
        let persistence = ControlledHistoryPersistence(entries: [oldEntry])
        await persistence.blockPersistCalls([1, 2])
        await persistence.failPersistCalls([1])
        let store = HistoryStore(persistence: persistence)
        await store.waitForInitialLoad()

        let clearTask = Task {
            try await store.clear()
        }
        await persistence.waitForPersistCallCount(1)
        store.record(
            source: newEntry.source,
            result: newEntry.result,
            createdAt: newEntry.createdAt
        )
        await persistence.waitForPersistCallCount(2)

        await persistence.releasePersistCall(1)
        do {
            try await clearTask.value
            XCTFail("Expected the clear write to fail")
        } catch {
            XCTAssertEqual(store.entries.map(\.source), [newEntry.source, oldEntry.source])
            XCTAssertNotNil(store.persistenceErrorMessage)
        }

        store.retryPersistence()
        await persistence.releasePersistCall(2)
        await store.flushPendingPersistence()

        XCTAssertNil(store.persistenceErrorMessage)
        XCTAssertEqual(store.entries.map(\.source), [newEntry.source])
        let persistedSources = await persistence.persistedEntries().map(\.source)
        XCTAssertEqual(persistedSources, [newEntry.source])
    }

    func testSecondClearAfterRecordClearsNewerEntryAndKeepsLaterRecord() async throws {
        let oldEntry = entry("Старый исходник", "Старый результат", at: 1)
        let persistence = ControlledHistoryPersistence(entries: [oldEntry])
        await persistence.blockPersistCalls([1, 3])
        let store = HistoryStore(persistence: persistence)
        await store.waitForInitialLoad()

        let firstClear = Task {
            try await store.clear()
        }
        await persistence.waitForPersistCallCount(1)
        store.record(
            source: "Новый исходник",
            result: "Новый результат",
            createdAt: Date(timeIntervalSince1970: 2)
        )
        await persistence.waitForPersistCallCount(2)

        var secondClearStarted = false
        let secondClear = Task {
            secondClearStarted = true
            try await store.clear()
        }
        let secondDidStart = await waitUntil { secondClearStarted }
        XCTAssertTrue(secondDidStart, "Timed out waiting for second clear to start")
        await allowLateResultsToArrive()
        await persistence.releasePersistCall(1)
        await persistence.waitForPersistCallCount(3)

        store.record(
            source: "Последний исходник",
            result: "Последний результат",
            createdAt: Date(timeIntervalSince1970: 3)
        )
        await persistence.releasePersistCall(3)
        try await firstClear.value
        try await secondClear.value
        await store.flushPendingPersistence()

        XCTAssertEqual(store.entries.map(\.source), ["Последний исходник"])
        let persistedSources = await persistence.persistedEntries().map(\.source)
        XCTAssertEqual(persistedSources, ["Последний исходник"])
    }

    func testConcurrentClearCallsShareOnePersistenceOperation() async throws {
        let persistence = ControlledHistoryPersistence()
        await persistence.blockPersistCalls([2])
        let store = HistoryStore(persistence: persistence)
        await store.waitForInitialLoad()
        store.record(source: "Исходник", result: "Результат")
        await store.flushPendingPersistence()

        let firstClear = Task { try await store.clear() }
        await persistence.waitForPersistCallCount(2)
        var secondClearStarted = false
        let secondClear = Task {
            secondClearStarted = true
            try await store.clear()
        }
        let secondDidStart = await waitUntil { secondClearStarted }
        XCTAssertTrue(secondDidStart, "Timed out waiting for second clear to start")
        await allowLateResultsToArrive()

        let callCountWhileBlocked = await persistence.persistCallCount()
        XCTAssertEqual(callCountWhileBlocked, 2)
        await persistence.releasePersistCall(2)
        try await firstClear.value
        try await secondClear.value

        let finalCallCount = await persistence.persistCallCount()
        XCTAssertEqual(finalCallCount, 2)
        XCTAssertTrue(store.entries.isEmpty)
        let persistedEntries = await persistence.persistedEntries()
        XCTAssertTrue(persistedEntries.isEmpty)
    }

    func testRetryInFlightIsDeduplicatedAndExposesEveryTransition() async {
        let persistence = ControlledHistoryPersistence()
        await persistence.failPersistCalls([1, 2])
        let store = HistoryStore(persistence: persistence)
        await store.waitForInitialLoad()

        store.record(source: "Исходник", result: "Результат")
        await store.flushPendingPersistence()

        XCTAssertNotNil(store.persistenceErrorMessage)

        await persistence.blockPersistCalls([2])
        store.retryPersistence()
        store.retryPersistence()
        await persistence.waitForPersistCallCount(2)

        XCTAssertTrue(store.isRetryingPersistence)
        let callCountDuringRetry = await persistence.persistCallCount()
        XCTAssertEqual(callCountDuringRetry, 2)

        await persistence.releasePersistCall(2)
        await store.flushPendingPersistence()

        XCTAssertFalse(store.isRetryingPersistence)
        XCTAssertNotNil(store.persistenceErrorMessage)

        store.retryPersistence()
        await store.flushPendingPersistence()

        XCTAssertFalse(store.isRetryingPersistence)
        XCTAssertNil(store.persistenceErrorMessage)
        let persistedSources = await persistence.persistedEntries().map(\.source)
        XCTAssertEqual(persistedSources, ["Исходник"])
    }

    func testRetryAvailabilityIsDisabledWhilePersistenceIsBusy() async {
        let persistence = ControlledHistoryPersistence()
        await persistence.failPersistCalls([1, 2])
        let store = HistoryStore(persistence: persistence)
        await store.waitForInitialLoad()

        store.record(source: "Первый", result: "Результат")
        await store.flushPendingPersistence()
        XCTAssertNotNil(store.persistenceErrorMessage)
        XCTAssertTrue(store.canRetryPersistence)

        await persistence.blockPersistCalls([2])
        let changed = Mutex(false)
        withObservationTracking {
            _ = store.canRetryPersistence
        } onChange: {
            changed.withLock { $0 = true }
        }
        store.record(source: "Второй", result: "Результат")
        await persistence.waitForPersistCallCount(2)

        XCTAssertTrue(changed.withLock { $0 })
        XCTAssertFalse(store.canRetryPersistence)
        store.retryPersistence()
        store.retryPersistence()
        let callCountWhileBusy = await persistence.persistCallCount()
        XCTAssertEqual(callCountWhileBusy, 2)

        await persistence.releasePersistCall(2)
        await store.flushPendingPersistence()
        XCTAssertTrue(store.canRetryPersistence)

        store.retryPersistence()
        await store.flushPendingPersistence()

        XCTAssertFalse(store.canRetryPersistence)
        XCTAssertNil(store.persistenceErrorMessage)
        let finalCallCount = await persistence.persistCallCount()
        XCTAssertEqual(finalCallCount, 3)
    }

    func testFlushWaitsWhileClearOwesCorrectivePersistence() async throws {
        let oldEntry = entry("Старый исходник", "Старый результат", at: 1)
        let persistence = ControlledHistoryPersistence(entries: [oldEntry])
        await persistence.blockPersistCalls([1, 3])
        let store = HistoryStore(persistence: persistence)
        await store.waitForInitialLoad()

        let clearTask = Task {
            try await store.clear()
        }
        await persistence.waitForPersistCallCount(1)

        store.record(
            source: "Новый исходник",
            result: "Новый результат",
            createdAt: Date(timeIntervalSince1970: 2)
        )
        await persistence.waitForPersistCallCount(2)

        let flushCompleted = expectation(description: "Flush completed")
        var flushStarted = false
        let flushTask = Task {
            flushStarted = true
            await store.flushPendingPersistence()
            flushCompleted.fulfill()
        }
        let flushDidStart = await waitUntil { flushStarted }
        XCTAssertTrue(flushDidStart, "Timed out waiting for flush task to start")

        await persistence.releasePersistCall(1)
        await persistence.waitForPersistCallCount(3)

        let earlyResult = await XCTWaiter().fulfillment(
            of: [flushCompleted],
            timeout: 0.05
        )
        XCTAssertEqual(earlyResult, .timedOut)

        await persistence.releasePersistCall(3)
        try await clearTask.value
        await flushTask.value

        XCTAssertEqual(store.entries.map(\.source), ["Новый исходник"])
        let persistedSources = await persistence.persistedEntries().map(\.source)
        XCTAssertEqual(persistedSources, ["Новый исходник"])
    }

    func testCorrectiveClearFailureThrowsAndRetriesExactSnapshot() async {
        let oldEntry = entry("Старый исходник", "Старый результат", at: 1)
        let persistence = ControlledHistoryPersistence(entries: [oldEntry])
        await persistence.blockPersistCalls([1])
        await persistence.failPersistCalls([3])
        let store = HistoryStore(persistence: persistence)
        await store.waitForInitialLoad()

        let clearTask = Task {
            try await store.clear()
        }
        await persistence.waitForPersistCallCount(1)
        store.record(
            source: "Новый исходник",
            result: "Новый результат",
            createdAt: Date(timeIntervalSince1970: 2)
        )
        await persistence.waitForPersistCallCount(2)
        await persistence.releasePersistCall(1)

        do {
            try await clearTask.value
            XCTFail("Expected the corrective write to fail")
        } catch {
            XCTAssertEqual(store.entries.map(\.source), ["Новый исходник"])
            XCTAssertNotNil(store.persistenceErrorMessage)
        }

        await persistence.blockPersistCalls([4])
        store.retryPersistence()
        await persistence.waitForPersistCallCount(4)

        XCTAssertTrue(store.isRetryingPersistence)
        let retrySources = await persistence.persistedSnapshot(forCall: 4).map(\.source)
        XCTAssertEqual(retrySources, ["Новый исходник"])

        await persistence.releasePersistCall(4)
        await store.flushPendingPersistence()

        XCTAssertFalse(store.isRetryingPersistence)
        XCTAssertNil(store.persistenceErrorMessage)
        XCTAssertEqual(store.entries.map(\.source), ["Новый исходник"])
        let persistedSources = await persistence.persistedEntries().map(\.source)
        XCTAssertEqual(persistedSources, ["Новый исходник"])
    }

    func testHistoryFilesUseOwnerOnlyPermissionsBeforeWriteAcrossCreateReplaceAndClear() async throws {
        let fileURL = temporaryFileURL()
        let directoryURL = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: directoryURL.path
        )

        let observed = ObservedTemporaries()
        let persistence = HistoryPersistence(
            fileURL: fileURL,
            hooks: HistoryPersistenceHooks(beforeWrite: { temporaryURL in
                observed.record(temporaryURL)
            })
        )
        let store = HistoryStore(persistence: persistence)
        await store.waitForInitialLoad()

        store.record(
            source: "Исходник",
            result: "Результат",
            createdAt: Date(timeIntervalSince1970: 1)
        )
        await store.flushPendingPersistence()

        XCTAssertEqual(filePermissions(at: directoryURL), 0o700)
        XCTAssertEqual(filePermissions(at: fileURL), 0o600)
        XCTAssertEqual(try directoryContents(directoryURL), ["history.json"])
        XCTAssertEqual(observed.observations, [
            TemporaryObservation(
                directoryPath: directoryURL.path,
                filePermissions: 0o600,
                directoryPermissions: 0o700,
                byteCount: 0
            )
        ])

        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644],
            ofItemAtPath: fileURL.path
        )
        store.record(
            source: "Второй исходник",
            result: "Второй результат",
            createdAt: Date(timeIntervalSince1970: 2)
        )
        await store.flushPendingPersistence()

        XCTAssertEqual(filePermissions(at: directoryURL), 0o700)
        XCTAssertEqual(filePermissions(at: fileURL), 0o600)
        XCTAssertEqual(try directoryContents(directoryURL), ["history.json"])
        XCTAssertEqual(observed.observations.count, 2)
        XCTAssertEqual(observed.observations.last, TemporaryObservation(
            directoryPath: directoryURL.path,
            filePermissions: 0o600,
            directoryPermissions: 0o700,
            byteCount: 0
        ))
        let replacedEntries = try JSONDecoder().decode(
            [HistoryEntry].self,
            from: Data(contentsOf: fileURL)
        )
        XCTAssertEqual(
            replacedEntries.map(\.source),
            ["Второй исходник", "Исходник"]
        )

        try await store.clear()

        XCTAssertEqual(filePermissions(at: directoryURL), 0o700)
        XCTAssertEqual(filePermissions(at: fileURL), 0o600)
        XCTAssertEqual(try directoryContents(directoryURL), ["history.json"])
        XCTAssertEqual(observed.observations.count, 3)
        XCTAssertEqual(observed.observations.last, TemporaryObservation(
            directoryPath: directoryURL.path,
            filePermissions: 0o600,
            directoryPermissions: 0o700,
            byteCount: 0
        ))
        let clearedEntries = try JSONDecoder().decode(
            [HistoryEntry].self,
            from: Data(contentsOf: fileURL)
        )
        XCTAssertTrue(clearedEntries.isEmpty)
    }

    func testPersistFailureBeforeReplacementPreservesPriorHistoryAndCleansUpTemporaryFile() async throws {
        let fileURL = temporaryFileURL()
        let directoryURL = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: directoryURL.path
        )
        let oldEntry = entry("Старый исходник", "Старый результат", at: 1)
        try JSONEncoder().encode([oldEntry]).write(to: fileURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: fileURL.path
        )
        let originalData = try Data(contentsOf: fileURL)

        let observed = ObservedTemporaries()
        let persistence = HistoryPersistence(
            fileURL: fileURL,
            hooks: HistoryPersistenceHooks(
                beforeWrite: { temporaryURL in
                    observed.record(temporaryURL)
                },
                beforeReplace: { temporaryURL in
                    observed.record(temporaryURL)
                    throw InjectedHistoryFailure.beforeReplacement
                }
            )
        )
        let store = HistoryStore(persistence: persistence)
        await store.waitForInitialLoad()
        store.record(
            source: "Новый исходник",
            result: "Новый результат",
            createdAt: Date(timeIntervalSince1970: 2)
        )
        await store.flushPendingPersistence()

        XCTAssertNotNil(store.persistenceErrorMessage)
        XCTAssertEqual(try Data(contentsOf: fileURL), originalData)
        XCTAssertEqual(filePermissions(at: fileURL), 0o600)
        XCTAssertEqual(filePermissions(at: directoryURL), 0o700)
        XCTAssertEqual(try directoryContents(directoryURL), ["history.json"])
        XCTAssertEqual(observed.observations.count, 2)
        XCTAssertEqual(observed.observations[0], TemporaryObservation(
            directoryPath: directoryURL.path,
            filePermissions: 0o600,
            directoryPermissions: 0o700,
            byteCount: 0
        ))
        let beforeReplace = observed.observations[1]
        XCTAssertEqual(beforeReplace.directoryPath, directoryURL.path)
        XCTAssertEqual(beforeReplace.filePermissions, 0o600)
        XCTAssertEqual(beforeReplace.directoryPermissions, 0o700)
        XCTAssertGreaterThan(beforeReplace.byteCount, 0)

        let restored = HistoryStore(fileURL: fileURL)
        await restored.waitForInitialLoad()
        XCTAssertEqual(restored.entries, [oldEntry])
    }

    func testStaleGenerationDoesNotReplaceExistingHistory() async throws {
        let fileURL = temporaryFileURL()
        let directoryURL = fileURL.deletingLastPathComponent()
        let persistence = HistoryPersistence(fileURL: fileURL)
        let current = HistoryEntry(
            source: "Текущий исходник",
            result: "Текущий результат"
        )
        let stale = HistoryEntry(
            source: "Устаревший исходник",
            result: "Устаревший результат"
        )

        try await persistence.persist([current], generation: 2)
        try await persistence.persist([stale], generation: 1)

        let decoded = try JSONDecoder().decode(
            [HistoryEntry].self,
            from: Data(contentsOf: fileURL)
        )
        XCTAssertEqual(decoded, [current])
        XCTAssertEqual(filePermissions(at: fileURL), 0o600)
        XCTAssertEqual(filePermissions(at: directoryURL), 0o700)
    }

    func testCanClearStaysDisabledUntilInitialLoadResolves() async {
        let stored = entry("Сохранённый", "Результат", at: 1)
        let persistence = ControlledHistoryPersistence(entries: [stored])
        await persistence.failLoadCalls([1])
        let store = HistoryStore(persistence: persistence)
        await store.waitForInitialLoad()

        XCTAssertFalse(store.canClear)
        store.record(source: "Новый", result: "Готово")
        XCTAssertFalse(store.canClear)

        store.retryPersistence()
        await store.flushPendingPersistence()

        XCTAssertTrue(store.canClear)
        XCTAssertEqual(store.entries.map(\.source), ["Новый", "Сохранённый"])
    }

    func testUnreadableDirectoryAtHistoryPathFailsLoadWithoutOverwriting() async throws {
        let fileURL = temporaryFileURL()
        try FileManager.default.createDirectory(
            at: fileURL,
            withIntermediateDirectories: true
        )

        let persistence = HistoryPersistence(fileURL: fileURL)
        let loadResult = await persistence.load(maximumEntryCount: HistoryStore.maximumEntryCount)
        XCTAssertEqual(loadResult, .failed)

        let store = HistoryStore(persistence: persistence)
        await store.waitForInitialLoad()
        XCTAssertNotNil(store.persistenceErrorMessage)
        XCTAssertFalse(store.canClear)

        store.record(source: "Новый", result: "Готово")
        await store.flushPendingPersistence()
        XCTAssertNotNil(store.persistenceErrorMessage)

        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
    }

    func testSymlinkAtHistoryPathFailsLoadWithoutReadingOrOverwritingTarget() async throws {
        let fileURL = temporaryFileURL()
        let directoryURL = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
        let targetURL = directoryURL.appendingPathComponent("target.json")
        let targetEntry = entry("Секретный исходник", "Секретный результат", at: 1)
        let targetData = try JSONEncoder().encode([targetEntry])
        try targetData.write(to: targetURL)
        try FileManager.default.createSymbolicLink(at: fileURL, withDestinationURL: targetURL)

        let persistence = HistoryPersistence(fileURL: fileURL)
        let loadResult = await persistence.load(maximumEntryCount: HistoryStore.maximumEntryCount)
        XCTAssertEqual(loadResult, .failed)

        let store = HistoryStore(persistence: persistence)
        await store.waitForInitialLoad()
        XCTAssertNotNil(store.persistenceErrorMessage)
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertFalse(store.canClear)

        store.record(source: "Новый", result: "Готово")
        await store.flushPendingPersistence()
        XCTAssertNotNil(store.persistenceErrorMessage)

        XCTAssertEqual(try Data(contentsOf: targetURL), targetData)
        var linkStat = stat()
        XCTAssertEqual(lstat(fileURL.path, &linkStat), 0)
        XCTAssertEqual(linkStat.st_mode & S_IFMT, S_IFLNK)

        try FileManager.default.removeItem(at: targetURL)
        let danglingResult = await persistence.load(maximumEntryCount: HistoryStore.maximumEntryCount)
        XCTAssertEqual(danglingResult, .failed)
    }

    func testFIFOAtHistoryPathFailsLoadPromptlyWithoutBlocking() async throws {
        let fileURL = temporaryFileURL()
        let directoryURL = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
        XCTAssertEqual(mkfifo(fileURL.path, 0o600), 0)

        let persistence = HistoryPersistence(fileURL: fileURL)
        let start = ContinuousClock.now
        let loadResult = await persistence.load(maximumEntryCount: HistoryStore.maximumEntryCount)
        let elapsed = start.duration(to: .now)

        XCTAssertEqual(loadResult, .failed)
        XCTAssertLessThan(elapsed, .seconds(2))

        let store = HistoryStore(persistence: persistence)
        await store.waitForInitialLoad()
        XCTAssertNotNil(store.persistenceErrorMessage)
        XCTAssertFalse(store.canClear)

        store.record(source: "Новый", result: "Готово")
        await store.flushPendingPersistence()
        XCTAssertNotNil(store.persistenceErrorMessage)

        var fifoStat = stat()
        XCTAssertEqual(lstat(fileURL.path, &fifoStat), 0)
        XCTAssertEqual(fifoStat.st_mode & S_IFMT, S_IFIFO)
    }

    func testOversizedFileFailsLoadWithoutOverwriting() async throws {
        let fileURL = temporaryFileURL()
        let directoryURL = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
        let stored = entry("Исходник", "Результат", at: 1)
        let encoded = try JSONEncoder().encode([stored])
        try encoded.write(to: fileURL)

        let exactCapPersistence = HistoryPersistence(
            fileURL: fileURL,
            maximumFileSizeBytes: encoded.count
        )
        let exactResult = await exactCapPersistence.load(
            maximumEntryCount: HistoryStore.maximumEntryCount
        )
        XCTAssertEqual(exactResult, .loaded([stored]))

        let tightCapPersistence = HistoryPersistence(
            fileURL: fileURL,
            maximumFileSizeBytes: encoded.count - 1
        )
        let oversizedResult = await tightCapPersistence.load(
            maximumEntryCount: HistoryStore.maximumEntryCount
        )
        XCTAssertEqual(oversizedResult, .failed)

        let store = HistoryStore(persistence: tightCapPersistence)
        await store.waitForInitialLoad()
        XCTAssertNotNil(store.persistenceErrorMessage)
        XCTAssertTrue(store.entries.isEmpty)
        store.record(source: "Новый", result: "Готово")
        await store.flushPendingPersistence()
        XCTAssertEqual(try Data(contentsOf: fileURL), encoded)

        let sparseFileURL = directoryURL.appendingPathComponent("sparse-history.json")
        let fd = open(sparseFileURL.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        XCTAssertGreaterThanOrEqual(fd, 0)
        let oversizedDefaultBytes = Int64(HistoryPersistence.defaultMaximumFileSizeBytes) + 1
        XCTAssertEqual(ftruncate(fd, oversizedDefaultBytes), 0)
        XCTAssertEqual(close(fd), 0)

        let defaultCapPersistence = HistoryPersistence(fileURL: sparseFileURL)
        let sparseResult = await defaultCapPersistence.load(
            maximumEntryCount: HistoryStore.maximumEntryCount
        )
        XCTAssertEqual(sparseResult, .failed)
    }

    func testFileGrowingPastCapDuringReadFailsLoad() async throws {
        let fileURL = temporaryFileURL()
        let directoryURL = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
        let stored = entry("Исходник", "Результат", at: 1)
        let encoded = try JSONEncoder().encode([stored])
        try encoded.write(to: fileURL)

        let persistence = HistoryPersistence(
            fileURL: fileURL,
            hooks: HistoryPersistenceHooks(afterLoadStat: { url in
                guard let handle = try? FileHandle(forUpdating: url) else {
                    return
                }
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: Data(" ".utf8))
            }),
            maximumFileSizeBytes: encoded.count
        )

        let loadResult = await persistence.load(
            maximumEntryCount: HistoryStore.maximumEntryCount
        )
        XCTAssertEqual(loadResult, .failed)
    }

    func testPersistCreatesNewSupportDirectoryWithOwnerOnlyPermissions() async throws {
        let baseFileURL = temporaryFileURL()
        let nestedDirectoryURL = baseFileURL
            .deletingLastPathComponent()
            .appendingPathComponent("nested", isDirectory: true)
        let fileURL = nestedDirectoryURL.appendingPathComponent("history.json")
        let persistence = HistoryPersistence(fileURL: fileURL)
        let stored = entry("Исходник", "Результат", at: 1)

        try await persistence.persist([stored], generation: 1)

        XCTAssertEqual(filePermissions(at: baseFileURL.deletingLastPathComponent()), 0o700)
        XCTAssertEqual(filePermissions(at: nestedDirectoryURL), 0o700)
        XCTAssertEqual(filePermissions(at: fileURL), 0o600)
        let loaded = await persistence.load(maximumEntryCount: HistoryStore.maximumEntryCount)
        XCTAssertEqual(loaded, .loaded([stored]))
    }

    func testPersistDoesNotWidenReadOnlyDirectoryAndFailsCleanly() async throws {
        let fileURL = temporaryFileURL()
        let directoryURL = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o500],
            ofItemAtPath: directoryURL.path
        )
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: directoryURL.path
            )
        }
        XCTAssertEqual(filePermissions(at: directoryURL), 0o500)

        let persistence = HistoryPersistence(fileURL: fileURL)
        let stored = entry("Исходник", "Результат", at: 1)

        do {
            try await persistence.persist([stored], generation: 1)
            XCTFail("Expected persist to fail in a read-only directory")
        } catch let error as NSError {
            XCTAssertEqual(error.domain, NSPOSIXErrorDomain)
            XCTAssertEqual(error.code, Int(EACCES))
        }

        XCTAssertEqual(filePermissions(at: directoryURL), 0o500)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
    }

    func testPersistTightensPreexistingDirectoryPermissionsAndWritesOwnerOnlyHistoryFile() async throws {
        let fileURL = temporaryFileURL()
        let directoryURL = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: directoryURL.path
        )
        XCTAssertEqual(filePermissions(at: directoryURL), 0o755)

        let persistence = HistoryPersistence(fileURL: fileURL)
        let stored = entry("Исходник", "Результат", at: 1)
        try await persistence.persist([stored], generation: 1)

        XCTAssertEqual(filePermissions(at: directoryURL), 0o700)
        XCTAssertEqual(filePermissions(at: fileURL), 0o600)
        XCTAssertEqual(try directoryContents(directoryURL), ["history.json"])
        let loaded = await persistence.load(maximumEntryCount: HistoryStore.maximumEntryCount)
        XCTAssertEqual(loaded, .loaded([stored]))
    }

    func testTightenDirectoryPermissionsDoesNotFollowSymlink() throws {
        let baseDirectory = temporaryFileURL().deletingLastPathComponent()
        let targetDirectory = baseDirectory.appendingPathComponent("target", isDirectory: true)
        let symlinkDirectory = baseDirectory.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createDirectory(
            at: targetDirectory,
            withIntermediateDirectories: true
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: targetDirectory.path
        )
        try FileManager.default.createSymbolicLink(
            at: symlinkDirectory,
            withDestinationURL: targetDirectory
        )

        OwnerOnlyFileIO.tightenExistingDirectoryPermissionsIfOwned(at: symlinkDirectory)

        XCTAssertEqual(filePermissions(at: targetDirectory), 0o755)
    }

    func testOwnerOnlyFileIOWriteAllFailsWithEIOOnZeroByteWriteAndRetriesEINTR() throws {
        var zeroWriteCalls = 0
        XCTAssertThrowsError(
            try OwnerOnlyFileIO.writeAll(Data("abc".utf8), to: -1) { _, _, _ in
                zeroWriteCalls += 1
                return 0
            }
        ) { error in
            let posix = error as NSError
            XCTAssertEqual(posix.domain, NSPOSIXErrorDomain)
            XCTAssertEqual(posix.code, Int(EIO))
        }
        XCTAssertEqual(zeroWriteCalls, 1)

        var collected = Data()
        var attempts = 0
        try OwnerOnlyFileIO.writeAll(Data("hello".utf8), to: -1) { _, pointer, count in
            attempts += 1
            if attempts == 1 {
                errno = EINTR
                return -1
            }
            let chunk = min(2, count)
            collected.append(pointer.assumingMemoryBound(to: UInt8.self), count: chunk)
            return chunk
        }
        XCTAssertEqual(attempts, 4)
        XCTAssertEqual(collected, Data("hello".utf8))
    }

    func testSuccessfulInitialLoadRetryWithNoNewEntriesRestoresWithoutPersisting() async {
        let stored = entry("Сохранённый", "Результат", at: 1)
        let persistence = ControlledHistoryPersistence(entries: [stored])
        await persistence.failLoadCalls([1])
        let store = HistoryStore(persistence: persistence)
        await store.waitForInitialLoad()
        XCTAssertNotNil(store.persistenceErrorMessage)
        XCTAssertTrue(store.canRetryPersistence)

        store.retryPersistence()
        await store.flushPendingPersistence()

        XCTAssertEqual(store.entries, [stored])
        XCTAssertNil(store.persistenceErrorMessage)
        XCTAssertFalse(store.canRetryPersistence)
        let persistCount = await persistence.persistCallCount()
        XCTAssertEqual(persistCount, 0)
    }

    func testClearFailsWhileInitialLoadRetryIsInFlightWithoutOverwritingLoadedEntries() async {
        let oldEntry1 = entry("Старый исходник 1", "Старый результат 1", at: 1)
        let oldEntry2 = entry("Старый исходник 2", "Старый результат 2", at: 2)
        let persistence = ControlledHistoryPersistence(entries: [oldEntry1, oldEntry2])
        await persistence.failLoadCalls([1])
        await persistence.blockLoadCalls([2])
        let store = HistoryStore(persistence: persistence)
        await store.waitForInitialLoad()

        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertFalse(store.canClear)
        XCTAssertTrue(store.canRetryPersistence)

        store.retryPersistence()
        await persistence.waitForLoadCallCount(2)
        XCTAssertTrue(store.isRetryingPersistence)
        XCTAssertFalse(store.canClear)

        do {
            try await store.clear()
            XCTFail("Expected clear to fail while initial load retry is in flight")
        } catch {
            XCTAssertEqual(error as? HistoryStoreError, .persistenceFailed)
        }

        XCTAssertTrue(store.isRetryingPersistence)
        let persistCallsBeforeRelease = await persistence.persistCallCount()
        XCTAssertEqual(persistCallsBeforeRelease, 0)

        await persistence.releaseLoadCall(2)
        await store.flushPendingPersistence()

        XCTAssertFalse(store.isRetryingPersistence)
        XCTAssertNil(store.persistenceErrorMessage)
        XCTAssertTrue(store.canClear)
        XCTAssertEqual(store.entries, [oldEntry1, oldEntry2])
        let persisted = await persistence.persistedEntries()
        XCTAssertEqual(persisted, [oldEntry1, oldEntry2])
        let finalPersistCalls = await persistence.persistCallCount()
        XCTAssertEqual(finalPersistCalls, 0)
    }

    func testClearFailsWhileInitialLoadRetryIsInFlightWithPendingRecordedEntry() async {
        let oldEntry1 = entry("Старый исходник 1", "Старый результат 1", at: 1)
        let oldEntry2 = entry("Старый исходник 2", "Старый результат 2", at: 2)
        let persistence = ControlledHistoryPersistence(entries: [oldEntry1, oldEntry2])
        await persistence.failLoadCalls([1])
        await persistence.blockLoadCalls([2])
        let store = HistoryStore(persistence: persistence)
        await store.waitForInitialLoad()

        store.record(
            source: "Новый исходник",
            result: "Новый результат",
            createdAt: Date(timeIntervalSince1970: 3)
        )
        XCTAssertFalse(store.canClear)

        store.retryPersistence()
        await persistence.waitForLoadCallCount(2)
        XCTAssertTrue(store.isRetryingPersistence)

        do {
            try await store.clear()
            XCTFail("Expected clear to fail while initial load retry is in flight")
        } catch {
            XCTAssertEqual(error as? HistoryStoreError, .persistenceFailed)
        }

        XCTAssertTrue(store.isRetryingPersistence)
        XCTAssertEqual(store.entries.map(\.source), ["Новый исходник"])
        let persistCallsBeforeRelease = await persistence.persistCallCount()
        XCTAssertEqual(persistCallsBeforeRelease, 0)

        await persistence.releaseLoadCall(2)
        await store.flushPendingPersistence()

        XCTAssertFalse(store.isRetryingPersistence)
        XCTAssertNil(store.persistenceErrorMessage)
        XCTAssertTrue(store.canClear)
        XCTAssertEqual(
            store.entries.map(\.source),
            ["Новый исходник", "Старый исходник 1", "Старый исходник 2"]
        )
        let persistedSources = await persistence.persistedEntries().map(\.source)
        XCTAssertEqual(
            persistedSources,
            ["Новый исходник", "Старый исходник 1", "Старый исходник 2"]
        )
        let finalPersistCalls = await persistence.persistCallCount()
        XCTAssertEqual(finalPersistCalls, 1)
    }

    func testClearWaitsForInFlightRetryBeforeClearing() async throws {
        let persistence = ControlledHistoryPersistence()
        await persistence.failPersistCalls([1])
        await persistence.blockPersistCalls([2])
        let store = HistoryStore(persistence: persistence)
        await store.waitForInitialLoad()

        store.record(source: "Запись", result: "Готово")
        await store.flushPendingPersistence()
        XCTAssertTrue(store.canRetryPersistence)

        store.retryPersistence()
        await persistence.waitForPersistCallCount(2)

        var clearStarted = false
        let clearTask = Task {
            clearStarted = true
            try await store.clear()
        }
        let clearDidStart = await waitUntil { clearStarted }
        XCTAssertTrue(clearDidStart, "Timed out waiting for clear task to start")
        await allowLateResultsToArrive()
        let callsBeforeRetryRelease = await persistence.persistCallCount()
        XCTAssertEqual(callsBeforeRetryRelease, 2)

        await persistence.releasePersistCall(2)
        try await clearTask.value
        await store.flushPendingPersistence()

        XCTAssertTrue(store.entries.isEmpty)
        let persisted = await persistence.persistedEntries()
        XCTAssertTrue(persisted.isEmpty)
        let finalCallCount = await persistence.persistCallCount()
        XCTAssertEqual(finalCallCount, 3)
    }

    func testOverlappingClearsWaitForRetryAndFlushWaitsForEveryClear() async throws {
        let persistence = ControlledHistoryPersistence()
        await persistence.failPersistCalls([1])
        await persistence.blockPersistCalls([2])
        let store = HistoryStore(persistence: persistence)
        await store.waitForInitialLoad()

        store.record(source: "Запись", result: "Готово")
        await store.flushPendingPersistence()
        XCTAssertTrue(store.canRetryPersistence)

        store.retryPersistence()
        await persistence.waitForPersistCallCount(2)

        var firstClearStarted = false
        let firstClear = Task {
            firstClearStarted = true
            try await store.clear()
        }
        var secondClearStarted = false
        let secondClear = Task {
            secondClearStarted = true
            try await store.clear()
        }
        let clearsDidStart = await waitUntil { firstClearStarted && secondClearStarted }
        XCTAssertTrue(clearsDidStart, "Timed out waiting for clear tasks to start")
        await allowLateResultsToArrive()
        XCTAssertFalse(store.canRetryPersistence)

        let flushCompleted = expectation(description: "Flush completed")
        var flushStarted = false
        let flushTask = Task {
            flushStarted = true
            await store.flushPendingPersistence()
            flushCompleted.fulfill()
        }
        let flushDidStart = await waitUntil { flushStarted }
        XCTAssertTrue(flushDidStart, "Timed out waiting for flush task to start")
        let earlyResult = await XCTWaiter().fulfillment(of: [flushCompleted], timeout: 0.05)
        XCTAssertEqual(earlyResult, .timedOut)

        await persistence.releasePersistCall(2)
        try await firstClear.value
        try await secondClear.value
        await flushTask.value

        XCTAssertTrue(store.entries.isEmpty)
        let persisted = await persistence.persistedEntries()
        XCTAssertTrue(persisted.isEmpty)
        let finalCallCount = await persistence.persistCallCount()
        XCTAssertEqual(finalCallCount, 3)
    }

    func testShutdownDisablesRetryAndClearButStillFlushesPendingPersistence() async throws {
        let persistence = ControlledHistoryPersistence()
        await persistence.failPersistCalls([1])
        let store = HistoryStore(persistence: persistence)
        await store.waitForInitialLoad()
        store.record(source: "Исходник", result: "Результат")
        await store.flushPendingPersistence()
        XCTAssertTrue(store.canRetryPersistence)
        XCTAssertNotNil(store.persistenceErrorMessage)

        store.beginShutdown()
        XCTAssertTrue(store.isShuttingDown)
        XCTAssertFalse(store.canRetryPersistence)
        store.retryPersistence()
        try await store.clear()
        await store.flushPendingPersistence()
        XCTAssertEqual(store.entries.map(\.source), ["Исходник"])
        let callCount = await persistence.persistCallCount()
        XCTAssertEqual(callCount, 1)

        let blocked = ControlledHistoryPersistence()
        await blocked.blockPersistCalls([1])
        let flushingStore = HistoryStore(persistence: blocked)
        await flushingStore.waitForInitialLoad()
        flushingStore.record(source: "Новый", result: "Готово")
        await blocked.waitForPersistCallCount(1)
        flushingStore.beginShutdown()
        let flushCompleted = expectation(description: "Flush completed")
        var flushStarted = false
        let flushTask = Task {
            flushStarted = true
            await flushingStore.flushPendingPersistence()
            flushCompleted.fulfill()
        }
        let flushDidStart = await waitUntil { flushStarted }
        XCTAssertTrue(flushDidStart, "Timed out waiting for flush task to start")
        let earlyResult = await XCTWaiter().fulfillment(of: [flushCompleted], timeout: 0.05)
        XCTAssertEqual(earlyResult, .timedOut)
        await blocked.releasePersistCall(1)
        await flushTask.value
        let persistedSources = await blocked.persistedEntries().map(\.source)
        XCTAssertEqual(persistedSources, ["Новый"])
    }

    func testAcceptedClearCompletesWhenShutdownStartsDuringRetry() async throws {
        let oldEntry = entry("Старый исходник", "Старый результат", at: 1)
        let persistence = ControlledHistoryPersistence(entries: [oldEntry])
        await persistence.failPersistCalls([1])
        let store = HistoryStore(persistence: persistence)
        await store.waitForInitialLoad()

        store.record(source: "Новый исходник", result: "Новый результат")
        await store.flushPendingPersistence()
        await persistence.blockPersistCalls([2])
        store.retryPersistence()
        await persistence.waitForPersistCallCount(2)

        var clearStarted = false
        let clearTask = Task {
            clearStarted = true
            try await store.clear()
        }
        let clearDidStart = await waitUntil { clearStarted }
        XCTAssertTrue(clearDidStart, "Timed out waiting for clear task to start")
        store.beginShutdown()
        await persistence.releasePersistCall(2)
        try await clearTask.value
        await store.flushPendingPersistence()

        XCTAssertTrue(store.entries.isEmpty)
        let persistedEntries = await persistence.persistedEntries()
        XCTAssertTrue(persistedEntries.isEmpty)
    }

    func testRetryAfterCorrectiveClearWritesCurrentEntriesInsteadOfStaleSnapshot() async throws {
        let oldEntry = entry("Старый исходник", "Старый результат", at: 1)
        let newEntry = entry("Новый исходник", "Новый результат", at: 2)
        let persistence = ControlledHistoryPersistence(entries: [oldEntry])
        await persistence.blockPersistCalls([1])
        await persistence.failPersistCalls([3])
        let store = HistoryStore(persistence: persistence)
        await store.waitForInitialLoad()

        let clearTask = Task { try await store.clear() }
        await persistence.waitForPersistCallCount(1)
        store.record(
            source: newEntry.source,
            result: newEntry.result,
            createdAt: newEntry.createdAt
        )
        await persistence.waitForPersistCallCount(2)
        await persistence.releasePersistCall(1)
        do {
            try await clearTask.value
            XCTFail("Expected the corrective write to fail")
        } catch {}

        store.record(
            source: "Последний исходник",
            result: "Последний результат",
            createdAt: Date(timeIntervalSince1970: 3)
        )
        await store.flushPendingPersistence()
        XCTAssertNotNil(store.persistenceErrorMessage)
        XCTAssertTrue(store.canRetryPersistence)

        await persistence.blockPersistCalls([5])
        store.retryPersistence()
        await persistence.waitForPersistCallCount(5)
        let retrySources = await persistence.persistedSnapshot(forCall: 5).map(\.source)
        XCTAssertEqual(retrySources, ["Последний исходник", newEntry.source])
        await persistence.releasePersistCall(5)
        await store.flushPendingPersistence()
        XCTAssertNil(store.persistenceErrorMessage)
        let persistedSources = await persistence.persistedEntries().map(\.source)
        XCTAssertEqual(persistedSources, ["Последний исходник", newEntry.source])
    }

    private func temporaryFileURL() -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("RusifikatorTests-\(UUID().uuidString)", isDirectory: true)
        temporaryDirectories.append(directory)
        return directory.appendingPathComponent("history.json")
    }

    private func entry(_ source: String, _ result: String, at time: TimeInterval) -> HistoryEntry {
        HistoryEntry(
            source: source,
            result: result,
            createdAt: Date(timeIntervalSince1970: time)
        )
    }

}

private actor ControlledHistoryPersistence: HistoryPersisting {
    private var entries: [HistoryEntry]
    private var latestGeneration = 0
    private var persistCalls = 0
    private var loadCalls = 0
    private var blockedCalls: Set<Int> = []
    private var blockedLoadCalls: Set<Int> = []
    private var failingCalls: Set<Int> = []
    private var failingLoadCalls: Set<Int> = []
    private var continuations: [Int: CheckedContinuation<Void, Never>] = [:]
    private var loadContinuations: [Int: CheckedContinuation<Void, Never>] = [:]
    private var callCountWaiters: [Int: [CheckedContinuation<Void, Never>]] = [:]
    private var loadCallCountWaiters: [Int: [CheckedContinuation<Void, Never>]] = [:]
    private var snapshotsByCall: [Int: [HistoryEntry]] = [:]

    init(entries: [HistoryEntry] = []) {
        self.entries = entries
    }

    func blockPersistCalls(_ calls: Set<Int>) {
        blockedCalls = calls
    }

    func blockLoadCalls(_ calls: Set<Int>) {
        blockedLoadCalls = calls
    }

    func failPersistCalls(_ calls: Set<Int>) {
        failingCalls = calls
    }

    func failLoadCalls(_ calls: Set<Int>) {
        failingLoadCalls = calls
    }

    func waitForPersistCallCount(_ expected: Int) async {
        guard persistCalls < expected else {
            return
        }
        await withCheckedContinuation { continuation in
            callCountWaiters[expected, default: []].append(continuation)
        }
    }

    func waitForLoadCallCount(_ expected: Int) async {
        guard loadCalls < expected else {
            return
        }
        await withCheckedContinuation { continuation in
            loadCallCountWaiters[expected, default: []].append(continuation)
        }
    }

    func load(maximumEntryCount: Int) async -> HistoryLoadResult {
        loadCalls += 1
        let call = loadCalls
        resumeLoadCallCountWaiters()
        if blockedLoadCalls.contains(call) {
            await withCheckedContinuation { continuation in
                loadContinuations[call] = continuation
            }
        }
        if failingLoadCalls.remove(call) != nil {
            return .failed
        }
        return .loaded(Array(entries.prefix(maximumEntryCount)))
    }

    func persist(
        _ entries: [HistoryEntry],
        generation: Int
    ) async throws {
        persistCalls += 1
        let call = persistCalls
        snapshotsByCall[call] = entries
        resumeCallCountWaiters()
        if blockedCalls.contains(call) {
            await withCheckedContinuation { continuation in
                continuations[call] = continuation
            }
        }
        guard generation >= latestGeneration else {
            return
        }
        latestGeneration = generation
        if failingCalls.remove(call) != nil {
            throw ControlledPersistenceError.writeFailed
        }
        self.entries = entries
    }

    func releasePersistCall(_ call: Int) {
        blockedCalls.remove(call)
        continuations.removeValue(forKey: call)?.resume()
    }

    func releaseLoadCall(_ call: Int) {
        blockedLoadCalls.remove(call)
        loadContinuations.removeValue(forKey: call)?.resume()
    }

    func persistedEntries() -> [HistoryEntry] {
        entries
    }

    func persistCallCount() -> Int {
        persistCalls
    }

    func persistedSnapshot(forCall call: Int) -> [HistoryEntry] {
        snapshotsByCall[call] ?? []
    }

    private func resumeCallCountWaiters() {
        let reachedCounts = callCountWaiters.keys.filter { $0 <= persistCalls }
        for count in reachedCounts {
            callCountWaiters.removeValue(forKey: count)?.forEach {
                $0.resume()
            }
        }
    }

    private func resumeLoadCallCountWaiters() {
        let reachedCounts = loadCallCountWaiters.keys.filter { $0 <= loadCalls }
        for count in reachedCounts {
            loadCallCountWaiters.removeValue(forKey: count)?.forEach {
                $0.resume()
            }
        }
    }
}

private enum ControlledPersistenceError: Error {
    case writeFailed
}

private enum InjectedHistoryFailure: Error {
    case beforeReplacement
}

private struct TemporaryObservation: Equatable, Sendable {
    let directoryPath: String
    let filePermissions: Int?
    let directoryPermissions: Int?
    let byteCount: Int
}

private final class ObservedTemporaries: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [TemporaryObservation] = []

    func record(_ fileURL: URL) {
        let directoryURL = fileURL.deletingLastPathComponent()
        let observation = TemporaryObservation(
            directoryPath: directoryURL.path,
            filePermissions: filePermissions(at: fileURL),
            directoryPermissions: filePermissions(at: directoryURL),
            byteCount: (try? Data(contentsOf: fileURL).count) ?? -1
        )
        lock.lock()
        values.append(observation)
        lock.unlock()
    }

    var observations: [TemporaryObservation] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
}

private func filePermissions(at url: URL) -> Int? {
    guard let attributes = try? FileManager.default.attributesOfItem(
        atPath: url.path
    ) else {
        return nil
    }
    return (attributes[.posixPermissions] as? NSNumber)?.intValue
}

private func directoryContents(_ url: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
}
