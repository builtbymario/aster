import AsterKit
import Foundation

/// Gemini Interactions, stateless (`store: false`): Google keeps nothing and the history goes as steps.
struct GeminiCodec: WireCodec {
    var provider: String
    let path = "/v1beta/interactions"

    func headers(for request: ModelRequest) -> [String: String] { ["Api-Revision": "2026-05-20"] }

    func encode(_ request: ModelRequest, record: ModelRecord?, continues: Bool) throws -> JSONValue {
        let turns = try History.prepare(request.messages, .init(provider: provider, model: request.model, record: record))
        var body: [String: JSONValue] = ["model": .string(request.model), "stream": true, "store": false, "input": .array(turns.flatMap(steps))]
        if !request.instructions.isEmpty { body["system_instruction"] = .string(request.instructions) }
        if let schema = request.responseSchema { body["response_format"] = ["type": "text", "mime_type": "application/json", "schema": schema] }
        var generation: [String: JSONValue] = [:]
        if let limit = OutputLimit.tokens(request.maxOutputTokens, effort: request.effort, record: record) { generation["max_output_tokens"] = .int(limit) }
        if let record, record.info.capabilities.contains(.reasoning) {
            generation["thinking_summaries"] = "auto"
            if let effort = request.effort { generation["thinking_level"] = .string(EffortScale.wire(effort, supported: record.wireEfforts)) }
        }
        if !generation.isEmpty { body["generation_config"] = .object(generation) }
        var tools: [JSONValue] = []
        if record?.acceptsTools ?? true {
            tools = request.tools.map { ["type": "function", "name": .string($0.name), "description": .string($0.description), "parameters": WireSchema.parameters($0.parameters)] }
        }
        if request.webSearch { tools.append(["type": "google_search"]) }
        if !tools.isEmpty { body["tools"] = .array(tools) }
        return .object(body)
    }

    private func steps(_ turn: History.Turn) -> [JSONValue] {
        switch turn {
        case .user(let parts): return [["type": "user_input", "content": .array(parts.compactMap(content))]]
        case .assistant(let parts): return parts.compactMap { part in
            switch part {
            case .text: return content(part).map { ["type": "model_output", "content": [$0]] }
            case .toolCall(let call): return ["type": "function_call", "id": .string(call.id), "name": .string(call.name), "arguments": call.sentArguments]
            case .opaque(_, let step): return step
            default: return nil
            }
        }
        case .results(let results): return results.map { result in
            var step: [String: JSONValue] = ["type": "function_result", "call_id": .string(result.callID), "name": .string(result.name)]
            step["result"] = .array([["type": "text", "text": .string((result.isError ? "Error: " : "") + result.sentText)]] + result.images.compactMap { content(.image($0)) })
            return .object(step)
        }
        }
    }
    private func content(_ part: ContentPart) -> JSONValue? {
        switch part {
        case .text(let text): ["type": "text", "text": .string(text)]
        case .image(let blob): ["type": "image", "mime_type": .string(blob.mimeType.lowercased()), "data": .string(blob.base64)]
        case .file(let blob): ["type": "document", "mime_type": .string(blob.mimeType), "data": .string(blob.base64)]
        default: nil
        }
    }
    func decoder() -> any WireDecoder { GeminiDecoder(provider: provider) }
}

struct GeminiDecoder: WireDecoder {
    private enum Step: Sendable {
        case output
        case thought(summary: String, signature: String)
        case call(PendingCall)
        case server(JSONValue)
    }
    let provider: String
    private var steps: [Int: Step] = [:]
    private var citations = CitationFilter()
    private var status: String?
    private var madeCalls = false
    init(provider: String) { self.provider = provider }

    mutating func read(_ event: ServerSentEvent, _ emit: (ModelEvent) -> Void) throws {
        guard let value = try? JSONValue(parsing: event.data) else { return }
        let index = value["index"]?.int ?? 0
        switch value["event_type"]?.string ?? event.name {
        case "step.start": if let step = value["step"] { start(step, at: index, emit) }
        case "step.delta": if let delta = value["delta"] { extend(delta, at: index, emit) }
        case "step.stop": stop(at: index, emit)
        case "interaction.completed": try complete(value["interaction"], emit)
        case "error": throw ProviderFailure.inStream(value)
        default: break
        }
    }

    private mutating func start(_ step: JSONValue, at index: Int, _ emit: (ModelEvent) -> Void) {
        switch step["type"]?.string {
        case "model_output":
            steps[index] = .output
            for part in step["content"]?.array ?? [] { write(part, emit) }
        case "thought":
            let summary = (step["summary"]?.array ?? []).compactMap { $0["text"]?.string }.joined()
            steps[index] = .thought(summary: summary, signature: step["signature"]?.string ?? "")
            if !summary.isEmpty { emit(.reasoning(summary)) }
        case "function_call":
            var call = PendingCall(id: step["id"]?.string ?? "call_\(index)", name: step["name"]?.string ?? "")
            if case .object(let input)? = step["arguments"], !input.isEmpty { call.json = JSONValue.object(input).text() }
            steps[index] = .call(call)
            emit(.toolCallStarted(id: call.id, name: call.name))
        case let type?:
            steps[index] = .server(step)
            if type == "google_search_call" { emit(.activity(L(WireText.searching))) }
            if type.hasSuffix("_result") { emit(.external) }
        case nil: break
        }
    }
    private mutating func write(_ part: JSONValue, _ emit: (ModelEvent) -> Void) {
        if let text = part["text"]?.string, !text.isEmpty { emit(.text(text)) }
        for note in part["annotations"]?.array ?? [] {
            if let citation = citations.accept(url: note["url"]?.string ?? note["uri"]?.string, title: note["title"]?.string) { emit(.citation(citation)) }
        }
    }
    private mutating func extend(_ delta: JSONValue, at index: Int, _ emit: (ModelEvent) -> Void) {
        switch steps[index] {
        case .thought(let summary, let signature)?:
            let more = delta.at("content", "text")?.string ?? ""
            steps[index] = .thought(summary: summary + more, signature: signature + (delta["signature"]?.string ?? ""))
            if !more.isEmpty { emit(.reasoning(more)) }
        case .call(var call)?:
            guard let more = delta["arguments"]?.string, !more.isEmpty else { return }
            steps[index] = nil
            call.json += more
            steps[index] = .call(call)
            emit(.toolCallDelta(id: call.id, json: more))
        case .server(.object(let step))?:
            guard case .object(var more) = delta else { return }
            more["type"] = nil
            steps[index] = .server(.object(step.merging(more) { $1 }))
        default: write(delta, emit)
        }
    }
    private mutating func stop(at index: Int, _ emit: (ModelEvent) -> Void) {
        switch steps.removeValue(forKey: index) {
        case .thought(let summary, let signature)? where !signature.isEmpty:
            let content: [JSONValue] = summary.isEmpty ? [] : [["type": "text", "text": .string(summary)]]
            emit(.opaque(provider: provider, ["type": "thought", "signature": .string(signature), "summary": .array(content)]))
        case .call(let call)?: madeCalls = true; emit(.toolCall(call.finished))
        case .server(let step)?: emit(.opaque(provider: provider, step))
        default: break
        }
    }
    private mutating func complete(_ interaction: JSONValue?, _ emit: (ModelEvent) -> Void) throws {
        if let usage = interaction?["usage"], usage.object != nil {
            func count(_ key: String) -> Int { usage[key]?.int ?? 0 }
            // Thought tokens are billed as output and are not part of `total_output_tokens`.
            emit(.usage(TokenUsage(input: count("total_input_tokens") + count("total_tool_use_tokens"), output: count("total_output_tokens") + count("total_thought_tokens"), cachedInput: count("total_cached_tokens"))))
        }
        status = interaction?["status"]?.string ?? "completed"
        if status == "failed" || status == "cancelled" { throw ProviderFailure.inStream(["error": interaction?["error"] ?? .null]) }
    }
    mutating func finish(_ emit: (ModelEvent) -> Void) throws {
        guard let status else { throw WireText.cutShort() }
        emit(.finished(status == "incomplete" ? .length : madeCalls || status == "requires_action" ? .toolCalls : .stop))
    }
}
