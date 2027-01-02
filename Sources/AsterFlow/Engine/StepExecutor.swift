import AsterKit
import AsterPolicy
import Foundation

/// Where a step comes from. What it may do without asking depends on it.
struct StepOrigin: Sendable {
    var source: FlowSource
    /// Whoever wrote the step had read content by others.
    var exposed: Bool
    /// The person's own words.
    var request: String
    var conversation: UUID?
    var autonomy: Autonomy?
    /// The person wants to see each change before it happens.
    var asksFirst = false
    /// What each number meant when the model read the screen.
    var refs: RefTable?
    /// How a recipe finds the control again, and the app it was in.
    var anchor: Anchor?
    var app: String?
}

/// Ends a step from anywhere inside it.
struct StepEnd: Error { var outcome: StepOutcome }

/// A control seen in one look, with the window as it was then.
struct Found {
    var index: ElementIndex
    var match: ElementMatch
    var node: UINode { match.node }
    var name: String { match.name }
}

struct StepResult: Sendable {
    var report: StepReport
    var app: AppRef?
    var anchor: Anchor?
    /// Something was sent to the Mac, whatever came of it.
    var acted: Bool
}

/// Does one step, whoever wrote it: find the control, ask the policy about its real name, act at
/// once, and look for the effect. If the first way has none, it tries the next one.
struct StepExecutor {
    let driver: any DesktopDriver, gate: any PolicyGate, approvals: any ApprovalCenter, clock: any FlowClock
    let control: RunControl, eyes: Eyes
    let emit: @Sendable (FlowEvent) -> Void
    let ask: @Sendable (FlowQuestion) async -> FlowAnswer?

    var pace = Pace()
    var origin = StepOrigin(source: .reflex, exposed: false, request: "")
    /// The previous step opened something that may still be loading.
    var arriving = false
    var timing = StepTiming()
    private var number = 0
    /// Something was sent to the Mac: from here on the step is never repeated.
    private var acted = false
    var found: Found?
    var app: AppRef?
    var title = ""

    init(services: FlowServices, control: RunControl, emit: @escaping @Sendable (FlowEvent) -> Void, ask: @escaping @Sendable (FlowQuestion) async -> FlowAnswer?) {
        driver = services.driver; gate = services.gate; approvals = services.approvals; clock = services.clock; eyes = services.eyes
        self.control = control; self.emit = emit; self.ask = ask
    }

    /// Throws only when the person took over before anything was done: the step can start again.
    mutating func run(_ step: FlowStep, number: Int, origin: StepOrigin) async throws -> StepResult {
        self.number = number; self.origin = origin
        timing = StepTiming(); acted = false; found = nil; app = nil; title = StepNarrator.title(step)
        emit(.stepStarted(number: number, title: title))
        let outcome: StepOutcome
        do { outcome = try await perform(step) } catch let end as StepEnd { outcome = end.outcome } catch let error as AsterError {
            outcome = .failed(error.message)
        } catch where control.isStopped || error is CancellationError { outcome = .stopped } catch let error as RunControl.Interrupted {
            guard acted else { throw error }
            outcome = .unverified(L("Has tomado el control antes de poder comprobarlo."))
        }
        if case .openApp = step { arriving = true } else if case .openURL = step { arriving = true } else { arriving = false }
        let report = StepReport(number: number, step: step, title: title, outcome: control.isStopped && !outcome.succeeded ? .stopped : outcome, timing: timing)
        emit(.stepFinished(report))
        return StepResult(report: report, app: app, anchor: found.map { Anchor(role: $0.node.role, identifier: $0.node.identifier, name: $0.name, section: $0.match.section) }, acted: acted)
    }

    // MARK: Seeing

    mutating func look(menus: Bool = false, everything: Bool = false) async throws -> ElementIndex {
        try control.check()
        let index = try await eyes.look(menus: menus, everything: everything)
        app = index.snapshot.app
        return index
    }

    private enum Sight { case one(ElementMatch), several([ElementMatch]), none }

    /// Finds the control, waiting for it as long as the window keeps changing.
    mutating func find(_ target: Target, _ purposes: [ElementQuery.Purpose]) async throws -> Found {
        let start = clock.now(), limit: Duration = arriving ? Pace.page : .seconds(5)
        let quiet: Duration = arriving ? .milliseconds(2500) : max(pace.patience, .milliseconds(700))
        var asleep: ElementMatch?, last = false, tries = 0
        defer { timing.find += (clock.now() - start).milliseconds }
        while true {
            let seen = eyes.changes.current
            let index = try await look()
            var sight = try sight(of: target, purposes, in: index), place = index
            // Out of view, but the app can still reach it.
            if case .none = sight, tries == 0 || last { place = try await look(everything: true); sight = try self.sight(of: target, purposes, in: place) }
            tries += 1
            switch sight {
            case .one(let match) where !match.node.state.contains(.disabled): return settle(on: Found(index: place, match: match))
            case .one(let match): asleep = match
            case .several(let matches): return settle(on: try await choose(among: matches))
            case .none: asleep = nil
            }
            guard !last else { break }
            let left = limit - (clock.now() - start)
            await eyes.changes.wait(after: seen, atMost: min(left, quiet), clock: clock)
            try Task.checkCancellation()
            // Nothing is on its way: one last look, for apps that do not tell when they change.
            last = eyes.changes.current == seen || left <= .zero
        }
        if let asleep { throw StepEnd(outcome: .failed(LF("«%@» está desactivado.", asleep.name))) }
        throw StepEnd(outcome: .failed(LF("No encuentro «%@» en la ventana.", target.text.isEmpty ? target.ref.flatMap { origin.refs?.entry($0)?.name } ?? "" : target.text)))
    }
    private mutating func settle(on found: Found) -> Found {
        self.found = found
        return found
    }

    private func sight(of target: Target, _ purposes: [ElementQuery.Purpose], in index: ElementIndex) throws -> Sight {
        if let app = origin.app, app != index.snapshot.app.bundleID { return .none }
        if let anchor = origin.anchor { return anchor.find(in: index).map(Sight.one) ?? .none }
        if let ref = target.ref {
            guard let entry = origin.refs?.entry(ref) else { throw StepEnd(outcome: .failed(LF("No hay ningún control con el número %@.", String(ref)))) }
            let nodes = index.snapshot.nodes
            // The same element with another name is another button for whoever chose it.
            if let i = index.position[entry.node], nodes[i].role == entry.role, entry.role.isEditable || index.name(at: i) == entry.name { return .one(index.control(at: i)) }
            let twins = nodes.indices.filter { nodes[$0].role == entry.role && index.name(at: $0) == entry.name && index.section(of: $0) == entry.section }
            return twins.count == 1 ? .one(index.control(at: twins[0])) : .none
        }
        for purpose in purposes {
            switch ElementMatcher.find(target.text, purpose: purpose, in: index) {
            case .found(let match): return .one(match)
            case .ambiguous(let matches): return .several(matches)
            case .missing: continue
            }
        }
        return .none
    }

    /// Several fit. The person settles their own words; whoever wrote the rest of the steps gets the list back.
    private mutating func choose(among matches: [ElementMatch]) async throws -> Found {
        let shown = Array(matches.prefix(6)), labels = Self.labels(shown)
        guard origin.source == .reflex, !origin.exposed else {
            let list = zip(shown, labels).map { match, label in (origin.refs?.shown(match.node.id)).map { "\($0): \(label)" } ?? label }.joined(separator: ", ")
            throw StepEnd(outcome: .failed(LF("Hay varios que encajan: %@.", list)))
        }
        let question = FlowQuestion(text: LF("Hay varios «%@». ¿Cuál?", shown[0].name), options: labels)
        let start = clock.now()
        let answer = await waiting { [ask] in await ask(question) }
        timing.find -= (clock.now() - start).milliseconds
        try Task.checkCancellation()
        let choice: Int? = switch answer {
        case .option(let i): i
        case .text(let text): Self.option(text, in: labels)
        case .cancel, nil: nil
        }
        guard let choice, shown.indices.contains(choice) else { throw StepEnd(outcome: .refused(L("Cancelado."))) }
        return try await reread(shown[choice])
    }
    private static func labels(_ matches: [ElementMatch]) -> [String] {
        let sections = Set(matches.map(\.section))
        return matches.enumerated().map { i, match in
            if Set(matches.map(\.name)).count == matches.count { return match.name }
            return sections.count == matches.count && !match.section.isEmpty ? match.section : LF("%@ (%@.º)", match.name, String(i + 1))
        }
    }
    /// "El del teclado", "el segundo", "2".
    static func option(_ answer: String, in options: [String]) -> Int? {
        let words = Set(Fold.words(answer)).subtracting(Lexicon.smallWords)
        if let number = words.lazy.compactMap({ Int($0) ?? Lexicon.ordinals[$0] }).first, options.indices.contains(number - 1) { return number - 1 }
        let hits = options.indices.filter { !words.isDisjoint(with: Fold.words(options[$0])) }
        return hits.count == 1 ? hits[0] : nil
    }

    /// The same control in a fresh look, after time went by; it must still be what it was.
    private mutating func reread(_ old: ElementMatch) async throws -> Found {
        let index = try await returnToApp()
        guard let i = index.position[old.node.id], index.snapshot.nodes[i].role == old.node.role, index.name(at: i) == old.name else {
            throw StepEnd(outcome: .failed(L("La pantalla ha cambiado mientras decidías. No se ha hecho nada.")))
        }
        return Found(index: index, match: index.control(at: i))
    }

    /// The person may have answered from another app.
    private mutating func returnToApp() async throws -> ElementIndex {
        if let app, let now = await driver.frontmost(), now.bundleID != app.bundleID {
            try await act(.openApp(app.bundleID))
            _ = try await settle(Pace.launch) { $0.snapshot.app.bundleID == app.bundleID }
        }
        return try await look()
    }

    // MARK: Permission

    func scene(_ index: ElementIndex, _ verb: String, target: String, text: String? = nil, secure: Bool = false) -> ControlStep {
        ControlStep(bundleID: index.snapshot.app.bundleID, app: index.snapshot.app.name, window: index.place, url: index.snapshot.url, verb: verb, target: target, text: text, secureField: secure)
    }

    /// Reviews what is about to happen to a control and returns it ready to use.
    mutating func permit(_ found: Found, _ verb: String, target: String? = nil, text: String? = nil, doubt: String? = nil) async throws -> Found {
        if verb != "select" { title = StepNarrator.title(naming: title, found.name) }
        let step = scene(found.index, verb, target: target ?? found.name, text: text, secure: found.node.role == .secureField)
        guard try await authorise(step, doubt: doubt) else { emit(.target(number: number, name: found.name, frame: found.node.frame)); return found }
        let fresh = try await reread(found.match)
        guard scene(fresh.index, verb, target: step.target, text: text, secure: step.secureField) == step else { throw StepEnd(outcome: .failed(L("La pantalla ha cambiado mientras decidías. No se ha hecho nada."))) }
        emit(.target(number: number, name: fresh.name, frame: fresh.node.frame))
        return fresh
    }

    /// Reviews a step for the window or its focus, which must be the same after an answer.
    mutating func permit(_ index: ElementIndex, _ verb: String, target: String = "", text: String? = nil, secure: Bool = false) async throws {
        guard try await authorise(scene(index, verb, target: target, text: text, secure: secure)) else { return }
        let now = try await returnToApp()
        guard now.snapshot.app == index.snapshot.app, now.place == index.place, now.snapshot.url == index.snapshot.url, now.snapshot.focused == index.snapshot.focused, now.snapshot.windowFrame == index.snapshot.windowFrame else {
            throw StepEnd(outcome: .failed(L("La pantalla ha cambiado mientras decidías. No se ha hecho nada.")))
        }
    }

    /// Verbs that only show something.
    private static let harmless: Set<String> = ["open", "scroll", "look"]

    /// Returns true when the person had to answer, so the screen must be read again.
    @discardableResult
    mutating func authorise(_ step: ControlStep, doubt: String? = nil) async throws -> Bool {
        let start = clock.now()
        var verdict = gate.review(step, state: ActionState(feature: "flow", conversation: origin.conversation, exposed: origin.exposed, autonomy: origin.autonomy, request: origin.request))
        let serious = step.verb != "open" && StepReviewer.isConsequential(label: step.target)
        if case .allow = verdict {
            if step.secureField, ["type", "set"].contains(step.verb) { verdict = .handOff(reason: L("Es un campo de contraseña. Escríbela tú.")) }
            else if let doubt { verdict = .ask(reason: doubt, canRemember: false) }
            else if origin.asksFirst, !Self.harmless.contains(step.verb) { verdict = .ask(reason: L("Elegiste que Estela pregunte antes de cada cambio."), canRemember: false) }
            else if serious, origin.exposed, ["press", "select", "menu"].contains(step.verb) { verdict = .ask(reason: L("Lo propone la IA después de leer la pantalla y puede tener consecuencias."), canRemember: false) }
        }
        timing.review += (clock.now() - start).milliseconds
        switch verdict {
        case .allow: return false
        case .block(let reason): throw StepEnd(outcome: .refused(reason))
        case .handOff(let reason):
            // Paused before saying so: the answer may come at once.
            control.pause()
            emit(.handOff(reason: reason))
            try await control.waitUntilRunning()
            throw StepEnd(outcome: .handedOff)
        case .ask(let reason, let canRemember):
            let request = ApprovalRequest(conversation: origin.conversation, title: title, detail: Self.detail(step), tool: "mac_control", effect: serious ? .irreversible : .writeExternal, reason: reason, canRemember: canRemember)
            emit(.waitingApproval(request))
            let decision = await waiting { [approvals] in await approvals.ask(request) }
            try Task.checkCancellation()
            guard let decision, decision != .deny else { throw StepEnd(outcome: .refused(L("No lo has permitido."))) }
            if decision == .allowAlways, canRemember { await gate.remember(request) }
            return true
        }
    }
    /// Everything the person needs to decide, the text included: it is their screen.
    private static func detail(_ step: ControlStep) -> String {
        var lines = [step.app.isEmpty ? nil : LF("App: %@", step.app), step.window.isEmpty ? nil : LF("Ventana: %@", step.window), step.url.map { LF("Página: %@", $0) }]
        lines.append(step.target.isEmpty ? nil : LF("Control: %@", step.target))
        lines.append(step.text.map { LF("Texto: %@", $0) })
        return lines.compactMap { $0 }.joined(separator: "\n")
    }

    /// Waits for the person. Meanwhile their hands on the Mac are welcome, and a stop ends the wait.
    private func waiting<Value: Sendable>(_ question: @escaping @Sendable () async -> Value?) async -> Value? {
        control.beginYielding(); defer { control.endYielding() }
        let reply = Reply<Value>()
        let asking = Task { reply.give(await question()) }
        defer { asking.cancel() }
        return await reply.wait()
    }

    // MARK: Acting

    /// Nothing asynchronous may come between the check and the action.
    mutating func act(_ action: DriverAction) async throws {
        try control.check()
        acted = true
        try await driver.perform(action)
    }

    enum Way {
        case act([DriverAction])
        /// Only if the control really takes the focus: keys sent elsewhere would be dangerous.
        case focused(NodeID, [DriverAction])
    }

    /// Tries each way until one shows its effect. The next way follows a refusal; after the app
    /// accepted it, only what is `repeatable` is tried again: a slow «Enviar» must not be sent twice.
    mutating func achieve(_ ways: [Way], repeatable: Bool, within limit: Duration? = nil, until met: (ElementIndex) -> Bool) async throws -> StepOutcome {
        var accepted = false, refusal: AsterError?
        for way in ways where repeatable || !accepted {
            let start = clock.now()
            do {
                switch way {
                case .act(let actions): for action in actions { try await act(action) }
                case .focused(let id, let actions):
                    try await act(.focus(id))
                    guard try await settle(.milliseconds(300), until: { $0.snapshot.focused == id }) else { continue }
                    for action in actions { try await act(action) }
                }
                accepted = true
            } catch let error as AsterError where error.code == .unsupported || error.code == .timeout {
                refusal = error
                // A hung app may still do it later.
                accepted = accepted || error.code == .timeout
                timing.act += (clock.now() - start).milliseconds
                continue
            }
            let sent = clock.now()
            timing.act += (sent - start).milliseconds
            if try await settle(limit ?? pace.patience, until: met) { pace.observed(clock.now() - sent); return .verified }
        }
        if !accepted, let refusal { throw refusal }
        return .unverified(L("La app lo ha aceptado, pero no se ve ningún cambio."))
    }

    /// Looks at once, at every change and now and then, because a change can arrive without notice: an app
    /// that came to the front unannounced would cost all the time it had to open.
    mutating func settle(_ limit: Duration, until met: (ElementIndex) -> Bool) async throws -> Bool {
        let start = clock.now(), takeovers = control.takeoverCount
        defer { timing.verify += (clock.now() - start).milliseconds }
        while true {
            let seen = eyes.changes.current
            // A window that is opening or closing cannot be read yet: that is not a failure.
            if let index = try? await eyes.look(), met(index) { return true }
            try Task.checkCancellation()
            guard control.takeoverCount == takeovers else { throw RunControl.Interrupted() }
            let left = limit - (clock.now() - start)
            guard left > .zero else { return false }
            let pause = min(left, .milliseconds(250))
            await eyes.changes.wait(after: seen, atMost: pause, clock: clock)
            // Drawn windows change without telling: the last look has to read the picture again.
            if pause == left, eyes.changes.current == seen { eyes.changes.fire() }
        }
    }
}

extension Anchor {
    /// Exactly one control must fit, from the most stable trait to the least. Anything else is not found.
    func find(in index: ElementIndex) -> ElementMatch? {
        let nodes = index.snapshot.nodes, alike = nodes.indices.filter { nodes[$0].role == role }
        let key = Fold.string(name)
        func only(_ hits: [Int]) -> ElementMatch? { hits.count == 1 ? index.control(at: hits[0]) : nil }
        if !identifier.isEmpty {
            let hits = alike.filter { nodes[$0].identifier == identifier }
            // Lists repeat identifiers: then the name decides.
            if let match = only(hits) ?? only(hits.filter { Fold.string(index.name(at: $0)) == key }) { return match }
        }
        guard !key.isEmpty else { return nil }
        let named = alike.filter { Fold.string(index.name(at: $0)) == key }
        return only(named) ?? only(named.filter { Fold.string(index.section(of: $0)) == Fold.string(section) })
    }
}
