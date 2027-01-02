import AsterFlow
import Foundation
import os

/// Runs an actor on its own thread with a run loop. Accessibility calls block and observers need a
/// run loop, so neither may use the shared concurrency pool. The thread sleeps while there is no work.
final class RunLoopExecutor: SerialExecutor {
    /// Observers are also in this mode: running it delivers their pending messages without running jobs.
    static var observerMode: CFRunLoopMode { CFRunLoopMode("aster.ax.observers" as CFString) }
    /// CFRunLoop is documented as thread-safe for scheduling and waking.
    private struct Loop: @unchecked Sendable { let raw: CFRunLoop }
    private let loop: Loop

    init(name: String) {
        let ready = DispatchSemaphore(value: 0)
        let box = OSAllocatedUnfairLock<Loop?>(initialState: nil)
        let thread = Thread {
            guard let current = CFRunLoopGetCurrent() else { ready.signal(); return }
            // An empty run loop returns at once; this source is never signalled.
            var context = CFRunLoopSourceContext()
            let keep = CFRunLoopSourceCreate(nil, 0, &context)
            CFRunLoopAddSource(current, keep, .defaultMode)
            let running = Loop(raw: current)
            box.withLock { $0 = running }
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = name; thread.qualityOfService = .userInteractive; thread.stackSize = 4 << 20
        thread.start(); ready.wait()
        loop = box.withLock { $0 } ?? Loop(raw: CFRunLoopGetMain())
    }
    deinit { CFRunLoopStop(loop.raw) }

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        // The job may drop the last reference to the actor, and with it this executor: keep it until the job ends.
        CFRunLoopPerformBlock(loop.raw, CFRunLoopMode.defaultMode.rawValue) { job.runSynchronously(on: self.asUnownedSerialExecutor()) }
        CFRunLoopWakeUp(loop.raw)
    }
    func asUnownedSerialExecutor() -> UnownedSerialExecutor { UnownedSerialExecutor(ordinary: self) }
    func checkIsolated() { precondition(CFEqual(CFRunLoopGetCurrent(), loop.raw), "Not on the accessibility thread") }
    /// Handles the messages that already arrived, without waiting. Call it only from this thread.
    static func deliverPending() { while CFRunLoopRunInMode(observerMode, 0, true) == .handledSource {} }
}

/// A value that arrives once, from any thread, to one waiter. Later values are ignored.
final class OneShot<Value: Sendable>: Sendable {
    private struct State { var value: Value?; var waiter: CheckedContinuation<Value, Never>? }
    private let state = OSAllocatedUnfairLock(initialState: State())
    func resolve(_ value: Value) {
        let waiter = state.withLock { state -> CheckedContinuation<Value, Never>? in
            guard state.value == nil else { return nil }
            state.value = value; defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume(returning: value)
    }
    /// Resolves to `fallback` when nothing arrived in time.
    func wait(_ limit: Duration, else fallback: Value) async -> Value {
        let timer = Task { try await Task.sleep(for: limit); resolve(fallback) }
        defer { timer.cancel() }
        return await withCheckedContinuation { continuation in
            let ready = state.withLock { state -> Value? in
                if state.value == nil { state.waiter = continuation }
                return state.value
            }
            if let ready { continuation.resume(returning: ready) }
        }
    }
}
