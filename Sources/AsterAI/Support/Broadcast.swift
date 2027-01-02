import AsterKit
import Foundation

/// Tells any number of listeners that something changed. Each one gets the newest value only: a
/// listener that is busy never sees a queue of old states.
final class Broadcast<Value: Sendable>: Sendable {
    private let listeners = Locked<[UUID: AsyncStream<Value>.Continuation]>([:])
    func stream() -> AsyncStream<Value> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: Value.self, bufferingPolicy: .bufferingNewest(1))
        continuation.onTermination = { [weak self] _ in self?.listeners.withLock { $0[id] = nil } }
        listeners.withLock { $0[id] = continuation }
        return stream
    }
    func send(_ value: Value) { for listener in listeners.withLock({ Array($0.values) }) { listener.yield(value) } }
}
