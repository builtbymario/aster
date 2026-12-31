import AsterFlow
import CoreGraphics
import Foundation
import os

/// Listens to mouse and keyboard events on its own thread while it exists. It never changes them.
final class InputTap: Sendable {
    typealias Handler = @Sendable (CGEventType, CGEvent) -> Void
    private final class Context: Sendable {
        struct Running { let port: CFMachPort, loop: CFRunLoop }
        let handler: Handler
        let running = OSAllocatedUnfairLock<Running?>(uncheckedState: nil)
        /// Nobody waits for the tap any more.
        let isAbandoned = OSAllocatedUnfairLock(initialState: false)
        init(_ handler: @escaping Handler) { self.handler = handler }
    }
    private let context: Context

    /// nil when the system does not let Aster listen.
    init?(_ types: [CGEventType], handler: @escaping Handler) {
        let context = Context(handler), ready = DispatchSemaphore(value: 0)
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        // Listening needs Input Monitoring; a filter that changes nothing needs only Accessibility,
        // which Aster already has.
        let option: CGEventTapOptions = CGPreflightListenEventAccess() ? .listenOnly : .defaultTap
        let thread = Thread {
            let reference = Unmanaged.passRetained(context)
            defer { reference.release() }
            guard let loop = CFRunLoopGetCurrent(), let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: option, eventsOfInterest: mask,
                                               callback: InputTap.callback, userInfo: reference.toOpaque()) else { ready.signal(); return }
            CGEvent.tapEnable(tap: port, enable: true)
            // Without permission macOS may give a tap that never works.
            guard CGEvent.tapIsEnabled(tap: port) else { CFMachPortInvalidate(port); ready.signal(); return }
            CFRunLoopAddSource(loop, CFMachPortCreateRunLoopSource(nil, port, 0), .defaultMode)
            context.running.withLockUnchecked { $0 = .init(port: port, loop: loop) }
            ready.signal()
            guard !context.isAbandoned.withLock({ $0 }) else { CFMachPortInvalidate(port); return }
            CFRunLoopRun()
            CFMachPortInvalidate(port)
        }
        thread.name = "aster.input"; thread.qualityOfService = .userInteractive
        thread.start()
        // The system may hold the request while it decides about the permission.
        guard ready.wait(timeout: .now() + 2) == .success, context.running.withLockUnchecked({ $0 != nil }) else {
            context.isAbandoned.withLock { $0 = true }
            return nil
        }
        self.context = context
    }
    deinit { context.running.withLockUnchecked { if let running = $0 { CFRunLoopStop(running.loop) } } }

    private static let callback: CGEventTapCallBack = { _, type, event, reference in
        if let reference {
            let context = Unmanaged<Context>.fromOpaque(reference).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                context.running.withLockUnchecked { if let running = $0 { CGEvent.tapEnable(tap: running.port, enable: true) } }
            } else { context.handler(type, event) }
        }
        return Unmanaged.passUnretained(event)
    }
}

/// Decides whether an event means that the person took over.
struct PersonFilter {
    enum Kind { case key, button, scroll, move }
    /// A hand resting on the mouse moves it a little; that is not taking over.
    var tolerance = 8.0, window = 0.15
    private var start: (time: Double, point: UIPoint)?
    private var lastReport = -Double.infinity

    mutating func personActed(_ kind: Kind, at time: Double, point: UIPoint, isOurs: Bool, lastPost: Double) -> Bool {
        if isOurs { start = nil; return false }
        if kind == .move {
            // Moving the pointer ourselves makes the mouse report one more position.
            if time - lastPost < 0.08 { start = nil; return false }
            guard let from = start, time - from.time < window else { start = (time, point); return false }
            guard hypot(point.x - from.point.x, point.y - from.point.y) > tolerance else { return false }
        }
        // One report is enough for a gesture made of hundreds of events.
        guard time - lastReport > 0.1 else { return false }
        lastReport = time
        return true
    }
}

/// Reports when the person uses the mouse or the keyboard, ignoring Aster's own events.
final class PersonWatch: Sendable {
    private struct State { var filter = PersonFilter(); var lastPost = -Double.infinity; var lastAct = -Double.infinity }
    private let state: OSAllocatedUnfairLock<State>
    private let tap: InputTap

    init?(_ act: @escaping @Sendable () -> Void) {
        let state = OSAllocatedUnfairLock(initialState: State())
        let types: [CGEventType] = [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown, .mouseMoved, .leftMouseDragged, .scrollWheel]
        guard let tap = InputTap(types, handler: { type, event in
            let kind: PersonFilter.Kind = switch type {
            case .keyDown, .flagsChanged: .key
            case .scrollWheel: .scroll
            case .mouseMoved, .leftMouseDragged: .move
            default: .button
            }
            let point = UIPoint(x: event.location.x, y: event.location.y), ours = EventPoster.isOurs(event), now = ProcessInfo.processInfo.systemUptime
            let acted = state.withLock { state in
                if ours { state.lastPost = now }
                let acted = state.filter.personActed(kind, at: now, point: point, isOurs: ours, lastPost: state.lastPost)
                if acted { state.lastAct = now }
                return acted
            }
            if acted { act() }
        }) else { return nil }
        self.state = state; self.tap = tap
    }
    /// Seconds of system uptime of the last thing the person did.
    var lastAct: Double { state.withLock { $0.lastAct } }
}

/// Two presses of Escape within a second.
struct DoublePress {
    var limit = 1.0
    private var last: Double?
    mutating func press(at time: Double) -> Bool {
        if let previous = last, time - previous <= limit, time > previous { last = nil; return true }
        last = time
        return false
    }
    /// Any other key in between starts again.
    mutating func reset() { last = nil }
}

/// Calls `stop` when the person presses Escape twice within a second, in any app. It listens only
/// while it exists: create it when something starts running and release it when nothing does.
public final class EscapeWatch: Sendable {
    private let tap: InputTap
    /// nil when macOS does not let Aster listen to the keyboard; offer a visible stop button then.
    public init?(_ stop: @escaping @Sendable () -> Void) {
        let presses = OSAllocatedUnfairLock(initialState: DoublePress())
        guard let tap = InputTap([.keyDown], handler: { _, event in
            guard !EventPoster.isOurs(event), event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return }
            let isEscape = event.getIntegerValueField(.keyboardEventKeycode) == 53
            let fires = presses.withLock { presses -> Bool in
                guard isEscape else { presses.reset(); return false }
                return presses.press(at: ProcessInfo.processInfo.systemUptime)
            }
            if fires { stop() }
        }) else { return nil }
        self.tap = tap
    }
}
