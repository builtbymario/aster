import Foundation

/// Sends a value to everyone listening now.
/// `@unchecked Sendable`: the listeners are only touched with the lock held.
nonisolated final class Broadcast<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var listeners: [UUID: AsyncStream<Value>.Continuation] = [:]

    func stream() -> AsyncStream<Value> {
        let (stream, continuation) = AsyncStream.makeStream(of: Value.self, bufferingPolicy: .bufferingNewest(512))
        let id = UUID()
        lock.withLock { listeners[id] = continuation }
        continuation.onTermination = { [weak self] _ in self?.remove(id) }
        return stream
    }
    func send(_ value: Value) { for listener in lock.withLock({ Array(listeners.values) }) { listener.yield(value) } }
    private func remove(_ id: UUID) { lock.withLock { listeners[id] = nil } }
}
