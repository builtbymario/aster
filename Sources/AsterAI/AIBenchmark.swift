import AsterKit
import Foundation

/// Measures the model layer alone: no network and no disk.
public enum AIBenchmark {
    public static func run() async throws -> [BenchmarkResult] {
        var results: [BenchmarkResult] = []
        let stream = sample(events: 10_000)
        results.append(await Benchmark.measure("ai.sse.10000-events", count: 20, warmup: 2, budgetMS: 250, note: "Parses and decodes 10,000 Chat Completions events fed in 16 KB pieces.") {
            var parser = ServerSentEvents(), decoder = ChatDecoder(provider: "bench", replay: .none), text = 0
            func read(_ event: ServerSentEvent) { try? decoder.read(event) { if case .text(let piece) = $0 { text += piece.utf8.count } } }
            for start in stride(from: 0, to: stream.count, by: 16_384) { try? parser.feed(stream[start..<min(start + 16_384, stream.count)], read) }
        })
        let request = history(messages: 500)
        for (name, codec) in [("anthropic", AnthropicCodec(provider: "bench") as any WireCodec), ("responses", ResponsesCodec(provider: "bench")), ("chat", ChatCodec(provider: "bench")), ("gemini", GeminiCodec(provider: "bench"))] {
            results.append(try await Benchmark.measure("ai.encode.\(name).500-messages", count: 30, budgetMS: 50, note: "History preparation, encoding and JSON text of 500 messages with tool calls.") {
                _ = try codec.encode(request, record: nil).data()
            })
        }
        results.append(try await routerOverhead())
        return results
    }

    private static func sample(events: Int) -> Data {
        var text = ""
        for index in 0..<events { text += "data: {\"id\":\"c\",\"object\":\"chat.completion.chunk\",\"choices\":[{\"index\":0,\"delta\":{\"content\":\"palabra \(index) \"},\"finish_reason\":null}]}\n\n" }
        return Data(text.utf8)
    }
    private static func history(messages count: Int) -> ModelRequest {
        let paragraph = String(repeating: "Una frase normal de una conversación con acentos y números 123. ", count: 8)
        let messages = (0..<count).map { index -> ChatMessage in
            switch index % 4 {
            case 0: ChatMessage(role: .user, parts: [.text(paragraph)])
            case 1: ChatMessage(role: .assistant, parts: [.text(paragraph), .toolCall(ToolCall(id: "call_\(index)", name: "read_file", arguments: ["path": "notas.txt"]))])
            case 2: ChatMessage(role: .tool, parts: [.toolResult(ToolResult(callID: "call_\(index - 1)", name: "read_file", output: paragraph))])
            default: ChatMessage(role: .assistant, parts: [.text(paragraph)])
            }
        }
        return ModelRequest(model: "bench", instructions: paragraph, messages: messages, cacheKey: "bench")
    }

    private static func routerOverhead() async throws -> BenchmarkResult {
        let factory = ProviderFactory(transport: NoTransport(), secrets: StagedSecrets(base: nil, staged: [:]), presets: [])
        factory.register(ProviderPreset("bench", "Bench", kind: .local, wire: .custom, baseURL: "", auth: .none)) { InstantProvider(id: $0.connection.id) }
        let connections = ConnectionStore(storage: ModelStorage(), factory: factory)
        try await connections.add(Connection(id: "bench", preset: "bench", name: "Bench", kind: .local))
        let router = ModelRouter(catalog: ModelCatalog(connections: connections), connections: connections, gate: OpenGate())
        let request = ModelRequest(model: "", messages: [ChatMessage(role: .user, parts: [.text("Hola")])])
        await router.catalog.refresh()
        return try await Benchmark.measure("ai.router.overhead", count: 200, budgetMS: 5, note: "A whole request through the router with a provider that answers at once.") {
            for try await _ in router.stream(request, using: .exact(ModelRef(provider: "bench", model: "instant")), context: UsageContext(feature: "bench")) {}
        }
    }

    private struct InstantProvider: ModelProvider {
        let id: String
        let kind = ConnectionKind.local
        func models() -> [ModelInfo] { [ModelInfo(ref: ModelRef(provider: id, model: "instant"), name: "Instant")] }
        func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, Error> {
            AsyncThrowingStream { $0.yield(.text("Hola")); $0.yield(.usage(TokenUsage(input: 1, output: 1))); $0.yield(.finished(.stop)); $0.finish() }
        }
    }
    private struct NoTransport: HTTPTransport {
        func open(_ request: HTTPRequest) async throws -> (HTTPResponse, AsyncThrowingStream<Data, Error>) { throw AsterError(.unsupported, "") }
    }
    /// Never reached with real data: the measure needs a gate and a company policy would change it.
    private struct OpenGate: PolicyGate {
        func managed() -> ManagedPolicy { ManagedPolicy() }
        func review(_ tool: ToolSpec, arguments: JSONValue, state: ActionState) -> Verdict { .block(reason: "") }
        func review(_ step: ControlStep, state: ActionState) -> Verdict { .block(reason: "") }
        func remember(_ request: ApprovalRequest) {}
        func refusal(model: ModelRef, vendor: String, kind: ConnectionKind) -> String? { nil }
        func redact(_ text: String) -> Redaction { Redaction(text: text) }
    }
}
