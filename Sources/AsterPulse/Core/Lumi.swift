import AsterKit
import Foundation

public enum LumiEvent: Sendable {
    case status(LumiStatus)
    case started(RunRecord)
    case finished(RunRecord)
    /// A new or updated card and what the attention budget decided for it.
    case card(FeedCard, AttentionDecision)
}

public struct LumiStatus: Sendable, Hashable {
    public enum Phase: String, Sendable, Hashable {
        case stopped, resting, working, paused
        /// Switched off in its settings.
        case off
        /// The company does not allow Lumi.
        case blocked
        /// Today's budget is spent; it goes on tomorrow.
        case budgetReached
    }
    public var phase: Phase
    /// nil while paused means "until resumed".
    public var pausedUntil: Date?
    /// The one alarm that is set.
    public var nextWake: Date?
    /// Ids of the responsibilities (or cards) being worked on.
    public var running: [UUID]
    public var spentToday: Double
    public var dailyBudget: Double?
    public var interruptionsToday: Int
    /// Who limits it, when a company does.
    public var organization: String?
    public init(phase: Phase, pausedUntil: Date? = nil, nextWake: Date? = nil, running: [UUID] = [], spentToday: Double = 0, dailyBudget: Double? = nil, interruptionsToday: Int = 0, organization: String? = nil) {
        self.phase = phase; self.pausedUntil = pausedUntil; self.nextWake = nextWake; self.running = running
        self.spentToday = spentToday; self.dailyBudget = dailyBudget; self.interruptionsToday = interruptionsToday; self.organization = organization
    }
}

public enum LumiOutcome: Sendable, Hashable {
    case done
    /// Working on it; the result arrives as a card.
    case started
    /// To review and save: Lumi never creates one by itself.
    case review(Responsibility)
}

/// Lumi: one identity that looks after responsibilities between conversations.
///
/// It sleeps on a single alarm for the earliest thing due and otherwise only reacts to events. A wake-up
/// is a funnel where each stage costs more than the one before: read signals, drop what was seen, drop
/// what does not concern the responsibility, sort with the fast model, and only then a full agent turn.
public actor Lumi {
    let store: any WorkspaceStore, agent: any AgentRunning, router: any ModelRouting, gate: any PolicyGate, audit: any AuditLog, host: any PulseHost
    let sources: [any SignalSource]

    struct Active {
        var run: UUID
        /// The wake-up this run answers; the next one is counted from it.
        var planned: Date
        var conversation: UUID?
        var background: Bool
        var limit: Date
        /// Time left when it stopped to wait for the person.
        var held: TimeInterval?
        var timedOut = false
        /// The run and the next wake-up are on disk.
        var claimed = false
        /// Notes rewritten in this run.
        var notes: String?
        var task: Task<RunRecord, Never>?
        var consumer: Task<TurnResult, Never>?
    }

    var preferences: LumiPreferences
    var ledger = Ledger()
    var items: [UUID: Responsibility] = [:]
    var pending: [UUID: PendingSignal] = [:]
    var active: [UUID: Active] = [:]
    var planner: Planner
    var policy = ManagedPolicy()
    var started = false
    private var loaded = false
    /// Everything the alarm waits for, folded into one.
    var alarm: (wake: Wake, task: Task<Void, Never>)?
    var ticking = false, tickAgain = false, returned = false
    var budgetStop = ""
    private var listeners: [Task<Void, Never>] = []
    private var subscribers: [UUID: AsyncStream<LumiEvent>.Continuation] = [:]
    private var lastStatus: LumiStatus?

    /// `preferences` are the starting ones; those the person saved in the workspace win. Aster's own tasks
    /// and missions are watched without a source for them.
    public init(store: any WorkspaceStore, agent: any AgentRunning, router: any ModelRouting, gate: any PolicyGate, audit: any AuditLog = NoAuditLog(),
                host: any PulseHost, sources: [any SignalSource] = [], preferences: LumiPreferences = LumiPreferences()) {
        self.store = store; self.agent = agent; self.router = router; self.gate = gate; self.audit = audit; self.host = host
        let own: [any SignalSource] = [TaskSignal(store: store), MissionSignal(store: store)]
        self.sources = sources + own.filter { o in !sources.contains { $0.kind == o.kind } }
        self.preferences = preferences
        planner = Planner(zone: host.timeZone(), quiet: preferences.quietHours)
    }

    // MARK: Life

    public func start() async throws {
        guard !started else { return }
        try await load()
        started = true
        await recover()
        await reload()
        for source in sources {
            let kind = source.kind, stream = source.changes()
            listeners.append(Task { [weak self] in for await _ in stream { await self?.signalChanged(kind) } })
        }
        let environment = host.environmentChanges(), changes = store.changes()
        listeners.append(Task { [weak self] in for await _ in environment { await self?.environmentChanged() } })
        listeners.append(Task { [weak self] in for await change in changes where change == .responsibilities { await self?.responsibilitiesChanged() } })
        await tick()
    }

    /// Stops listening and cuts what is running; what was written stays.
    public func stop() async {
        started = false
        listeners.forEach { $0.cancel() }; listeners = []
        alarm?.task.cancel(); alarm = nil
        for (_, run) in active {
            run.consumer?.cancel()
            if let conversation = run.conversation { await agent.stop(conversation: conversation) }
        }
        for run in active.values { _ = await run.task?.value }
        publishStatus()
    }

    /// nil pauses until `resume()`. What is running finishes; what comes due waits and runs once.
    public func pause(until: Date? = nil) async throws {
        try await load()
        ledger.paused = true; ledger.pausedUntil = until
        try await saveLedger()
        await tick()
    }
    public func resume() async throws {
        try await load()
        ledger.paused = false; ledger.pausedUntil = nil
        try await saveLedger()
        await tick()
    }

    /// Runs a responsibility now, also while Lumi is paused, and waits for the result.
    @discardableResult public func run(_ responsibility: UUID) async throws -> RunRecord {
        try await load()
        if let running = active[responsibility]?.task { return await running.value }
        policy = await gate.managed()
        guard policy.allowLumi != false else { throw AsterError(.blockedByPolicy, L("Tu organización no permite usar Lumi.")) }
        if items[responsibility] == nil { await reload() }
        guard items[responsibility] != nil else { throw AsterError(.notFound, L("Ese encargo ya no existe.")) }
        guard await affordable(0) else { throw AsterError(.budgetExceeded, budgetText) }
        return await begin(responsibility, manual: true).value
    }

    // MARK: State

    public func events() -> AsyncStream<LumiEvent> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(100)) { continuation in
            subscribers[id] = continuation
            continuation.onTermination = { [weak self] _ in Task { await self?.unsubscribe(id) } }
        }
    }
    private func unsubscribe(_ id: UUID) { subscribers[id] = nil }
    func publish(_ event: LumiEvent) { for s in subscribers.values { s.yield(event) } }
    func publishStatus() {
        let now = status()
        guard now != lastStatus else { return }
        lastStatus = now; publish(.status(now))
    }

    public func status() -> LumiStatus {
        let phase: LumiStatus.Phase = !started ? .stopped : policy.allowLumi == false ? .blocked : !active.isEmpty ? .working : !preferences.enabled ? .off
            : ledger.paused ? .paused : budgetStop == today ? .budgetReached : .resting
        return LumiStatus(phase: phase, pausedUntil: ledger.paused ? ledger.pausedUntil : nil, nextWake: alarm?.wake.date, running: active.keys.sorted { $0.uuidString < $1.uuidString },
                          spentToday: ledger.spent, dailyBudget: preferences.dailyBudget, interruptionsToday: ledger.interruptions.count, organization: policy.organization)
    }

    public func currentPreferences() async throws -> LumiPreferences { try await load(); return preferences }
    public func update(_ preferences: LumiPreferences) async throws {
        try await load()
        try await store.set(preferences, for: LumiPreferences.key)
        // A higher budget lifts today's stop.
        if preferences.dailyBudget != self.preferences.dailyBudget { budgetStop = "" }
        adopt(preferences)
        await audit.append(AuditEvent(date: host.now(), action: "settings.change", actor: "user", target: "lumi", outcome: "saved"))
        await tick()
    }
    private func adopt(_ value: LumiPreferences) { preferences = value; planner.quiet = value.quietHours; (gate as? LumiGate)?.use(value) }

    func load() async throws {
        guard !loaded else { return }
        let saved = try await store.value(LumiPreferences.self, for: LumiPreferences.key), old = try await store.value(Ledger.self, for: Ledger.key)
        guard !loaded else { return }
        if let old { ledger = old }
        adopt(saved ?? preferences)
        planner.zone = host.timeZone(); ledger.roll(to: today)
        loaded = true
    }
    func saveLedger() async throws { try await store.set(ledger, for: Ledger.key) }

    var civil: CivilTime { CivilTime(planner.zone) }
    var today: String { civil.key(host.now()) }
    var budgetText: String { LF("%@ ha llegado a su presupuesto de hoy. Sigue mañana, o súbelo en Ajustes → Lumi.", preferences.name) }
    func autonomy(_ r: Responsibility) -> Autonomy { min(r.autonomy, policy.maximumAutonomy ?? .act) }
}
