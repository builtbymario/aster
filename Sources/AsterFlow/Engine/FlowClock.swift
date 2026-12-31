import Foundation

/// Time as Estela uses it: to measure and to give up waiting. Tests bring their own.
public protocol FlowClock: Sendable {
    /// Time since an arbitrary origin; never goes back.
    func now() -> Duration
    func sleep(for duration: Duration) async throws
}

public struct SystemFlowClock: FlowClock {
    private let origin = ContinuousClock.now
    public init() {}
    public func now() -> Duration { origin.duration(to: .now) }
    public func sleep(for duration: Duration) async throws { try await Task.sleep(for: duration) }
}

/// Wakes whoever waits for something to change, or for the time to run out.
final class ChangeSignal: @unchecked Sendable {
    // Unchecked: every access to the state goes through `lock`.
    private let lock = NSLock()
    private var generation = 0
    private var waiters: [Int: CheckedContinuation<Void, Never>] = [:]
    private var nextWaiter = 0

    var current: Int { lock.withLock { generation } }
    func fire() {
        let waiting = lock.withLock { generation += 1; defer { waiters = [:] }; return Array(waiters.values) }
        for waiter in waiting { waiter.resume() }
    }
    /// Returns when something fired after `seen`, when the time is over or when the task is cancelled.
    func wait(after seen: Int, atMost limit: Duration, clock: any FlowClock) async {
        guard limit > .zero else { return }
        let id = lock.withLock { nextWaiter += 1; return nextWaiter }
        var timer: Task<Void, Never>?
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let now = lock.withLock { if generation != seen || Task.isCancelled { return true }; waiters[id] = continuation; return false }
                // The time starts once somebody is waiting, or its end could go unnoticed.
                if now { continuation.resume() } else { timer = Task { try? await clock.sleep(for: limit); wake(id) } }
            }
        } onCancel: { wake(id) }
        timer?.cancel()
    }
    private func wake(_ id: Int) { lock.withLock { waiters.removeValue(forKey: id) }?.resume() }
}
