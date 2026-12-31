import Foundation

/// A value behind a lock, for small state read from synchronous code where an actor would force a hop.
public final class Locked<Value>: @unchecked Sendable {
    // Safe to share: `value` is only touched while `lock` is held.
    private let lock = NSLock()
    private var value: Value
    public init(_ value: Value) { self.value = value }
    public func withLock<R>(_ body: (inout Value) throws -> R) rethrows -> R {
        lock.lock(); defer { lock.unlock() }
        return try body(&value)
    }
}
extension Locked where Value: Sendable {
    public var current: Value { withLock { $0 } }
}
