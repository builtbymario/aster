import AsterKit
import Foundation
import Testing
@testable import AsterAI

/// The same answer in four protocols: text, reasoning and two parallel calls.
@Suite struct CodecTests {
    static let codecs: [(name: String, codec: any WireCodec)] = [
        ("anthropic-tools.sse", AnthropicCodec(provider: "c")), ("responses-tools.sse", ResponsesCodec(provider: "c")),
        ("chat-tools.sse", ChatCodec(quirks: .init { $0.reasoning = .content }, provider: "c")), ("gemini-tools.sse", GeminiCodec(provider: "c")),
    ]
    static let weather = ToolSpec(name: "weather", description: "Weather in a city", parameters: ["type": "object", "properties": ["city": ["type": "string"]], "required": ["city"]], effect: .readLocal)

    @Test(arguments: codecs.indices) func readsTextReasoningAndParallelCalls(_ index: Int) throws {
        let (name, codec) = Self.codecs[index]
        let events = try codec.decode(try fixture(name))
        #expect(events.text == "Voy a mirar el tiempo 🌦️ en Málaga y León.")
        #expect(events.reasoning == "Miro los dos sitios.")
        #expect(events.calls == [ToolCall(id: "toolu_A", name: "weather", arguments: ["city": "Málaga"]), ToolCall(id: "toolu_B", name: "weather", arguments: ["city": "León"])])
        #expect(events.opaque.count == 1)
        #expect(events.usage?.input == 1225 && events.usage?.output == 89 && events.usage?.cachedInput == 1000)
        #expect(events.last == .finished(.toolCalls))
        // Deltas are announced first and add up to the final arguments.
        let deltas = events.compactMap { if case .toolCallDelta("toolu_A", let json) = $0 { return json }; return nil }.joined()
        #expect(ToolCall.arguments(from: deltas) == ["city": "Málaga"])
        #expect(events.contains(.toolCallStarted(id: "toolu_B", name: "weather")))
    }

    @Test(arguments: codecs.indices) func givesTheSameWhereverTheNetworkCuts(_ index: Int) throws {
        let (name, codec) = Self.codecs[index]
        let data = try fixture(name), whole = try codec.decode(data)
        for cut in 1..<data.count { #expect(try codec.decode(data, cuts: [cut]) == whole, "cut at \(cut)") }
        #expect(try codec.decode(data, cuts: Array(1..<data.count)) == whole)
    }

    @Test(arguments: codecs.indices) func aCutAnswerIsAnError(_ index: Int) throws {
        let (name, codec) = Self.codecs[index]
        let data = try fixture(name)
        #expect(throws: AsterError.self) { try codec.decode(data.prefix(data.count / 2)) }
    }

    /// Decode, store, answer the calls out of order, encode: every call keeps its own result.
    @Test(arguments: codecs.indices) func roundTripOfParallelCalls(_ index: Int) throws {
        let (name, codec) = Self.codecs[index]
        let answer = try codec.decode(try fixture(name)).message
        let results = ChatMessage(role: .tool, parts: [.toolResult(ToolResult(callID: "toolu_B", name: "weather", output: "frío")), .toolResult(ToolResult(callID: "toolu_A", name: "weather", output: "calor", isError: true))])
        let request = ModelRequest(model: "m", instructions: "Sé breve.", messages: [ChatMessage(role: .user, text: "¿Qué tiempo hace?"), answer, results], tools: [Self.weather])
        let body = try codec.encode(request, record: nil)
        #expect(try JSONValue(parsing: body.data()) == body)
        func pairs(_ items: [JSONValue], id: String, value: (JSONValue) -> String?) -> [String: String] {
            var found: [String: String] = [:]
            for item in items { if let key = item[id]?.string { found[key] = value(item) } }
            return found
        }
        func names(_ items: [JSONValue], _ keys: String...) -> [String] { items.map { item in keys.lazy.compactMap { item[$0]?.string }.first ?? "" } }
        switch index {
        case 0:
            let messages = body["messages"]?.array ?? []
            #expect(names(messages, "role") == ["user", "assistant", "user"])
            #expect(names(messages[1]["content"]?.array ?? [], "type") == ["thinking", "text", "tool_use", "tool_use"])
            #expect(messages[1].dig("content", 0, "signature") == "c2lnbmF0dXJl")
            #expect(pairs(messages[2]["content"]?.array ?? [], id: "tool_use_id") { $0.dig("content", 0, "text")?.string } == ["toolu_A": "calor", "toolu_B": "frío"])
            #expect(messages[2].dig("content", 0, "is_error") == true)
        case 1:
            let input = body["input"]?.array ?? []
            #expect(names(input, "type", "role") == ["user", "reasoning", "assistant", "function_call", "function_call", "function_call_output", "function_call_output"])
            #expect(input[1]["encrypted_content"] == "Z0FBQUE=" && input[1]["id"] == nil)
            #expect(pairs(Array(input.suffix(2)), id: "call_id") { $0["output"]?.string } == ["toolu_A": "Error: calor", "toolu_B": "frío"])
        case 2:
            let messages = body["messages"]?.array ?? []
            #expect(names(messages, "role") == ["system", "user", "assistant", "tool", "tool"])
            #expect(messages[2]["reasoning_content"] == "Miro los dos sitios.")
            #expect(pairs(Array(messages.suffix(2)), id: "tool_call_id") { $0["content"]?.string } == ["toolu_A": "Error: calor", "toolu_B": "frío"])
        default:
            let input = body["input"]?.array ?? []
            #expect(names(input, "type") == ["user_input", "thought", "model_output", "function_call", "function_call", "function_result", "function_result"])
            #expect(input[1]["signature"] == "c2lnbmF0dXJl")
            #expect(pairs(Array(input.suffix(2)), id: "call_id") { $0.dig("result", 0, "text")?.string } == ["toolu_A": "Error: calor", "toolu_B": "frío"])
        }
    }

    // MARK: Details of each protocol

    @Test func anthropicMarksAtMostFourCachePointsAndKeepsThePrefix() throws {
        let codec = AnthropicCodec(provider: "c")
        var messages: [ChatMessage] = []
        func marks(_ value: JSONValue) -> Int {
            switch value {
            case .object(let object): (object["cache_control"] == nil ? 0 : 1) + object.values.reduce(0) { $0 + marks($1) }
            case .array(let items): items.reduce(0) { $0 + marks($1) }
            default: 0
            }
        }
        func bare(_ value: JSONValue) -> JSONValue {
            switch value {
            case .object(var object): object["cache_control"] = nil; return .object(object.mapValues(bare))
            case .array(let items): return .array(items.map(bare))
            default: return value
            }
        }
        var previous: [JSONValue] = []
        for turn in 0..<6 {
            messages.append(ChatMessage(role: .user, text: "Pregunta \(turn)"))
            let body = try codec.encode(ModelRequest(model: "m", instructions: "Sistema", messages: messages, tools: [Self.weather], cacheKey: "k"), record: nil)
            #expect((1...4).contains(marks(body)))
            let sent = bare(body["messages"] ?? .null).array ?? []
            #expect(Array(sent.prefix(previous.count)) == previous)
            previous = sent
            messages.append(ChatMessage(role: .assistant, text: "Respuesta \(turn)"))
        }
    }

    @Test func anthropicFollowsWhatTheModelAccepts() throws {
        let codec = AnthropicCodec(provider: "anthropic"), bundled = BundledCatalog.shared.records("anthropic")
        func body(_ model: String, _ effort: Effort?) throws -> JSONValue {
            try codec.encode(ModelRequest(model: model, messages: [ChatMessage(role: .user, text: "Hola")], effort: effort, maxOutputTokens: 100), record: bundled.first { $0.info.ref.model == model })
        }
        let opus = try body("claude-opus-5-6", .minimal)
        #expect(opus.dig("output_config", "effort") == "low" && opus.dig("thinking", "type") == "adaptive")
        #expect(try body("claude-opus-5-6", .max).dig("output_config", "effort") == "max")
        #expect(try body("claude-haiku-5-5", .minimal).dig("thinking", "type") == "disabled")
        let old = try body("claude-haiku-4-5", .high)
        #expect(old["output_config"] == nil && old.dig("thinking", "type") == "enabled")
        #expect((old["max_tokens"]?.int ?? 0) > (old.dig("thinking", "budget_tokens")?.int ?? .max))
        #expect(try body("desconocido", .high)["thinking"] == nil)
    }

    @Test func structuredOutputClosesObjectsForAnthropic() throws {
        let schema: JSONValue = ["type": "object", "properties": ["list": ["type": "array", "minItems": 3, "items": ["type": "object", "properties": ["n": ["type": "integer", "minimum": 1]]]]]]
        let sent = try AnthropicCodec(provider: "c").encode(ModelRequest(model: "m", messages: [ChatMessage(role: .user, text: "x")], responseSchema: schema), record: nil).dig("output_config", "format", "schema")
        #expect(sent?["additionalProperties"] == false)
        #expect(sent?.dig("properties", "list", "minItems") == 1)
        #expect(sent?.dig("properties", "list", "items", "additionalProperties") == false)
        #expect(sent?.dig("properties", "list", "items", "properties", "n", "minimum") == nil)
    }

    @Test func badArgumentsReachTheAgentInsteadOfFailing() throws {
        let call = #"data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"a","function":{"name":"weather","arguments":"{\"city\": "}}]},"finish_reason":"tool_calls"}]}"# + "\n\n"
        let events = try ChatCodec(provider: "c").decode(call)
        let broken = try #require(events.calls.first)
        #expect(broken.arguments == .string("{\"city\": "))
        #expect(broken.argumentsProblem != nil)
        // And the history stays valid for every provider.
        for (_, codec) in Self.codecs {
            let body = try codec.encode(ModelRequest(model: "m", messages: [ChatMessage(role: .user, text: "x"), events.message]), record: nil)
            #expect(body.text().contains("invalid_json"))
        }
        #expect(ToolCall.arguments(from: " \n") == [:] && ToolCall.arguments(from: #""{\"a\":1}""#) == ["a": 1])
    }

    @Test func chatToleratesServersThatNumberCallsBadly() throws {
        // Two whole calls in one chunk without index; a second call that repeats index 0; one without id.
        let together = #"data: {"choices":[{"delta":{"tool_calls":[{"id":"a","function":{"name":"f","arguments":"{}"}},{"id":"b","function":{"name":"g","arguments":{"x":1}}}]},"finish_reason":"stop"}]}"# + "\n\n"
        #expect(try ChatCodec(provider: "c").decode(together).calls.map(\.name) == ["f", "g"])
        #expect(try ChatCodec(provider: "c").decode(together).last == .finished(.toolCalls))
        let repeated = ["a", "b"].map { #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"\#($0)","function":{"name":"f","arguments":"{}"}}]}}]}"# + "\n\n" }.joined() + "data: [DONE]\n\n"
        #expect(try ChatCodec(provider: "c").decode(repeated).calls.map(\.id) == ["a", "b"])
        let unnamed = #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"name":"f","arguments":"{}"}}]},"finish_reason":"tool_calls"}]}"# + "\n\n"
        #expect(try ChatCodec(provider: "c").decode(unnamed).calls.first?.id.hasPrefix("call_") == true)
    }

    @Test func thinkTagsAreReasoningWhereverTheyAreCut() throws {
        let text = "\n<think>Pienso < esto</think>\n\nHola <think>literal</think>"
        for cut in 0...text.count {
            var tags = ThinkTags(), pieces = tags.read(String(text.prefix(cut))) + tags.read(String(text.dropFirst(cut)))
            pieces += tags.finish()
            #expect(pieces.compactMap { if case .reasoning(let t) = $0 { return t }; return nil }.joined() == "Pienso < esto")
            #expect(pieces.compactMap { if case .answer(let t) = $0 { return t }; return nil }.joined().hasSuffix("Hola <think>literal</think>"))
        }
    }

    @Test func mistralAndGeminiSpeakTheirOwnShapes() throws {
        let chunk = #"data: {"choices":[{"delta":{"content":[{"type":"thinking","thinking":[{"type":"text","text":"mmm"}]},{"type":"text","text":"Hola"}]},"finish_reason":"stop"}]}"# + "\n\n"
        let events = try ChatCodec(provider: "c").decode(chunk)
        #expect(events.reasoning == "mmm" && events.text == "Hola")
        let codec = ChatCodec(quirks: .init { $0.callIDs = .nineAlphanumerics; $0.imageURLIsString = true }, provider: "c")
        let image = Blob(name: "a.png", mimeType: "image/png", data: Data([1, 2, 3]))
        let body = try codec.encode(ModelRequest(model: "m", messages: [
            ChatMessage(role: .assistant, parts: [.toolCall(ToolCall(id: "toolu_long_identifier", name: "shot", arguments: [:]))]),
            ChatMessage(role: .tool, parts: [.toolResult(ToolResult(callID: "toolu_long_identifier", name: "shot", output: "ok", images: [image]))]),
        ]), record: nil)
        let messages = body["messages"]?.array ?? []
        let id = messages.lazy.compactMap { $0.dig("tool_calls", 0, "id")?.string }.first
        #expect(id?.count == 9 && messages.contains { $0["tool_call_id"]?.string == id })
        // A result cannot carry an image here, so it follows in a user message.
        #expect(messages.map { $0["role"]?.string } == ["user", "assistant", "tool", "assistant", "user"])
        #expect(messages.last?.dig("content", 1, "image_url")?.string?.hasPrefix("data:image/png;base64,") == true)
    }

    @Test func finishReasonsAndErrorsInsideTheStream() throws {
        func chat(_ reason: String) throws -> ModelEvent? { try ChatCodec(provider: "c").decode("data: {\"choices\":[{\"delta\":{\"content\":\"x\"},\"finish_reason\":\"\(reason)\"}]}\n\n").last }
        #expect(try chat("length") == .finished(.length) && chat("content_filter") == .finished(.refusal) && chat("stop") == .finished(.stop))
        func thrown(_ codec: any WireCodec, _ text: String) -> AsterError.Code? {
            do { _ = try codec.decode(text); return nil } catch let failure as ProviderFailure { return failure.error(provider: "P", model: "m").code } catch { return nil }
        }
        #expect(thrown(AnthropicCodec(provider: "c"), "event: error\ndata: {\"type\":\"error\",\"error\":{\"type\":\"overloaded_error\",\"message\":\"Overloaded\"}}\n\n") == .server)
        #expect(thrown(ResponsesCodec(provider: "c"), "data: {\"type\":\"response.failed\",\"response\":{\"error\":{\"code\":\"rate_limit_exceeded\",\"message\":\"slow\"}}}\n\n") == .rateLimited)
        #expect(thrown(ResponsesCodec(provider: "c"), "data: {\"type\":\"error\",\"code\":\"insufficient_quota\",\"message\":\"no\"}\n\n") == .quotaExceeded)
        #expect(thrown(ChatCodec(provider: "c"), "data: {\"error\":{\"code\":502,\"message\":\"Provider returned error\"}}\n\n") == .server)
        #expect(thrown(GeminiCodec(provider: "c"), "event: error\ndata: {\"error\":{\"code\":\"deadline_exceeded\",\"message\":\"slow\"}}\n\n") == .timeout)
    }
}
