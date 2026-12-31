import Foundation

/// One wake-up at a wall-clock time. The leeway lets macOS group it with others, and a Mac that
/// slept past the date fires as soon as it wakes. Nothing runs in between.
enum Alarm {
    static func sleep(until date: Date, tolerance: TimeInterval) async throws {
        try Task.checkCancellation()
        let delay = date.timeIntervalSinceNow
        guard delay > 0 else { return }
        let timer = Protected<(any DispatchSourceTimer)?>(nil)
        defer { timer.withLock { $0?.cancel(); $0 = nil } }
        let reply = Reply<Void>()
        try await reply.value {
            let source = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            source.setEventHandler { reply.resolve(.success(())) }
            // A year is more than any schedule needs and keeps the nanoseconds in range.
            source.schedule(wallDeadline: .now() + min(delay, 366 * 86_400), leeway: .milliseconds(Int(min(max(tolerance, 0), 86_400) * 1000)))
            timer.withLock { $0 = source }
            source.activate()
        }
    }
}
