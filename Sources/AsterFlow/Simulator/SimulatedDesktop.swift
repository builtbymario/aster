import AsterKit
import Foundation

/// A pretend Mac for tests, previews and the demo: a browser, Mail, Notas, Finder, Calculadora,
/// Ajustes, an app that accessibility cannot read and a jumping target.
public actor SimulatedDesktop: DesktopDriver {
    public struct Options: Sendable {
        /// Until an action is accepted, and from then until its effect is visible.
        public var latency: Duration, reaction: Duration
        public var launch: Duration
        /// Messages in the inbox: each is three nodes, to make big windows.
        public var messages: Int
        public init(latency: Duration = .zero, reaction: Duration = .zero, launch: Duration = .zero, messages: Int = 3) { self.latency = latency; self.reaction = reaction; self.launch = launch; self.messages = messages }
        /// Close to how a Mac feels, for the demo.
        public static let lifelike = Options(latency: .milliseconds(8), reaction: .milliseconds(60), launch: .milliseconds(400))
    }
    /// Ways in which real apps misbehave.
    public enum Fault: Sendable, Hashable {
        /// The app says it pressed the control and nothing happens; a real click works.
        case deaf(String)
        /// The control refuses the accessibility action.
        case refuses(String)
        /// The app gives back the text it was handed without using it, as some web shells do.
        case fakesValues
    }

    /// What a test or a demo can look at.
    public struct State: Sendable {
        public var front: String, url: String?, tabs: Int, cart: [String], orders: Int, contact: [String: String]?, accountDeleted: Bool, workspace: String?, darkMode: Bool
        public var sent: [[String: String]], inbox: Int, composing: Bool, openMessage: Int?
        public var notes: [String], exports: [String], saves: Int
        public var folder: String, openedFiles: [String], trash: [String], files: [String]
        public var display: String, settings: Set<String>, appearance: String, tool: String, exported: Int, hits: Int, scrolled: Double, clipboard: String
    }

    private var browser = SimulatedBrowser(), mail: SimulatedMail, notes = SimulatedNotes(), finder = SimulatedFinder(), calculator = SimulatedCalculator(), settings = SimulatedSettings(), paint = SimulatedPaint(), target = SimulatedTarget()
    private var front: String, running: Set<String>, scrolled = 0.0, clipboard = ""
    private var ids: [String: UInt32] = [:]
    private var revision: UInt64 = 1
    private var cache: [String: (revision: UInt64, menus: Bool, snapshot: UISnapshot, keys: [NodeID: String])] = [:]
    private var faults: Set<Fault> = []
    private var pending: Task<Void, Never>?
    public private(set) var performed: [DriverAction] = []
    /// When each action arrived, for the benchmarks.
    private var arrivals: [ContinuousClock.Instant] = []
    private var jumps = 0, shown: ContinuousClock.Instant?
    /// From each new place of the jumping target to the press on it.
    public private(set) var reactions: [Duration] = []
    private let options: Options, clock: any FlowClock
    private nonisolated let subscribers = Subscribers()

    public init(options: Options = .init(), clock: any FlowClock = SystemFlowClock(), front: String = "Notas") {
        self.options = options; self.clock = clock; mail = SimulatedMail(messages: options.messages)
        self.front = "com.apple.Notes"; running = ["com.apple.Notes", "com.apple.finder"]
        if let app = Self.catalog.first(where: { $0.name == front }) { self.front = app.bundleID; running.insert(app.bundleID) }
    }
    private static let catalog = [SimulatedBrowser().ref, SimulatedMail().ref, SimulatedNotes().ref, SimulatedFinder().ref, SimulatedCalculator().ref, SimulatedSettings().ref, SimulatedPaint().ref, SimulatedTarget().ref]

    // MARK: Looking from outside

    public var state: State {
        State(front: app(front).ref.name, url: front == browser.ref.bundleID ? browser.url : nil, tabs: browser.tabs.count, cart: browser.cart, orders: browser.orders, contact: browser.contact, accountDeleted: browser.accountDeleted, workspace: browser.text.fields["saved"], darkMode: browser.dark,
              sent: mail.sent, inbox: mail.inbox.count, composing: mail.composing, openMessage: mail.open, notes: notes.all, exports: notes.exports, saves: notes.saves,
              folder: finder.folder, openedFiles: finder.opened, trash: finder.trash, files: finder.files[finder.folder] ?? [], display: calculator.display, settings: settings.on, appearance: settings.appearance,
              tool: paint.tool, exported: paint.exported, hits: target.hits, scrolled: scrolled, clipboard: clipboard)
    }
    public func add(_ fault: Fault) { faults.insert(fault) }
    /// The person touches the mouse or the keyboard.
    public nonisolated func personActs() { subscribers.send(.personActed) }
    /// The person goes to a page by hand.
    public func visit(_ url: String) { browser.go(url); front = browser.ref.bundleID; running.insert(front); changed(window: true) }
    /// Returns when every accepted action has had its effect.
    public func settled() async { await pending?.value }
    public func showTarget() { target.visible = true; changed() }
    /// The target appears somewhere else as soon as it is hit, this many times.
    public func jump(times: Int) { jumps = times }
    public func firstAction(after start: ContinuousClock.Instant) -> Duration? { arrivals.first { $0 >= start }.map { start.duration(to: $0) } }

    // MARK: DesktopDriver

    public func frontmost() -> AppRef? { app(front).ref }
    public func apps() -> [AppRef] { Self.catalog }
    public nonisolated func events() -> AsyncStream<DesktopEvent> { subscribers.stream() }

    public func snapshot(of app: AppRef?, options: SnapshotOptions) throws -> UISnapshot { drawing(of: app?.bundleID ?? front, menus: options.includeMenus).snapshot }

    private func drawing(of bundle: String, menus: Bool) -> (snapshot: UISnapshot, keys: [NodeID: String]) {
        if let hit = cache[bundle], hit.revision == revision, hit.menus || !menus { return (hit.snapshot, hit.keys) }
        let app = self.app(bundle)
        var ui = SimulatedCanvas(app: bundle, text: app.text, ids: ids)
        app.draw(&ui)
        if menus { ui.menuBar(app.menus) }
        ids.merge(ui.newIDs) { $1 }
        let snapshot = UISnapshot(app: app.ref, window: app.window, windowFrame: .init(x: 0, y: 0, width: 1200, height: 800), url: app.url, nodes: ui.nodes, focused: ui.focused, revision: revision &* 2 + (menus ? 1 : 0))
        cache[bundle] = (revision, menus, snapshot, ui.keys)
        return (snapshot, ui.keys)
    }

    public func screenshot(maximumSide: Int) throws -> Blob { Blob(name: "pantalla.jpg", mimeType: "image/jpeg", data: Data([0xFF, 0xD8, 0xFF, 0xD9])) }
    public func recognizeText() -> [UINode] {
        guard front == paint.ref.bundleID else { return [] }
        return SimulatedPaint.words.enumerated().map { UINode(id: NodeID(900_000 + UInt32($0.offset)), role: .text, label: $0.element, frame: SimulatedPaint.frame($0.offset)) }
    }

    public func perform(_ action: DriverAction) async throws {
        arrivals.append(.now)
        if let shown { reactions.append(shown.duration(to: arrivals[arrivals.count - 1])); self.shown = nil }
        performed.append(action)
        if options.latency > .zero { try await clock.sleep(for: options.latency) }
        try validate(action)
        let delay: Duration = if case .openApp(let name) = action, let ref = Places.app(name, among: Self.catalog)?.app, !running.contains(ref.bundleID) { options.launch } else { options.reaction }
        if delay == .zero { apply(action); return }
        // Apps handle what they receive in order, however slow they are.
        pending = Task { [pending] in await pending?.value; try? await self.clock.sleep(for: delay); self.apply(action) }
    }

    // MARK: Acting

    private func node(_ id: NodeID) throws -> (UINode, String) {
        let drawing = drawing(of: front, menus: true)
        guard let node = drawing.snapshot.nodes.first(where: { $0.id == id }), let key = drawing.keys[id] else { throw AsterError(.notFound, L("Ese control ya no está.")) }
        return (node, key)
    }
    private func validate(_ action: DriverAction) throws {
        switch action {
        case .press(let id), .showMenu(let id), .setValue(let id, _):
            let (node, key) = try node(id)
            if node.state.contains(.disabled) { throw AsterError(.unsupported, L("Ese control está desactivado.")) }
            if node.role == .secureField, case .setValue = action { throw AsterError(.denied, L("Aster no escribe contraseñas. Introdúcela tú.")) }
            if node.role == .popUp, case .setValue(_, let option) = action, !app(front).options(in: key).contains(option) { throw AsterError(.notFound, L("Esa opción no está en la lista.")) }
            if faults.contains(.refuses(node.label)) { throw AsterError(.unsupported, L("El control no responde.")) }
        case .openApp(let name), .quitApp(let name): guard Places.app(name, among: Self.catalog) != nil else { throw AsterError(.notFound, L("Esa app no está instalada.")) }
        case .menu(let path): guard menuItem(path) != nil else { throw AsterError(.notFound, L("Ese menú no existe.")) }
        case .type: if app(front).text.focus == nil { throw AsterError(.unsupported, L("No hay ningún campo activo.")) }
        default: break
        }
    }
    private func menuItem(_ path: [String]) -> String? {
        guard path.count == 2 else { return nil }
        return app(front).menus.first { $0.title == path[0] }?.items.first { $0.title == path[1] }?.key
    }

    private func apply(_ action: DriverAction) {
        let title = app(front).window, before = front
        switch action {
        case .openApp(let name): if let ref = Places.app(name, among: Self.catalog)?.app { front = ref.bundleID; running.insert(front) }
        case .quitApp(let name): if let ref = Places.app(name, among: Self.catalog)?.app { running.remove(ref.bundleID); if front == ref.bundleID { front = "com.apple.finder" } }
        case .openURL(let url): browser.go(url); front = browser.ref.bundleID; running.insert(front)
        case .openFile(let path): front = finder.ref.bundleID; if path == "~/Downloads" { finder.folder = "Descargas" } else if path == "~/Documents" { finder.folder = "Documentos" } else { finder.opened.append(path) }
        case .press(let id): press(id, .single, real: false)
        case .showMenu(let id): press(id, .secondary, real: false)
        case .focus(let id): if let (_, key) = try? node(id) { edit { $0.text.focus = key; $0.text.allSelected = false } }
        case .setValue(let id, let value): setValue(id, value)
        case .menu(let path): if let key = menuItem(path) { edit { $0.press(key, .single) } }
        case .type(let text): edit { app in
                app.text.type(text.replacingOccurrences(of: "\n", with: ""))
                if text.hasSuffix("\n"), let focus = app.text.focus { app.submit(focus) }
            }
        case .key(let chord): press(chord)
        case .scroll(_, let direction, let amount): scrolled += direction == .down ? amount : direction == .up ? -amount : 0
        case .click(let point, let count, let secondary): click(point, secondary ? .secondary : count > 1 ? .double : .single)
        case .drag: break
        case .closeWindow: running.remove(front); front = "com.apple.finder"
        }
        if case .key(let chord) = action, chord.description == "cmd+c" { return }
        if !target.visible, jumps > 0 { jumps -= 1; target.visible = true; shown = .now }
        changed(window: app(front).window != title, activated: front != before)
    }
    private func press(_ id: NodeID, _ kind: ClickKind, real: Bool) {
        guard let (node, key) = try? node(id), real || !faults.contains(.deaf(node.label)), !node.state.contains(.disabled) else { return }
        edit { app in
            if node.role.isEditable { app.text.focus = key; app.text.allSelected = false }
            else if node.role == .popUp { app.text.openPopUp = app.text.openPopUp == key ? nil : key }
            else if let popUp = app.text.openPopUp { app.text.openPopUp = nil; if key.hasPrefix(popUp + "=") { app.choose(String(key.dropFirst(popUp.count + 1)), in: popUp) } }
            else { app.press(key, kind) }
        }
    }
    private func setValue(_ id: NodeID, _ value: String) {
        guard let (node, key) = try? node(id), !faults.contains(.fakesValues) else { return }
        edit { app in
            switch node.role {
            case .popUp: app.choose(value, in: key)
            case .checkbox, .toggle: if node.state.contains(.checked) != (value == "1") { app.press(key, .single) }
            default: app.text.fields[key] = value; app.text.allSelected = false
            }
        }
    }
    private func press(_ chord: KeyChord) {
        let name = chord.description, drawing = drawing(of: front, menus: false).snapshot
        // Space presses the focused button and Return follows the focused link.
        if let node = drawing.nodes.first(where: { $0.id == drawing.focused }), node.role.isInteractive, !node.role.isEditable, name == "space" || name == "return" { press(node.id, .single, real: true); return }
        edit { app in
            if app.shortcut(name) { return }
            switch name {
            case "return": if let focus = app.text.focus { if focus.hasPrefix("body") { app.text.type("\n") } else { app.submit(focus) } }
            case "escape": app.text.openPopUp = nil
            case "cmd+a": app.text.allSelected = true
            case "cmd+c": if let focus = app.text.focus { clipboard = app.field(focus) }
            case "cmd+v": app.text.type(clipboard)
            case "delete": if let focus = app.text.focus { app.text.fields[focus] = app.text.allSelected ? "" : String(app.field(focus).dropLast()); app.text.allSelected = false }
            default: break
            }
        }
    }
    private func click(_ point: UIPoint, _ kind: ClickKind) {
        if front == paint.ref.bundleID {
            if let i = SimulatedPaint.words.indices.first(where: { SimulatedPaint.frame($0).contains(point) }) { paint.press(SimulatedPaint.words[i], kind) }
            return
        }
        if let hit = drawing(of: front, menus: false).snapshot.nodes.last(where: { $0.role.isInteractive && $0.frame.contains(point) }) { press(hit.id, kind, real: true) }
    }

    // MARK: Apps

    private func app(_ bundle: String) -> any SimulatedApp {
        switch bundle {
        case browser.ref.bundleID: browser
        case mail.ref.bundleID: mail
        case notes.ref.bundleID: notes
        case calculator.ref.bundleID: calculator
        case settings.ref.bundleID: settings
        case paint.ref.bundleID: paint
        case target.ref.bundleID: target
        default: finder
        }
    }
    private func edit(_ change: (inout any SimulatedApp) -> Void) {
        var app = self.app(front)
        change(&app)
        switch app {
        case let new as SimulatedBrowser: browser = new
        case let new as SimulatedMail: mail = new
        case let new as SimulatedNotes: notes = new
        case let new as SimulatedFinder: finder = new
        case let new as SimulatedCalculator: calculator = new
        case let new as SimulatedSettings: settings = new
        case let new as SimulatedTarget: target = new
        default: break
        }
    }
    private func changed(window: Bool = false, activated: Bool = false) {
        revision += 1
        let ref = app(front).ref
        if activated { subscribers.send(.appActivated(ref)) }
        if window { subscribers.send(.windowChanged(ref)) }
        subscribers.send(.contentsChanged(ref, revision: revision))
    }

    /// Everyone listening to the desktop's events.
    private final class Subscribers: @unchecked Sendable {
        // Unchecked: every access to the state goes through `lock`.
        private let lock = NSLock()
        private var all: [Int: AsyncStream<DesktopEvent>.Continuation] = [:]
        private var next = 0
        func stream() -> AsyncStream<DesktopEvent> {
            let (stream, continuation) = AsyncStream.makeStream(of: DesktopEvent.self)
            let id = lock.withLock { next += 1; all[next] = continuation; return next }
            continuation.onTermination = { [weak self] _ in self?.remove(id) }
            return stream
        }
        private func remove(_ id: Int) { lock.withLock { all[id] = nil } }
        func send(_ event: DesktopEvent) { for one in lock.withLock({ Array(all.values) }) { one.yield(event) } }
    }
}
