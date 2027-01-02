import AsterKit
import Foundation

/// Plans a goal, runs its parts with a team of isolated agents, checks each result and writes the
/// conclusion. Everything is saved as it happens, so a mission survives quitting the app. Work moves
/// only when something changes (a part ends, the person acts, a wait is over): there is no loop.
public actor MissionEngine {
    struct Live {
        var mission: Mission
        var workers: [UUID: Task<Void, Never>] = [:]
        /// The planner, the conclusion or the agent that works alone.
        var lead: (token: UUID, task: Task<Void, Never>)?
        /// Agents at once now: halved when a provider says "too many requests", restored little by little.
        var width: Int
        var streak = 0
        /// Not before this moment, after a passing failure.
        var retryAt: [UUID: Date] = [:]
        /// What each running part had spent when it started this time, and what was set aside for it.
        var base: [UUID: MissionSpend] = [:]
        var reserved: [UUID: MissionSpend] = [:]
        var ceilings: [UUID: RunCeiling] = [:]
        /// The plan is being made again: nothing new starts meanwhile.
        var replanning = false
        var savedStatus: Mission.Status?
        var lastWrite: Task<Void, Never>?
    }
    let agent: any AgentRunning
    let models: any ModelRouting
    let store: any WorkspaceStore
    let quick: QuickModel
    let tools: [any ToolProviding]
    let audit: any AuditLog
    let clock: AgentClock
    let options: MissionOptions
    var lives: [UUID: Live] = [:]
    private var listeners: [UUID: [UUID: AsyncStream<MissionEvent>.Continuation]] = [:]

    public init(agent: any AgentRunning, models: any ModelRouting, store: any WorkspaceStore, gate: any PolicyGate, tools: [any ToolProviding], audit: any AuditLog = NoAuditLog(),
                clock: AgentClock = .system, options: MissionOptions = MissionOptions()) {
        self.agent = agent; self.models = models; self.store = store; quick = QuickModel(models: models, gate: gate); self.tools = tools; self.audit = audit
        self.clock = clock; self.options = options
    }

    // MARK: Reading

    static let openKey = "missions.open"
    static func key(_ id: UUID) -> String { "mission." + id.uuidString }

    public func mission(_ id: UUID) async throws -> Mission? {
        if let live = lives[id] { return live.mission }
        return try await store.value(Mission.self, for: Self.key(id))
    }
    /// What happens in a mission, starting with how it is now. For any number of windows.
    public func events(_ id: UUID) async -> AsyncStream<MissionEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: MissionEvent.self)
        let token = UUID()
        continuation.onTermination = { _ in Task { await self.unsubscribe(id, token) } }
        if lives[id] == nil { _ = try? await load(id) }
        if let mission = lives[id]?.mission { continuation.yield(.mission(mission)) }
        listeners[id, default: [:]][token] = continuation
        return stream
    }
    private func unsubscribe(_ id: UUID, _ token: UUID) {
        listeners[id]?[token] = nil
        if listeners[id]?.isEmpty == true { listeners[id] = nil }
    }
    func emit(_ id: UUID, _ event: MissionEvent) { listeners[id]?.values.forEach { $0.yield(event) } }
    /// Waits until a mission is not planning or running. For the command line and tests.
    @discardableResult public func settled(_ id: UUID) async -> Mission? {
        for await event in await events(id) {
            if case .mission(let mission) = event, mission.status != .planning, mission.status != .running { return mission }
        }
        return nil
    }

    // MARK: What the person does

    /// Creates a mission and plans it in the background. With `start`, it begins as soon as the plan
    /// is ready; otherwise it waits in `planned` for `edit` and `start`. `conversation` and `message` are
    /// those where the person already wrote the goal, if there are any.
    public func create(goal: String, conversation: UUID = UUID(), message: ChatMessage? = nil, project: UUID? = nil, budget: MissionBudget = MissionBudget(), route: ModelRoute? = nil, webSearch: Bool = true,
                       start: Bool = false) async throws -> Mission {
        let goal = goal.trimmed
        guard !goal.isEmpty else { throw AsterError(.invalidInput, L("Escribe qué quieres conseguir con la misión.")) }
        let now = clock.now(), message = message ?? ChatMessage(role: .user, text: goal, date: now)
        let mission = Mission(id: conversation, goal: goal, project: project, status: .planning, single: false, items: [], budget: budget, notes: [], route: route, webSearch: webSearch,
                              notice: nil, overhead: MissionSpend(), created: now, ended: nil, goalMessage: message.id, startsWhenPlanned: start)
        try await store.save(Conversation(id: mission.id, kind: .mission, title: AfterTurn.clean(goal), project: project, route: route, status: .running, created: now, updated: now))
        try await store.save(message, in: mission.id)
        lives[mission.id] = Live(mission: mission, width: options.parallel)
        await save(mission.id)
        lead(mission.id) { await self.plan(mission.id) }
        return mission
    }

    /// Replaces the parts that have not started. The others stay as they are, and one that was cut keeps
    /// what it has unless its work changes.
    public func edit(_ id: UUID, items: [MissionItem]) async throws {
        var live = try await load(id)
        guard live.mission.status == .planned || live.mission.status == .paused else { throw AsterError(.invalidInput, L("Pausa la misión para cambiar su plan.")) }
        let fixed = live.mission.items.filter { $0.state != .pending }, fixedIDs = Set(fixed.map(\.id))
        let plan = fixed + items.filter { !fixedIDs.contains($0.id) }.map { item in
            guard var old = live.mission.item(item.id) else {
                return MissionItem(id: item.id, title: item.title, brief: item.brief, dependencies: item.dependencies, tier: item.tier, tools: item.tools, expected: item.expected, check: item.check)
            }
            if old.asksTheSame(as: item) { return old }
            old.title = item.title; old.brief = item.brief; old.dependencies = item.dependencies; old.tier = item.tier; old.tools = item.tools; old.expected = item.expected; old.check = item.check
            old.restart()
            return old
        }
        guard !plan.isEmpty, MissionGraph.problems(plan, maximum: .max).isEmpty else {
            throw AsterError(.invalidInput, L("El plan no se puede ejecutar: revisa que cada parte tenga título y encargo y que no se esperen en círculo."))
        }
        let orphans = live.mission.setItems(plan)
        live.mission.single = false
        lives[id] = live
        await save(id)
        for conversation in orphans { try await store.deleteConversation(conversation) }
    }

    public func setBudget(_ id: UUID, _ budget: MissionBudget) async throws {
        _ = try await load(id)
        lives[id]?.mission.budget = budget
        await save(id)
    }

    /// Starts a planned mission, or goes on with one that was paused, stopped or failed.
    public func start(_ id: UUID) async throws {
        var live = try await load(id)
        guard live.mission.status != .planning, live.mission.status != .running else { return }
        live.mission.notice = nil; live.mission.ended = nil; live.retryAt = [:]
        let unplanned = live.mission.items.isEmpty && !live.mission.single
        live.mission.status = unplanned ? .planning : .running
        live.mission.startsWhenPlanned = true
        for index in live.mission.items.indices where [.stopped, .skipped].contains(live.mission.items[index].state) {
            live.mission.items[index].state = .pending; live.mission.items[index].problem = nil
        }
        lives[id] = live
        await save(id)
        if unplanned { lead(id) { await self.plan(id) } } else { await advance(id) }
    }

    /// Stops the agents where they are and keeps what they have; `start` goes on from there.
    public func pause(_ id: UUID) async throws { _ = try await load(id); await halt(id, as: .paused, notice: nil) }
    public func stop(_ id: UUID) async throws { _ = try await load(id); await halt(id, as: .stopped, notice: nil) }

    /// Does one part again from the beginning, and the ones that were skipped because of it.
    public func retry(_ id: UUID, item: UUID) async throws {
        var live = try await load(id)
        guard let index = live.mission.items.firstIndex(where: { $0.id == item }), live.mission.items[index].state.isSettled else { throw AsterError(.invalidInput, L("Esa parte aún no ha terminado.")) }
        let old = live.mission.items[index].conversation
        live.mission.items[index].restart()
        for index in live.mission.items.indices where live.mission.items[index].state == .skipped { live.mission.items[index].restart() }
        live.mission.delivered = false
        lives[id] = live
        if let old { try await store.deleteConversation(old) }
        if live.mission.status == .running { await save(id); await advance(id) } else { try await start(id) }
    }

    /// Adds something the person wants, for one part or for the whole mission. Whoever is working reads
    /// it at the next step, and what has not started is planned again with it.
    public func steer(_ id: UUID, _ text: String, item: UUID? = nil) async throws {
        _ = try await load(id)
        let text = text.trimmed
        guard !text.isEmpty else { return }
        lives[id]?.mission.notes.append(text)
        guard let mission = lives[id]?.mission else { return }
        if mission.single, mission.status == .running { await save(id); return forward(text, to: id, of: mission) }
        try await store.save(ChatMessage(role: .user, text: text, date: clock.now()), in: id)
        await save(id)
        for worker in mission.items where [.running, .waiting].contains(worker.state) && (item == nil || worker.id == item) {
            if let conversation = worker.conversation { forward(text, to: conversation, of: mission) }
        }
        guard item == nil, mission.items.contains(where: { $0.state == .pending }) else { return }
        await replan(id)
        await advance(id)
    }
    private func forward(_ text: String, to conversation: UUID, of mission: Mission) {
        let delivery = agent.run(AgentTurn(conversation: conversation, message: ChatMessage(role: .user, text: text, date: clock.now()), feature: "mission", request: mission.request))
        Task { for try await _ in delivery {} }
    }

    /// Launches more or fewer agents after the computer's power changed.
    public func powerChanged() async { for id in Array(lives.keys) { await advance(id) } }

    /// Call once when the app starts, before or after the agent's own recovery. Missions that were
    /// running go on, or stay paused with `resume: false`.
    @discardableResult public func recover(resume: Bool = true) async throws -> [Mission] {
        var found: [Mission] = []
        for id in try await store.value([UUID].self, for: Self.openKey) ?? [] where lives[id] == nil {
            guard var live = try? await load(id) else { continue }
            let starts = live.mission.status == .running || live.mission.startsWhenPlanned
            for index in live.mission.items.indices where !live.mission.items[index].state.isSettled { live.mission.items[index].state = .pending }
            live.mission.status = .paused
            live.mission.notice = L("Aster se cerró mientras trabajaba.")
            lives[id] = live
            await save(id)
            if resume, starts { try await start(id) } else if resume {
                lives[id]?.mission.status = .planning
                await save(id)
                lead(id) { await self.plan(id) }
            }
            if let mission = lives[id]?.mission { found.append(mission) }
        }
        return found
    }
    /// Removes a mission with the conversations of its agents. Its own conversation belongs to whoever deletes the mission.
    public func forget(_ id: UUID) async throws {
        guard let live = try? await load(id) else { return }
        await halt(id, as: .stopped, notice: nil)
        for conversation in live.mission.items.compactMap(\.conversation) { try await store.deleteConversation(conversation) }
        await lives[id]?.lastWrite?.value
        lives[id] = nil
        try await store.set(Mission?.none, for: Self.key(id))
    }

    // MARK: State

    func load(_ id: UUID) async throws -> Live {
        if let live = lives[id] { return live }
        guard let mission = try await store.value(Mission.self, for: Self.key(id)) else { throw AsterError(.notFound, L("Esa misión ya no existe.")) }
        if let live = lives[id] { return live }
        let live = Live(mission: mission, width: options.parallel, savedStatus: mission.status)
        lives[id] = live
        return live
    }
    func lead(_ id: UUID, _ work: @escaping @Sendable () async -> Void) {
        let token = UUID()
        lives[id]?.lead = (token, Task { await work(); await self.leadEnded(id, token) })
    }
    private func leadEnded(_ id: UUID, _ token: UUID) async {
        guard lives[id]?.lead?.token == token else { return }
        lives[id]?.lead = nil
        await advance(id)
    }

    /// Changes one part, tells whoever is looking and writes it.
    func update(_ id: UUID, _ item: UUID, _ change: (inout MissionItem) -> Void) async {
        guard let index = lives[id]?.mission.items.firstIndex(where: { $0.id == item }) else { return }
        lives[id]?.mission.items[index].change(change)
        if let changed = lives[id]?.mission.items[index] { emit(id, .item(changed)) }
        await save(id, announce: false)
    }
    /// Writes the mission after everything written before it, and then announces it.
    func save(_ id: UUID, announce: Bool = true) async {
        guard let live = lives[id] else { return }
        let mission = live.mission, before = live.lastWrite, changed = live.savedStatus != mission.status
        lives[id]?.savedStatus = mission.status
        let write = Task { [store] in
            await before?.value
            try? await store.set(mission, for: Self.key(id))
            try? await store.save(mission.record)
            if changed {
                if var conversation = try? await store.conversation(id) { conversation.status = mission.status.run; try? await store.save(conversation) }
                await self.saveOpen()
            }
            if announce { self.emit(id, .mission(mission)) }
        }
        lives[id]?.lastWrite = write
        await write.value
    }
    private func saveOpen() async {
        let open = lives.values.filter { $0.mission.status == .running || $0.mission.status == .planning }.map(\.mission.id).sorted { $0.uuidString < $1.uuidString }
        try? await store.set(open.isEmpty ? nil : open, for: Self.openKey)
    }

    /// Ends the work in progress. What each agent has stays in its conversation. Never call it from a
    /// worker or a lead: it waits for them.
    func halt(_ id: UUID, as status: Mission.Status, notice: String?) async {
        guard let mission = lives[id]?.mission, [.planning, .running, .paused, .planned].contains(mission.status), mission.status != status else { return }
        lives[id]?.mission.status = status
        lives[id]?.mission.notice = notice
        if status != .paused { lives[id]?.mission.ended = clock.now() }
        let tasks = Array((lives[id]?.workers ?? [:]).values) + [lives[id]?.lead?.task].compactMap { $0 }
        for conversation in [id] + mission.items.compactMap(\.conversation) { await agent.stop(conversation: conversation) }
        for task in tasks { task.cancel() }
        for task in tasks { await task.value }
        guard var live = lives[id], live.mission.status == status else { return }
        for index in live.mission.items.indices where !live.mission.items[index].state.isSettled {
            live.mission.items[index].state = status == .paused ? .pending : .stopped
            if status != .paused { live.mission.items[index].problem = L("Se detuvo antes de terminar.") }
        }
        lives[id] = live
        await save(id)
        await log(live.mission)
    }
    func log(_ mission: Mission) async {
        let detail = ["parts": String(mission.items.count), "done": String(mission.items.count { $0.state.hasResult })]
        await audit.append(AuditEvent(date: clock.now(), action: "mission." + mission.status.rawValue, actor: "aster", target: mission.id.uuidString, outcome: mission.status.rawValue, detail: detail))
    }
}

extension MissionItem {
    mutating func restart() {
        state = .pending; conversation = nil; result = nil; review = nil; problem = nil; started = nil; ended = nil; attempts = 0; sentBack = false
    }
    fileprivate mutating func change(_ edit: (inout MissionItem) -> Void) { edit(&self) }
}
extension Mission.Status {
    var run: RunStatus {
        switch self {
        case .planning, .running: .running
        case .planned, .paused: .waitingForUser
        case .completed: .completed
        case .stopped: .stopped
        case .failed: .failed
        }
    }
}
extension Mission {
    /// How the mission appears among everything Aster has done.
    var record: RunRecord {
        let steps = items.map { item -> RunStep in
            let took = item.started.flatMap { start in item.ended.map { $0.timeIntervalSince(start) * 1000 } }
            return RunStep(id: item.id, date: item.started ?? created, title: item.title, detail: item.problem ?? item.result?.summary ?? "", status: item.state.run, milliseconds: took)
        }
        return RunRecord(id: id, feature: "mission", title: AfterTurn.clean(goal), status: status.run, started: created, ended: ended, conversation: id, steps: steps, summary: notice ?? "")
    }
}
private extension MissionItem.State {
    var run: RunStatus {
        switch self {
        case .pending: .idle
        case .running, .reviewing: .running
        case .waiting: .waitingForUser
        case .done, .flawed: .completed
        case .failed, .skipped: .failed
        case .stopped: .stopped
        }
    }
}
