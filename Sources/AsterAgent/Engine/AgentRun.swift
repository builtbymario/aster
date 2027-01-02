import AsterKit
import Foundation

/// Everything a run works with.
struct AgentEnvironment: Sendable {
    let models: any ModelRouting
    let store: any WorkspaceStore
    let gate: any PolicyGate
    let approvals: any ApprovalCenter
    let audit: any AuditLog
    let providers: [any ToolProviding]
    let hooks: [any TurnHook]
    let clock: AgentClock
    let limits: @Sendable (String) -> AgentLimits
    let registry: RunRegistry
    let archive: OutputArchive
    let readings: ModelReadings
    let attachments: Attachments
    var quick: QuickModel { QuickModel(models: models, gate: gate) }
    var context: ContextBuilder { ContextBuilder(store: store, now: clock.now) }
}

/// One run: model, tools, approvals, again, until there is an answer.
actor AgentRun {
    struct Outcome: Sendable { var status: RunStatus; var failure: AsterError?; var feature: String; var question: ChatMessage?; var answer: String }

    let env: AgentEnvironment
    let mailbox: RunMailbox
    let events: AsyncThrowingStream<AgentEvent, Error>.Continuation
    var turn: AgentTurn
    var conversation: Conversation
    var transcript = Transcript(messages: [])
    /// The person's own words in this turn. Never a model's.
    var request = ""
    var instructions = ""
    /// Every tool Aster has, by name, listed or not.
    var known: [String: any AgentTool] = [:]
    var limits: AgentLimits
    var spending = Spending()
    var loopGuard = LoopGuard()
    /// Calls that began, and whether they change something.
    var begun: [String: Bool] = [:]
    var approval: RunState.Approval?
    var usedCallIDs: Set<String> = []
    /// Bytes of one tool result that stay in the conversation; follows the window of the model in use.
    var resultLimit = 24_000
    let redactor: OutgoingRedactor
    let attachments: AttachmentTexts
    private var lastDate = Date.distantPast
    private var answer = ""

    init(_ turn: AgentTurn, env: AgentEnvironment, mailbox: RunMailbox, events: AsyncThrowingStream<AgentEvent, Error>.Continuation) {
        self.turn = turn; self.env = env; self.mailbox = mailbox; self.events = events
        conversation = Conversation(id: turn.conversation)
        limits = env.limits(turn.feature)
        redactor = OutgoingRedactor(gate: env.gate)
        attachments = AttachmentTexts(env.attachments)
    }

    func execute() async -> Outcome {
        var status = RunStatus.completed, failure: AsterError?
        do {
            try await loop(starting: prepare())
        } catch {
            if Task.isCancelled || error is CancellationError { status = .stopped } else { status = .failed; failure = asterError(error) }
        }
        let ended = status
        await shielded { await self.finish(ended) }
        return Outcome(status: ended, failure: failure, feature: turn.feature, question: turn.message, answer: answer)
    }

    // MARK: Beginning and end

    /// Loads the conversation, closes what a previous run left open and adds the new message.
    /// Returns the calls that were still waiting for their turn when the app closed.
    private func prepare() async throws -> [ToolCall] {
        let saved = try await env.registry.state(turn.conversation)
        if turn.message == nil, let saved { turn = saved.resumed(by: turn) }
        limits = env.limits(turn.feature).lowered(to: turn.ceiling)
        let kinds: [String: ConversationKind] = ["mission": .mission, "lumi": .lumi, "flow": .flow]
        conversation = try await env.store.conversation(turn.conversation)
            ?? Conversation(id: turn.conversation, kind: kinds[turn.feature] ?? .chat, created: env.clock.now(), updated: env.clock.now())
        transcript = try await Transcript.load(conversation.id, from: env.store)
        lastDate = transcript.messages.last?.date ?? transcript.summary?.through ?? .distantPast
        usedCallIDs = Set(transcript.messages.flatMap(\.toolCalls).map(\.id))
        for provider in env.providers { for tool in await provider.tools() { known[tool.spec.name] = known[tool.spec.name] ?? tool } }
        known[ReadOutputTool.name] = ReadOutputTool(archive: env.archive)
        conversation.status = .running
        try await env.store.save(conversation)

        let waiting = try await closeOrphans(saved)
        for message in saved?.queued ?? [] { try await receive(message) }
        try await addMessage()
        guard !transcript.messages.isEmpty || transcript.summary != nil else { throw AsterError(.invalidInput, L("Escribe un mensaje para empezar.")) }
        request = turn.request ?? transcript.messages.last { $0.role == .user && !$0.isInternal }?.text ?? ""
        instructions = try await env.context.instructions(for: conversation, turn: turn.instructions)
        var state = RunState(turn, started: env.clock.now())
        state.approval = approval
        try await env.registry.put(state)
        return waiting
    }

    private func closeOrphans(_ saved: RunState?) async throws -> [ToolCall] {
        var waiting: [ToolCall] = []
        for call in transcript.unresolvedCalls {
            if saved?.running.contains(call.id) == true { try await record(.interrupted(call)) }
            else if turn.message == nil, saved != nil { waiting.append(call) }
            else if saved != nil { try await record(.problem(call, "Not run: the person wrote a new message instead.")) }
            else { try await record(.interrupted(call)) }
        }
        if let pending = saved?.approval, waiting.contains(where: { $0.id == pending.callID }) { approval = pending }
        return waiting
    }

    private func addMessage() async throws {
        guard let message = turn.message else { return }
        // The app may have saved it already, to show it at once.
        transcript.messages.removeAll { $0.id == message.id }
        var additions: [String] = []
        if turn.request == nil {
            for hook in env.hooks {
                guard let addition = await hook.prepare(turn, conversation: conversation) else { continue }
                additions.append(addition.instructions)
                if let tools = addition.tools { turn.tools = turn.tools?.intersection(tools) ?? tools }
            }
        }
        try await receive(message, addition: additions.joined(separator: "\n\n"))
    }
    private func receive(_ message: ChatMessage, addition: String? = nil) async throws {
        var message = message
        // A document is written by others, however it gets here.
        if message.parts.contains(where: { part in switch part { case .file, .image: true; default: false } }) { try await markExposed() }
        if !message.isInternal, !message.parts.contains(where: { $0.noteText != nil }) {
            message.parts.append(try await env.context.note(for: message, in: conversation, history: transcript.messages, addition: addition, tasks: turn.feature != "mission"))
        }
        try await append(message)
    }

    /// Always runs to the end, also after a stop: every call gets its result and nothing the person wrote is lost.
    private func finish(_ status: RunStatus) async {
        for call in transcript.unresolvedCalls {
            let text = switch begun[call.id] {
            case true?: "Stopped by the person while it was running. Part of it may have happened: check before doing it again."
            case false?: "Stopped before it finished."
            case nil: "Not run: the work stopped before its turn."
            }
            try? await record(.problem(call, text))
        }
        for letter in mailbox.close() {
            try? await receive(letter.message)
            letter.reply.yield(.saved(letter.message))
            letter.reply.finish()
        }
        try? await setStatus(status)
        try? await env.registry.remove(conversation.id)
        events.yield(.finished(status))
    }

    // MARK: The loop

    private func loop(starting waiting: [ToolCall]) async throws {
        if !waiting.isEmpty { try await run(waiting) }
        var nudge: String?
        while true {
            try Task.checkCancellation()
            try await deliverLetters()
            if let reason = spending.exceeded(limits) ?? (loopGuard.isLooping ? .loop : nil) { return try await wrapUp(reason) }
            let reply = try await respond(nudge: nudge)
            if !reply.calls.isEmpty { nudge = nil; try await run(reply.calls); continue }
            if !reply.hasText {
                guard nudge == nil else { throw AsterError(.invalidResponse, L("El modelo no ha devuelto ninguna respuesta. Inténtalo de nuevo o elige otro modelo.")) }
                nudge = Prompts.answerNow
                continue
            }
            nudge = nil
            if mailbox.closeIfEmpty() { return }
        }
    }

    private func deliverLetters() async throws {
        let letters = mailbox.take()
        if letters.isEmpty { return }
        for letter in letters {
            if let route = letter.turn.route { turn.route = route }
            request = letter.turn.request ?? (request.isEmpty ? letter.message.text : request + "\n" + letter.message.text)
            try await receive(letter.message)
            letter.reply.yield(.saved(letter.message))
            letter.reply.finish()
        }
        let delivered = Set(letters.map(\.message.id))
        try await env.registry.update(conversation.id) { $0.queued.removeAll { delivered.contains($0.id) } }
    }

    /// One last answer that says what is missing, instead of stopping in silence.
    private func wrapUp(_ reason: WrapUpReason) async throws {
        let reply = try await respond(nudge: Prompts.wrapUp(reason))
        for call in reply.calls { try await record(.problem(call, "Not run: this task reached its limit.")) }
        if reply.hasText { return }
        try await append(ChatMessage(role: .assistant, text: L("He llegado al límite de esta tarea y no está terminada. Lo hecho hasta aquí está arriba; escribe «sigue» para continuar."), date: nextDate()))
    }

    // MARK: Writing

    /// Strictly after everything before it, whatever the clock says: the order of the history never changes.
    func nextDate() -> Date { max(env.clock.now(), lastDate.addingTimeInterval(0.001)) }

    func append(_ message: ChatMessage) async throws {
        var message = message
        if message.date <= lastDate { message.date = nextDate() }
        try await env.store.save(message, in: conversation.id)
        lastDate = message.date
        transcript.messages.append(message)
        if message.role == .assistant, !message.text.isEmpty { answer = message.text }
        events.yield(.saved(message))
    }
    func record(_ result: ToolResult, summary: String? = nil) async throws {
        events.yield(.toolFinished(result, summary: summary))
        try await append(ChatMessage(role: .tool, parts: [.toolResult(result)], date: nextDate()))
    }
    /// Reads the row again first: the person may have renamed or pinned the conversation meanwhile.
    private func change(_ edit: (inout Conversation) -> Void) async throws {
        let exposed = conversation.exposed
        if let fresh = try await env.store.conversation(conversation.id) { conversation = fresh }
        conversation.exposed = conversation.exposed || exposed
        edit(&conversation)
        try await env.store.save(conversation)
    }
    func setStatus(_ status: RunStatus) async throws { try await change { $0.status = status } }
    /// Durable before anything else is decided. If it cannot be written, the run ends.
    func markExposed() async throws {
        guard !conversation.exposed else { return }
        try await change { $0.exposed = true }
    }
    func isExternal(_ tool: String) -> Bool { tool == ReadOutputTool.name || known[tool]?.returnsExternalContent ?? true }
}

/// What the engine has learned about each model while using it.
final class ModelReadings: Sendable {
    private struct Reading { var window: Int?; var scale = 1.0 }
    private let readings = Locked<[ModelRef: Reading]>([:])
    func window(_ model: ModelRef) -> Int? { readings.withLock { $0[model]?.window } }
    func scale(_ model: ModelRef) -> Double { readings.withLock { $0[model]?.scale ?? 1 } }
    func refused(_ model: ModelRef, tokens: Int) { readings.withLock { $0[model, default: Reading()].window = max(2_000, tokens * 3 / 4) } }
    func counted(_ model: ModelRef, estimated: Int, real: Int) {
        guard estimated > 200, real > 0 else { return }
        readings.withLock { $0[model, default: Reading()].scale = min(2.5, max(0.6, Double(real) / Double(estimated))) }
    }
}
