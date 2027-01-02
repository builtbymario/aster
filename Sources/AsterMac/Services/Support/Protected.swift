import Foundation

/// A value behind its own lock, for the few places that system callbacks reach from any thread.
/// Unchecked because every access goes through `withLock`.
final class Protected<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    @discardableResult func withLock<R>(_ body: (inout Value) throws -> R) rethrows -> R {
        lock.lock(); defer { lock.unlock() }
        return try body(&value)
    }
}

/// A continuation that may be answered from several places: only the first answer counts.
final class Reply<Value: Sendable>: Sendable {
    private enum State { case waiting, ready(CheckedContinuation<Value, any Error>), done(Result<Value, any Error>?) }
    private let state = Protected(State.waiting)

    /// Waits for `resolve`. Cancelling the task resolves it with `CancellationError`.
    func value(start: () -> Void = {}) async throws -> Value {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let early = state.withLock { state -> Result<Value, any Error>? in
                    if case .done(let result) = state { state = .done(nil); return result }
                    state = .ready(continuation); return nil
                }
                if let early { continuation.resume(with: early) } else { start() }
            }
        } onCancel: { resolve(.failure(CancellationError())) }
    }
    /// True when this was the answer that counted.
    @discardableResult func resolve(_ result: Result<Value, any Error>) -> Bool {
        let (first, continuation) = state.withLock { state -> (Bool, CheckedContinuation<Value, any Error>?) in
            switch state {
            case .waiting: state = .done(result); return (true, nil)
            case .ready(let continuation): state = .done(nil); return (true, continuation)
            case .done: return (false, nil)
            }
        }
        continuation?.resume(with: result)
        return first
    }
}
