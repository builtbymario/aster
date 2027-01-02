import AsterKit
import Foundation

/// OpenAI Responses, without anything stored on the server: the whole conversation goes every time.
struct ResponsesCodec: WireCodec {
    var quirks = ResponsesQuirks()
    var provider: String
    let path = "/responses"

    func headers(for request: ModelRequest) -> [String: String] { sessionHeader(quirks.sessionHeader, request) }

    func encode(_ request: ModelRequest, record: ModelRecord?, continues: Bool) throws -> JSONValue {
        let turns = try History.prepare(request.messages, .init(provider: provider, model: request.model, record: record, readsPDF: quirks.files))
        var body: [String: JSONValue] = ["model": .string(request.model), "stream": true, "store": false, "input": .array(turns.flatMap(items))]
        if !request.instructions.isEmpty { body["instructions"] = .string(request.instructions) }
        if quirks.maxOutputTokens, let limit = OutputLimit.tokens(request.maxOutputTokens, effort: request.effort, record: record) { body["max_output_tokens"] = .int(limit) }
        if quirks.cacheKey, let key = request.cacheKey { body["prompt_cache_key"] = .string(key.utf8.count <= 64 ? key : String(SHA256.hex(key.utf8).prefix(64))) }
        if let schema = request.responseSchema {
            body["text"] = ["format": ["type": "json_schema", "name": "answer", "schema": schema, "strict": .bool(WireSchema.isStrict(schema))]]
        }
        let reasons = record.map { !$0.isDescribed || $0.info.capabilities.contains(.reasoning) } ?? true
        if reasons {
            var reasoning: [String: JSONValue] = [:]
            if let effort = request.effort { reasoning["effort"] = .string(EffortScale.wire(effort, supported: record?.wireEfforts ?? [])) }
            if quirks.reasoningSummary { reasoning["summary"] = "auto" }
            if !reasoning.isEmpty { body["reasoning"] = .object(reasoning) }
            if quirks.encryptedReasoning { body["include"] = ["reasoning.encrypted_content"] }
        }
        let searches = quirks.search && request.webSearch
        var tools: [JSONValue] = []
        if record?.acceptsTools ?? true {
            tools = request.tools.filter { !searches || $0.name != "web_search" }.map {
                ["type": "function", "name": .string($0.name), "description": .string($0.description), "parameters": WireSchema.parameters($0.parameters), "strict": false]
            }
        }
        if searches { tools.append(["type": "web_search"]) }
        if !tools.isEmpty { body["tools"] = .array(tools) }
        return .object(body)
    }

    private func items(_ turn: History.Turn) -> [JSONValue] {
        switch turn {
        case .user(let parts): return [["role": "user", "content": .array(parts.compactMap(input))]]
        case .results(let results): return results.map(item)
        case .assistant(let parts): return parts.compactMap { part in
            switch part {
            case .text(let text): return ["role": "assistant", "content": [["type": "output_text", "text": .string(text)]]]
            case .toolCall(let call): return ["type": "function_call", "call_id": .string(call.id), "name": .string(call.name), "arguments": .string(call.sentArguments.text())]
            // With nothing stored, an item's id refers to nothing: the encrypted content is what counts.
            case .opaque(_, let item): return item.setting("id", nil)
            default: return nil
            }
        }
        }
    }
    private func input(_ part: ContentPart) -> JSONValue? {
        switch part {
        case .text(let text): ["type": "input_text", "text": .string(text)]
        case .image(let blob): Self.image(blob)
        case .file(let blob): ["type": "input_file", "filename": .string(blob.name), "file_data": .string(blob.dataURL)]
        default: nil
        }
    }
    private static func image(_ blob: Blob) -> JSONValue { ["type": "input_image", "image_url": .string(blob.dataURL)] }
    private func item(_ result: ToolResult) -> JSONValue {
        let text = (result.isError ? "Error: " : "") + result.sentText
        let output: JSONValue = result.images.isEmpty ? .string(text) : .array([["type": "input_text", "text": .string(text)]] + result.images.map(Self.image))
        return ["type": "function_call_output", "call_id": .string(result.callID), "output": output]
    }

    func decoder() -> any WireDecoder { ResponsesDecoder(provider: provider) }
}

func sessionHeader(_ name: String?, _ request: ModelRequest) -> [String: String] {
    guard let name, let session = RequestScope.context?.conversation?.uuidString.lowercased() ?? request.cacheKey else { return [:] }
    return [name: session]
}

/// What the request is for, set by the router while a provider builds it. Some vendors ask for a
/// stable id per conversation, and the Hub accounts by feature.
enum RequestScope {
    @TaskLocal static var context: UsageContext?
}

struct ResponsesDecoder: WireDecoder {
    let provider: String
    /// Keyed by the item's id, or by its position when a server leaves ids out.
    private var calls: [String: PendingCall] = [:]
    private var citations = CitationFilter()
    private var madeCalls = false, refused = false, wroteReasoning = false
    private var finished: FinishReason?
    init(provider: String) { self.provider = provider }

    private static func key(_ value: JSONValue, item: JSONValue? = nil) -> String {
        value["item_id"]?.string ?? item?["id"]?.string ?? "#\(value["output_index"]?.int ?? 0)"
    }

    mutating func read(_ event: ServerSentEvent, _ emit: (ModelEvent) -> Void) throws {
        guard let value = try? JSONValue(parsing: event.data) else { return }
        switch value["type"]?.string ?? event.name {
        case "response.output_text.delta": if let text = value["delta"]?.string, !text.isEmpty { emit(.text(text)) }
        case "response.refusal.delta": refused = true; if let text = value["delta"]?.string { emit(.text(text)) }
        case "response.reasoning_summary_text.delta", "response.reasoning_text.delta":
            if let text = value["delta"]?.string, !text.isEmpty { wroteReasoning = true; emit(.reasoning(text)) }
        case "response.reasoning_summary_part.added": if wroteReasoning { emit(.reasoning("\n\n")) }
        case "response.output_text.annotation.added":
            if let citation = citations.accept(url: value.at("annotation", "url")?.string, title: value.at("annotation", "title")?.string) { emit(.citation(citation)) }
        case "response.output_item.added": if let item = value["item"] { started(item, value, emit) }
        case "response.function_call_arguments.delta":
            let key = Self.key(value), more = value["delta"]?.string ?? ""
            guard calls[key] != nil, !more.isEmpty else { return }
            calls[key]?.json += more
            if let id = calls[key]?.id { emit(.toolCallDelta(id: id, json: more)) }
        case "response.output_item.done": if let item = value["item"] { ended(item, value, emit) }
        case "response.completed": complete(value["response"], emit); finished = refused ? .refusal : madeCalls ? .toolCalls : .stop
        case "response.incomplete":
            complete(value["response"], emit)
            finished = value.at("response", "incomplete_details", "reason") == "content_filter" ? .refusal : .length
        case "response.failed": throw ProviderFailure.inStream(["error": value.at("response", "error") ?? .null])
        case "error": throw ProviderFailure.inStream(value["error"] == nil ? ["error": value] : value)
        default: break
        }
    }

    private mutating func started(_ item: JSONValue, _ value: JSONValue, _ emit: (ModelEvent) -> Void) {
        switch item["type"]?.string {
        case "function_call":
            let call = PendingCall(id: item["call_id"]?.string ?? item["id"]?.string ?? "call_\(value["output_index"]?.int ?? 0)", name: item["name"]?.string ?? "", json: item["arguments"]?.string ?? "")
            calls[Self.key(value, item: item)] = call
            emit(.toolCallStarted(id: call.id, name: call.name))
        case "web_search_call": emit(.activity(L(WireText.searching)))
        default: break
        }
    }

    private mutating func ended(_ item: JSONValue, _ value: JSONValue, _ emit: (ModelEvent) -> Void) {
        switch item["type"]?.string {
        case "function_call":
            let key = Self.key(value, item: item)
            var call = calls.removeValue(forKey: key) ?? PendingCall(id: item["call_id"]?.string ?? "call_\(value["output_index"]?.int ?? 0)", name: item["name"]?.string ?? "")
            // The final item is authoritative; the deltas only show progress.
            if let whole = item["arguments"]?.string { call.json = whole }
            madeCalls = true
            emit(.toolCall(call.finished))
        case "reasoning": if item["encrypted_content"]?.string != nil { emit(.opaque(provider: provider, item)) }
        case "web_search_call": emit(.external); emit(.opaque(provider: provider, item))
        default: break
        }
    }

    private func complete(_ response: JSONValue?, _ emit: (ModelEvent) -> Void) {
        guard let usage = response?["usage"], !usage.isNull else { return }
        let details = usage["input_tokens_details"]
        emit(.usage(TokenUsage(input: usage["input_tokens"]?.int ?? 0, output: usage["output_tokens"]?.int ?? 0, cachedInput: details?["cached_tokens"]?.int ?? 0, cacheWrite: details?["cache_write_tokens"]?.int ?? 0)))
    }

    mutating func finish(_ emit: (ModelEvent) -> Void) throws {
        guard let finished else { throw WireText.cutShort() }
        emit(.finished(finished))
    }
}
