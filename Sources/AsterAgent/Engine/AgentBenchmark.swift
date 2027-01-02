import AsterKit
import Foundation

/// How much time the engine itself adds. No network, no disk and no real model: those are measured apart.
public enum AgentBenchmark {
    public static func run() async throws -> [BenchmarkResult] {
        try await [turn(), context(), streaming()]
    }

    /// A whole turn with one tool call: two model answers, a review and every write to a store in memory.
    private static func turn() async throws -> BenchmarkResult {
        let models = InstantModels { request in
            request.messages.last?.role == .tool ? [.text("Listo."), .finished(.stop)]
                : [.toolCall(ToolCall(id: UUID().uuidString, name: "echo", arguments: ["text": "hola"])), .finished(.toolCalls)]
        }
        let engine = engine(models, MemoryWorkspace())
        return try await Benchmark.measure("agent.turn", count: 200, budgetMS: 10, note: "Turno con una herramienta, sin red ni disco") {
            for try await _ in engine.run(AgentTurn(conversation: UUID(), message: ChatMessage(role: .user, text: "Di hola"))) {}
        }
    }

    /// Loading and rendering a conversation of 2,000 messages with tool results from outside.
    private static func context() async throws -> BenchmarkResult {
        let store = MemoryWorkspace(), id = UUID(), text = String(repeating: "Una frase corriente con algunos datos. ", count: 12)
        for index in 0..<500 {
            let date = Date(timeIntervalSince1970: Double(index) * 10), call = "call\(index)"
            let messages = [ChatMessage(role: .user, text: text, date: date),
                            ChatMessage(role: .assistant, parts: [.toolCall(ToolCall(id: call, name: "fetch", arguments: ["url": "https://example.com"]))], date: date.addingTimeInterval(1)),
                            ChatMessage(role: .tool, parts: [.toolResult(ToolResult(callID: call, name: "fetch", output: text))], date: date.addingTimeInterval(2)),
                            ChatMessage(role: .assistant, text: text, date: date.addingTimeInterval(3))]
            for message in messages { await store.save(message, in: id) }
        }
        return try await Benchmark.measure("agent.context.2000", count: 50, budgetMS: 50, note: "Preparar el contexto de 2.000 mensajes, sin disco") {
            let messages = try await Transcript.load(id, from: store).rendered(isExternal: { _ in true })
            guard messages.count == 2_001, Tokens.estimate(messages) > 100_000 else { throw AsterError(.internalError, "context benchmark lost messages") }
        }
    }

    /// An answer in 10,000 pieces, from the provider's stream to the interface's.
    private static func streaming() async throws -> BenchmarkResult {
        let events = (0..<10_000).map { ModelEvent.text("palabra\($0 % 10) ") } + [.finished(.stop)]
        let engine = engine(InstantModels { _ in events }, MemoryWorkspace())
        return try await Benchmark.measure("agent.stream.10000", count: 20, warmup: 2, budgetMS: 200, note: "10.000 fragmentos de texto en una respuesta") {
            var received = 0
            for try await event in engine.run(AgentTurn(conversation: UUID(), message: ChatMessage(role: .user, text: "Escribe"))) { if case .text = event { received += 1 } }
            guard received == 10_000 else { throw AsterError(.internalError, "streaming benchmark lost pieces") }
        }
    }

    private static func engine(_ models: InstantModels, _ store: MemoryWorkspace) -> AgentEngine {
        var options = AgentOptions()
        options.titles = false; options.learning = false
        return AgentEngine(models: models, store: store, gate: OpenGate(), approvals: NobodyAsks(), tools: [Echo()], options: options)
    }
}

private struct InstantModels: ModelRouting {
    let answer: @Sendable (ModelRequest) -> [ModelEvent]
    func stream(_ request: ModelRequest, using route: ModelRoute, context: UsageContext) -> AsyncThrowingStream<ModelEvent, Error> {
        AsyncThrowingStream { stream in
            for event in answer(request) { stream.yield(event) }
            stream.finish()
        }
    }
    func info(for ref: ModelRef) async -> ModelInfo? { nil }
    func resolve(_ route: ModelRoute) async throws -> ModelRef { ModelRef(provider: "bench", model: "instant") }
}
private struct OpenGate: PolicyGate {
    func managed() async -> ManagedPolicy { ManagedPolicy() }
    func review(_ tool: ToolSpec, arguments: JSONValue, state: ActionState) async -> Verdict { .allow }
    func review(_ step: ControlStep, state: ActionState) -> Verdict { .allow }
    func remember(_ request: ApprovalRequest) async {}
    func refusal(model: ModelRef, vendor: String, kind: ConnectionKind) async -> String? { nil }
    func redact(_ text: String) async -> Redaction { Redaction(text: text) }
}
private struct NobodyAsks: ApprovalCenter { func ask(_ request: ApprovalRequest) async -> ApprovalDecision { .deny } }
private struct Echo: ToolProviding, AgentTool {
    let spec = ToolSpec(name: "echo", description: "Repeats a text.", parameters: ["type": "object", "required": ["text"], "properties": ["text": ["type": "string"]]], effect: .readLocal)
    func tools() async -> [any AgentTool] { [self] }
    func run(_ arguments: JSONValue, context: ToolContext) async throws -> ToolOutput { ToolOutput(arguments["text"]?.string ?? "") }
}
