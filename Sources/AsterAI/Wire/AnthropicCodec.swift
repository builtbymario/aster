import AsterKit
import Foundation

/// Anthropic Messages, version 2026-10-21, and the servers that copy it.
struct AnthropicCodec: WireCodec {
    var quirks = AnthropicQuirks()
    /// The connection's id, which marks the blocks that may go back.
    var provider: String
    let path = "/v1/messages"
    static let version = "2026-10-21"
    /// Lets the API drop thinking whose conversation changed (an edited message, another tool list) instead of failing.
    private static let bindingBeta = "thinking-binding-controls-2026-08-01"

    func headers(for request: ModelRequest) -> [String: String] {
        quirks.native ? ["anthropic-version": Self.version, "anthropic-beta": Self.bindingBeta] : ["anthropic-version": "2023-06-01"]
    }

    func encode(_ request: ModelRequest, record: ModelRecord?, continues: Bool) throws -> JSONValue {
        let turns = try History.prepare(request.messages, .init(provider: provider, model: request.model, record: record, readsPDF: quirks.files, continues: continues))
        let limit = OutputLimit.tokens(request.maxOutputTokens, effort: request.effort, record: record) ?? min(record?.info.maxOutput ?? 32_000, 64_000)
        var body: [String: JSONValue] = ["model": .string(request.model), "stream": true]
        var instructions = request.instructions
        var output: [String: JSONValue] = [:]
        if let schema = request.responseSchema {
            if quirks.native { output["format"] = ["type": "json_schema", "schema": WireSchema.closed(schema)] } else { instructions += "\n\n" + WireSchema.instruction(schema) }
        }
        let efforts = record?.wireEfforts ?? []
        if quirks.native, let effort = request.effort, !efforts.isEmpty { output["effort"] = .string(EffortScale.wire(effort, supported: efforts)) }
        if !output.isEmpty { body["output_config"] = .object(output) }
        let thinking = quirks.native ? Self.thinking(request, turns: turns, record: record, limit: limit) : nil
        body["thinking"] = thinking?.value
        body["max_tokens"] = .int(max(limit, thinking?.minimumTokens ?? 1))

        let isReused = request.cacheKey != nil || request.messages.count > 1 || !request.tools.isEmpty
        var tools = encode(tools: request, record: record)
        if !instructions.isEmpty {
            var block: [String: JSONValue] = ["type": "text", "text": .string(instructions)]
            if isReused { block["cache_control"] = Self.cacheMark }
            body["system"] = [.object(block)]
        } else if isReused, let last = tools.popLast() { tools.append(last.setting("cache_control", Self.cacheMark)) }
        if !tools.isEmpty { body["tools"] = .array(tools) }
        var messages = turns.reduce(into: [JSONValue]()) { append($1, to: &$0) }
        if isReused { Self.markCache(&messages) }
        body["messages"] = .array(messages)
        return .object(body)
    }

    // MARK: Thinking

    private static func thinking(_ request: ModelRequest, turns: [History.Turn], record: ModelRecord?, limit: Int) -> (value: JSONValue, minimumTokens: Int)? {
        let traits = record?.traits ?? []
        if traits.contains("adaptive") {
            if request.effort == .minimal, traits.contains("thinking-off") { return (["type": "disabled"], 1) }
            return (["type": "adaptive", "display": "summarized", "block_binding": ["prefix_mismatch_behavior": "drop_block"]], 1)
        }
        guard traits.contains("budget"), let effort = request.effort, effort != .minimal, effort != .low, !lacksThinking(turns) else { return nil }
        let budget = effort == .medium ? 4096 : 16_384
        return (["type": "enabled", "budget_tokens": .int(budget)], budget + min(limit, 8192))
    }
    /// Older models require the thinking of a turn that is still waiting for its tool results.
    private static func lacksThinking(_ turns: [History.Turn]) -> Bool {
        guard case .results? = turns.last, turns.count > 1, case .assistant(let parts) = turns[turns.count - 2] else { return false }
        return !parts.contains { if case .opaque(_, let block) = $0 { return block["type"]?.string?.hasSuffix("thinking") == true }; return false }
    }

    // MARK: Cache

    private static let cacheMark: JSONValue = ["type": "ephemeral"]
    /// Marks the end of the last two user turns: one is written now, the other is what the previous
    /// request wrote and this one reads, however many blocks a tool loop has added in between.
    private static func markCache(_ messages: inout [JSONValue]) {
        for index in messages.indices.filter({ messages[$0]["role"] == "user" }).suffix(2) {
            guard var content = messages[index]["content"]?.array, let last = content.popLast() else { continue }
            content.append(last.setting("cache_control", cacheMark))
            messages[index] = messages[index].setting("content", .array(content))
        }
    }

    // MARK: Tools and messages

    private func encode(tools request: ModelRequest, record: ModelRecord?) -> [JSONValue] {
        let searches = quirks.native && request.webSearch
        var tools: [JSONValue] = []
        if record?.acceptsTools ?? true {
            tools = request.tools.filter { !searches || $0.name != "web_search" }.map { tool in
                var value: [String: JSONValue] = ["name": .string(tool.name), "description": .string(tool.description), "input_schema": WireSchema.parameters(tool.parameters)]
                if quirks.native { value["eager_input_streaming"] = true }
                return .object(value)
            }
        }
        if searches {
            let version = record?.traits.contains("budget") == true ? "web_search_20250305" : "web_search_20260318"
            tools.append(["type": .string(version), "name": "web_search", "max_uses": 8])
        }
        return tools
    }

    /// Results and what the person says next travel in the same user message.
    private func append(_ turn: History.Turn, to messages: inout [JSONValue]) {
        let role: JSONValue, blocks: [JSONValue]
        switch turn {
        case .user(let parts): role = "user"; blocks = parts.compactMap(block)
        case .assistant(let parts): role = "assistant"; blocks = parts.compactMap(block)
        case .results(let results): role = "user"; blocks = results.map(block)
        }
        if let last = messages.last, last["role"] == role, let earlier = last["content"]?.array {
            messages[messages.count - 1] = ["role": role, "content": .array(earlier + blocks)]
        } else { messages.append(["role": role, "content": .array(blocks)]) }
    }
    private func block(_ part: ContentPart) -> JSONValue? {
        switch part {
        case .text(let text): return ["type": "text", "text": .string(text)]
        case .image(let blob): return Self.image(blob)
        case .file(let blob): return ["type": "document", "title": .string(blob.name), "source": ["type": "base64", "media_type": .string(blob.mimeType), "data": .string(blob.base64)]]
        case .toolCall(let call): return ["type": "tool_use", "id": .string(call.id), "name": .string(call.name), "input": call.sentArguments]
        case .opaque(_, let value): return value
        case .reasoning, .toolResult, .citation: return nil
        }
    }
    private static func image(_ blob: Blob) -> JSONValue {
        ["type": "image", "source": ["type": "base64", "media_type": .string(blob.mimeType.lowercased()), "data": .string(blob.base64)]]
    }
    private func block(_ result: ToolResult) -> JSONValue {
        var value: [String: JSONValue] = ["type": "tool_result", "tool_use_id": .string(result.callID)]
        value["content"] = .array([["type": "text", "text": .string(result.sentText)]] + result.images.map(Self.image))
        if result.isError { value["is_error"] = true }
        return .object(value)
    }

    func decoder() -> any WireDecoder { AnthropicDecoder(provider: provider) }
}

extension ModelRecord {
    var acceptsTools: Bool { !isDescribed || info.capabilities.contains(.tools) }
}

struct AnthropicDecoder: WireDecoder {
    private enum Block: Sendable {
        case text
        case thinking(text: String, signature: String)
        case call(PendingCall)
        /// Any block of the server's own tools: kept whole, with its input if it streams.
        case server(JSONValue, json: String)
    }
    let provider: String
    private var blocks: [Int: Block] = [:]
    private var usage = TokenUsage()
    private var stopReason: String?
    private var isComplete = false
    private var citations = CitationFilter()
    init(provider: String) { self.provider = provider }
    var wantsContinuation: Bool { isComplete && stopReason == "pause_turn" }

    mutating func read(_ event: ServerSentEvent, _ emit: (ModelEvent) -> Void) throws {
        guard let value = try? JSONValue(parsing: event.data), let type = value["type"]?.string else { return }
        let index = value["index"]?.int ?? 0
        switch type {
        case "message_start": update(value.at("message", "usage"), emit)
        case "content_block_start": if let block = value["content_block"] { start(block, at: index, emit) }
        case "content_block_delta": if let delta = value["delta"] { extend(delta, at: index, emit) }
        case "content_block_stop": stop(at: index, emit)
        case "message_delta":
            stopReason = value.at("delta", "stop_reason")?.string ?? stopReason
            update(value["usage"], emit)
        case "message_stop": isComplete = true
        case "error": throw ProviderFailure.inStream(value)
        default: break
        }
    }

    private mutating func update(_ value: JSONValue?, _ emit: (ModelEvent) -> Void) {
        guard let value else { return }
        let cached = value["cache_read_input_tokens"]?.int ?? usage.cachedInput, written = value["cache_creation_input_tokens"]?.int ?? usage.cacheWrite
        let fresh = value["input_tokens"]?.int ?? usage.input - usage.cachedInput - usage.cacheWrite
        usage = TokenUsage(input: fresh + cached + written, output: value["output_tokens"]?.int ?? usage.output, cachedInput: cached, cacheWrite: written)
        emit(.usage(usage))
    }

    private mutating func start(_ block: JSONValue, at index: Int, _ emit: (ModelEvent) -> Void) {
        switch block["type"]?.string {
        case "text":
            blocks[index] = .text
            if let text = block["text"]?.string, !text.isEmpty { emit(.text(text)) }
        case "thinking": blocks[index] = .thinking(text: block["thinking"]?.string ?? "", signature: block["signature"]?.string ?? "")
        case "tool_use":
            var call = PendingCall(id: block["id"]?.string ?? "call_\(index)", name: block["name"]?.string ?? "")
            if case .object(let input)? = block["input"], !input.isEmpty { call.json = JSONValue.object(input).text() }
            blocks[index] = .call(call)
            emit(.toolCallStarted(id: call.id, name: call.name))
        case let type?:
            blocks[index] = .server(block, json: "")
            if type == "server_tool_use" { emit(.activity(L(WireText.searching))) }
            if type.hasSuffix("_tool_result") { emit(.external) }
        case nil: break
        }
    }

    private mutating func extend(_ delta: JSONValue, at index: Int, _ emit: (ModelEvent) -> Void) {
        switch (delta["type"]?.string, blocks[index]) {
        case ("text_delta", _): if let text = delta["text"]?.string, !text.isEmpty { emit(.text(text)) }
        case ("thinking_delta", .thinking(let text, let signature)?):
            let more = delta["thinking"]?.string ?? ""
            blocks[index] = .thinking(text: text + more, signature: signature)
            if !more.isEmpty { emit(.reasoning(more)) }
        case ("signature_delta", .thinking(let text, let signature)?): blocks[index] = .thinking(text: text, signature: signature + (delta["signature"]?.string ?? ""))
        case ("input_json_delta", .call(var call)?):
            let more = delta["partial_json"]?.string ?? ""
            blocks[index] = nil
            call.json += more
            blocks[index] = .call(call)
            if !more.isEmpty { emit(.toolCallDelta(id: call.id, json: more)) }
        case ("input_json_delta", .server(let block, let json)?): blocks[index] = .server(block, json: json + (delta["partial_json"]?.string ?? ""))
        case ("citations_delta", _):
            if let citation = citations.accept(url: delta.at("citation", "url")?.string, title: delta.at("citation", "title")?.string) { emit(.citation(citation)) }
        default: break
        }
    }

    private mutating func stop(at index: Int, _ emit: (ModelEvent) -> Void) {
        switch blocks.removeValue(forKey: index) {
        case .thinking(let text, let signature)?: emit(.opaque(provider: provider, ["type": "thinking", "thinking": .string(text), "signature": .string(signature)]))
        case .call(let call)?: emit(.toolCall(call.finished))
        case .server(let block, let json)?: emit(.opaque(provider: provider, json.isEmpty ? block : block.setting("input", ToolCall.arguments(from: json))))
        case .text?, nil: break
        }
    }

    mutating func finish(_ emit: (ModelEvent) -> Void) throws {
        guard isComplete else { throw WireText.cutShort() }
        let reason: FinishReason = switch stopReason {
        case "tool_use": .toolCalls
        case "max_tokens", "model_context_window_exceeded": .length
        case "refusal": .refusal
        case "end_turn", "stop_sequence", nil: .stop
        default: .other
        }
        emit(.finished(reason))
    }
}
