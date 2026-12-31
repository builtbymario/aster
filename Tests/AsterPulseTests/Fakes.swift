import AsterKit
import Foundation
@testable import AsterPulse

/// A Mac with a clock moved by hand. It records every alarm and notification.
final class FakeHost: PulseHost {
    struct State {
        var now: Date, zone: TimeZone, power = PowerState(), presence = Presence.active
        var sleepers: [UUID: (date: Date, wake: CheckedContinuation<Void, any Error>)] = [:]
        var alarmsAtOnce = 0, notes: [(card: FeedCard, sound: Bool)] = []
    }
    let state: Locked<State>
    let environment = AsyncStream<Void>.makeStream()
    init(_ now: Date, zone: TimeZone) { state = Locked(State(now: now, zone: zone)) }

    func power() async -> PowerState { state.withLock { $0.power } }
    func presence() async -> Presence { state.withLock { $0.presence } }
    func environmentChanges() -> AsyncStream<Void> { environment.stream }
    func notify(_ card: FeedCard, sound: Bool) async { state.withLock { $0.notes.append((card, sound)) } }
    func now() -> Date { state.withLock { $0.now } }
    func timeZone() -> TimeZone { state.withLock { $0.zone } }
    var notes: [FeedCard] { state.withLock { $0.notes.map(\.card) } }
    var nextAlarm: Date? { state.withLock { $0.sleepers.values.map(\.date).min() } }

    func sleep(until date: Date, tolerance: TimeInterval) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { wake in
                let cancelled = Task.isCancelled
                let due = state.withLock { s -> Bool in
                    if cancelled || date <= s.now { return true }
                    s.sleepers[id] = (date, wake); s.alarmsAtOnce = max(s.alarmsAtOnce, s.sleepers.count); return false
                }
                if due { cancelled ? wake.resume(throwing: CancellationError()) : wake.resume() }
            }
        } onCancel: { state.withLock { $0.sleepers.removeValue(forKey: id) }?.wake.resume(throwing: CancellationError()) }
    }
    func move(to date: Date) {
        let due = state.withLock { s in s.now = date; let due = s.sleepers.filter { $0.value.date <= date }; for id in due.keys { s.sleepers[id] = nil }; return due.values.map(\.wake) }
        due.forEach { $0.resume() }
    }
}

actor FakeStore: WorkspaceStore {
    var conversations: [UUID: Conversation] = [:], messages: [UUID: [ChatMessage]] = [:], tasks: [UUID: TaskItem] = [:], items: [UUID: Responsibility] = [:]
    var cards: [FeedCard] = [], runs: [UUID: RunRecord] = [:], records: [UsageRecord] = [], values: [String: Data] = [:]
    private(set) var writes = 0
    private let hub = Locked<[AsyncStream<StoreChange>.Continuation]>([])

    nonisolated func changes() -> AsyncStream<StoreChange> { AsyncStream { c in hub.withLock { $0.append(c) } } }
    private func changed(_ change: StoreChange) { writes += 1; hub.current.forEach { $0.yield(change) } }

    func conversations(kind: ConversationKind?, project: UUID?, archived: Bool, limit: Int, before: Date?) -> [Conversation] { Array(conversations.values.filter { (kind == nil || $0.kind == kind) && $0.archived == archived }.sorted { $0.created > $1.created }.prefix(limit)) }
    func conversation(_ id: UUID) -> Conversation? { conversations[id] }
    func save(_ c: Conversation) { conversations[c.id] = c; changed(.conversation(c.id)) }
    func deleteConversation(_ id: UUID) { conversations[id] = nil }
    func messages(in id: UUID, limit: Int, before: Date?) -> [ChatMessage] { Array((messages[id] ?? []).suffix(limit)) }
    func save(_ m: ChatMessage, in id: UUID) { if let i = messages[id]?.firstIndex(where: { $0.id == m.id }) { messages[id]?[i] = m } else { messages[id, default: []].append(m) }; changed(.messages(id)) }
    func deleteMessages(_ ids: [UUID], in id: UUID) { messages[id]?.removeAll { ids.contains($0.id) } }
    func projects(archived: Bool) -> [Project] { [] }
    func save(_ project: Project) {}
    func deleteProject(_ id: UUID) {}
    func memories(project: UUID?) -> [Memory] { [] }
    func memories(matching text: String, project: UUID?, limit: Int) -> [Memory] { [] }
    func save(_ memory: Memory) {}
    func deleteMemory(_ id: UUID) {}
    func tasks(project: UUID?, includeDone: Bool) -> [TaskItem] { tasks.values.filter { includeDone || !$0.done } }
    func save(_ task: TaskItem) { tasks[task.id] = task; changed(.tasks) }
    func deleteTask(_ id: UUID) { tasks[id] = nil }
    func responsibilities() -> [Responsibility] { items.values.sorted { $0.created > $1.created } }
    func save(_ r: Responsibility) { items[r.id] = r; changed(.responsibilities) }
    func deleteResponsibility(_ id: UUID) { items[id] = nil; changed(.responsibilities) }
    func feed(state: FeedCard.State?, limit: Int) -> [FeedCard] { Array(cards.filter { state == nil || $0.state == state }.reversed().prefix(limit)) }
    func save(_ card: FeedCard) -> Bool {
        if cards.contains(where: { $0.id != card.id && $0.fingerprint == card.fingerprint && ($0.state == .open || card.created.timeIntervalSince($0.created) < 86_400) }) { return false }
        cards.removeAll { $0.id == card.id }; cards.append(card); changed(.feed); return true
    }
    func runs(feature: String?, limit: Int, before: Date?) -> [RunRecord] { Array(runs.values.filter { feature == nil || $0.feature == feature }.sorted { $0.started > $1.started }.prefix(limit)) }
    func save(_ run: RunRecord) { runs[run.id] = run; changed(.run(run.id)) }
    func record(_ usage: UsageRecord) { records.append(usage) }
    func usage(from: Date, to: Date, by: UsageGrouping) -> [UsageTotal] {
        Dictionary(grouping: records.filter { $0.date >= from && $0.date <= to }) { $0.context.feature }.map { UsageTotal(key: $0.key, requests: $0.value.count, usage: TokenUsage(), cost: $0.value.reduce(0) { $0 + ($1.cost ?? 0) }) }
    }
    func search(_ text: String, limit: Int) -> [SearchHit] { [] }
    func value<T: Codable & Sendable>(_ type: T.Type, for key: String) throws -> T? { try values[key].map { try JSONDecoder().decode(type, from: $0) } }
    func set<T: Codable & Sendable>(_ value: T?, for key: String) throws { values[key] = try value.map { try JSONEncoder().encode($0) }; writes += 1 }
}

/// Answers triage requests with a closure and counts them.
final class FakeRouter: ModelRouting {
    let calls = Locked<[ModelRequest]>([])
    let answer: Locked<@Sendable (ModelRequest) throws -> String>
    let price: ModelPricing?
    init(price: ModelPricing? = ModelPricing(input: 1, output: 5), _ answer: @escaping @Sendable (ModelRequest) throws -> String = { _ in #"{"subjects":[],"notes":null}"# }) { self.price = price; self.answer = Locked(answer) }
    func stream(_ request: ModelRequest, using route: ModelRoute, context: UsageContext) -> AsyncThrowingStream<ModelEvent, Error> {
        calls.withLock { $0.append(request) }
        return AsyncThrowingStream { c in
            do {
                let text = try answer.current(request)
                c.yield(.text(text)); c.yield(.usage(TokenUsage(input: request.messages[0].text.count / 4 + 300, output: text.count / 4))); c.yield(.finished(.stop)); c.finish()
            } catch { c.finish(throwing: error) }
        }
    }
    func info(for ref: ModelRef) async -> ModelInfo? { ModelInfo(ref: ref, name: ref.model, pricing: price) }
    func resolve(_ route: ModelRoute) async throws -> ModelRef { ModelRef(provider: "test", model: "small") }
}

/// Runs a script instead of an agent.
final class FakeAgent: AgentRunning {
    typealias Script = @Sendable (AgentTurn, AsyncThrowingStream<AgentEvent, Error>.Continuation) async -> Void
    let turns = Locked<[AgentTurn]>([]), stopped = Locked<[UUID]>([])
    let script: Locked<Script>
    init(_ script: @escaping Script = { _, c in say("<lumi>{\"cards\":[],\"notes\":null}</lumi>", c) }) { self.script = Locked(script) }
    func run(_ turn: AgentTurn) -> AsyncThrowingStream<AgentEvent, Error> {
        turns.withLock { $0.append(turn) }
        return AsyncThrowingStream { c in
            let task = Task { await script.current(turn, c); c.finish() }
            c.onTermination = { _ in task.cancel() }
        }
    }
    func stop(conversation: UUID) async { stopped.withLock { $0.append(conversation) } }
}
func say(_ text: String, cost: Double = 0.01, _ c: AsyncThrowingStream<AgentEvent, Error>.Continuation) {
    c.yield(.saved(ChatMessage(role: .assistant, text: text))); c.yield(.usage(TokenUsage(input: 1000, output: 200), cost: cost)); c.yield(.finished(.completed))
}

struct FakeGate: PolicyGate {
    var policy = ManagedPolicy()
    var verdict = Verdict.allow
    func managed() async -> ManagedPolicy { policy }
    func review(_ tool: ToolSpec, arguments: JSONValue, state: ActionState) async -> Verdict { verdict }
    func review(_ step: ControlStep, state: ActionState) -> Verdict { verdict }
    func remember(_ request: ApprovalRequest) async {}
    func refusal(model: ModelRef, vendor: String, kind: ConnectionKind) async -> String? { nil }
    func redact(_ text: String) async -> Redaction { Redaction(text: text) }
}

final class FakeSource: SignalSource {
    let kind: SignalKind
    let list = Locked<[SignalItem]>([]), reads = Locked(0), failure = Locked<AsterError?>(nil), stream = AsyncStream<Void>.makeStream()
    init(_ kind: SignalKind) { self.kind = kind }
    func changes() -> AsyncStream<Void> { stream.stream }
    func items(since: Date?) async throws -> [SignalItem] {
        reads.withLock { $0 += 1 }
        if let error = failure.current { throw error }
        return kind == .mail ? list.current.filter { ($0.date ?? .distantFuture) >= since ?? .distantPast } : list.current
    }
}

/// Lumi with everything around it under control.
final class Rig {
    let host: FakeHost, store: FakeStore, router: FakeRouter, agent: FakeAgent, mail = FakeSource(.mail), calendar = FakeSource(.calendar), lumi: Lumi
    private(set) var wakeUps = 0

    init(_ now: String = "2027-02-10T10:00", zone: TimeZone = madrid, router: FakeRouter = FakeRouter(), agent: FakeAgent = FakeAgent(), gate: any PolicyGate = FakeGate(), store: FakeStore = FakeStore(),
         _ change: (inout LumiPreferences) -> Void = { _ in }) {
        var preferences = LumiPreferences(); preferences.morningBrief = nil; change(&preferences)
        host = FakeHost(at(now, zone), zone: zone); self.store = store; self.router = router; self.agent = agent
        lumi = Lumi(store: store, agent: agent, router: router, gate: gate, host: host, sources: [mail, calendar], preferences: preferences)
    }

    func add(_ r: Responsibility) async { await store.save(r); await lumi.responsibilitiesChanged(); await settle() }
    func watchMail(people: [String] = [], autonomy: Autonomy = .prepare, brief: String = "Avísame de lo importante") async -> UUID {
        let r = Responsibility(title: "Correo", brief: brief, trigger: .signal([.mail]), autonomy: autonomy, created: host.now(), scope: people.isEmpty ? nil : .init(people: people))
        await add(r); await advance(minutes: 2); return r.id
    }
    func receive(_ items: [SignalItem]) async { mail.list.withLock { $0 += items }; await lumi.signalChanged(.mail) }
    func item(_ id: String, _ title: String, from: String, _ detail: String = "") -> SignalItem { SignalItem(id: id, kind: .mail, title: title, detail: detail, date: host.now(), from: from) }

    /// Waits until Lumi sleeps on an alarm in the future, or has nothing to wait for.
    func settle() async {
        // Bounded by real time, not by turns: a loaded machine needs more turns, and nothing here sleeps.
        let limit = ContinuousClock.now.advanced(by: .seconds(30))
        while ContinuousClock.now < limit {
            if await lumi.isResting, host.nextAlarm.map({ $0 > host.now() }) ?? true, await lumi.alarmDate == host.nextAlarm { return }
            await Task.yield()
        }
        Issue("Lumi never settles")
    }
    /// Lives until then, alarm by alarm.
    func live(until end: Date) async {
        await settle()
        while let next = host.nextAlarm, next <= end { wakeUps += 1; host.move(to: next); await settle() }
        host.move(to: end); await settle()
    }
    func live(until text: String) async { await live(until: at(text, host.timeZone())) }
    func advance(minutes: Double) async { await live(until: host.now().addingTimeInterval(minutes * 60)) }
    var modelCalls: Int { router.calls.current.count + agent.turns.current.count }
    var feed: [FeedCard] { get async { await store.feed(state: .open, limit: 1000) } }
    func item(_ id: UUID) async -> Responsibility? { await store.items[id] }
}

extension Lumi {
    var isResting: Bool { !ticking && active.values.allSatisfy { $0.held != nil } }
    var alarmDate: Date? { alarm?.wake.date }
}

import Testing
func Issue(_ text: String) { Testing.Issue.record(Comment(rawValue: text)) }
