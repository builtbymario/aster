import AsterKit
import Foundation

/// Sends store changes to any number of listeners. Each listener keeps only the distinct changes it
/// has not read yet, so a burst of writes becomes one event and a slow listener never holds a writer.
final class ChangeHub: @unchecked Sendable {
    // `listeners` and `finished` are only touched while holding `lock`.
    private struct Weak { weak var listener: ChangeListener? }
    private let lock = NSLock()
    private var listeners: [Weak] = []
    private var finished = false

    /// Listening starts now, not when the stream is first read. Dropping the stream ends it.
    func stream() -> AsyncStream<StoreChange> {
        let listener = ChangeListener()
        let live = lock.withLock {
            listeners.removeAll { $0.listener == nil }
            if !finished { listeners.append(Weak(listener: listener)) }
            return !finished
        }
        if !live { listener.finish() }
        return AsyncStream(unfolding: { await listener.next() }, onCancel: { listener.finish() })
    }
    func send(_ changes: [StoreChange]) {
        guard !changes.isEmpty else { return }
        for listener in lock.withLock({ listeners.compactMap(\.listener) }) { listener.receive(changes) }
    }
    func finish() {
        let all = lock.withLock { finished = true; defer { listeners = [] }; return listeners.compactMap(\.listener) }
        for listener in all { listener.finish() }
    }
}

final class ChangeListener: @unchecked Sendable {
    // Every field is only touched while holding `lock`.
    private let lock = NSLock()
    private var queue: [StoreChange] = []
    private var read = 0
    private var queued: Set<StoreChange> = []
    private var waiters: [CheckedContinuation<StoreChange?, Never>] = []
    private var finished = false

    func receive(_ changes: [StoreChange]) {
        lock.lock()
        for change in changes where !finished && queued.insert(change).inserted { queue.append(change) }
        var ready: [(CheckedContinuation<StoreChange?, Never>, StoreChange)] = []
        while !waiters.isEmpty, let change = pop() { ready.append((waiters.removeFirst(), change)) }
        lock.unlock()
        for (waiter, change) in ready { waiter.resume(returning: change) }
    }
    func next() async -> StoreChange? {
        await withCheckedContinuation { continuation in
            lock.lock()
            let change = pop()
            if change == nil, !finished { waiters.append(continuation); lock.unlock(); return }
            lock.unlock()
            continuation.resume(returning: change)
        }
    }
    func finish() {
        lock.lock()
        finished = true; queue = []; read = 0; queued = []
        let ended = waiters; waiters = []
        lock.unlock()
        for waiter in ended { waiter.resume(returning: nil) }
    }
    private func pop() -> StoreChange? {
        guard read < queue.count else { return nil }
        let change = queue[read]
        read += 1; queued.remove(change)
        if read == queue.count { queue.removeAll(keepingCapacity: true); read = 0 }
        return change
    }
}
