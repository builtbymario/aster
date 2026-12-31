import AsterKit
import Foundation

/// Estela: does on the Mac what a person says, as they say it.
///
/// What it understands by itself runs at once, without a model. What it does not, a fast model writes
/// step by step while the steps already run. Every step goes through the same executor and the same
/// policy, and the person's hand on the mouse always wins.
public actor FlowEngine {
    private let services: FlowServices
    private let live = Locked<LiveRun?>(nil)
    private let listeners = Listeners()
    private var speech: Speech?

    /// Without `router`, only what the reflexes and the learned recipes understand.
    public init(driver: any DesktopDriver, gate: any PolicyGate, approvals: any ApprovalCenter, router: (any ModelRouting)? = nil, audit: any AuditLog = NoAuditLog(),
                recipes: any RecipeStore = MemoryRecipeStore(), configuration: FlowConfiguration = .init(), clock: any FlowClock = SystemFlowClock()) {
        services = FlowServices(driver: driver, gate: gate, approvals: approvals, router: router, audit: audit, recipes: recipes, chosen: Locked(configuration), clock: clock, eyes: Eyes(driver: driver))
    }

    /// Applies to what starts from now on.
    public nonisolated func update(_ configuration: FlowConfiguration) { services.chosen.withLock { $0 = configuration } }

    // MARK: Commands

    /// Carries out a command and tells how it goes; the last event is always `.finished`. A new command
    /// stops the previous one, and so does letting go of the stream. `caller` says who asks when it is
    /// not the person directly: a chat that read outside content passes `exposed`.
    public nonisolated func run(_ command: String, caller: ActionState = ActionState(feature: "flow")) -> AsyncStream<FlowEvent> {
        if let answered = obey(command) { return answered }
        let (run, events) = start(command, caller)
        run.give(.command(command, ReflexSession(), nil), last: true)
        return events
    }
    /// Runs steps that are already written, through the same reviews.
    public nonisolated func run(steps: [FlowStep], title: String, caller: ActionState = ActionState(feature: "flow")) -> AsyncStream<FlowEvent> {
        let (run, events) = start(title, caller)
        run.give(.steps(steps), last: true)
        return events
    }

    /// Nothing else is done after this returns, except what the Mac had already received.
    public nonisolated func stop() { live.current?.stop() }
    /// After the person took over, or did the step they were asked to do.
    public nonisolated func resume() { if let run = live.current { run.control.resume { run.emit(.resumed) } } }
    public nonisolated func answer(_ answer: FlowAnswer) { live.current?.question.current?.give(answer) }
    /// Every event of every run, for whoever only watches.
    public nonisolated func events() -> AsyncStream<FlowEvent> { listeners.stream() }

    /// Keeps the last task that worked, with its texts, to repeat it with the same phrase and no model.
    public func saveLastTask() async throws -> Recipe {
        guard let last = services.last.current, !last.done.isEmpty else { throw AsterError(.notFound, L("Todavía no hay ninguna tarea que guardar. Haz una y guárdala después.")) }
        guard let new = RecipeBook.learn(last.command, last.done, constants: true) else { throw AsterError(.unsupported, L("Esta tarea no se puede repetir sola: tuvo pasos que hiciste tú o que no se pudieron comprobar.")) }
        let recipe = try await services.recipes.recipes().first { $0.pattern == new.pattern }.map { RecipeBook.merge(new, into: $0) } ?? new
        try await services.recipes.save(recipe)
        return recipe
    }

    // MARK: Speech

    private struct Speech {
        var session = ReflexSession(), context = ReflexContext(), last = "", guesses = 0
        var run: (run: LiveRun, events: AsyncStream<FlowEvent>)?
        var pause: Task<Void, Never>?
        var opening: (text: String, opening: FlowPlanner.Opening)?
    }

    /// The sentence so far. Prepares what it can and starts the safe steps that no later word can change.
    public func hear(partial text: String) async {
        if speech == nil {
            speech = Speech()
            let context = ReflexContext(apps: await services.driver.apps(), front: await services.driver.frontmost())
            speech?.context = context
            // Reading the window now saves that time when the sentence ends.
            if let screen = try? await services.eyes.look() { speech?.context.screen = screen }
        }
        guard var now = speech, live.current?.question.current == nil else { return }
        let early = now.session.hear(text, context: now.context, allowed: \.isHarmless)
        now.last = text
        now.pause?.cancel()
        if now.session.latest.control == .stop { stop() }
        if !early.isEmpty {
            let run = now.run ?? start(text, ActionState(feature: "flow"))
            run.run.give(.early(early), last: false)
            now.run = run
        }
        if services.router != nil, services.configuration.preparesEarly, now.guesses < 2, !now.session.latest.understood, now.session.latest.control == nil, text.split(separator: " ").count > 2 {
            now.pause = Task { [clock = services.clock] in if (try? await clock.sleep(for: .milliseconds(250))) != nil, !Task.isCancelled { await self.prepare(text) } }
        }
        speech = now
    }

    /// The person paused: maybe that was all. Asks the model now, and uses the answer only if it was.
    private func prepare(_ text: String) async {
        guard let router = services.router, speech?.last == text, let screen = try? await services.eyes.look(), FlowPlanner.refusal(to: screen, gate: services.gate, state: ActionState(feature: "flow", request: text)) == nil, !screen.isMute else { return }
        var planner = FlowPlanner(router: router, route: services.configuration.route, usage: UsageContext(feature: "flow"), gate: services.gate, task: text)
        await planner.observe(screen)
        guard speech?.last == text else { return }
        speech?.guesses += 1
        speech?.opening = (Fold.string(text), .init(planner: planner, stream: planner.stream()))
    }

    /// The whole sentence. Does what is left of it; the events include the steps already started.
    public func hear(final text: String) -> AsyncStream<FlowEvent> {
        let heard = speech ?? Speech()
        heard.pause?.cancel(); speech = nil
        if let question = live.current?.question.current { question.give(.text(text)); return .init { $0.finish() } }
        if let answered = obey(text) { heard.run?.run.stop(); return answered }
        let (run, events) = heard.run ?? start(text, ActionState(feature: "flow"))
        run.give(.command(text, heard.session, heard.opening.flatMap { $0.text == Fold.string(text) ? $0.opening : nil }), last: true)
        return events
    }
    /// The sentence was dropped.
    public func stopHearing() {
        speech?.pause?.cancel(); speech?.run?.run.stop()
        speech = nil
    }

    // MARK: Runs

    /// «Para» and «sigue» are for Estela, not for the Mac. nil when the command is a task.
    private nonisolated func obey(_ command: String) -> AsyncStream<FlowEvent>? {
        let message: String
        switch ReflexParser().parse(command).control {
        case .stop: stop(); message = L("Detenido.")
        case .resume where live.current?.control.isPaused == true: resume(); message = L("Sigo.")
        default: return nil
        }
        return AsyncStream { stream in
            stream.yield(.finished(FlowResult(status: .completed, message: message, record: RunRecord(feature: "flow", title: command, status: .completed, ended: Date(), summary: message))))
            stream.finish()
        }
    }

    private nonisolated func start(_ command: String, _ caller: ActionState) -> (run: LiveRun, events: AsyncStream<FlowEvent>) {
        let (events, output) = AsyncStream.makeStream(of: FlowEvent.self)
        let run = LiveRun(output: output, listeners: listeners)
        let previous = live.withLock { current in defer { current = run }; return current }
        previous?.stop()
        output.onTermination = { [weak run] reason in if case .cancelled = reason { run?.stop() } }
        let work = Task(priority: .userInitiated) { [services, live] in
            // Two runs never touch the Mac at once.
            await previous?.finished()
            var flow = FlowRun(id: run.id, command: command, services: services, control: run.control, caller: caller, emit: { run.emit($0) }, ask: { await run.ask($0) })
            await flow.run(run.inbox)
            live.withLock { if $0 === run { $0 = nil } }
            output.finish()
        }
        run.task.withLock { $0 = work }
        return (run, events)
    }
}

/// The handle of a run: how the outside talks to it.
final class LiveRun: Sendable {
    let id = UUID(), control = RunControl(), question = Locked<Reply<FlowAnswer>?>(nil), task = Locked<Task<Void, Never>?>(nil)
    let inbox: AsyncStream<FlowWork>
    private let input: AsyncStream<FlowWork>.Continuation, output: AsyncStream<FlowEvent>.Continuation, listeners: Listeners

    init(output: AsyncStream<FlowEvent>.Continuation, listeners: Listeners) {
        (inbox, input) = AsyncStream.makeStream()
        self.output = output; self.listeners = listeners
    }
    func give(_ work: FlowWork, last: Bool) { input.yield(work); if last { input.finish() } }
    func emit(_ event: FlowEvent) { output.yield(event); listeners.send(event) }
    func stop() {
        control.stop(); input.finish()
        question.current?.give(nil)
        task.current?.cancel()
    }
    func finished() async { await task.current?.value }
    func ask(_ question: FlowQuestion) async -> FlowAnswer? {
        let reply = Reply<FlowAnswer>()
        self.question.withLock { $0 = reply }
        defer { self.question.withLock { $0 = nil } }
        emit(.question(question))
        return control.isStopped ? nil : await reply.wait()
    }
}

final class Listeners: Sendable {
    private let all = Locked<[UUID: AsyncStream<FlowEvent>.Continuation]>([:])
    func stream() -> AsyncStream<FlowEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: FlowEvent.self), id = UUID()
        all.withLock { $0[id] = continuation }
        continuation.onTermination = { [weak self] _ in self?.all.withLock { $0[id] = nil } }
        return stream
    }
    func send(_ event: FlowEvent) { for one in all.current.values { one.yield(event) } }
}
