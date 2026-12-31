import AsterKit
import Foundation

/// OpenAI Chat Completions, the protocol most vendors and local servers copy, each in its own way.
struct ChatCodec: WireCodec {
    var quirks = ChatQuirks()
    var provider: String
    let path = "/chat/completions"

    func headers(for request: ModelRequest) -> [String: String] { sessionHeader(quirks.sessionHeader, request) }

    func encode(_ request: ModelRequest, record: ModelRecord?, continues: Bool) throws -> JSONValue {
        let turns = try History.prepare(request.messages, .init(provider: provider, model: request.model, record: record, callIDs: quirks.callIDs, readsPDF: quirks.files))
        var body: [String: JSONValue] = ["model": .string(request.model), "stream": true]
        var instructions = request.instructions
        if let schema = request.responseSchema {
            switch quirks.schema {
            case .jsonSchema: body["response_format"] = ["type": "json_schema", "json_schema": ["name": "answer", "schema": schema, "strict": .bool(WireSchema.isStrict(schema))]]
            case .jsonObject: body["response_format"] = ["type": "json_object"]; instructions += "\n\n" + WireSchema.instruction(schema)
            case .unsupported: instructions += "\n\n" + WireSchema.instruction(schema)
            }
        }
        if quirks.streamUsage { body["stream_options"] = ["include_usage": true] }
        if let limit = OutputLimit.tokens(request.maxOutputTokens, effort: request.effort, record: record) ?? quirks.defaultMaxTokens { body[quirks.maxTokensField] = .int(limit) }
        if quirks.cacheKey, let key = request.cacheKey { body["prompt_cache_key"] = .string(key) }
        if let effort = request.effort, let record, !record.wireEfforts.isEmpty || record.info.capabilities.contains(.reasoning) {
            let level = JSONValue.string(EffortScale.wire(effort, supported: record.wireEfforts))
            switch quirks.effort {
            case .unsupported: break
            case .field: body["reasoning_effort"] = level
            case .object: body["reasoning"] = ["effort": level]
            case .thinkingAndField: body["thinking"] = ["type": "enabled"]; body["reasoning_effort"] = level
            }
        }
        var tools: [JSONValue] = []
        if record?.acceptsTools ?? true {
            tools = request.tools.map { ["type": "function", "function": ["name": .string($0.name), "description": .string($0.description), "parameters": WireSchema.parameters($0.parameters)]] }
        }
        if quirks.search == .openRouter, request.webSearch { tools.append(["type": "openrouter:web_search"]) }
        if !tools.isEmpty { body["tools"] = .array(tools) }

        var messages: [JSONValue] = []
        if !instructions.isEmpty { messages.append(["role": "system", "content": .string(instructions)]) }
        for turn in turns { append(turn, to: &messages) }
        if quirks.cacheMarks, request.model.hasPrefix("anthropic/") { Self.markCache(&messages) }
        body["messages"] = .array(messages)
        return .object(body)
    }

    private func append(_ turn: History.Turn, to messages: inout [JSONValue]) {
        switch turn {
        case .user(let parts): appendUser(content(parts), to: &messages)
        case .assistant(let parts): messages.append(assistant(parts))
        case .results(let results):
            for result in results {
                messages.append(["role": "tool", "tool_call_id": .string(result.callID), "content": .string((result.isError ? "Error: " : "") + result.sentText)])
            }
            // Tool messages carry only text here: the images follow in a user message.
            let images = results.flatMap { result in result.images.isEmpty ? [] : [ContentPart.text("Images returned by \(result.name):")] + result.images.map(ContentPart.image) }
            if !images.isEmpty { appendUser(content(images), to: &messages) }
        }
    }
    private func appendUser(_ content: JSONValue, to messages: inout [JSONValue]) {
        // Mistral refuses a user message right after a tool result.
        if quirks.callIDs == .nineAlphanumerics, messages.last?["role"] == "tool" { messages.append(["role": "assistant", "content": "OK."]) }
        messages.append(["role": "user", "content": content])
    }
    /// Plain text stays a string: several small servers read nothing else.
    private func content(_ parts: [ContentPart]) -> JSONValue {
        let texts = parts.compactMap { if case .text(let text) = $0 { return text }; return nil }
        if texts.count == parts.count { return .string(texts.joined(separator: "\n\n")) }
        return .array(parts.compactMap { part in
            switch part {
            case .text(let text): return ["type": "text", "text": .string(text)]
            case .image(let blob): return ["type": "image_url", "image_url": quirks.imageURLIsString ? .string(blob.dataURL) : ["url": .string(blob.dataURL)]]
            case .file(let blob): return ["type": "file", "file": ["filename": .string(blob.name), "file_data": .string(blob.dataURL)]]
            default: return nil
            }
        })
    }
    private func assistant(_ parts: [ContentPart]) -> JSONValue {
        var text = "", calls: [JSONValue] = [], message: [String: JSONValue] = ["role": "assistant"]
        for part in parts {
            switch part {
            case .text(let more): text += more
            case .toolCall(let call): calls.append(["id": .string(call.id), "type": "function", "function": ["name": .string(call.name), "arguments": .string(call.sentArguments.text())]])
            case .opaque(_, .object(let block)) where quirks.reasoning != .none: message.merge(block) { $1 }
            default: break
            }
        }
        message["content"] = text.isEmpty && !calls.isEmpty ? .null : .string(text)
        if !calls.isEmpty { message["tool_calls"] = .array(calls) }
        return .object(message)
    }

    /// OpenRouter passes Anthropic's marks through: the instructions and the last user message.
    private static func markCache(_ messages: inout [JSONValue]) {
        let places = [messages.firstIndex { $0["role"] == "system" }, messages.lastIndex { $0["role"] == "user" }]
        for index in places.compactMap({ $0 }) {
            var blocks = messages[index]["content"]?.array ?? []
            if let text = messages[index]["content"]?.string { blocks = [["type": "text", "text": .string(text)]] }
            guard let last = blocks.popLast() else { continue }
            messages[index] = messages[index].setting("content", .array(blocks + [last.setting("cache_control", ["type": "ephemeral"])]))
        }
    }

    func decoder() -> any WireDecoder { ChatDecoder(provider: provider, replay: quirks.reasoning) }
}

struct ChatDecoder: WireDecoder {
    let provider: String
    let replay: ChatQuirks.ReasoningReplay
    private var calls: [Int: PendingCall] = [:]
    private var order: [Int] = []
    private var tags = ThinkTags()
    private var reasoning = ""
    private var details: [JSONValue] = []
    private var citations = CitationFilter()
    private var reason: String?
    private var refused = false, isDone = false
    init(provider: String, replay: ChatQuirks.ReasoningReplay) { self.provider = provider; self.replay = replay }

    mutating func read(_ event: ServerSentEvent, _ emit: (ModelEvent) -> Void) throws {
        if event.data.starts(with: "[DONE]".utf8) { isDone = true; return }
        guard let value = try? JSONValue(parsing: event.data) else { return }
        if let error = value["error"], !error.isNull { throw ProviderFailure.inStream(value) }
        if let usage = value["usage"], usage.object != nil { emit(.usage(Self.usage(usage))) }
        for url in value["citations"]?.array ?? [] { if let citation = citations.accept(url: url.string, title: nil) { emit(.external); emit(.citation(citation)) } }
        guard let choice = value["choices"]?[0] else { return }
        if let delta = choice["delta"] ?? choice["message"] { read(delta: delta, emit) }
        if let finish = choice["finish_reason"]?.string {
            if finish == "error" { throw ProviderFailure.inStream(["error": ["message": "The model stopped with an error."]]) }
            reason = finish
        }
    }

    static func usage(_ value: JSONValue) -> TokenUsage {
        let details = value["prompt_tokens_details"]
        let cached = details?["cached_tokens"]?.int ?? value["prompt_cache_hit_tokens"]?.int ?? value["cached_tokens"]?.int ?? 0
        return TokenUsage(input: value["prompt_tokens"]?.int ?? 0, output: value["completion_tokens"]?.int ?? 0, cachedInput: cached, cacheWrite: details?["cache_write_tokens"]?.int ?? 0)
    }

    private mutating func read(delta: JSONValue, _ emit: (ModelEvent) -> Void) {
        if let text = delta["reasoning_content"]?.string ?? delta["reasoning"]?.string { reason(text, emit) }
        if replay == .details { for detail in delta["reasoning_details"]?.array ?? [] { merge(detail) } }
        switch delta["content"] {
        case .string(let text)? where tags.isOver: if !text.isEmpty { emit(.text(text)) }
        case .string(let text)?: for piece in tags.read(text) { write(piece, emit) }
        case .array(let parts)?:
            for part in parts {
                if part["type"] == "thinking" { reason((part["thinking"]?.array ?? []).compactMap { $0["text"]?.string }.joined(), emit) }
                else if let text = part["text"]?.string, !text.isEmpty { emit(.text(text)) }
            }
        default: break
        }
        if let text = delta["refusal"]?.string, !text.isEmpty { refused = true; emit(.text(text)) }
        for (position, call) in (delta["tool_calls"]?.array ?? []).enumerated() { read(call: call, position: position, emit) }
        for note in delta["annotations"]?.array ?? [] {
            if let citation = citations.accept(url: note.at("url_citation", "url")?.string, title: note.at("url_citation", "title")?.string) { emit(.external); emit(.citation(citation)) }
        }
    }
    private mutating func write(_ piece: ThinkTags.Piece, _ emit: (ModelEvent) -> Void) {
        switch piece { case .answer(let text): emit(.text(text)); case .reasoning(let text): reason(text, emit) }
    }
    private mutating func reason(_ text: String, _ emit: (ModelEvent) -> Void) {
        guard !text.isEmpty else { return }
        if replay == .content { reasoning += text }
        emit(.reasoning(text))
    }

    private mutating func read(call: JSONValue, position: Int, _ emit: (ModelEvent) -> Void) {
        let id = call["id"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        var index = call["index"]?.int ?? position
        // Servers that leave the index out, or repeat 0, tell calls apart only by a new id.
        if let id, let open = calls[index], open.id != id { index = order.first { calls[$0]?.id == id } ?? (order.max() ?? -1) + 1 }
        else if id == nil, call["index"] == nil, calls[index] == nil || order.count > 1, let last = order.last { index = last }
        if calls[index] == nil {
            guard let name = call.at("function", "name")?.string, !name.isEmpty else { return }
            let new = PendingCall(id: id ?? "call_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(20), name: name)
            calls[index] = new
            order.append(index)
            emit(.toolCallStarted(id: new.id, name: new.name))
        }
        let more: String = switch call.at("function", "arguments") {
        case .string(let text)?: text
        case .object(let object)?: JSONValue.object(object).text()
        default: ""
        }
        guard !more.isEmpty, let callID = calls[index]?.id else { return }
        calls[index]?.json += more
        emit(.toolCallDelta(id: callID, json: more))
    }

    /// Reasoning blocks arrive in pieces that share an index; the whole must go back as it was.
    private mutating func merge(_ piece: JSONValue) {
        guard let last = details.last, last["type"] == piece["type"], last["index"] == piece["index"], case .object(var whole) = last, case .object(let more) = piece else { return details.append(piece) }
        for (key, value) in more {
            if ["text", "summary", "data"].contains(key), let old = whole[key]?.string, let new = value.string { whole[key] = .string(old + new) }
            else if !value.isNull { whole[key] = value }
        }
        details[details.count - 1] = .object(whole)
    }

    mutating func finish(_ emit: (ModelEvent) -> Void) throws {
        guard reason != nil || isDone else { throw WireText.cutShort() }
        for piece in tags.finish() { write(piece, emit) }
        if !reasoning.isEmpty { emit(.opaque(provider: provider, ["reasoning_content": .string(reasoning)])) }
        if !details.isEmpty { emit(.opaque(provider: provider, ["reasoning_details": .array(details)])) }
        for index in order { if let call = calls[index] { emit(.toolCall(call.finished)) } }
        let outcome: FinishReason = switch reason {
        case "length", "max_tokens", "model_length": .length
        case "content_filter": .refusal
        case "stop", "tool_calls", "function_call", "eos", nil: refused ? .refusal : order.isEmpty ? .stop : .toolCalls
        default: order.isEmpty ? .other : .toolCalls
        }
        emit(.finished(outcome))
    }
}

/// Some open models write their reasoning inside `<think>…</think>` at the start of the answer.
struct ThinkTags: Sendable {
    enum Piece: Sendable, Hashable { case answer(String), reasoning(String) }
    private enum State { case start, inside, outside }
    private var state = State.start
    private var held = ""
    private static let open = "<think>", close = "</think>"
    /// Nothing left to look for: the rest is the answer.
    var isOver: Bool { state == .outside }

    mutating func read(_ text: String) -> [Piece] {
        if isOver { return text.isEmpty ? [] : [.answer(text)] }
        held += text
        if state == .start {
            let trimmed = held.drop(while: \.isWhitespace)
            if trimmed.count < Self.open.count, Self.open.hasPrefix(trimmed) { return [] }
            guard trimmed.hasPrefix(Self.open) else { state = .outside; return finish() }
            state = .inside
            held = String(trimmed.dropFirst(Self.open.count).drop(while: \.isWhitespace))
        }
        if let end = held.range(of: Self.close) {
            let thought = String(held[..<end.lowerBound]), rest = String(held[end.upperBound...].drop(while: \.isWhitespace))
            state = .outside; held = ""
            return (thought.isEmpty ? [] : [.reasoning(thought)]) + (rest.isEmpty ? [] : [.answer(rest)])
        }
        // Keep back what could be the beginning of the closing mark.
        let kept = (1..<Self.close.count).reversed().first { held.hasSuffix(Self.close.prefix($0)) } ?? 0
        let ready = String(held.dropLast(kept))
        held = String(held.suffix(kept))
        return ready.isEmpty ? [] : [.reasoning(ready)]
    }
    mutating func finish() -> [Piece] {
        defer { held = "" }
        return held.isEmpty ? [] : [state == .inside ? .reasoning(held) : .answer(held)]
    }
}
