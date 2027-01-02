import AsterKit
import AsterPolicy
import Foundation

// What each step of the language does with the driver's primitives.
extension StepExecutor {
    mutating func perform(_ step: FlowStep) async throws -> StepOutcome {
        switch step {
        case .openApp(let name): try await open(app: name)
        case .openURL(let url): try await open(url: url)
        case .openFile(let path): try await open(file: path)
        case .press(let target, let kind): try await press(target, kind)
        case .point(let x, let y, let what): try await point(x, y, what)
        case .check(let target, let on): try await check(try await find(target, [.toggle]), on: on)
        case .set(let target, let text, let enter): try await set(target, text, enter: enter)
        case .type(let text, let enter): try await type(text, enter: enter)
        case .key(let chord, let times): try await key(chord, times: times)
        case .menu(let path): try await menu(path)
        case .scroll(let target, let direction, let amount): try await scroll(target, direction, amount)
        case .select(let option, let target): try await select(option, from: target)
        case .search(let text): try await search(text)
        case .wait(let condition): try await wait(condition)
        case .closeWindow: try await closeWindow()
        case .quitApp(let name): try await quit(name)
        case .ask, .look, .say, .done: .verified
        }
    }

    // MARK: Opening

    private func installed(_ name: String) async throws -> AppRef {
        guard let app = Places.app(name, among: await driver.apps())?.app else { throw StepEnd(outcome: .failed(LF("No encuentro la app «%@» en este Mac.", name))) }
        return app
    }
    private mutating func open(app name: String) async throws -> StepOutcome {
        let target = try await installed(name)
        try await authorise(ControlStep(bundleID: target.bundleID, app: target.name, verb: "open", target: target.name))
        app = target
        if await driver.frontmost()?.bundleID == target.bundleID { return .alreadyDone }
        let outcome = try await achieve([.act([.openApp(target.bundleID.isEmpty ? target.name : target.bundleID)])], repeatable: false, within: Pace.launch) { $0.snapshot.app.bundleID == target.bundleID }
        // An app without windows cannot be read, but it can be in front.
        if case .unverified = outcome, await driver.frontmost()?.bundleID == target.bundleID { return .verified }
        return outcome
    }
    private mutating func open(url: String) async throws -> StepOutcome {
        try await authorise(ControlStep(bundleID: "", app: "", verb: "open", target: url, text: url))
        func host(_ address: String?) -> String? { address.flatMap(URL.init)?.host.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } }
        let before = try? await look(), wanted = host(url)
        return try await achieve([.act([.openURL(url)])], repeatable: false, within: Pace.page) { now in
            guard before.map({ now.differs(from: $0) }) ?? true else { return false }
            // A browser that does not say its address still shows that something opened.
            return now.snapshot.url == nil || host(now.snapshot.url) == wanted
        }
    }
    private mutating func open(file path: String) async throws -> StepOutcome {
        try await authorise(ControlStep(bundleID: "", app: "", verb: "open", target: path, text: path))
        let before = try? await look()
        return try await achieve([.act([.openFile(path)])], repeatable: false, within: .seconds(4)) { now in before.map { now.differs(from: $0) } ?? true }
    }

    // MARK: Pressing

    private mutating func press(_ target: Target, _ kind: ClickKind) async throws -> StepOutcome {
        try await press(try await find(target, [.press]), kind)
    }
    private mutating func press(_ first: Found, _ kind: ClickKind, verb: String = "press") async throws -> StepOutcome {
        let serious = StepReviewer.isConsequential(label: first.name)
        let found = try await permit(first, verb, doubt: serious && first.match.kind < .synonym ? LF("No es exactamente lo que has pedido: «%@». Comprueba que es este.", first.name) : nil)
        let node = found.node, before = found.index
        if node.state.contains(.selected), kind == .single, [.tab, .radio, .row].contains(node.role) { return .alreadyDone }
        func click(_ count: Int, secondary: Bool = false) -> [Way] { node.frame.width > 0 ? [.act([.click(node.frame.center, count: count, secondary: secondary)])] : [] }
        let native = before.snapshot.url == nil, reachable = !node.id.isVisual && (node.role.isInteractive || node.abilities.contains(.press))
        var ways: [Way]
        switch kind {
        case .secondary: ways = (node.id.isVisual || !node.abilities.contains(.showMenu) ? [] : [.act([.showMenu(node.id)])]) + click(1, secondary: true)
        case .double: ways = click(2)
        case .open where native && [.row, .cell, .image, .text].contains(node.role): ways = click(2)
        case .single, .open:
            ways = reachable ? [.act([.press(node.id)])] : []
            if reachable, node.abilities.contains(.focus), !node.role.isEditable { ways.append(.focused(node.id, [.key(KeyChord(node.role == .link ? "return" : "space"))])) }
            ways += click(1)
        }
        guard !ways.isEmpty else { throw StepEnd(outcome: .failed(LF("«%@» no se puede pulsar.", found.name))) }
        return try await achieve(ways, repeatable: !serious && Self.showsItsEffect(node.role)) { $0.differs(from: before, focusing: node.role.isEditable ? nil : node.id) }
    }
    /// Pressing these twice is harmless and always leaves a trace. A plain button may have worked in
    /// silence: "+" on a calculator, or something already added to a cart.
    private static func showsItsEffect(_ role: UIRole) -> Bool {
        switch role { case .link, .tab, .row, .cell, .popUp, .menuButton, .menuBarItem, .text, .image: true; default: role.isEditable }
    }

    private mutating func point(_ x: Int, _ y: Int, _ what: String) async throws -> StepOutcome {
        let index = try await look(), frame = index.snapshot.windowFrame
        let place = UIPoint(x: frame.x + frame.width * Double(x) / 1000, y: frame.y + frame.height * Double(y) / 1000)
        // What is written there counts more than what the model says is there: the strictest name decides.
        let names = [what] + index.names(at: place)
        let state = ActionState(feature: "flow", conversation: origin.conversation, exposed: origin.exposed, autonomy: origin.autonomy, request: origin.request)
        let name = names.first { gate.review(scene(index, "press", target: $0), state: state) != .allow || StepReviewer.isConsequential(label: $0) } ?? what
        try await permit(index, "press", target: name)
        return try await achieve([.act([.click(place, count: 1, secondary: false)])], repeatable: false) { $0.differs(from: index) }
    }

    private mutating func check(_ first: Found, on: Bool) async throws -> StepOutcome {
        if first.node.state.contains(.checked) == on { title = StepNarrator.title(naming: title, first.name); return .alreadyDone }
        let found = try await permit(first, "check"), id = found.node.id
        return try await achieve([.act([.press(id)]), .act([.setValue(id, on ? "1" : "0")]), .act([.click(found.node.frame.center, count: 1, secondary: false)])], repeatable: true) {
            $0[id].map { $0.state.contains(.checked) == on } ?? false
        }
    }

    // MARK: Writing

    private static let onWords: Set<String> = ["1", "on", "true", "yes", "si", "activado", "encendido"], offWords: Set<String> = ["0", "off", "false", "no", "desactivado", "apagado"]

    private mutating func set(_ target: Target, _ text: String, enter: Bool) async throws -> StepOutcome {
        let found = try await find(target, [.edit, .choose, .toggle])
        switch found.node.role {
        case .popUp, .menuButton: return try await choose(text, in: found)
        case .checkbox, .toggle, .radio:
            let word = Fold.string(text)
            guard Self.onWords.contains(word) || Self.offWords.contains(word) else { throw StepEnd(outcome: .failed(LF("«%@» solo se puede activar o desactivar.", found.name))) }
            return try await check(found, on: Self.onWords.contains(word))
        case .slider, .stepper: return try await fill(found, text, enter: false)
        case let role where role.isEditable: return try await fill(found, text, enter: enter)
        default: throw StepEnd(outcome: .failed(LF("En «%@» no se puede escribir.", found.name)))
        }
    }

    /// What a field shows after writing in it: apps trim, reflow and drop the last line break.
    private static func same(_ value: String, _ text: String) -> Bool { value == text || plain(value) == plain(text) }
    private static func plain(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    private mutating func fill(_ first: Found, _ text: String, enter: Bool) async throws -> StepOutcome {
        let old = first.node.value
        // Undo does not always bring back what a whole-value change replaced.
        let doubt = origin.exposed && first.node.role == .textArea && old.count > 200 && !text.contains(old) ? L("Sustituye todo el texto que ya hay.") : nil
        let found = try await permit(first, "set", text: enter ? text + "\n" : text, doubt: doubt), id = found.node.id
        var outcome = StepOutcome.alreadyDone
        if !Self.same(old, text) {
            outcome = try await achieve([.act([.setValue(id, text)]), .focused(id, [.key(KeyChord("a", .command))] + Self.pieces(text).map(DriverAction.type))], repeatable: true) { $0[id].map { Self.same($0.value, text) } ?? false }
        }
        guard enter else { return outcome }
        // Return goes to whatever has the focus, so the field must have it.
        if try await look().snapshot.focused != id {
            try await act(.focus(id))
            guard try await settle(pace.patience, until: { $0.snapshot.focused == id }) else { throw StepEnd(outcome: .failed(LF("No se ha podido confirmar «%@» con Intro.", found.name))) }
        }
        let before = try await look()
        let sent = try await achieve([.act([.key(KeyChord("return"))])], repeatable: false) { $0.differs(from: before) }
        // A search that filters while typing has nothing left to do on Return.
        return first.node.role == .searchField && outcome == .verified ? outcome : sent
    }

    /// Short pieces, so that a stop is felt in the middle of a long text.
    private static func pieces(_ text: String) -> [String] {
        var pieces: [String] = [], rest = text[...]
        while !rest.isEmpty { pieces.append(String(rest.prefix(160))); rest = rest.dropFirst(160) }
        return pieces
    }

    private mutating func type(_ text: String, enter: Bool) async throws -> StepOutcome {
        var index = try await look()
        if let anchor = origin.anchor, index.focused.map({ $0.role != anchor.role || $0.identifier != anchor.identifier && index.name(of: $0.id) != anchor.name }) ?? true {
            // A recipe types in the field it learned, not in whatever has the cursor today.
            let field = try await find(Target(anchor.name), [.edit]).node.id
            try await act(.focus(field))
            guard try await settle(pace.patience, until: { $0.snapshot.focused == field }) else { throw StepEnd(outcome: .failed(L("No se ha podido poner el cursor en el campo."))) }
            index = try await look()
        }
        if index.focused?.role.isEditable != true, !index.isMute {
            // "Escribe hola" in a note without the cursor: there is only one place it can mean.
            let areas = index.snapshot.nodes.filter { $0.role == .textArea && !$0.state.contains(.disabled) }
            guard areas.count == 1 else { throw StepEnd(outcome: .failed(L("No hay ningún campo activo donde escribir. Haz clic en él o dime cuál es."))) }
            try await act(.focus(areas[0].id))
            guard try await settle(pace.patience, until: { $0.snapshot.focused == areas[0].id }) else { throw StepEnd(outcome: .failed(L("No se ha podido poner el cursor en el campo."))) }
            index = try await look()
        }
        guard let field = index.snapshot.focused, let place = index.position[field] else {
            // An app that draws itself has no fields to check: it is typed and said to be unverified.
            try await permit(index, "type", text: enter ? text + "\n" : text)
            return try await achieve([.act(Self.pieces(text).map(DriverAction.type) + (enter ? [.key(KeyChord("return"))] : []))], repeatable: false) { $0.differs(from: index) }
        }
        let found = try await permit(Found(index: index, match: index.control(at: place)), "type", text: enter ? text + "\n" : text)
        self.found = found
        let old = Self.plain(found.node.value), wanted = Self.plain(text)
        let outcome = try await achieve([.act(Self.pieces(text).map(DriverAction.type))], repeatable: false) {
            guard let value = $0[field].map({ Self.plain($0.value) }) else { return false }
            return value != old && value.contains(wanted)
        }
        guard enter else { return outcome }
        let before = try await look()
        guard before.snapshot.focused == field else { throw StepEnd(outcome: .failed(LF("No se ha podido confirmar «%@» con Intro.", found.name))) }
        return try await achieve([.act([.key(KeyChord("return"))])], repeatable: false) { $0.differs(from: before) }
    }

    /// Shortcuts that leave no trace on screen: waiting for one would only waste time.
    private static let silent: Set<String> = ["cmd+c", "cmd+s", "shift+cmd+c"]

    private mutating func key(_ chord: KeyChord, times: Int) async throws -> StepOutcome {
        let index = try await look(), focused = index.focused
        try await permit(index, "key", target: focused.map { index.name(of: $0.id) } ?? "", text: chord.description, secure: focused?.role == .secureField && chord.modifiers.isEmpty)
        let silent = Self.silent.contains(chord.description)
        let outcome = try await achieve([.act(Array(repeating: .key(chord), count: times))], repeatable: false, within: silent ? .zero : nil) { $0.differs(from: index) }
        if case .unverified = outcome, silent { return .unverified(L("Este atajo no deja señal en la pantalla.")) }
        return outcome
    }

    // MARK: Menus, lists and scrolling

    private mutating func menu(_ path: [String]) async throws -> StepOutcome {
        let start = clock.now()
        let full = try await look(menus: true)
        guard let items = Self.resolve(path, in: full) else { throw StepEnd(outcome: .failed(LF("No encuentro el menú %@.", path.joined(separator: " › ")))) }
        let names = items.map(\.label)
        if let last = items.last, last.state.contains(.disabled) { throw StepEnd(outcome: .failed(LF("«%@» está desactivado.", last.label))) }
        timing.find += (clock.now() - start).milliseconds
        title = StepNarrator.title(.menu(names))
        let before = try await look()
        try await permit(before, "menu", target: names.joined(separator: " > "))
        return try await achieve([.act([.menu(names)])], repeatable: false) { $0.differs(from: before) }
    }
    /// The real titles for a spoken path. One name alone is looked for in every menu.
    static func resolve(_ path: [String], in index: ElementIndex) -> [UINode]? {
        let nodes = index.snapshot.nodes
        guard let bar = nodes.firstIndex(where: { $0.role == .menuBar }) else { return nil }
        var parent = bar, chosen: [UINode] = []
        for (depth, name) in path.enumerated() {
            let inside = nodes.indices.filter { $0 > parent && index.isInside($0, parent) && (nodes[$0].role == .menuItem || nodes[$0].role == .menuBarItem) }
            let children = depth == 0 && path.count > 1 ? inside.filter { nodes[$0].role == .menuBarItem } : inside
            var snapshot = index.snapshot
            snapshot.nodes = children.map { nodes[$0] }; snapshot.focused = nil
            guard case .found(let match) = ElementMatcher.find(name, in: ElementIndex(snapshot)), let i = index.position[match.node.id] else { return nil }
            // The menus in between, when the item was named alone.
            var between: [UINode] = [], up = Int(index.parents[i])
            while up > parent { if nodes[up].role == .menuItem || nodes[up].role == .menuBarItem { between.insert(nodes[up], at: 0) }; up = Int(index.parents[up]) }
            chosen += between + [nodes[i]]; parent = i
        }
        return chosen
    }

    private mutating func select(_ option: String, from target: Target?) async throws -> StepOutcome {
        if let target { return try await choose(option, in: try await find(target, [.choose])) }
        return try await press(try await find(Target(option), [.press]), .single, verb: "select")
    }
    private mutating func choose(_ option: String, in first: Found) async throws -> StepOutcome {
        func chosen(_ index: ElementIndex) -> Bool { index[first.node.id].map { Fold.string($0.value) == Fold.string(option) } ?? false }
        if chosen(first.index) { return .alreadyDone }
        let found = try await permit(first, "select", target: option), id = found.node.id
        do { if try await achieve([.act([.setValue(id, option)])], repeatable: false, until: chosen) == .verified { return .verified } } catch let error as AsterError where [.unsupported, .notFound, .invalidInput].contains(error.code) {}
        // By hand: open the list and press the option.
        try await act(.press(id))
        var item: UINode?
        guard try await settle(pace.patience, until: { index in
            if case .found(let match) = ElementMatcher.find(option, purpose: .press, in: index), match.node.role == .menuItem, match.kind >= .synonym { item = match.node }
            return item != nil
        }), let item else {
            try await act(.key(KeyChord("escape")))
            throw StepEnd(outcome: .failed(LF("«%@» no tiene la opción «%@».", found.name, option)))
        }
        return try await achieve([.act([.press(item.id)])], repeatable: true) { index in index[id].map { Fold.string($0.value) == Fold.string(item.label) } ?? false }
    }

    private mutating func scroll(_ target: Target?, _ direction: ScrollDirection, _ amount: Double) async throws -> StepOutcome {
        var place: Found?
        if let target { place = try await find(target, [.any]) }
        let before = if let place { place.index } else { try await look() }
        try await permit(before, "scroll", target: place?.name ?? "")
        let outcome = try await achieve([.act([.scroll(place.flatMap { $0.node.id.isVisual ? nil : $0.node.id }, direction, amount: amount)])], repeatable: false) { $0.differs(from: before) }
        if case .unverified = outcome { return .unverified(L("No se ha movido nada: puede que ya estuviera en el extremo.")) }
        return outcome
    }

    private mutating func search(_ text: String) async throws -> StepOutcome {
        let index = try await look()
        if let field = index.snapshot.nodes.indices.first(where: { index.snapshot.nodes[$0].role == .searchField && !index.snapshot.nodes[$0].state.contains(.disabled) }) {
            let place = Found(index: index, match: index.control(at: field))
            found = place
            return try await fill(place, text, enter: true)
        }
        try await permit(index, "key", text: "cmd+f")
        try await act(.key(KeyChord("f", .command)))
        guard try await settle(pace.patience, until: { $0.focused?.role.isEditable == true && $0.snapshot.focused != index.snapshot.focused }) else { throw StepEnd(outcome: .failed(L("Esta app no tiene un buscador que Aster pueda usar."))) }
        return try await type(text, enter: true)
    }

    // MARK: Waiting and closing

    private mutating func wait(_ condition: WaitCondition) async throws -> StepOutcome {
        func shows(_ text: String) -> (ElementIndex) -> Bool { { if case .missing = ElementMatcher.find(text, in: $0) { false } else { true } } }
        switch condition {
        case .time(let milliseconds): try await clock.sleep(for: .milliseconds(milliseconds)); return .verified
        case .appears(let text):
            guard try await settle(.seconds(15), until: shows(text)) else { throw StepEnd(outcome: .failed(LF("No ha aparecido «%@».", text))) }
        case .disappears(let text):
            guard try await settle(.seconds(30), until: { !shows(text)($0) }) else { throw StepEnd(outcome: .failed(LF("«%@» sigue en la pantalla.", text))) }
        case .settled:
            let limit = clock.now() + Pace.page
            while clock.now() < limit {
                let seen = eyes.changes.current
                await eyes.changes.wait(after: seen, atMost: .milliseconds(400), clock: clock)
                try Task.checkCancellation()
                if eyes.changes.current == seen { break }
            }
        }
        return .verified
    }

    private mutating func closeWindow() async throws -> StepOutcome {
        let before = try await look()
        try await permit(before, "close", target: before.snapshot.window)
        return try await achieve([.act([.closeWindow])], repeatable: false) { $0.differs(from: before) }
    }
    private mutating func quit(_ name: String) async throws -> StepOutcome {
        let target = try await installed(name), front = await driver.frontmost()?.bundleID == target.bundleID
        let window = front ? (try? await look())?.place ?? "" : ""
        try await authorise(ControlStep(bundleID: target.bundleID, app: target.name, window: window, verb: "quit", target: target.name))
        app = target
        return try await achieve([.act([.quitApp(target.bundleID.isEmpty ? target.name : target.bundleID)])], repeatable: false, within: front ? .seconds(4) : .zero) { front && $0.snapshot.app.bundleID != target.bundleID }
    }
}
