import Foundation

/// The switch between the person and Estela. Read synchronously right before every action, so a stop
/// or a hand on the mouse takes effect even with an action already decided.
final class RunControl: @unchecked Sendable {
    enum State { case running, paused, stopped }
    // Unchecked: every access to the state goes through `lock`.
    private let lock = NSLock()
    private var state = State.running
    private var waiters: [CheckedContinuation<Void, Never>] = []
    /// While Estela waits for the person (an approval, an answer, a password), their hands are welcome.
    private var yielding = 0
    /// Counts takeovers, so a step can tell that the screen changed hands while it waited.
    private var takeovers = 0

    var takeoverCount: Int { lock.withLock { takeovers } }
    var isStopped: Bool { lock.withLock { state == .stopped } }
    var isPaused: Bool { lock.withLock { state == .paused } }

    /// The person acted. True when it pauses a run that was working.
    func personActed() -> Bool {
        lock.withLock { guard state == .running, yielding == 0 else { return false }; state = .paused; takeovers += 1; return true }
    }
    func pause() { lock.withLock { if state == .running { state = .paused; takeovers += 1 } } }
    /// `announce` runs only if it was paused, and before anything moves: afterwards the run may already be over.
    func resume(_ announce: () -> Void = {}) { change(to: .running, if: { $0 == .paused }, announce) }
    func stop() { change(to: .stopped, if: { $0 != .stopped }) }
    private func change(to new: State, if allowed: (State) -> Bool, _ announce: () -> Void = {}) {
        let waiting: [CheckedContinuation<Void, Never>] = lock.withLock {
            guard allowed(state) else { return [] }
            announce(); state = new; defer { waiters = [] }; return waiters
        }
        waiting.forEach { $0.resume() }
    }

    /// Throws when stopped. Call it immediately before acting, with nothing asynchronous in between.
    func check() throws { if lock.withLock({ state != .running }) { throw Interrupted() } }
    struct Interrupted: Error {}

    /// Suspends while paused; throws `CancellationError` once stopped.
    func waitUntilRunning() async throws {
        await withCheckedContinuation { continuation in
            let ready = lock.withLock { if state == .paused { waiters.append(continuation); return false }; return true }
            if ready { continuation.resume() }
        }
        if isStopped { throw CancellationError() }
    }
    func beginYielding() { lock.withLock { yielding += 1 } }
    func endYielding() { lock.withLock { yielding -= 1 } }
}

/// Waits for a value the person gives later, or nil when the run stops first.
final class Reply<Value: Sendable>: @unchecked Sendable {
    // Unchecked: every access to the state goes through `lock`.
    private let lock = NSLock()
    private var value: Value??
    private var waiter: CheckedContinuation<Value?, Never>?

    func give(_ new: Value?) {
        let waiting: CheckedContinuation<Value?, Never>? = lock.withLock {
            guard value == nil else { return nil }
            value = .some(new); defer { waiter = nil }; return waiter
        }
        waiting?.resume(returning: new)
    }
    func wait() async -> Value? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let ready: Value?? = lock.withLock { if value == nil { waiter = continuation }; return value }
                if let ready { continuation.resume(returning: ready) }
            }
        } onCancel: { give(nil) }
    }
}
