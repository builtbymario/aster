import AsterKit
import Foundation

/// Hands items from a thread that may block to a task that must not. The thread waits while the
/// mailbox is full, so a program that talks faster than Aster reads is slowed down instead of
/// filling the memory.
final class Mailbox<Item: Sendable>: @unchecked Sendable {
    // Safe to share: everything mutable is only touched while `room` is locked, and the reader is
    // resumed after unlocking it.
    private let room = NSCondition()
    private let capacity: Int
    private var items: [Item] = []
    private var first = 0
    private var isClosed = false
    private var reader: CheckedContinuation<Item?, Never>?

    init(capacity: Int) { self.capacity = capacity }

    /// Blocks while full. False when nobody will read any more.
    func put(_ item: Item) -> Bool {
        room.lock()
        while items.count - first >= capacity, !isClosed { room.wait() }
        guard !isClosed else { room.unlock(); return false }
        let waiting = reader
        reader = nil
        if waiting == nil { items.append(item) }
        room.unlock()
        waiting?.resume(returning: item)
        return true
    }
    /// The next item in order, or nil once closed and empty. One reader at a time.
    func next() async -> Item? {
        await withCheckedContinuation { continuation in
            room.lock()
            var ready: Item??
            if first < items.count {
                ready = .some(items[first])
                first += 1
                if first == items.count { items.removeAll(keepingCapacity: true); first = 0 }
                else if first >= capacity { items.removeFirst(first); first = 0 }
                room.signal()
            } else if isClosed { ready = .some(nil) } else { reader = continuation }
            room.unlock()
            if let ready { continuation.resume(returning: ready) }
        }
    }
    /// What is already inside can still be read.
    func close() {
        room.lock()
        isClosed = true
        let waiting = reader
        reader = nil
        room.broadcast()
        room.unlock()
        waiting?.resume(returning: nil)
    }
}

/// A value that arrives once. Whoever gives it first decides; later values are ignored.
final class Latch<Value: Sendable>: Sendable {
    private enum State { case waiting([CheckedContinuation<Value, Never>]), ready(Value) }
    private let state = Locked(State.waiting([]))

    /// Whether this was the first value.
    @discardableResult func resolve(_ value: Value) -> Bool {
        let waiting: [CheckedContinuation<Value, Never>]? = state.withLock {
            guard case .waiting(let list) = $0 else { return nil }
            $0 = .ready(value)
            return list
        }
        waiting?.forEach { $0.resume(returning: value) }
        return waiting != nil
    }
    var value: Value? { state.withLock { if case .ready(let value) = $0 { return value }; return nil } }
    func wait() async -> Value {
        await withCheckedContinuation { continuation in
            let ready: Value? = state.withLock {
                if case .ready(let value) = $0 { return value }
                if case .waiting(let list) = $0 { $0 = .waiting(list + [continuation]) }
                return nil
            }
            if let ready { continuation.resume(returning: ready) }
        }
    }
}
