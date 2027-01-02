import AsterKit
import Foundation
import Testing
@testable import AsterAI

@Suite struct FailureTests {
    /// status, body, expected code, seconds to wait.
    static let table: [(Int, String, AsterError.Code, TimeInterval?)] = [
        (401, #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#, .unauthorized, nil),
        (400, #"{"type":"error","error":{"type":"invalid_request_error","message":"prompt is too long: 210000 tokens > 200000 maximum"}}"#, .contextTooLong, nil),
        (402, #"{"type":"error","error":{"type":"billing_error","message":"credit"}}"#, .quotaExceeded, nil),
        (429, #"{"type":"error","error":{"type":"rate_limit_error","message":"spend","details":{"error_code":"enforced_spend_limit_reached"}}}"#, .quotaExceeded, nil),
        (429, #"{"type":"error","error":{"type":"rate_limit_error","message":"slow down"}}"#, .rateLimited, nil),
        (529, #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#, .server, nil),
        (429, #"{"error":{"message":"You exceeded your current quota","type":"insufficient_quota","code":"insufficient_quota"}}"#, .quotaExceeded, nil),
        (400, #"{"error":{"message":"too long","type":"invalid_request_error","code":"context_length_exceeded"}}"#, .contextTooLong, nil),
        (404, #"{"error":{"message":"The model does not exist","type":"invalid_request_error","code":"model_not_found"}}"#, .modelUnavailable, nil),
        (400, #"{"error":{"message":"Unknown parameter","type":"invalid_request_error"}}"#, .invalidInput, nil),
        (429, #"[{"error":{"code":429,"message":"Resource exhausted, retry","status":"RESOURCE_EXHAUSTED","details":[{"@type":"type.googleapis.com/google.rpc.RetryInfo","retryDelay":"12s"}]}}]"#, .rateLimited, 12),
        (400, #"{"error":{"code":400,"message":"API key not valid","status":"INVALID_ARGUMENT","details":[]}}"#, .invalidInput, nil),
        (403, #"{"error":{"message":"Your credit balance is too low"}}"#, .quotaExceeded, nil),
        (403, #"{"error":{"message":"not allowed"}}"#, .unauthorized, nil),
        (402, #"{"error":{"code":"budget_exceeded","message":"monthly"}}"#, .budgetExceeded, nil), (429, #"{"error":{"code":"budget_exceeded","message":"monthly"}}"#, .budgetExceeded, nil),
        (403, #"{"error":{"code":"blocked_by_policy","message":"no"}}"#, .blockedByPolicy, nil),
        (503, "<html>Bad gateway</html>", .server, nil), (504, "", .timeout, nil), (302, "", .invalidResponse, nil),
    ]
    @Test(arguments: table.indices) func mapsWhatProvidersSay(_ index: Int) {
        let (status, body, code, wait) = Self.table[index]
        let error = ProviderFailure(status: status, headers: [:], body: try? JSONValue(parsing: body), now: Date()).error(provider: "Prueba", model: "m")
        #expect(error.code == code, "\(body)")
        #expect(error.retryAfter == wait)
        #expect(!error.message.isEmpty && error.message.contains(code == .contextTooLong ? "m" : "Prueba"))
    }

    @Test func waitsInEveryNotation() {
        let now = Date(timeIntervalSince1970: 1_792_567_680) // Wed, 21 Oct 2026 07:28:00 GMT
        #expect(ProviderFailure.retryAfter(["retry-after": "7"], now: now) == 7)
        #expect(ProviderFailure.retryAfter(["retry-after-ms": "1500", "retry-after": "2"], now: now) == 1.5)
        #expect(ProviderFailure.retryAfter(["retry-after": "Wed, 21 Oct 2026 07:28:30 GMT"], now: now) == 30)
        #expect(ProviderFailure.retryAfter(["retry-after": "pronto"], now: now) == nil)
        for (text, seconds) in [("6m0s", 360), ("2m59.56s", 179.56), ("120ms", 0.12), ("1h2m3s", 3723), ("45", 45), ("2026-10-21T07:29:00Z", 60)] {
            #expect(abs((RateLimitHeaders.reset(text, now: now)?.timeIntervalSince(now) ?? -1) - seconds) < 0.001, "\(text)")
        }
        #expect(RateLimitHeaders.reset("mañana", now: now) == nil)
        let quota = RateLimitHeaders.snapshot(["anthropic-ratelimit-requests-limit": "50", "anthropic-ratelimit-requests-remaining": "40", "x-ratelimit-limit-tokens": "0", "x-ratelimit-remaining-tokens": "0"], provider: "c", now: now)
        #expect(quota?.windows.count == 1 && abs((quota?.windows[0].used ?? 0) - 0.2) < 0.001)
    }
}

@Suite struct WireProviderTests {
    private func provider(_ preset: String, _ transport: ScriptedTransport, configure: (inout Connection) -> Void = { _ in }) throws -> any ModelProvider {
        var connection = Connection(preset: try #require(ProviderPreset.builtIn(preset)))
        configure(&connection)
        return try ProviderFactory(transport: transport, secrets: MemorySecrets([connection.keyAccount: "secreto\n"])).provider(for: connection)
    }
    private func collect(_ provider: any ModelProvider, _ request: ModelRequest) async throws -> [ModelEvent] {
        var events: [ModelEvent] = []
        for try await event in provider.stream(request) { events.append(event) }
        return events
    }
    private let hello = ModelRequest(model: "claude-opus-5-6", messages: [ChatMessage(role: .user, text: "Hola")])

    @Test func goesOnWhenTheProviderPausesItsSearch() async throws {
        let transport = ScriptedTransport([.init(body: try fixture("anthropic-search-pause.sse")), .init(body: try fixture("anthropic-search-end.sse"))])
        var request = hello
        request.webSearch = true
        let events = try await collect(try provider("anthropic", transport), request)
        #expect(events.text == "El 2 de agosto de 2027.")
        #expect(events.contains(.external) && events.contains(.citation(Citation(title: "Eclipse", url: "https://example.org/eclipse"))))
        #expect(events.usage == TokenUsage(input: 250, output: 32))
        #expect(events.filter { if case .finished = $0 { return true }; return false } == [.finished(.stop)])
        let again = transport.requests[1].json["messages"]?.array ?? []
        #expect(again.map { $0["role"]?.string } == ["user", "assistant"])
        #expect(again[1]["content"]?.array?.map { $0["type"]?.string } == ["server_tool_use", "web_search_tool_result"])
        #expect(again[1].dig("content", 0, "input", "query") == "eclipse 2027")
    }

    @Test func identifiesItselfAndCleansTheKey() async throws {
        let transport = ScriptedTransport([.init(headers: ["content-type": "text/event-stream", "anthropic-ratelimit-requests-limit": "10", "anthropic-ratelimit-requests-remaining": "9"], body: try fixture("anthropic-tools.sse"))])
        let events = try await collect(try provider("anthropic", transport), hello)
        let sent = try #require(transport.requests.first)
        #expect(sent.url.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(sent.headers["x-api-key"] == "secreto" && sent.headers["anthropic-version"] == "2026-10-21" && sent.headers["User-Agent"]?.hasPrefix("aster/") == true)
        #expect(events.contains { if case .quota = $0 { return true }; return false })
    }

    @Test func rejectedBlocksAreDroppedOnceAndOnlyOnce() async throws {
        let rejection = ScriptedTransport.Answer.json(["error": ["type": "invalid_request_error", "message": "thinking blocks cannot be modified"]], status: 400)
        var request = hello
        request.messages += [ChatMessage(role: .assistant, parts: [.opaque(provider: "anthropic", ["type": "thinking", "thinking": "", "signature": "x"]), .text("Sí")]), ChatMessage(role: .user, text: "¿Y?")]
        let transport = ScriptedTransport([rejection, .init(body: try fixture("anthropic-tools.sse"))])
        _ = try await collect(try provider("anthropic", transport), request)
        #expect(transport.requests[0].json.text().contains("signature") && !transport.requests[1].json.text().contains("signature"))
        let stubborn = ScriptedTransport([rejection, rejection, rejection])
        await #expect(throws: AsterError.self) { try await collect(try provider("anthropic", stubborn), request) }
        #expect(stubborn.requests.count == 2)
    }

    @Test func aServerThatDoesNotStreamStillAnswers() async throws {
        let transport = ScriptedTransport([.json(["choices": [["message": ["content": "Hola"], "finish_reason": "stop"]], "usage": ["prompt_tokens": 3, "completion_tokens": 1]])])
        let events = try await collect(try provider("ollama", transport), ModelRequest(model: "qwen3:8b", messages: hello.messages))
        #expect(events.text == "Hola" && events.last == .finished(.stop) && events.usage == TokenUsage(input: 3, output: 1))
    }

    @Test func addressesAreChecked() async throws {
        let transport = ScriptedTransport([])
        #expect(throws: AsterError.self) { try provider("openai", transport) { $0.baseURL = "http://api.example.com/v1" } }
        #expect(throws: AsterError.self) { try provider("openai-compatible", transport) }
        #expect(throws: AsterError.self) { try provider("azure", transport) { $0.fields = ["resource": "a.evil.com/x?"] } }
        #expect(try provider("ollama", transport) { $0.baseURL = "http://192.168.1.20:11434/v1" }.kind == .local)
        // A cloud address is a cloud connection even under a local preset.
        #expect(try provider("ollama", transport) { $0.baseURL = "https://models.example.com/v1" }.kind == .apiKey)
    }

    @Test func theHubUsesTheProtocolOfEachVendor() async throws {
        let transport = ScriptedTransport { _ in .json(["error": ["code": "blocked_by_policy", "message": "no"]], status: 403) }
        var connection = Connection(preset: try #require(ProviderPreset.builtIn("hub")))
        connection.baseURL = "https://hub.example.com"
        let factory = ProviderFactory(transport: transport, secrets: MemorySecrets([connection.keyAccount: "t"]))
        let models = [("a/claude", "anthropic", "/v1/messages"), ("a/gpt", "openai", "/v1/responses"), ("a/glm", "zai", "/v1/chat/completions")]
        factory.directory.replace(models.map { ModelRecord(ModelInfo(ref: ModelRef(provider: "hub", model: $0.0), name: $0.0), vendor: $0.1, isDescribed: false) }, connection: "hub")
        let hub = try factory.provider(for: connection)
        for (model, _, path) in models {
            await #expect(throws: AsterError.self) {
                try await RequestScope.$context.withValue(UsageContext(feature: "mission")) { try await collect(hub, ModelRequest(model: model, messages: hello.messages)) }
            }
            #expect(transport.requests.last?.url.path == path && transport.requests.last?.headers["x-aster-feature"] == "mission")
        }
    }
}
