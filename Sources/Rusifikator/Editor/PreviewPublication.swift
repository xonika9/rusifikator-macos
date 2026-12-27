import Foundation

final class PreviewPublication: @unchecked Sendable {
    private static let deliveryInterval: Duration = .milliseconds(100)
    private let lock = NSLock()
    private var latest: String?
    private var accumulated = ""
    private var hasPendingDelta = false
    private var delivery: Task<Void, Never>?
    private var closed = false
    private let clock: any NetworkClock
    private let publish: @MainActor @Sendable (String) -> Void

    init(clock: any NetworkClock = ContinuousNetworkClock(), publish: @escaping @MainActor @Sendable (String) -> Void) {
        self.clock = clock
        self.publish = publish
    }

    func receive(_ text: String) {
        lock.withLock {
            guard !closed else { return }
            latest = text
            startDeliveryLocked()
        }
    }

    /// Appends an incremental delta and publishes the accumulated snapshot on
    /// the delivery tick, avoiding a full-string copy for every received chunk.
    func receiveDelta(_ delta: String) {
        guard !delta.isEmpty else { return }
        lock.withLock {
            guard !closed else { return }
            accumulated.append(delta)
            hasPendingDelta = true
            startDeliveryLocked()
        }
    }

    private func startDeliveryLocked() {
        guard delivery == nil else { return }
        delivery = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                guard self.deliverLatest() else { break }
                do { try await self.clock.sleep(until: self.clock.now.advanced(by: Self.deliveryInterval)) }
                catch { break }
                let hasMore = self.lock.withLock { () -> Bool in
                    if (self.latest != nil || self.hasPendingDelta) && !self.closed { return true }
                    self.delivery = nil
                    return false
                }
                if !hasMore { return }
            }
            self.lock.withLock { self.delivery = nil }
        }
    }

    @MainActor
    private func deliverLatest() -> Bool {
        let value = lock.withLock { () -> String? in
            guard !closed else { return nil }
            if let pending = latest {
                latest = nil
                return pending
            }
            guard hasPendingDelta else { return nil }
            hasPendingDelta = false
            return accumulated
        }
        guard let value else { return false }
        publish(value)
        return true
    }

    func cancel() {
        let task = lock.withLock { () -> Task<Void, Never>? in
            closed = true
            latest = nil
            accumulated = ""
            hasPendingDelta = false
            let task = delivery
            delivery = nil
            return task
        }
        task?.cancel()
    }
}
