import Foundation

/// One system observation shared by several listeners. It starts with the first listener and stops
/// with the last, so it costs nothing while nobody listens.
final class Broadcaster<Element: Sendable>: Sendable {
    typealias Emit = @Sendable (Element) -> Void
    typealias Stop = @Sendable () -> Void
    private enum Phase { case idle, starting, running(Stop) }
    private struct State {
        var listeners: [UUID: AsyncStream<Element>.Continuation] = [:]
        var phase = Phase.idle
    }
    private let state = Protected(State())
    private let start: @Sendable (@escaping Emit) -> Stop

    /// `start` begins observing and returns how to stop. It runs outside the lock and may emit at once.
    init(start: @escaping @Sendable (@escaping Emit) -> Stop) { self.start = start }

    func stream(_ policy: AsyncStream<Element>.Continuation.BufferingPolicy = .bufferingNewest(1)) -> AsyncStream<Element> {
        AsyncStream(bufferingPolicy: policy) { continuation in
            let id = UUID()
            // Strong on purpose: the observation lives as long as somebody listens.
            continuation.onTermination = { _ in self.remove(id) }
            self.add(id, continuation)
        }
    }
    func emit(_ element: Element) {
        let listeners = state.withLock { Array($0.listeners.values) }
        for listener in listeners { listener.yield(element) }
    }
    var isObserving: Bool { state.withLock { if case .idle = $0.phase { return false }; return true } }

    private func add(_ id: UUID, _ continuation: AsyncStream<Element>.Continuation) {
        let mustStart = state.withLock { state -> Bool in
            state.listeners[id] = continuation
            guard case .idle = state.phase else { return false }
            state.phase = .starting; return true
        }
        guard mustStart else { return }
        let stop = start { [weak self] in self?.emit($0) }
        let abandoned = state.withLock { state -> Bool in
            state.phase = state.listeners.isEmpty ? .idle : .running(stop)
            return state.listeners.isEmpty
        }
        if abandoned { stop() }
    }
    private func remove(_ id: UUID) {
        let stop = state.withLock { state -> Stop? in
            state.listeners[id] = nil
            guard state.listeners.isEmpty, case .running(let stop) = state.phase else { return nil }
            state.phase = .idle; return stop
        }
        stop?()
    }
}
