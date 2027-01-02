import AsterKit
import Foundation

/// How the engine behaves, read at the start of each run.
public struct AgentOptions: Sendable {
    /// Write a title after the first answer.
    public var titles = true
    /// Learn lasting facts from what the person says.
    public var learning = true
    /// Ceilings by feature: "chat", "mission", "lumi", "flow".
    public var limits: @Sendable (String) -> AgentLimits = { feature in
        feature == "lumi" ? AgentLimits(steps: 30, cost: 0.5, tokens: 1_000_000) : AgentLimits()
    }
    public init() {}
}

/// A run the app left open when it closed.
public struct InterruptedRun: Sendable, Hashable {
    public var conversation: UUID
    public var feature: String
    /// Set when it was waiting for the person: `run(AgentTurn(conversation:))` asks again and goes on.
    public var approval: ApprovalRequest?
}

/// Runs models with tools. One per app: it keeps one active run per conversation.
public actor AgentEngine: AgentRunning {
    private struct Active { var token: UUID; var task: Task<AgentRun.Outcome, Never>; var mailbox: RunMailbox }
    private let env: AgentEnvironment
    private var options: AgentOptions
    private let limits: Locked<@Sendable (String) -> AgentLimits>
    private var active: [UUID: Active] = [:]
    private var background: [UUID: Task<Void, Never>] = [:]

    public init(models: any ModelRouting, store: any WorkspaceStore, gate: any PolicyGate, approvals: any ApprovalCenter, audit: any AuditLog = NoAuditLog(),
                tools: [any ToolProviding], hooks: [any TurnHook] = [], attachments: Attachments = Attachments(), clock: AgentClock = .system, options: AgentOptions = AgentOptions()) {
        self.options = options
        let limits = Locked(options.limits)
        self.limits = limits
        env = AgentEnvironment(models: models, store: store, gate: gate, approvals: approvals, audit: audit, providers: tools, hooks: hooks, clock: clock,
                               limits: { feature in limits.current(feature) }, registry: RunRegistry(store: store), archive: OutputArchive(store: store), readings: ModelReadings(), attachments: attachments)
    }

    public func update(_ options: AgentOptions) { self.options = options; limits.withLock { $0 = options.limits } }

    // MARK: Running

    public nonisolated func run(_ turn: AgentTurn) -> AsyncThrowingStream<AgentEvent, Error> {
        let (stream, events) = AsyncThrowingStream.makeStream(of: AgentEvent.self, throwing: Error.self)
        let task = Task { await self.drive(turn, events) }
        events.onTermination = { if case .cancelled = $0 { task.cancel() } }
        return stream
    }

    private func drive(_ turn: AgentTurn, _ events: AsyncThrowingStream<AgentEvent, Error>.Continuation) async {
        while let current = active[turn.conversation] {
            // Nothing to add to a run that is already going.
            guard let message = turn.message else { return events.finish() }
            if current.mailbox.put(.init(turn: turn, message: message, reply: events)) {
                try? await env.registry.update(turn.conversation) { $0.queued.append(message) }
                return
            }
            // It is ending: this message starts the next run.
            _ = await current.task.value
            release(turn.conversation, current.token)
        }
        let mailbox = RunMailbox(), token = UUID()
        let run = AgentRun(turn, env: env, mailbox: mailbox, events: events)
        let task = Task { await run.execute() }
        active[turn.conversation] = Active(token: token, task: task, mailbox: mailbox)
        let outcome = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        release(turn.conversation, token)
        follow(outcome, conversation: turn.conversation)
        // Last, so that whoever waited for the end finds the engine ready for the next message.
        events.finish(throwing: outcome.failure)
    }
    private func release(_ conversation: UUID, _ token: UUID) { if active[conversation]?.token == token { active[conversation] = nil } }

    /// Stops the run and returns when everything it leaves is written.
    public func stop(conversation: UUID) async {
        guard let current = active[conversation] else { return }
        current.task.cancel()
        _ = await current.task.value
        release(conversation, current.token)
    }
    public func isRunning(_ conversation: UUID) -> Bool { active[conversation] != nil }

    // MARK: After an answer

    /// Titles and memories come after the answer, without making the person wait.
    private func follow(_ outcome: AgentRun.Outcome, conversation: UUID) {
        guard outcome.status == .completed, outcome.feature == "chat", !outcome.answer.isEmpty, options.titles || options.learning else { return }
        let after = AfterTurn(quick: env.quick, store: env.store, clock: env.clock), options = options, id = UUID()
        background[id] = Task {
            if options.titles { await after.title(conversation, question: outcome.question?.text, answer: outcome.answer) }
            if options.learning, let question = outcome.question { await after.learn(from: question.text, in: conversation) }
            self.background[id] = nil
        }
    }
    /// Waits for titles and memories still being written: before the command line exits, and in tests.
    public func settle() async { while let task = background.values.first { await task.value } }

    // MARK: Upkeep

    /// Call once when the app starts. Closes what was running when it quit, so no conversation stays
    /// "running", and returns every run that was open; those with an approval can go on. The agents of
    /// a mission are left out: `MissionEngine.recover()` takes care of them.
    public func recover() async throws -> [InterruptedRun] {
        var open: [InterruptedRun] = []
        for state in try await env.registry.all().values.sorted(by: { $0.started < $1.started }) where active[state.conversation] == nil {
            if state.feature != "mission" { open.append(InterruptedRun(conversation: state.conversation, feature: state.feature, approval: state.approval?.request)) }
            if state.approval == nil { try await close(state) }
        }
        try await env.archive.prune()
        return open
    }
    private func close(_ state: RunState) async throws {
        if var conversation = try await env.store.conversation(state.conversation) {
            let transcript = try await Transcript.load(conversation.id, from: env.store)
            var date = transcript.messages.last?.date ?? .distantPast
            for var message in transcript.unresolvedCalls.map({ ChatMessage(role: .tool, parts: [.toolResult(.interrupted($0))]) }) + state.queued {
                date = max(env.clock.now(), date.addingTimeInterval(0.001))
                message.date = date
                try await env.store.save(message, in: conversation.id)
            }
            conversation.status = .stopped
            try await env.store.save(conversation)
        }
        try await env.registry.remove(state.conversation)
    }

    /// Summarises the older part of a conversation now. False when there is nothing to summarise yet.
    public func compact(_ conversation: UUID) async throws -> Bool {
        guard active[conversation] == nil else { throw AsterError(.invalidInput, L("Espera a que termine la respuesta para resumir la conversación.")) }
        var names: Set<String> = [ReadOutputTool.name]
        for provider in env.providers { for tool in await provider.tools() where !tool.returnsExternalContent { names.insert(tool.spec.name) } }
        let local = names, transcript = try await Transcript.load(conversation, from: env.store)
        let compactor = Compactor(quick: env.quick, store: env.store, attachments: env.attachments)
        return try await compactor.compact(transcript, of: conversation, keep: 2_000, isExternal: { !local.contains($0) }, context: UsageContext(feature: "system", conversation: conversation)) != nil
    }

    /// Removes what the engine keeps beside a conversation. Call it when the person deletes one.
    public func forget(_ conversation: UUID) async throws {
        await stop(conversation: conversation)
        try await env.archive.forget(conversation.uuidString)
        try await env.store.set(ConversationSummary?.none, for: ConversationSummary.key(conversation))
    }
}
