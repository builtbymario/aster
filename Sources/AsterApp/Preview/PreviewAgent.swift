import AsterKit
import Foundation

/// Plays a script instead of calling a model: thinks, uses a tool, asks when it would send
/// something and writes an answer. Saves like the real agent does.
actor PreviewAgent: AgentRunning {
    private let store: any WorkspaceStore
    private let approvals: any ApprovalCenter
    /// Pause between pieces; zero in tests.
    private let pace: Duration
    private var stopped: Set<UUID> = []
    private var busy: Set<UUID> = []
    /// Messages sent during a turn, read when it ends.
    private var waiting: [UUID: [(ChatMessage, CheckedContinuation<Void, Never>)]] = [:]

    init(store: any WorkspaceStore, approvals: any ApprovalCenter, pace: Duration = .milliseconds(18)) { self.store = store; self.approvals = approvals; self.pace = pace }

    nonisolated func run(_ turn: AgentTurn) -> AsyncThrowingStream<AgentEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do { try await self.play(turn) { continuation.yield($0) }; continuation.finish() } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
    func stop(conversation: UUID) { stopped.insert(conversation) }

    private func play(_ turn: AgentTurn, _ emit: @Sendable (AgentEvent) -> Void) async throws {
        let id = turn.conversation, model = ModelRef(provider: "claude", model: "claude-opus-5-6")
        if busy.contains(id), var message = turn.message {
            await withCheckedContinuation { waiting[id, default: []].append((message, $0)) }
            message.date = Date()
            try await store.save(message, in: id); emit(.saved(message))
            return
        }
        busy.insert(id)
        defer { busy.remove(id); for (_, taken) in waiting.removeValue(forKey: id) ?? [] { taken.resume() } }
        stopped.remove(id)
        if let message = turn.message { try await store.save(message, in: id); emit(.saved(message)) }
        let asked = turn.message?.text.lowercased() ?? ""
        if asked.contains("falla") { throw AsterError(.network, L("No hay conexión con el servicio. Comprueba la red y reinténtalo.")) }

        let first = UUID()
        emit(.started(message: first, model: model))
        for piece in PreviewData.thought.pieces { try await wait(); emit(.reasoning(message: first, piece)) }
        let sends = asked.contains("correo") || asked.contains("envía")
        let call = sends
            ? ToolCall(id: UUID().uuidString, name: "send_mail", arguments: ["to": "compras@hotelmiramar.es"])
            : ToolCall(id: UUID().uuidString, name: "search_workspace", arguments: ["query": .string(String(asked.prefix(40)))])
        let title = PreviewData.describe(call)
        let plan = ChatMessage(id: first, role: .assistant, parts: [.reasoning(PreviewData.thought), .toolCall(call)], model: model)
        try await store.save(plan, in: id); emit(.saved(plan))
        emit(.toolStarted(call, title: title))
        var allowed = true
        if sends {
            let request = ApprovalRequest(conversation: id, title: title, detail: PreviewData.mail, tool: call.name, effect: .irreversible, reason: L("Enviar un correo no se puede deshacer."), canRemember: false)
            emit(.waiting(request))
            allowed = await approvals.ask(request) != .deny
            emit(.resumed)
        }
        try await wait(); try await wait()
        let result = ToolResult(callID: call.id, name: call.name, output: allowed ? L("Hecho.") : L("La persona dijo que no."), isError: !allowed)
        emit(.toolFinished(result, summary: allowed ? (sends ? L("Enviado") : L("3 resultados")) : L("No permitido")))
        let returned = ChatMessage(role: .tool, parts: [.toolResult(result)])
        try await store.save(returned, in: id); emit(.saved(returned))

        let second = UUID()
        emit(.started(message: second, model: model))
        var written = ""
        for piece in (allowed ? PreviewData.reply : PreviewData.refusal).pieces {
            if stopped.contains(id) || Task.isCancelled { break }
            try? await wait()
            written += piece; emit(.text(message: second, piece))
        }
        let answer = ChatMessage(id: second, role: .assistant, text: written, model: model)
        try await store.save(answer, in: id); emit(.saved(answer))
        emit(.usage(TokenUsage(input: 4210, output: 380), cost: 0.03))
        emit(.finished(stopped.remove(id) != nil ? .stopped : .completed))
    }
    private func wait() async throws { if pace > .zero { try await Task.sleep(for: pace) } else { await Task.yield() } }
}

nonisolated extension String {
    /// Groups of about a word, as models send them.
    var pieces: [String] {
        var pieces: [String] = [], current = ""
        for character in self { current.append(character); if character == " " || character == "\n" { pieces.append(current); current = "" } }
        return current.isEmpty ? pieces : pieces + [current]
    }
}
