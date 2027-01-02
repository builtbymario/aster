import ApplicationServices
import AsterFlow
import Foundation
import os

/// Accessibility notifications waiting to be handled. The observer only drops them here: reading the
/// app from inside a notification would delay the next ones.
final class AXMailbox: Sendable {
    struct Letter: Sendable, Hashable { var pid: pid_t; var element: AXElement; var name: String }
    private struct State {
        var letters: [Letter] = [], seen: Set<Letter> = [], overflowed = false
        var wake: (@Sendable () -> Void)?
        var isAwake = false
        var openings: [OneShot<AXError>] = []
        var openMenus: [Letter] = []
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private static let openers: Set<String> = ["AXMenuOpened", "AXSheetCreated", "AXWindowCreated", "AXFocusedWindowChanged"]

    func post(_ letter: Letter) {
        let (wake, openings) = state.withLock { state -> ((@Sendable () -> Void)?, [OneShot<AXError>]) in
            if letter.name == "AXMenuOpened" { state.openMenus.append(letter) }
            if letter.name == "AXMenuClosed" { state.openMenus.removeAll { $0.element == letter.element } }
            if state.letters.count >= 256 { state.overflowed = true } else if state.seen.insert(letter).inserted { state.letters.append(letter) }
            var openings: [OneShot<AXError>] = []
            if Self.openers.contains(letter.name) { swap(&openings, &state.openings) }
            guard state.wake != nil, !state.isAwake else { return (nil, openings) }
            state.isAwake = true
            return (state.wake, openings)
        }
        openings.forEach { $0.resolve(.success) }
        wake?()
    }
    func take() -> (letters: [Letter], overflowed: Bool) {
        state.withLock { state in
            defer { state.letters = []; state.seen = []; state.overflowed = false; state.isAwake = false }
            return (state.letters, state.overflowed)
        }
    }
    /// Called once when mail arrives after each `take`; nil when nobody is waiting for events.
    func onMail(_ wake: (@Sendable () -> Void)?) { state.withLock { $0.wake = wake; $0.isAwake = false } }
    /// Resolves when a menu, a sheet or a window opens: the app is then busy inside the action that opened it.
    func expectOpening(_ shot: OneShot<AXError>) { state.withLock { $0.openings.append(shot) } }
    /// Menus open now, known before their notification is handled.
    func openMenus(pid: pid_t) -> [AXElement] { state.withLock { $0.openMenus.filter { $0.pid == pid }.map(\.element) } }
    func forget(_ pid: pid_t) { state.withLock { $0.openMenus.removeAll { $0.pid == pid } } }
    func stopExpecting(_ shot: OneShot<AXError>) { state.withLock { $0.openings.removeAll { $0 === shot } } }
}

/// The notifications still to be confirmed by an app. One that is opening is too busy to confirm them,
/// and a notification that was never confirmed never arrives: a menu would open without anybody knowing.
struct PendingNotifications {
    private(set) var names: [String]
    /// Stops at the first silence, because each one holds the accessibility thread for a quarter of a
    /// second. A notification that the app does not have is not asked for again.
    mutating func ask(_ add: (String) -> AXError) {
        while let name = names.first {
            names.removeFirst()
            guard add(name) != .cannotComplete else { return names.append(name) }
        }
    }
}

/// The notifications of one app, delivered to the mailbox. Created and ended on the accessibility thread.
final class AXWatch {
    private final class Context { let mailbox: AXMailbox, pid: pid_t; init(_ mailbox: AXMailbox, _ pid: pid_t) { self.mailbox = mailbox; self.pid = pid } }
    static let names = ["AXFocusedWindowChanged", "AXMainWindowChanged", "AXFocusedUIElementChanged", "AXWindowCreated", "AXWindowMoved", "AXWindowResized",
                        "AXSheetCreated", "AXUIElementDestroyed", "AXCreated", "AXValueChanged", "AXTitleChanged", "AXLayoutChanged", "AXRowCountChanged",
                        "AXRowExpanded", "AXRowCollapsed", "AXSelectedChildrenChanged", "AXSelectedRowsChanged", "AXExpandedChanged", "AXLoadComplete",
                        "AXMenuOpened", "AXMenuClosed"]
    private let observer: AXObserver
    private let app: AXElement
    private let context: Unmanaged<Context>
    private(set) var pending = PendingNotifications(names: AXWatch.names)

    init?(pid: pid_t, app: AXElement, mailbox: AXMailbox) {
        var created: AXObserver?
        let callback: AXObserverCallback = { _, element, name, reference in
            guard let reference else { return }
            let context = Unmanaged<Context>.fromOpaque(reference).takeUnretainedValue()
            context.mailbox.post(.init(pid: context.pid, element: AXElement(element), name: name as String))
        }
        guard AXObserverCreate(pid, callback, &created) == .success, let created else { return nil }
        observer = created; self.app = app; context = .passRetained(Context(mailbox, pid))
        register()
        let source = AXObserverGetRunLoopSource(created)
        for mode in [CFRunLoopMode.defaultMode, RunLoopExecutor.observerMode] { CFRunLoopAddSource(CFRunLoopGetCurrent(), source, mode) }
    }
    func register() { pending.ask { AXObserverAddNotification(observer, app.raw, $0 as CFString, context.toOpaque()) } }
    func end() {
        CFRunLoopSourceInvalidate(AXObserverGetRunLoopSource(observer))
        let held = context.takeUnretainedValue()
        held.mailbox.forget(held.pid)
        context.release()
    }
}
