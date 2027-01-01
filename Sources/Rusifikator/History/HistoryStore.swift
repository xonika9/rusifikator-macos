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
        case persist
        case clearInitial(clearedEntryIDs: Set<HistoryEntry.ID>)
        case clearCorrective
    }

    private struct TrackedOperation {
        let id: Int
        let task: Task<PersistenceOutcome, Never>
        let clearedEntryIDs: Set<HistoryEntry.ID>?
    }

    private(set) var entries: [HistoryEntry]
    private(set) var isLoading = true
    private(set) var isShuttingDown = false
    private(set) var persistenceErrorMessage: String?

    var isRetryingPersistence: Bool {
        activeRetryOperation != nil
    }

    var canClear: Bool {
        initialLoadResolved && !entries.isEmpty
    }

    @ObservationIgnored
    private let persistence: any HistoryPersisting

    @ObservationIgnored
    private var initialLoadTask: Task<Void, Never>?

    private var initialLoadResolved = false

    @ObservationIgnored
    private var persistenceGeneration = 0

    private var pendingPersistenceTask: Task<PersistenceOutcome, Never>?

    private var retryIntent: RetryIntent?

    private var activeClearOperations: [Int: Task<PersistenceOutcome, Never>] = [:]

    private var activeClearWrite: TrackedOperation?

    private var activeRetryOperation: TrackedOperation?

    @ObservationIgnored
    private var nextOperationID = 0

    convenience init(fileURL: URL? = nil) {
        let resolvedFileURL = fileURL ?? Self.defaultFileURL()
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
            guard let loaded = await loadEntries() else {
                isLoading = false
                markPersistenceFailure(.load)
                return
            }
            finishInitialLoad(loaded)
        }
    }

    private func loadEntries() async -> [HistoryEntry]? {
        let result = await persistence.load(
            maximumEntryCount: Self.maximumEntryCount
        )
        switch result {
        case let .loaded(loaded):
            return loaded
        case .missing, .corrupted:
            return []
        case .failed:
            return nil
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
        if initialLoadResolved {
            persistInBackground()
        }
    }

    func clear() async throws {
        guard !isShuttingDown else { return }
        nextOperationID += 1
        let operationID = nextOperationID
        let task = Task { [weak self] in
            guard let self else {
                return PersistenceOutcome.failure
            }
            let outcome = await self.performClearRequest()
            self.finishClearOperation(id: operationID)
            return outcome
        }
        activeClearOperations[operationID] = task
        let outcome = await task.value
        guard outcome == .success else {
            throw HistoryStoreError.persistenceFailed
        }
    }

    private func performClearRequest() async -> PersistenceOutcome {
        await initialLoadTask?.value
        let clearedEntryIDs = Set(entries.map(\.id))
        while true {
            if let activeClearWrite {
                if activeClearWrite.clearedEntryIDs == clearedEntryIDs {
                    return await activeClearWrite.task.value
                }
                _ = await activeClearWrite.task.value
                continue
            }
            if let activeRetryOperation {
                _ = await activeRetryOperation.task.value
                continue
            }
            guard initialLoadResolved else {
                return .failure
            }

            let operation = startClearOperation(clearedEntryIDs: clearedEntryIDs)
            return await operation.task.value
        }
    }

    func flushPendingPersistence() async {
        await initialLoadTask?.value
        while true {
            if let clearTask = activeClearOperations.values.first {
                _ = await clearTask.value
                continue
            }
            if let clearWriteTask = activeClearWrite?.task {
                _ = await clearWriteTask.value
                continue
            }
            if let retryTask = activeRetryOperation?.task {
                _ = await retryTask.value
                continue
            }

            let generation = persistenceGeneration
            let task = pendingPersistenceTask
            _ = await task?.value
            guard activeClearOperations.isEmpty,
                  activeClearWrite == nil,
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

    func beginShutdown() {
        isShuttingDown = true
    }

    var canRetryPersistence: Bool {
        !isShuttingDown
            && !isLoading
            && retryIntent != nil
            && (pendingPersistenceTask == nil || hasPendingClearRetry)
            && activeClearOperations.isEmpty
            && activeClearWrite == nil
            && activeRetryOperation == nil
    }

    func retryPersistence() {
        guard !isShuttingDown, canRetryPersistence, let retryIntent else {
            return
        }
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
        managesFailureState: Bool
    ) {
        guard generation == persistenceGeneration else {
            return
        }
        pendingPersistenceTask = nil
        guard managesFailureState, !hasPendingClearRetry else {
            return
        }
        switch outcome {
        case .success:
            clearPersistenceFailure()
        case .failure:
            markPersistenceFailure(.persist)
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
                clearedEntryIDs: clearedEntryIDs
            )
            self.finishClearWrite(id: operationID)
            return outcome
        }
        let operation = TrackedOperation(
            id: operationID,
            task: task,
            clearedEntryIDs: clearedEntryIDs
        )
        activeClearWrite = operation
        return operation
    }

    private func finishClearWrite(id: Int) {
        guard activeClearWrite?.id == id else {
            return
        }
        activeClearWrite = nil
    }

    private func finishClearOperation(id: Int) {
        activeClearOperations[id] = nil
    }

    private func finishRetryOperation(id: Int) {
        guard activeRetryOperation?.id == id else {
            return
        }
        activeRetryOperation = nil
    }

    private func performRetry(_ intent: RetryIntent) async -> PersistenceOutcome {
        switch intent {
        case .load:
            return await performInitialLoadRetry()

        case .persist:
            return await performPersistenceRetry()

        case let .clearInitial(clearedEntryIDs):
            return await performClear(clearedEntryIDs: clearedEntryIDs)

        case .clearCorrective:
            return await performClearCorrection()
        }
    }

    private func performInitialLoadRetry() async -> PersistenceOutcome {
        guard let loaded = await loadEntries() else {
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
        return await performPersistenceRetry()
    }

    private func performPersistenceRetry() async -> PersistenceOutcome {
        await performConvergingWrite { .persist }
    }

    private func performClear(
        clearedEntryIDs: Set<HistoryEntry.ID>
    ) async -> PersistenceOutcome {
        let survivingEntries = entries.filter { !clearedEntryIDs.contains($0.id) }
        let (outcome, generation) = await performManagedWrite(survivingEntries)
        guard outcome == .success else {
            markPersistenceFailure(
                .clearInitial(clearedEntryIDs: clearedEntryIDs)
            )
            return .failure
        }

        entries.removeAll { clearedEntryIDs.contains($0.id) }
        guard generation != persistenceGeneration || entries != survivingEntries else {
            clearPersistenceFailure()
            return .success
        }
        return await performClearCorrection()
    }

    private func performClearCorrection() async -> PersistenceOutcome {
        await performConvergingWrite { .clearCorrective }
    }

    private func performConvergingWrite(
        retryIntent: () -> RetryIntent
    ) async -> PersistenceOutcome {
        var snapshot = entries
        while true {
            let (outcome, generation) = await performManagedWrite(snapshot)
            guard outcome == .success else {
                if generation == persistenceGeneration {
                    markPersistenceFailure(retryIntent())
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

    private static func defaultFileURL() -> URL {
        AppStorageDirectory.url()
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
    var afterLoadStat: (@Sendable (URL) -> Void)?
}

actor HistoryPersistence: HistoryPersisting {
    static let defaultMaximumFileSizeBytes = 64 * 1024 * 1024

    private enum FileReadOutcome {
        case loaded(Data)
        case missing
        case failed
    }

    private let fileURL: URL
    private let hooks: HistoryPersistenceHooks
    private let maximumFileSizeBytes: Int
    private let fileManager = FileManager.default
    private var latestGeneration = 0

    init(
        fileURL: URL,
        hooks: HistoryPersistenceHooks = HistoryPersistenceHooks(),
        maximumFileSizeBytes: Int = HistoryPersistence.defaultMaximumFileSizeBytes
    ) {
        self.fileURL = fileURL
        self.hooks = hooks
        self.maximumFileSizeBytes = max(0, maximumFileSizeBytes)
    }

    func load(maximumEntryCount: Int) -> HistoryLoadResult {
        let data: Data
        switch readRegularFile(at: fileURL) {
        case let .loaded(loadedData):
            data = loadedData
        case .missing:
            return .missing
        case .failed:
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

    private func readRegularFile(at url: URL) -> FileReadOutcome {
        url.withUnsafeFileSystemRepresentation { path in
            guard let path else {
                return .failed
            }

            var fileDescriptor: Int32 = -1
            while true {
                fileDescriptor = Darwin.open(
                    path,
                    O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK
                )
                if fileDescriptor >= 0 {
                    break
                }
                let openErrno = errno
                if openErrno == EINTR {
                    continue
                }
                return openErrno == ENOENT ? .missing : .failed
            }
            defer {
                _ = Darwin.close(fileDescriptor)
            }

            var fileStat = stat()
            guard Darwin.fstat(fileDescriptor, &fileStat) == 0 else {
                return .failed
            }
            guard (fileStat.st_mode & S_IFMT) == S_IFREG else {
                return .failed
            }
            guard fileStat.st_size >= 0,
                  fileStat.st_size <= Int64(maximumFileSizeBytes) else {
                return .failed
            }

            hooks.afterLoadStat?(url)

            let expectedSize = Int(fileStat.st_size)
            var data = Data()
            if expectedSize > 0 {
                data.reserveCapacity(expectedSize)
            }

            let chunkSize = 64 * 1024
            var buffer = [UInt8](repeating: 0, count: chunkSize)

            while true {
                let remaining = maximumFileSizeBytes - data.count
                // Request up to remaining + 1 bytes so growth past the cap after fstat
                // is detected even after reading exactly maximumFileSizeBytes.
                let bytesToRead = remaining >= chunkSize ? chunkSize : remaining + 1
                let (bytesRead, readErrno): (Int, Int32) = buffer.withUnsafeMutableBytes { rawBuffer in
                    guard let baseAddress = rawBuffer.baseAddress else {
                        return (-1, EINVAL)
                    }
                    let count = Darwin.read(fileDescriptor, baseAddress, bytesToRead)
                    return (count, count < 0 ? errno : 0)
                }
                if bytesRead < 0 {
                    if readErrno == EINTR {
                        continue
                    }
                    return .failed
                }
                if bytesRead == 0 {
                    break
                }
                if bytesRead > remaining {
                    return .failed
                }
                data.append(contentsOf: buffer[0..<bytesRead])
            }

            return .loaded(data)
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
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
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
