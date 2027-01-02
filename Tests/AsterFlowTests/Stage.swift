import AsterKit
import AsterPolicy
import Foundation
@testable import AsterFlow

/// Time that jumps to the next deadline as soon as nobody has anything else to do.
final class VirtualClock: FlowClock {
    private struct State { var now = Duration.zero, sleepers: [Int: (until: Duration, wake: CheckedContinuation<Void, Never>)] = [:], next = 0, activity = 0, pumping = false }
    private let state = Locked(State())

    func now() -> Duration { state.withLock { $0.now } }
    func sleep(for duration: Duration) async throws {
        let id = state.withLock { $0.next += 1; return $0.next }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let start = state.withLock { state -> Bool in
                    state.activity += 1
                    if Task.isCancelled { continuation.resume(); return false }
                    state.sleepers[id] = (state.now + duration, continuation)
                    defer { state.pumping = true }
                    return !state.pumping
                }
                if start { Task { await pump() } }
            }
        } onCancel: { state.withLock { $0.activity += 1; return $0.sleepers.removeValue(forKey: id) }?.wake.resume() }
        try Task.checkCancellation()
    }
    private func pump() async {
        while true {
            let before = state.withLock { $0.activity }
            for _ in 0..<80 { await Task.yield() }
            let (woken, over) = state.withLock { state -> (CheckedContinuation<Void, Never>?, Bool) in
                guard let first = state.sleepers.min(by: { ($0.value.until, $0.key) < ($1.value.until, $1.key) }) else { state.pumping = false; return (nil, true) }
                guard state.activity == before else { return (nil, false) }
                state.now = max(state.now, first.value.until); state.activity += 1
                return (state.sleepers.removeValue(forKey: first.key)?.wake, false)
            }
            woken?.resume()
            if over { return }
        }
    }
}

final class Approver: ApprovalCenter {
    let requests = Locked<[ApprovalRequest]>([])
    private let decide: @Sendable (ApprovalRequest) async -> ApprovalDecision
    init(_ decision: ApprovalDecision = .deny) { decide = { _ in decision } }
    init(_ decide: @escaping @Sendable (ApprovalRequest) async -> ApprovalDecision) { self.decide = decide }
    func ask(_ request: ApprovalRequest) async -> ApprovalDecision { requests.withLock { $0.append(request) }; return await decide(request) }
}

/// Answers each round with what the test wrote, cut where no line ends.
final class ScriptedRouter: ModelRouting {
    let requests = Locked<[ModelRequest]>([]), contexts = Locked<[UsageContext]>([]), routes = Locked<[ModelRoute]>([])
    private let answer: @Sendable (Int, ModelRequest) -> String, chunk: Int, vision: Bool
    init(chunk: Int = 7, vision: Bool = false, _ answer: @escaping @Sendable (Int, ModelRequest) -> String) { self.chunk = chunk; self.vision = vision; self.answer = answer }
    convenience init(chunk: Int = 7, vision: Bool = false, _ answers: String...) { self.init(chunk: chunk, vision: vision) { round, _ in answers.indices.contains(round) ? answers[round] : #"{"do":"done","text":"fin"}"# } }

    func stream(_ request: ModelRequest, using route: ModelRoute, context: UsageContext) -> AsyncThrowingStream<ModelEvent, Error> {
        let round = requests.withLock { $0.append(request); return $0.count - 1 }
        contexts.withLock { $0.append(context) }; routes.withLock { $0.append(route) }
        let text = answer(round, request), chunk = chunk
        return AsyncThrowingStream { stream in
            var rest = text[...]
            while !rest.isEmpty { stream.yield(.text(String(rest.prefix(chunk)))); rest = rest.dropFirst(chunk) }
            stream.yield(.usage(TokenUsage(input: 900, output: 40))); stream.yield(.finished(.stop)); stream.finish()
        }
    }
    func resolve(_ route: ModelRoute) async throws -> ModelRef { ModelRef(provider: "test", model: "fast") }
    func info(for ref: ModelRef) async -> ModelInfo? { ModelInfo(ref: ref, name: "Fast", capabilities: vision ? [.vision] : []) }
}
extension ModelRequest {
    var lastText: String { messages.last?.text ?? "" }
    /// The number the prompt gave to a control: `ref("button \"Enviar\"")`.
    func ref(_ line: String) -> Int {
        for message in messages.reversed() { for one in message.text.split(separator: "\n") where one.contains(line) {
            if let number = one.split(whereSeparator: { " +~".contains($0) }).first.flatMap({ Int($0) }) { return number }
        } }
        return -1
    }
}

final class Audit: AuditLog {
    let events = Locked<[AuditEvent]>([])
    func append(_ event: AuditEvent) async { events.withLock { $0.append(event) } }
}

/// Lets a test act at an exact moment: right after the Mac accepts the nth action.
struct HookedDriver: DesktopDriver {
    let base: SimulatedDesktop, count = Locked(0), hook = Locked<@Sendable (Int) async -> Void>({ _ in })
    /// A slow app: each look at the window reads this many controls more. Never more than `limit`.
    let reading = Locked<(step: Int, limit: Int, seen: Int)?>(nil)
    func frontmost() async -> AppRef? { await base.frontmost() }
    func apps() async -> [AppRef] { await base.apps() }
    func snapshot(of app: AppRef?, options: SnapshotOptions) async throws -> UISnapshot {
        var shot = try await base.snapshot(of: app, options: options)
        guard let seen = reading.withLock({ state -> Int? in
            guard var now = state else { return nil }
            now.seen = min(now.seen + now.step, now.limit); state = now
            return now.seen
        }), seen < shot.nodes.count else { return shot }
        shot.nodes = Array(shot.nodes.prefix(seen)); shot.truncated = true; shot.revision = shot.revision &* 1000 &+ UInt64(seen)
        return shot
    }
    /// An app, or a Mac, that does not tell when something changes.
    let isSilent = Locked(false)
    func events() -> AsyncStream<DesktopEvent> { isSilent.current ? AsyncStream { _ in } : base.events() }
    func perform(_ action: DriverAction) async throws { try await base.perform(action); await hook.current(count.withLock { $0 += 1; return $0 }) }
    func screenshot(maximumSide: Int) async throws -> Blob { try await base.screenshot(maximumSide: maximumSide) }
    func recognizeText() async throws -> [UINode] { await base.recognizeText() }
}

/// A pretend Mac with an engine on it.
struct Stage {
    let desktop: SimulatedDesktop, engine: FlowEngine, approver: Approver, audit = Audit(), recipes: MemoryRecipeStore, clock = VirtualClock(), driver: HookedDriver

    init(front: String = "Notas", visit: String? = nil, options: SimulatedDesktop.Options = .init(), approver: Approver = Approver(), router: ScriptedRouter? = nil, gate: any PolicyGate = PolicyEngine(), recipes: MemoryRecipeStore = .init(), configuration: FlowConfiguration = .init()) async {
        self.approver = approver; self.recipes = recipes
        desktop = SimulatedDesktop(options: options, clock: clock, front: front)
        if let visit { await desktop.visit(visit) }
        driver = HookedDriver(base: desktop)
        engine = FlowEngine(driver: driver, gate: gate, approvals: approver, router: router, audit: audit, recipes: recipes, configuration: configuration, clock: clock)
    }

    /// The person touches the mouse during the nth action. The action does not end until Estela has
    /// noticed, so the test does not depend on which thread runs first.
    func takeOver(during action: Int) {
        let events = engine.events()
        driver.hook.withLock { $0 = { [desktop] in
            guard $0 == action else { return }
            desktop.personActs()
            for await event in events where event == .paused { return }
        } }
    }

    /// Runs a command to the end. `react` answers what the engine asks on the way.
    @discardableResult
    func run(_ command: String, caller: ActionState = ActionState(feature: "flow"), react: @Sendable (FlowEvent, FlowEngine) async -> Void = { _, _ in }) async -> Run {
        await collect(engine.run(command, caller: caller), react: react)
    }
    func collect(_ stream: AsyncStream<FlowEvent>, react: @Sendable (FlowEvent, FlowEngine) async -> Void = { _, _ in }) async -> Run {
        var events: [FlowEvent] = []
        for await event in stream { events.append(event); await react(event, engine) }
        await desktop.settled()
        return Run(events: events, state: await desktop.state)
    }
    struct Run {
        var events: [FlowEvent], state: SimulatedDesktop.State
        var result: FlowResult? { if case .finished(let result)? = events.last { result } else { nil } }
        var status: RunStatus? { result?.status }
        var reports: [StepReport] { events.compactMap { if case .stepFinished(let report) = $0 { report } else { nil } } }
        var questions: [FlowQuestion] { events.compactMap { if case .question(let question) = $0 { question } else { nil } } }
        var sources: [FlowSource] { events.compactMap { if case .understood(let source, _) = $0 { source } else { nil } } }
    }
}
