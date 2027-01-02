import AppKit
import AsterFlow
import AsterKit
import Foundation

/// Reads and operates other apps through Accessibility, on its own thread.
actor AXReader {
    private let executor = RunLoopExecutor(name: "aster.accessibility")
    nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }
    let mailbox = AXMailbox()
    private let hub: EventHub
    private var sessions: [pid_t: AXSession] = [:]
    var registry = NodeRegistry()
    private var revision: UInt64 = 0
    /// The app whose changes subscribers of `events()` receive.
    private var followed: pid_t?
    private var lastDelivery = ContinuousClock.now
    /// What the subscribers already know. A look by somebody else may find the change first.
    private var announced: (revision: UInt64?, window: AXElement?) = (nil, nil)
    private var lookout: Task<Void, Never>?
    private var releaser: Task<Void, Never>?
    /// Text found by recognition: where to click for each number.
    private var pictures: [NodeID: UINode] = [:]
    /// How a refresh of a known window divides its time.
    static let slice = Duration.milliseconds(6), freshness = Duration.milliseconds(300)

    init(hub: EventHub) { self.hub = hub; AXElement.setProcessTimeout(0.25) }

    // MARK: Snapshot

    func snapshot(of ref: AppRef, options: SnapshotOptions) throws -> UISnapshot {
        let session = try open(ref)
        var isSecondLook = false
        return try patiently(session) { () throws(AXFault) -> UISnapshot in
            // Inside a closure the compiler does not work out the error's type by itself.
            do throws(AXFault) { return try look(session, options) } catch {
                guard error == .gone, let window = session.window else { throw error }
                // The window closed while reading: look once more for the one now in front.
                session.drop(window)
                if isSecondLook { return remember(UISnapshot(app: ref), session, menus: false) }
                isSecondLook = true
                return try look(session, options)
            }
        }
    }

    /// Asks again while the app is only busy. An app that used up its patience gets one try each time
    /// until it answers.
    private func patiently<Value>(_ session: AXSession, _ body: () throws(AXFault) -> Value) throws -> Value {
        let end = ContinuousClock.now + session.patience
        while true {
            do { let value = try body(); session.isStalled = false; return value } catch {
                guard error == .unresponsive else { throw AsterFailure.from(error, app: session.ref.name) }
                guard AXIsProcessTrusted() else { throw AsterFailure.noAccess }
                guard !Task.isCancelled else { throw CancellationError() }
                guard !session.isStalled, ContinuousClock.now < end else { session.isStalled = true; throw AsterFailure.hung(session.ref.name) }
                // An app that is still opening refuses at once instead of running out of time.
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
    }

    private func look(_ session: AXSession, _ options: SnapshotOptions) throws(AXFault) -> UISnapshot {
        let clock = ContinuousClock(), start = clock.now, deadline = start + options.budget
        sortMail()
        try locate(session)
        guard let window = session.window else { return remember(UISnapshot(app: session.ref, revision: 0), session, menus: false) }
        let tree = session.tree(for: window, visibleOnly: options.visibleOnly, registry: &registry)
        // Right after an action the last look may be older than its effect, however recent it is.
        let isCalm = session.lastAction.map { start - $0 > .seconds(1) } ?? true
        let isFresh = isCalm && session.isWatched && tree.isSettled && tree.checked.map { start - $0 < Self.freshness } ?? false
        if !isFresh { _ = try tree.refresh(until: deadline, slice: Self.slice, limit: options.maximumNodes, focused: session.focused, registry: &registry) }
        var nodes = tree.nodes, complete = !tree.isTruncated
        for open in session.openMenus { nodes += open.nodes }
        if options.includeMenus {
            // Asked for by name and then kept for a while: cut short, a command would seem not to exist.
            let menus = try session.menus.nodes(until: max(deadline, clock.now + .milliseconds(1500)), registry: &registry)
            nodes += menus.nodes; complete = complete && menus.complete
        }
        let root = tree.root.node
        return remember(UISnapshot(app: session.ref, window: root.label, windowFrame: root.frame, url: tree.url, nodes: nodes,
                                   focused: tree.nodes.first { $0.state.contains(.focused) }?.id, truncated: !complete), session, menus: options.includeMenus)
    }

    /// Gives the answer a revision: the same one while its contents are the same.
    private func remember(_ snapshot: UISnapshot, _ session: AXSession, menus: Bool) -> UISnapshot {
        var snapshot = snapshot
        if let last = session.latest[menus] {
            snapshot.revision = last.revision
            if snapshot == last { return last }
        }
        revision += 1; snapshot.revision = revision
        session.latest[menus] = snapshot
        return snapshot
    }

    /// Notifications of the app that are not being heard, for measuring.
    func unheard(pid: pid_t) -> [String] { sessions[pid]?.watch?.pending.names ?? [] }
    /// Messages sent for the front window of this app since it was first read.
    func messages(pid: pid_t) -> Int { sessions[pid]?.tree?.messages ?? 0 }

    /// Reads every control of the known window again and returns the milliseconds it took. For measuring.
    func fullPass(_ ref: AppRef) throws -> Double {
        let session = try open(ref)
        session.tree?.needsFullPass = true
        return try ContinuousClock().measure { _ = try snapshot(of: ref, options: SnapshotOptions(budget: .seconds(2))) }.milliseconds
    }

    // MARK: Sessions

    func open(_ ref: AppRef) throws -> AXSession {
        // Asking our own process for its interface outside the main thread traps.
        guard ref.pid > 0, ref.pid != getpid() else { throw AsterFailure.noApp }
        let session: AXSession
        if let known = sessions[ref.pid], known.ref.bundleID == ref.bundleID { session = known } else {
            guard AXIsProcessTrusted() else { throw AsterFailure.noAccess }
            session = AXSession(ref); sessions[ref.pid] = session
            forgetOldSessions()
        }
        session.lastUse = .now
        session.startWatching(mailbox)
        session.wakeWebContent()
        scheduleRelease()
        return session
    }
    private func forgetOldSessions() {
        for (pid, session) in sessions where kill(pid, 0) != 0 { session.stopWatching(); sessions[pid] = nil }
        while sessions.count > 6, let oldest = sessions.values.filter({ $0.ref.pid != followed }).min(by: { $0.lastUse < $1.lastUse }) {
            oldest.stopWatching(); oldest.restWebContent(); sessions[oldest.ref.pid] = nil
        }
    }

    /// The front window and the control with the keyboard.
    private func locate(_ session: AXSession) throws(AXFault) {
        guard !session.isLocated else { return }
        let reply = session.app.read(Self.places)
        if let fault = AXFault(reply.error) { throw fault }
        session.window = reply.element("AXFocusedWindow") ?? reply.element("AXMainWindow") ?? reply.elements("AXWindows")?.first
        session.focused = reply.element("AXFocusedUIElement")
        session.isLocated = session.isWatched && session.window != nil
    }
    private static let places = AXAttributes(["AXFocusedWindow", "AXMainWindow", "AXFocusedUIElement", "AXWindows"])

    /// Watching ends a few seconds after the last use, and Chromium's extra work a minute after.
    private func scheduleRelease() {
        guard releaser == nil else { return }
        releaser = Task(priority: .utility) { [weak self] in
            repeat { try? await Task.sleep(for: .seconds(5), tolerance: .seconds(1)) } while await self?.releaseIdle() == true
        }
    }
    /// Returns true while something is still held.
    private func releaseIdle() -> Bool {
        var holds = false
        for session in sessions.values where session.ref.pid != followed {
            let idle = ContinuousClock.now - session.lastUse
            if idle > .seconds(5) { session.stopWatching() } else { holds = true }
            if session.isWebAwake { if idle > .seconds(60) { session.restWebContent() } else { holds = true } }
        }
        if !holds { releaser = nil }
        return holds
    }
    /// Leaves every app as it was. Call it before quitting.
    func releaseAll() { lookout?.cancel(); for session in sessions.values { session.stopWatching(); session.restWebContent() }; sessions = [:] }

    // MARK: Notifications

    private func sortMail() {
        RunLoopExecutor.deliverPending()
        let mail = mailbox.take()
        if mail.overflowed { for session in sessions.values { session.isLocated = false; session.allTrees.forEach { $0.needsFullPass = true } } }
        var climbs = 0
        for letter in mail.letters { if let session = sessions[letter.pid] { sort(letter, session, &climbs) } }
    }

    private func sort(_ letter: AXMailbox.Letter, _ session: AXSession, _ climbs: inout Int) {
        let element = letter.element
        switch letter.name {
        case "AXFocusedWindowChanged", "AXMainWindowChanged", "AXWindowCreated": session.isLocated = false
        case "AXFocusedUIElementChanged":
            session.focused = element
            _ = session.tree?.mark(element, .content)
        case "AXMenuOpened":
            guard !session.openMenus.contains(where: { $0.menu == element }) else { return }
            let nodes = (try? session.menus.open(element, until: .now + .milliseconds(60), registry: &registry)) ?? []
            session.openMenus.append((element, nodes))
        case "AXMenuClosed": session.openMenus.removeAll { $0.menu == element }
        case "AXUIElementDestroyed":
            if session.allTrees.contains(where: { $0.root.element == element }) { session.drop(element) } else {
                session.allTrees.forEach { _ = $0.mark(element, .removed) }
            }
            registry.forget(element)
        case "AXValueChanged", "AXTitleChanged", "AXWindowMoved", "AXWindowResized", "AXExpandedChanged": mark(element, .content, session, &climbs)
        default: mark(element, letter.name == "AXCreated" ? .content : .subtree, session, &climbs)
        }
    }
    /// Marks the control, or its nearest known container when it is new.
    private func mark(_ element: AXElement, _ change: WindowTree.Change, _ session: AXSession, _ climbs: inout Int) {
        guard let tree = session.tree else { return }
        if tree.mark(element, change) || session.allTrees.contains(where: { $0.mark(element, change) }) { return }
        var next = element
        while climbs < 12 {
            climbs += 1
            guard let parent = next.read("AXParent").element("AXParent"), parent != session.app else { return }
            if tree.mark(parent, .content) { return }
            next = parent
        }
        tree.needsFullPass = true
    }

    /// Starts or stops sending the front app's changes to the subscribers.
    func follow(_ ref: AppRef?) {
        guard let ref, hub.isActive else { followed = nil; lookout?.cancel(); mailbox.onMail(nil); return }
        guard followed != ref.pid else { return }
        followed = nil
        mailbox.onMail { [weak self] in
            guard let self else { return }
            Task(priority: .userInitiated) { await self.deliver() }
        }
        followed = ref.pid
        let session = try? open(ref)
        announced = (session?.latest[false]?.revision, session?.window)
    }

    /// Reads what the notifications announced and tells the subscribers, at most about 40 times a second.
    private func deliver() async {
        let pause = Duration.milliseconds(25) - (ContinuousClock.now - lastDelivery)
        if pause > .zero { try? await Task.sleep(for: pause) }
        lastDelivery = .now
        guard let pid = followed, let session = sessions[pid] else { _ = mailbox.take(); return }
        // A busy app is looked at again with its next notification.
        guard let snapshot = try? look(session, SnapshotOptions(budget: .milliseconds(40))) else { return }
        if session.window != announced.window {
            if announced.window != nil { hub.send(.windowChanged(session.ref)) }
            announced.window = session.window
        }
        if snapshot.revision != announced.revision {
            announced.revision = snapshot.revision
            hub.send(.contentsChanged(session.ref, revision: snapshot.revision))
        }
    }

    /// Many apps change without a notification. For a moment after an action the driver looks by
    /// itself, so that whoever waits for an event does not wait for nothing.
    private func lookAround() {
        lookout?.cancel()
        lookout = Task(priority: .userInitiated) { [weak self] in
            for pause in [10, 25, 25, 40, 60, 90, 140, 200, 300] {
                try? await Task.sleep(for: .milliseconds(pause))
                guard !Task.isCancelled else { return }
                await self?.deliver()
            }
        }
    }

    // MARK: Lookup

    struct Target { let element: AXElement; let session: AXSession; let node: UINode; let isInPage: Bool }

    /// The control behind a number, read again so that nothing acts on old information.
    func target(_ id: NodeID) throws -> Target {
        guard let element = registry.element(id), let session = sessions[element.pid] ?? sessions.values.first(where: { $0.tree?.entry(element) != nil || $0.openMenus.contains { $0.nodes.contains { $0.id == id } } })
        else { throw AsterFailure.gone }
        session.lastUse = .now; session.startWatching(mailbox); scheduleRelease()
        let reply = try patiently(session) { () throws(AXFault) -> AXReply in
            let reply = element.read(AXRoles.core)
            guard let fault = AXFault(reply.error) else { return reply }
            if fault == .gone { session.allTrees.forEach { _ = $0.mark(element, .removed) }; registry.forget(element) }
            throw fault
        }
        var node = UINode(id: id, role: AXRoles.role(reply.string("AXRole"), reply.string("AXSubrole")))
        if node.role == .textField, reply.isUnknown("AXSubrole") { node.role = .secureField }
        node.frame = reply.frame ?? node.frame
        let entry = session.allTrees.lazy.compactMap { $0.entry(element).map { ($0, $0.node) } }.first
        node.label = [reply.string("AXTitle"), reply.string("AXDescription"), entry?.1.label ?? ""].first { !$0.isEmpty } ?? node.role.rawValue
        if reply.bool("AXEnabled") == false { node.state.insert(.disabled) }
        return Target(element: element, session: session, node: node, isInPage: entry.map { WindowTree.isInsidePage($0.0) } ?? false)
    }
    func session(of ref: AppRef) throws -> AXSession { try open(ref) }

    /// The app was operated: read the whole window again, whatever it announces, and the control first.
    func touched(_ session: AXSession, _ element: AXElement? = nil) {
        session.lastAction = .now; session.isLocated = false
        session.tree?.needsFullPass = true
        if let element { session.tree?.watchClosely(element) }
        guard hub.isActive else { return }
        follow(session.ref)
        lookAround()
    }

    func remember(pictures nodes: [UINode]) -> [UINode] {
        // The same text in the same place keeps its number.
        let old = Dictionary(pictures.values.map { (Self.place($0), $0.id) }, uniquingKeysWith: { a, _ in a })
        let numbered = nodes.map { node in var node = node; node.id = old[Self.place(node)] ?? registry.fresh(); return node }
        pictures = Dictionary(numbered.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return numbered
    }
    private static func place(_ node: UINode) -> String { "\(node.label)|\(Int(node.frame.x / 8))|\(Int(node.frame.y / 8))" }
    func picture(_ id: NodeID) -> UINode? { pictures[id] }
    func frame(of id: NodeID) -> UIRect? { pictures[id]?.frame ?? registry.element(id).flatMap { $0.read(AXRoles.geometry).frame } }
}
