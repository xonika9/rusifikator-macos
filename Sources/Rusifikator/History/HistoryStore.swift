import Darwin
import Foundation
import Observation

struct HistoryEntry: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let source: String
    let result: String
    let createdAt: Date

    init(
        id: UUID = UUID(),
        source: String,
        result: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.source = source
        self.result = result
        self.createdAt = createdAt
    }
}

@MainActor
protocol HistoryRecording: AnyObject {
    func record(source: String, result: String)
}

enum HistoryLoadResult: Equatable, Sendable {
    case loaded([HistoryEntry])
    case missing
    case corrupted
    case failed
}

protocol HistoryPersisting: Sendable {
    func load(maximumEntryCount: Int) async -> HistoryLoadResult
    func persist(_ entries: [HistoryEntry], generation: Int) async throws
}

@Observable
@MainActor
final class HistoryStore: HistoryRecording {
    static let maximumEntryCount = 5

    private enum PersistenceOutcome: Equatable, Sendable {
        case success
        case failure
    }

    private enum RetryIntent {
        case load
        case persist(snapshot: [HistoryEntry])
        case clearInitial(
            snapshot: [HistoryEntry],
            clearedEntryIDs: Set<HistoryEntry.ID>
        )
        case clearCorrective(snapshot: [HistoryEntry])
    }

    private struct TrackedOperation {
        let id: Int
        let task: Task<PersistenceOutcome, Never>
        let clearedEntryIDs: Set<HistoryEntry.ID>?
    }

    private(set) var entries: [HistoryEntry]
    private(set) var isLoading = true
    private(set) var persistenceErrorMessage: String?
    private(set) var isRetryingPersistence = false

    @ObservationIgnored
    private let persistence: any HistoryPersisting

    @ObservationIgnored
    private var initialLoadTask: Task<Void, Never>?

    @ObservationIgnored
    private var initialLoadResolved = false

    @ObservationIgnored
    private var persistenceGeneration = 0

    @ObservationIgnored
    private var pendingPersistenceTask: Task<PersistenceOutcome, Never>?

    @ObservationIgnored
    private var retryIntent: RetryIntent?

    @ObservationIgnored
    private var activeClearOperation: TrackedOperation?

    @ObservationIgnored
    private var activeRetryOperation: TrackedOperation?

    @ObservationIgnored
    private var nextOperationID = 0

    convenience init(
        fileURL: URL? = nil,
        fileManager: FileManager = .default
    ) {
        let resolvedFileURL = fileURL ?? Self.defaultFileURL(fileManager: fileManager)
        self.init(
            persistence: HistoryPersistence(fileURL: resolvedFileURL)
        )
    }

    init(persistence: any HistoryPersisting) {
        self.persistence = persistence
        self.entries = []
        startInitialLoad()
    }

    private func startInitialLoad() {
        initialLoadTask = Task { [weak self] in
            guard let self else {
                return
            }
            let result = await persistence.load(
                maximumEntryCount: Self.maximumEntryCount
            )
            switch result {
            case let .loaded(loaded):
                finishInitialLoad(loaded)
            case .missing, .corrupted:
                finishInitialLoad([])
            case .failed:
                isLoading = false
                markPersistenceFailure(.load)
            }
        }
    }

    private func finishInitialLoad(_ loaded: [HistoryEntry]) {
        initialLoadResolved = true
        let pendingEntries = entries
        entries = Self.mergedEntries(
            pendingEntries,
            loaded
        )
        isLoading = false
        if !pendingEntries.isEmpty {
            persistInBackground()
        }
    }

    func record(source: String, result: String) {
        record(source: source, result: result, createdAt: Date())
    }

    func record(
        source: String,
        result: String,
        createdAt: Date
    ) {
        entries.insert(
            HistoryEntry(
                source: source,
                result: result,
                createdAt: createdAt
            ),
            at: 0
        )
        if entries.count > Self.maximumEntryCount {
            entries.removeLast(entries.count - Self.maximumEntryCount)
        }
        if !isLoading, initialLoadResolved {
            persistInBackground()
        }
    }

    func clear() async throws {
        await initialLoadTask?.value
        let clearedEntryIDs = Set(entries.map(\.id))
        while true {
            if let activeClearOperation {
                if activeClearOperation.clearedEntryIDs == clearedEntryIDs {
                    guard await activeClearOperation.task.value == .success else {
                        throw HistoryStoreError.persistenceFailed
                    }
                    return
                }
                _ = await activeClearOperation.task.value
                continue
            }
            if let activeRetryOperation {
                _ = await activeRetryOperation.task.value
                continue
            }
            guard initialLoadResolved else {
                throw HistoryStoreError.persistenceFailed
            }

            let operation = startClearOperation(clearedEntryIDs: clearedEntryIDs)
            let outcome = await operation.task.value
            guard outcome == .success else {
                throw HistoryStoreError.persistenceFailed
            }
            return
        }
    }

    func flushPendingPersistence() async {
        await initialLoadTask?.value
        while true {
            if let clearTask = activeClearOperation?.task {
                _ = await clearTask.value
                continue
            }
            if let retryTask = activeRetryOperation?.task {
                _ = await retryTask.value
                continue
            }

            let generation = persistenceGeneration
            let task = pendingPersistenceTask
            _ = await task?.value
            guard activeClearOperation == nil,
                  activeRetryOperation == nil,
                  generation == persistenceGeneration
            else {
                continue
            }
            return
        }
    }

    func waitForInitialLoad() async {
        await initialLoadTask?.value
    }

    func retryPersistence() {
        guard !isLoading,
              let retryIntent,
              pendingPersistenceTask == nil || hasPendingClearRetry,
              activeClearOperation == nil,
              activeRetryOperation == nil
        else {
            return
        }
        isRetryingPersistence = true
        nextOperationID += 1
        let operationID = nextOperationID
        let task = Task { [weak self] in
            guard let self else {
                return PersistenceOutcome.failure
            }
            let outcome = await self.performRetry(retryIntent)
            self.finishRetryOperation(id: operationID)
            return outcome
        }
        activeRetryOperation = TrackedOperation(
            id: operationID,
            task: task,
            clearedEntryIDs: nil
        )
    }

    private func persistInBackground() {
        persistenceGeneration += 1
        let generation = persistenceGeneration
        startPersistence(
            entries,
            generation: generation,
            managesFailureState: true
        )
    }

    @discardableResult
    private func startPersistence(
        _ snapshot: [HistoryEntry],
        generation: Int,
        managesFailureState: Bool
    ) -> Task<PersistenceOutcome, Never> {
        let persistence = persistence
        let task = Task { [weak self] in
            let outcome: PersistenceOutcome
            do {
                try await persistence.persist(
                    snapshot,
                    generation: generation
                )
                outcome = .success
            } catch {
                outcome = .failure
            }
            self?.finishPersistence(
                outcome,
                generation: generation,
                snapshot: snapshot,
                managesFailureState: managesFailureState
            )
            return outcome
        }
        pendingPersistenceTask = task
        return task
    }

    private func finishPersistence(
        _ outcome: PersistenceOutcome,
        generation: Int,
        snapshot: [HistoryEntry],
        managesFailureState: Bool
    ) {
        guard generation == persistenceGeneration else {
            return
        }
        pendingPersistenceTask = nil
        guard managesFailureState else {
            return
        }
        switch outcome {
        case .success:
            if !hasPendingClearRetry {
                clearPersistenceFailure()
            }
        case .failure:
            if !hasPendingClearRetry {
                markPersistenceFailure(.persist(snapshot: snapshot))
            }
        }
    }

    private var hasPendingClearRetry: Bool {
        switch retryIntent {
        case .clearInitial, .clearCorrective:
            true
        case .load, .persist, nil:
            false
        }
    }

    private func startClearOperation(
        clearedEntryIDs: Set<HistoryEntry.ID>
    ) -> TrackedOperation {
        nextOperationID += 1
        let operationID = nextOperationID
        let task = Task { [weak self] in
            guard let self else {
                return PersistenceOutcome.failure
            }
            let outcome = await self.performClear(
                initialSnapshot: [],
                clearedEntryIDs: clearedEntryIDs
            )
            self.finishClearOperation(id: operationID)
            return outcome
        }
        let operation = TrackedOperation(
            id: operationID,
            task: task,
            clearedEntryIDs: clearedEntryIDs
        )
        activeClearOperation = operation
        return operation
    }

    private func finishClearOperation(id: Int) {
        guard activeClearOperation?.id == id else {
            return
        }
        activeClearOperation = nil
    }

    private func finishRetryOperation(id: Int) {
        guard activeRetryOperation?.id == id else {
            return
        }
        activeRetryOperation = nil
        isRetryingPersistence = false
    }

    private func performRetry(_ intent: RetryIntent) async -> PersistenceOutcome {
        switch intent {
        case .load:
            return await performInitialLoadRetry()

        case let .persist(snapshot):
            return await performPersistenceRetry(initialSnapshot: snapshot)

        case let .clearInitial(snapshot, clearedEntryIDs):
            return await performClear(
                initialSnapshot: snapshot,
                clearedEntryIDs: clearedEntryIDs
            )

        case let .clearCorrective(snapshot):
            return await performClearCorrection(initialSnapshot: snapshot)
        }
    }

    private func performInitialLoadRetry() async -> PersistenceOutcome {
        let result = await persistence.load(
            maximumEntryCount: Self.maximumEntryCount
        )
        let loaded: [HistoryEntry]
        switch result {
        case let .loaded(entries):
            loaded = entries
        case .missing, .corrupted:
            loaded = []
        case .failed:
            markPersistenceFailure(.load)
            return .failure
        }

        initialLoadResolved = true
        let pendingEntries = entries
        entries = Self.mergedEntries(pendingEntries, loaded)
        guard !pendingEntries.isEmpty else {
            clearPersistenceFailure()
            return .success
        }
        return await performConvergingWrite(initialSnapshot: entries) {
            .persist(snapshot: $0)
        }
    }

    private func performPersistenceRetry(
        initialSnapshot: [HistoryEntry]
    ) async -> PersistenceOutcome {
        await performConvergingWrite(initialSnapshot: initialSnapshot) {
            .persist(snapshot: $0)
        }
    }

    private func performClear(
        initialSnapshot: [HistoryEntry],
        clearedEntryIDs: Set<HistoryEntry.ID>
    ) async -> PersistenceOutcome {
        let (outcome, generation) = await performManagedWrite(initialSnapshot)
        guard outcome == .success else {
            markPersistenceFailure(
                .clearInitial(
                    snapshot: initialSnapshot,
                    clearedEntryIDs: clearedEntryIDs
                )
            )
            return .failure
        }

        entries.removeAll { clearedEntryIDs.contains($0.id) }
        guard generation != persistenceGeneration || !entries.isEmpty else {
            clearPersistenceFailure()
            return .success
        }
        return await performClearCorrection(initialSnapshot: entries)
    }

    private func performClearCorrection(
        initialSnapshot: [HistoryEntry]
    ) async -> PersistenceOutcome {
        await performConvergingWrite(initialSnapshot: initialSnapshot) {
            .clearCorrective(snapshot: $0)
        }
    }

    private func performConvergingWrite(
        initialSnapshot: [HistoryEntry],
        retryIntent: ([HistoryEntry]) -> RetryIntent
    ) async -> PersistenceOutcome {
        var snapshot = initialSnapshot
        while true {
            let (outcome, generation) = await performManagedWrite(snapshot)
            guard outcome == .success else {
                if generation == persistenceGeneration {
                    markPersistenceFailure(retryIntent(snapshot))
                }
                return .failure
            }
            guard generation != persistenceGeneration || snapshot != entries else {
                clearPersistenceFailure()
                return .success
            }
            snapshot = entries
        }
    }

    private func performManagedWrite(
        _ snapshot: [HistoryEntry]
    ) async -> (PersistenceOutcome, Int) {
        persistenceGeneration += 1
        let generation = persistenceGeneration
        pendingPersistenceTask?.cancel()
        let outcome = await startPersistence(
            snapshot,
            generation: generation,
            managesFailureState: false
        ).value
        return (outcome, generation)
    }

    private func markPersistenceFailure(_ intent: RetryIntent) {
        retryIntent = intent
        switch intent {
        case .load:
            persistenceErrorMessage =
                "Не удалось загрузить историю. Проверь доступ к диску и повтори загрузку."
        case .persist, .clearInitial, .clearCorrective:
            persistenceErrorMessage =
                "Не удалось сохранить изменения истории. Проверь доступ к диску и повтори сохранение."
        }
    }

    private func clearPersistenceFailure() {
        retryIntent = nil
        persistenceErrorMessage = nil
    }

    private static func mergedEntries(
        _ first: [HistoryEntry],
        _ second: [HistoryEntry]
    ) -> [HistoryEntry] {
        var seen = Set<HistoryEntry.ID>()
        var merged: [HistoryEntry] = []
        for entry in first + second where seen.insert(entry.id).inserted {
            merged.append(entry)
            if merged.count == maximumEntryCount {
                break
            }
        }
        return merged
    }

    private static func defaultFileURL(fileManager: FileManager) -> URL {
        let applicationSupport = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? fileManager.temporaryDirectory

        return applicationSupport
            .appendingPathComponent("Rusifikator", isDirectory: true)
            .appendingPathComponent("history.json")
    }
}

private enum HistoryStoreError: LocalizedError {
    case persistenceFailed

    var errorDescription: String? {
        "Не удалось сохранить историю на диске."
    }
}

struct HistoryPersistenceHooks: Sendable {
    var beforeWrite: (@Sendable (URL) throws -> Void)?
    var beforeReplace: (@Sendable (URL) throws -> Void)?
}

actor HistoryPersistence: HistoryPersisting {
    private let fileURL: URL
    private let hooks: HistoryPersistenceHooks
    private let fileManager = FileManager.default
    private var latestGeneration = 0

    init(
        fileURL: URL,
        hooks: HistoryPersistenceHooks = HistoryPersistenceHooks()
    ) {
        self.fileURL = fileURL
        self.hooks = hooks
    }

    func load(maximumEntryCount: Int) -> HistoryLoadResult {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            let nsError = error as NSError
            if nsError.domain == NSCocoaErrorDomain,
               nsError.code == NSFileReadNoSuchFileError {
                return .missing
            }
            return .failed
        }
        do {
            let decoded = try JSONDecoder().decode(
                [HistoryEntry].self,
                from: data
            )
            return .loaded(Array(decoded.prefix(maximumEntryCount)))
        } catch {
            return .corrupted
        }
    }

    func persist(
        _ entries: [HistoryEntry],
        generation: Int
    ) throws {
        try Task.checkCancellation()
        guard generation >= latestGeneration else {
            return
        }
        latestGeneration = generation

        let directoryURL = fileURL.deletingLastPathComponent()
        try fileManager.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
        try fileManager.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: directoryURL.path
        )

        let data = try JSONEncoder().encode(entries)
        let temporaryURL = directoryURL.appendingPathComponent(
            ".\(fileURL.lastPathComponent).\(UUID().uuidString).tmp"
        )
        let fileDescriptor = open(
            temporaryURL.path,
            O_WRONLY | O_CREAT | O_EXCL,
            0o600
        )
        guard fileDescriptor >= 0 else {
            throw historyPOSIXError(errno)
        }
        var openDescriptor: Int32? = fileDescriptor
        var didReplace = false
        defer {
            if let openDescriptor {
                _ = close(openDescriptor)
            }
            if !didReplace {
                _ = unlink(temporaryURL.path)
            }
        }

        guard fchmod(fileDescriptor, 0o600) == 0 else {
            throw historyPOSIXError(errno)
        }
        try hooks.beforeWrite?(temporaryURL)
        try writeData(data, to: fileDescriptor)
        guard close(fileDescriptor) == 0 else {
            let code = errno
            openDescriptor = nil
            throw historyPOSIXError(code)
        }
        openDescriptor = nil
        try hooks.beforeReplace?(temporaryURL)
        guard rename(temporaryURL.path, fileURL.path) == 0 else {
            throw historyPOSIXError(errno)
        }
        didReplace = true
    }

    private func writeData(_ data: Data, to fileDescriptor: Int32) throws {
        try data.withUnsafeBytes { buffer in
            guard let baseAddress = buffer.baseAddress else {
                return
            }
            var offset = 0
            while offset < buffer.count {
                let written = Darwin.write(
                    fileDescriptor,
                    baseAddress.advanced(by: offset),
                    buffer.count - offset
                )
                if written < 0 {
                    if errno == EINTR {
                        continue
                    }
                    throw historyPOSIXError(errno)
                }
                offset += written
            }
        }
    }
}

private func historyPOSIXError(_ code: Int32) -> NSError {
    NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: nil)
}
