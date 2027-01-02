import AsterKit
import AsterPolicy
import Foundation
@testable import AsterAgent

/// A model whose answers are written in the test, one per call.
final class ScriptedModels: ModelRouting {
    typealias Script = @Sendable (ModelRequest, Int) -> [Step]
    enum Step: Sendable {
        case event(ModelEvent)
        case fail(AsterError)
        /// Waits here until the gate opens or the consumer goes away.
        case wait(ScriptedGate)
        case perform(@Sendable () async -> Void)
    }
    struct Seen: Sendable { var request: ModelRequest; var route: ModelRoute; var context: UsageContext }
    private struct State { var seen: [Seen] = []; var script: Script; var quick: @Sendable (ModelRequest, ModelRoute) -> String? }
    private let state: Locked<State>
    let info: ModelInfo?
    let kind: ConnectionKind?
    static let ref = ModelRef(provider: "test", model: "main")

    /// `quick` answers the calls made outside the conversation (titles, summaries, plans); nil makes them fail.
    init(info: ModelInfo? = ModelInfo(ref: ScriptedModels.ref, name: "Main", contextWindow: 200_000, pricing: ModelPricing(input: 1, output: 10)), kind: ConnectionKind? = .apiKey,
         quick: @escaping @Sendable (ModelRequest, ModelRoute) -> String? = { _, _ in nil }, script: @escaping Script) {
        self.info = info; self.kind = kind
        state = Locked(State(script: script, quick: quick))
    }
    /// Plays these answers in order.
    convenience init(info: ModelInfo? = ModelInfo(ref: ScriptedModels.ref, name: "Main", contextWindow: 200_000, pricing: ModelPricing(input: 1, output: 10)),
                     quick: @escaping @Sendable (ModelRequest, ModelRoute) -> String? = { _, _ in nil }, _ answers: [[Step]]) {
        self.init(info: info, quick: quick) { _, index in index < answers.count ? answers[index] : .say("Fin.") }
    }
    var requests: [ModelRequest] { state.withLock { $0.seen.map(\.request) } }
    var seen: [Seen] { state.withLock { $0.seen } }

    func stream(_ request: ModelRequest, using route: ModelRoute, context: UsageContext) -> AsyncThrowingStream<ModelEvent, Error> {
        if context.feature == "system" || request.responseSchema != nil {
            let answer = state.withLock { $0.quick }(request, route)
            return AsyncThrowingStream { stream in
                guard let answer else { return stream.finish(throwing: AsterError(.modelUnavailable, "no quick model")) }
                stream.yield(.text(answer)); stream.yield(.usage(TokenUsage(input: 100, output: 20))); stream.yield(.finished(.stop)); stream.finish()
            }
        }
        let steps = state.withLock { state in
            state.seen.append(Seen(request: request, route: route, context: context))
            return state.script(request, state.seen.count - 1)
        }
        return AsyncThrowingStream { stream in
            let task = Task {
                for step in steps {
                    switch step {
                    case .event(let event): stream.yield(event)
                    case .fail(let error): return stream.finish(throwing: error)
                    case .wait(let gate): await gate.wait()
                    case .perform(let action): await action()
                    }
                    if Task.isCancelled { return stream.finish(throwing: CancellationError()) }
                }
                stream.finish()
            }
            stream.onTermination = { _ in task.cancel() }
        }
    }
    func info(for ref: ModelRef) async -> ModelInfo? { info }
    func resolve(_ route: ModelRoute) async throws -> ModelRef { if case .exact(let ref) = route { return ref }; return Self.ref }
    func kind(of ref: ModelRef) async -> ConnectionKind? { kind }
}

extension [ScriptedModels.Step] {
    static func say(_ text: String, _ reason: FinishReason = .stop) -> Self { [.event(.text(text)), .event(.usage(TokenUsage(input: 1_000, output: 100))), .event(.finished(reason))] }
    static func call(_ calls: (String, String, JSONValue)...) -> Self {
        calls.map { .event(.toolCall(ToolCall(id: $0.0, name: $0.1, arguments: $0.2))) } + [.event(.usage(TokenUsage(input: 1_000, output: 100))), .event(.finished(.toolCalls))]
    }
}

/// Opens once; waiting ends too when the task is cancelled.
final class ScriptedGate: Sendable {
    private let state = Locked<(open: Bool, waiters: [UUID: CheckedContinuation<Void, Never>])>((false, [:]))
    func open() {
        let waiters = state.withLock { state in defer { state = (true, [:]) }; return Array(state.waiters.values) }
        for waiter in waiters { waiter.resume() }
    }
    func wait() async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { waiter in
                let ready = state.withLock { state in
                    if state.open || Task.isCancelled { return true }
                    state.waiters[id] = waiter
                    return false
                }
                if ready { waiter.resume() }
            }
        } onCancel: { state.withLock { $0.waiters.removeValue(forKey: id) }?.resume() }
    }
}

struct ScriptedTool: AgentTool {
    var spec: ToolSpec
    var external: Bool?
    var exact: ToolEffect?
    var body: @Sendable (JSONValue) async throws -> ToolOutput
    init(_ name: String, _ effect: ToolEffect, parameters: JSONValue = ["type": "object"], external: Bool? = nil, exact: ToolEffect? = nil,
         _ body: @escaping @Sendable (JSONValue) async throws -> ToolOutput = { _ in ToolOutput("ok") }) {
        spec = ToolSpec(name: name, description: name, parameters: parameters, effect: effect); self.external = external; self.exact = exact; self.body = body
    }
    var returnsExternalContent: Bool { external ?? (spec.effect == .readExternal || spec.effect == .control) }
    func effect(_ arguments: JSONValue) -> ToolEffect { exact ?? spec.effect }
    func describe(_ arguments: JSONValue) -> String { "Usar " + spec.name }
    func run(_ arguments: JSONValue, context: ToolContext) async throws -> ToolOutput { try await body(arguments) }
}
struct ScriptedTools: ToolProviding {
    var list: [any AgentTool]
    func tools() async -> [any AgentTool] { list }
}

/// The rules the real gate follows for what matters here: outside writes run alone only when the
/// person asked for them and nothing from outside was read; the irreversible always asks.
final class ScriptedPolicy: PolicyGate {
    struct Review: Sendable { var tool: ToolSpec; var arguments: JSONValue; var state: ActionState }
    let reviews = Locked<[Review]>([])
    let remembered = Locked<[ApprovalRequest]>([])
    let decide: @Sendable (ToolSpec, ActionState) -> Verdict?
    let hides: [String: String]
    /// Hides with the app's own redactor instead of `hides`.
    let real: AsterPolicy.Redactor?
    init(hides: [String: String] = [:], real: AsterPolicy.Redactor? = nil, decide: @escaping @Sendable (ToolSpec, ActionState) -> Verdict? = { _, _ in nil }) {
        self.decide = decide; self.hides = hides; self.real = real
    }

    func managed() async -> ManagedPolicy { ManagedPolicy() }
    func review(_ tool: ToolSpec, arguments: JSONValue, state: ActionState) async -> Verdict {
        reviews.withLock { $0.append(Review(tool: tool, arguments: arguments, state: state)) }
        if let decided = decide(tool, state) { return decided }
        switch tool.effect {
        case .readLocal, .readExternal, .writeLocal, .control: return .allow
        case .irreversible: return .ask(reason: "irreversible", canRemember: false)
        case .writeExternal:
            if state.exposed { return .ask(reason: "exposed", canRemember: false) }
            return state.request.contains(tool.name) ? .allow : .ask(reason: "not asked", canRemember: true)
        }
    }
    func review(_ step: ControlStep, state: ActionState) -> Verdict { .allow }
    func remember(_ request: ApprovalRequest) async { remembered.withLock { $0.append(request) } }
    func refusal(model: ModelRef, vendor: String, kind: ConnectionKind) async -> String? { nil }
    /// The same value always gets the same placeholder, as the real gate promises.
    func redact(_ text: String) async -> Redaction {
        if let real { return real.redact(text) }
        var redaction = Redaction(text: text)
        for (index, item) in hides.sorted(by: { $0.key < $1.key }).enumerated() where text.contains(item.key) {
            let key = "[\(item.value)_\(index + 1)]"
            redaction.text = redaction.text.replacingOccurrences(of: item.key, with: key); redaction.replacements[key] = item.key
        }
        return redaction
    }
}

final class ScriptedApprovals: ApprovalCenter {
    let asked = Locked<[ApprovalRequest]>([])
    private let answer: @Sendable (ApprovalRequest) async -> ApprovalDecision
    init(_ answer: @escaping @Sendable (ApprovalRequest) async -> ApprovalDecision = { _ in .allowOnce }) { self.answer = answer }
    func ask(_ request: ApprovalRequest) async -> ApprovalDecision { asked.withLock { $0.append(request) }; return await answer(request) }
}

/// A clock that moves only when somebody sleeps.
final class ScriptedClock: Sendable {
    private let time = Locked(Date(timeIntervalSince1970: 1_800_000_000))
    var clock: AgentClock {
        AgentClock(now: { [time] in time.withLock { $0.addTimeInterval(0.01); return $0 } }, sleep: { [time] seconds in
            try Task.checkCancellation()
            // Tool time limits are far away; they never arrive in a test unless it asks for one.
            if seconds >= 600 { try await Task.sleep(for: .seconds(3_600)) }
            time.withLock { $0.addTimeInterval(seconds) }
        })
    }
}

struct ScriptedEngine {
    let store: MemoryWorkspace
    let engine: AgentEngine
    let conversation = UUID()
    init(_ models: any ModelRouting, tools: [any AgentTool] = [], gate: any PolicyGate = ScriptedPolicy(), approvals: any ApprovalCenter = ScriptedApprovals(), audit: any AuditLog = NoAuditLog(),
         hooks: [any TurnHook] = [], attachments: Attachments = Attachments(), store: MemoryWorkspace = MemoryWorkspace(), limits: AgentLimits = AgentLimits(), titles: Bool = false, learning: Bool = false) {
        var options = AgentOptions()
        options.titles = titles; options.learning = learning; options.limits = { _ in limits }
        self.store = store
        engine = AgentEngine(models: models, store: store, gate: gate, approvals: approvals, audit: audit, tools: [ScriptedTools(list: tools)], hooks: hooks, attachments: attachments, clock: ScriptedClock().clock, options: options)
    }
    func turn(_ text: String?) -> AgentTurn { AgentTurn(conversation: conversation, message: text.map { ChatMessage(role: .user, text: $0) }) }
    /// Runs to the end and returns every event; a failure is the last value.
    @discardableResult func run(_ turn: AgentTurn) async -> (events: [AgentEvent], error: AsterError?) {
        var events: [AgentEvent] = []
        do { for try await event in engine.run(turn) { events.append(event) }; return (events, nil) } catch { return (events, error as? AsterError) }
    }
    @discardableResult func say(_ text: String?) async -> (events: [AgentEvent], error: AsterError?) { await run(turn(text)) }
    func history(_ id: UUID? = nil) async -> [ChatMessage] { await store.messages(in: id ?? conversation, limit: 10_000, before: nil) }
    func state() async -> Conversation? { await store.conversation(conversation) }
}

extension [AgentEvent] {
    var status: RunStatus? { compactMap { if case .finished(let status) = $0 { return status }; return nil }.last }
    var text: String { compactMap { if case .text(_, let piece) = $0 { return piece }; return nil }.joined() }
}
extension [ChatMessage] {
    var results: [ToolResult] { flatMap(\.toolResults) }
}
