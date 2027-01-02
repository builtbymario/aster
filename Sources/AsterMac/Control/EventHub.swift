import AppKit
import AsterFlow
import os

/// Hands desktop events to everybody who listens, and says when the first arrives and the last leaves.
final class EventHub: Sendable {
    private struct State { var listeners: [UInt64: AsyncStream<DesktopEvent>.Continuation] = [:]; var next: UInt64 = 0; var changed: (@Sendable () -> Void)? }
    private let state = OSAllocatedUnfairLock(initialState: State())

    var isActive: Bool { state.withLock { !$0.listeners.isEmpty } }
    /// Called after listeners go from none to some or back. Look at `isActive`: calls may overlap.
    func onChange(_ changed: @escaping @Sendable () -> Void) { state.withLock { $0.changed = changed } }

    func stream() -> AsyncStream<DesktopEvent> {
        // A slow listener loses old events, never the memory of the Mac.
        let (stream, continuation) = AsyncStream.makeStream(of: DesktopEvent.self, bufferingPolicy: .bufferingNewest(64))
        let (id, first) = state.withLock { state -> (UInt64, (@Sendable () -> Void)?) in
            state.next += 1; state.listeners[state.next] = continuation
            return (state.next, state.listeners.count == 1 ? state.changed : nil)
        }
        continuation.onTermination = { [weak self] _ in self?.remove(id) }
        first?()
        return stream
    }
    private func remove(_ id: UInt64) {
        let last = state.withLock { state -> (@Sendable () -> Void)? in
            guard state.listeners.removeValue(forKey: id) != nil, state.listeners.isEmpty else { return nil }
            return state.changed
        }
        last?()
    }
    func send(_ event: DesktopEvent) {
        for listener in state.withLock({ Array($0.listeners.values) }) { listener.yield(event) }
    }
}
