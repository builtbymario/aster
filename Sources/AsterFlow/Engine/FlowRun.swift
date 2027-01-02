import AsterKit
import Foundation

public struct FlowConfiguration: Sendable {
    /// Which model writes the steps that Estela does not know by itself.
    public var route: ModelRoute
    public var maximumRounds: Int
    /// Steps a model may write in one answer, and in the whole task.
    public var stepsPerPlan: Int, stepsPerTask: Int
    /// Ask the model during a pause in the sentence, to have the answer ready when it ends.
    public var preparesEarly: Bool
    /// Remember what worked, to repeat it without a model.
    public var learns: Bool
    /// Propose every change and wait for a yes, also when the person gives the command.
    public var asksFirst: Bool
    public init(route: ModelRoute = .automatic(.fast), maximumRounds: Int = 10, stepsPerPlan: Int = 40, stepsPerTask: Int = 60, preparesEarly: Bool = true, learns: Bool = true, asksFirst: Bool = false) {
        self.route = route; self.maximumRounds = maximumRounds; self.stepsPerPlan = stepsPerPlan; self.stepsPerTask = stepsPerTask; self.preparesEarly = preparesEarly; self.learns = learns; self.asksFirst = asksFirst
    }
}

/// What every run shares.
struct FlowServices: Sendable {
    let driver: any DesktopDriver, gate: any PolicyGate, approvals: any ApprovalCenter, router: (any ModelRouting)?
    let audit: any AuditLog, recipes: any RecipeStore, chosen: Locked<FlowConfiguration>, clock: any FlowClock, eyes: Eyes
    var configuration: FlowConfiguration { chosen.current }
    /// The last task that worked, in case the person wants to keep it.
    let last = Locked<(command: String, done: [StepResult])?>(nil)
}

/// What a run is given to do. Speech gives it in parts.
enum FlowWork: Sendable {
    /// Safe steps from a sentence that has not ended.
    case early([FlowStep])
    case command(String, ReflexSession, FlowPlanner.Opening?)
    case steps([FlowStep])
}

/// One task from beginning to end. It lives in a single task: nothing here runs at the same time.
struct FlowRun {
    let id: UUID, services: FlowServices, control: RunControl, caller: ActionState
    let emit: @Sendable (FlowEvent) -> Void
    let ask: @Sendable (FlowQuestion) async -> FlowAnswer?

    var executor: StepExecutor
    var done: [StepResult] = []
    var command: String
    private var problem: StepOutcome?
    private var doubts: [FlowStep: String] = [:]
    /// Whether a model wrote steps, and whether the person answered something: both decide what can be learned.
    var wroteModel = false, asked = false
    private let auditor: AsyncStream<AuditEvent>.Continuation, audits: AsyncStream<AuditEvent>
    private let started = Date()

    struct Ending { var status: RunStatus; var message: String }

    init(id: UUID, command: String, services: FlowServices, control: RunControl, caller: ActionState, emit: @escaping @Sendable (FlowEvent) -> Void, ask: @escaping @Sendable (FlowQuestion) async -> FlowAnswer?) {
        self.id = id; self.command = command; self.services = services; self.control = control; self.caller = caller; self.emit = emit; self.ask = ask
        (audits, auditor) = AsyncStream.makeStream()
        executor = StepExecutor(services: services, control: control, emit: emit, ask: ask)
    }

    mutating func run(_ inbox: AsyncStream<FlowWork>) async {
        let watching = services.eyes.watch(control) { [emit] in emit(.paused) }
        // Written in order and apart: the audit never delays a step.
        let writing = Task { [audits, audit = services.audit] in for await event in audits { await audit.append(event) } }
        emit(.started(run: id, command: command))
        var ending = Ending(status: .stopped, message: L("Detenido."))
        do {
            for await work in inbox {
                switch work {
                case .early(let steps): problem = try await follow(steps, .reflex)?.outcome
                case .steps(let steps): ending = finished(try await follow(steps, .reflex)?.outcome)
                case .command(let text, let session, let opening): command = text; ending = try await carryOut(text, session, opening)
                }
            }
        } catch let error as AsterError { ending = Ending(status: .failed, message: error.message) } catch {}
        if control.isStopped { ending = Ending(status: .stopped, message: L("Detenido.")) }
        if ending.status == .completed {
            services.last.withLock { [command, done] in $0 = (command, done) }
            await learn()
        }
        watching.cancel(); auditor.finish()
        await writing.value
        let steps = done.map { result in RunStep(title: result.report.title, detail: result.report.outcome.note, status: result.report.outcome.status, milliseconds: result.report.timing.total) }
        emit(.finished(FlowResult(status: ending.status, message: ending.message, record: RunRecord(id: id, feature: "flow", title: command, status: ending.status, started: started, ended: Date(), conversation: caller.conversation, steps: steps, summary: ending.message))))
    }

    // MARK: Understanding

    private mutating func carryOut(_ text: String, _ session: ReflexSession, _ opening: FlowPlanner.Opening?) async throws -> Ending {
        let start = services.clock.now()
        func known(_ source: FlowSource) { emit(.understood(source, milliseconds: (services.clock.now() - start).milliseconds)) }
        var context = ReflexContext(apps: await services.driver.apps(), front: await services.driver.frontmost())
        var reading = session, (result, pending) = reading.finish(text, context: context)
        if !result.understood || result.needsScreen, result.control == nil, let screen = try? await services.eyes.look() {
            context.screen = screen
            var again = session
            let second = again.finish(text, context: context)
            if second.result.understood || second.result.steps.count >= result.steps.count { (result, pending) = second }
        }
        doubts = result.doubts
        // «Continuar» with nothing paused is a button.
        if result.control == .resume { pending = [.press(Target(text), .single)] }

        if result.understood, problem == nil {
            known(.reflex)
            guard let failure = try await follow(pending, .reflex) else { return finished(nil) }
            guard case .failed = failure.outcome, services.router != nil else { return finished(failure.outcome) }
            problem = failure.outcome
        }
        if problem == nil || done.allSatisfy({ !$0.acted }), let (recipe, slots) = await recipe(for: text) {
            known(.recipe)
            problem = try await replay(recipe, slots)
            guard case .failed? = problem, services.router != nil else { return finished(problem) }
        }
        guard let router = services.router else {
            if let problem { return finished(problem) }
            return Ending(status: .failed, message: L("No he entendido la orden. Dila de otra forma o conecta un modelo en Ajustes."))
        }
        known(.model); wroteModel = true
        // The beginning that was understood does not need to wait for a model.
        if problem == nil, !result.understood, result.confidence >= ReflexParser.certain {
            problem = try await follow(Array(pending.prefix(while: \.isHarmless)), .reflex)?.outcome
        }
        return try await plan(opening?.planner ?? FlowPlanner(router: router, route: services.configuration.route, usage: UsageContext(feature: "flow", conversation: caller.conversation), gate: services.gate, task: text), opening: opening?.stream)
    }

    // MARK: Steps

    /// Runs steps in order; returns the first that did not work.
    mutating func follow(_ steps: [FlowStep], _ source: FlowSource) async throws -> (outcome: StepOutcome, rest: [FlowStep])? {
        for (i, written) in steps.enumerated() {
            for step in try await settled(written) {
                if let outcome = try await take(step, origin(source))?.outcome, !outcome.succeeded { return (outcome, Array(steps[i...])) }
            }
        }
        return nil
    }
    /// The whole sentence is read before its dialogs exist: "…, escribe Ana en Para" can only be told
    /// from a text that ends in "en Para" once «Para» is, or is not, on screen.
    /// And "pulsa 7 por 8 igual" becomes four keys once there is a calculator.
    private mutating func settled(_ step: FlowStep) async throws -> [FlowStep] {
        guard let clause = doubts[step] else { return [step] }
        for attempt in 0..<2 {
            let seen = services.eyes.changes.current
            guard let screen = try? await services.eyes.look() else { return [step] }
            let reading = ReflexParser().parse(clause, context: ReflexContext(front: screen.snapshot.app, screen: screen))
            let isSequence = reading.steps.count > 1 && reading.steps.allSatisfy { if case .press = $0 { true } else { false } }
            if reading.understood, reading.steps.count == 1 || isSequence, reading.steps != [step] { return reading.steps }
            if attempt == 0 { await services.eyes.changes.wait(after: seen, atMost: executor.pace.patience, clock: services.clock) }
        }
        return [step]
    }
    func origin(_ source: FlowSource, refs: RefTable? = nil) -> StepOrigin {
        StepOrigin(source: source, exposed: caller.exposed || source == .model, request: caller.request.isEmpty ? command : caller.request, conversation: caller.conversation, autonomy: caller.autonomy,
                   asksFirst: services.configuration.asksFirst, refs: refs)
    }

    /// One step. When the person takes over first, it waits for them and starts it again, except for a
    /// model's step: what the model saw is no longer there, so it returns nil.
    mutating func take(_ step: FlowStep, _ origin: StepOrigin) async throws -> StepReport? {
        while true {
            try await control.waitUntilRunning()
            do {
                let result = try await executor.run(step, number: done.count + 1, origin: origin)
                done.append(result); audit(result, origin.source)
                if case .stopped = result.report.outcome { throw CancellationError() }
                return result.report
            } catch is RunControl.Interrupted {
                if control.isStopped { throw CancellationError() }
                if origin.source == .model { try await control.waitUntilRunning(); return nil }
            }
        }
    }

    func finished(_ outcome: StepOutcome?) -> Ending {
        switch outcome {
        case .refused(let reason): return Ending(status: .stopped, message: reason)
        case .failed(let reason): return Ending(status: .failed, message: reason)
        case .stopped: return Ending(status: .stopped, message: L("Detenido."))
        default:
            let doubtful = done.filter { if case .unverified = $0.report.outcome { true } else { false } }
            guard let first = doubtful.first else { return Ending(status: .completed, message: L("Hecho.")) }
            return Ending(status: .completed, message: LF("Hecho, pero no he podido comprobar este paso: %@.", first.report.title))
        }
    }

    /// What was done, never what was written: names of rows and links may be somebody's messages.
    private func audit(_ result: StepResult, _ source: FlowSource) {
        let verb = result.report.step.json["do"]?.string ?? "", contents: Set<UIRole> = [.row, .cell, .link, .text, .tab]
        var target = result.anchor.map { contents.contains($0.role) || $0.role.isEditable && $0.identifier.isEmpty && $0.name.count > 40 ? $0.role.rawValue : String($0.name.prefix(80)) } ?? ""
        if case .openURL(let url) = result.report.step { target = URL(string: url)?.host ?? "" }
        auditor.yield(AuditEvent(action: "flow.step", actor: "flow", target: [result.app?.name, target].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "), outcome: result.report.outcome.word,
                                 detail: ["verb": verb, "source": source.rawValue, "ms": String(Int(result.report.timing.total.rounded())), "run": id.uuidString]))
    }
}

extension StepOutcome {
    /// For the audit and the model.
    var word: String {
        switch self {
        case .verified: "ok"
        case .unverified: "unverified"
        case .alreadyDone: "already"
        case .refused: "refused"
        case .handedOff: "person"
        case .failed: "failed"
        case .stopped: "stopped"
        }
    }
    /// For the person.
    var note: String {
        switch self {
        case .verified: ""
        case .unverified(let why), .refused(let why), .failed(let why): why
        case .alreadyDone: L("Ya estaba así.")
        case .handedOff: L("Lo has hecho tú.")
        case .stopped: L("Detenido.")
        }
    }
    var status: RunStatus {
        switch self { case .verified, .unverified, .alreadyDone, .handedOff: .completed; case .failed: .failed; case .refused, .stopped: .stopped }
    }
}

extension FlowStep {
    /// Can be undone by looking the other way: done before a sentence ends or before a model answers.
    var isHarmless: Bool {
        switch self {
        case .openApp, .openURL, .openFile, .scroll, .wait: true
        case .key(let chord, _): ["cmd+t", "cmd+l", "cmd+f"].contains(chord.description)
        default: false
        }
    }
}
