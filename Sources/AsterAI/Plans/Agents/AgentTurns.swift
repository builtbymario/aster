import AsterKit
import Foundation

/// The turns in progress of one program: where its events go and what it is waiting for.
final class AgentTurns: Sendable {
    private struct Turn: Sendable {
        var emit: @Sendable (ModelEvent) -> Void
        var conversation: UUID?
        /// Ends the turn, for programs that announce it with a notification.
        let end = Latch<Result<FinishReason, any Error>>()
        var questions: [UUID: Latch<ApprovalDecision?>] = [:]
        var events = 0
        /// The message being written, to separate it from the next.
        var source: String?
        var isBroken = false
    }
    private let turns = Locked<[String: Turn]>([:])
    private let approve: @Sendable (ApprovalRequest) async -> ApprovalDecision
    init(approve: @escaping @Sendable (ApprovalRequest) async -> ApprovalDecision) { self.approve = approve }

    func begin(_ thread: String, conversation: UUID?, emit: @escaping @Sendable (ModelEvent) -> Void) {
        turns.withLock { $0[thread] = Turn(emit: emit, conversation: conversation) }
    }
    /// Forgets the turn and answers "cancelled" to every question the person had not decided.
    func end(_ thread: String) {
        let turn = turns.withLock { $0.removeValue(forKey: thread) }
        turn?.questions.values.forEach { $0.resolve(nil) }
        turn?.end.resolve(.failure(CancellationError()))
    }

    func send(_ event: ModelEvent, to thread: String) {
        let emit = turns.withLock { turns -> (@Sendable (ModelEvent) -> Void)? in
            turns[thread]?.events += 1
            return turns[thread]?.emit
        }
        emit?(event)
    }
    /// Text of the message `source`. Two messages with work between them are two paragraphs.
    func write(_ text: String, source: String?, to thread: String) {
        guard !text.isEmpty else { return }
        let separates = turns.withLock { turns -> Bool in
            guard var turn = turns[thread] else { return false }
            let separates = turn.source != nil && (turn.isBroken || turn.source != (source ?? ""))
            turn.source = source ?? ""; turn.isBroken = false
            turns[thread] = turn
            return separates
        }
        send(.text(separates ? "\n\n" + text : text), to: thread)
    }
    /// The agent does something on its side. What it reads there may have been written by others.
    func act(_ activity: String, isExternal: Bool, in thread: String) {
        turns.withLock { $0[thread]?.isBroken = true }
        send(.activity(activity), to: thread)
        if isExternal { send(.external, to: thread) }
    }
    func broadcast(_ event: ModelEvent) { for thread in turns.current.keys { send(event, to: thread) } }
    func count(_ thread: String) -> Int { turns.withLock { $0[thread]?.events ?? 0 } }

    func finish(_ thread: String, _ result: Result<FinishReason, any Error>) { turns.withLock { $0[thread]?.end }?.resolve(result) }
    func failAll(_ error: AsterError) { for turn in turns.current.values { turn.end.resolve(.failure(error)) } }
    func waitForEnd(_ thread: String) async throws -> FinishReason {
        guard let end = turns.withLock({ $0[thread]?.end }) else { throw CancellationError() }
        return try await withTaskCancellationHandler { await end.wait() } onCancel: { end.resolve(.failure(CancellationError())) }.get()
    }

    /// Asks the person. nil when the turn ends first, or when nobody is running it.
    func ask(_ request: ApprovalRequest, in thread: String) async -> ApprovalDecision? {
        let answer = Latch<ApprovalDecision?>()
        let conversation: UUID?? = turns.withLock {
            $0[thread]?.questions[request.id] = answer
            return $0[thread]?.conversation
        }
        guard let conversation else { return nil }
        var request = request
        request.conversation = conversation
        let question = Task { [approve, request] in answer.resolve(await approve(request)) }
        let decision = await answer.wait()
        question.cancel()
        turns.withLock { $0[thread]?.questions[request.id] = nil }
        return decision
    }
}

extension AgentPlan {
    /// The card the person sees. Nothing can be remembered: each command is decided on its own.
    func approval(_ what: String, detail: String, tool: String, effect: ToolEffect) -> ApprovalRequest {
        let limit = 6000
        let whole = detail.count > limit ? detail.prefix(limit) + "\n" + LF("… y %@ caracteres más", String(detail.count - limit)) : detail
        return ApprovalRequest(title: LF("%@ quiere: %@", name, what), detail: whole, tool: "\(id).\(tool)", effect: effect,
                               reason: LF("%@ trabaja con sus propias herramientas y pide permiso para esta acción.", name), canRemember: false)
    }
    var signedOut: AsterError { AsterError(.unauthorized, LF("%@ no tiene la sesión iniciada. Entra desde Ajustes › Modelos y planes.", name)) }
}
