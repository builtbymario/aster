import AsterKit
import Foundation

/// A model API as pure functions: what to send for a request, and what each streamed event means.
/// Nothing here touches the network, so every protocol is tested with recorded text.
protocol WireCodec: Sendable {
    /// Added to the connection's base URL.
    var path: String { get }
    func headers(for request: ModelRequest) -> [String: String]
    /// `continues`: the last message is an unfinished assistant turn to go on with.
    func encode(_ request: ModelRequest, record: ModelRecord?, continues: Bool) throws -> JSONValue
    func decoder() -> any WireDecoder
}
extension WireCodec {
    func headers(for request: ModelRequest) -> [String: String] { [:] }
    func encode(_ request: ModelRequest, record: ModelRecord?) throws -> JSONValue { try encode(request, record: record, continues: false) }
}

protocol WireDecoder: Sendable {
    /// Reads one event. Throws what the provider reports in the middle of the stream.
    mutating func read(_ event: ServerSentEvent, _ emit: (ModelEvent) -> Void) throws
    /// The body ended: emits `.finished`, or throws when the answer was cut short.
    mutating func finish(_ emit: (ModelEvent) -> Void) throws
    /// The provider paused its own tools and expects the same turn back to go on.
    var wantsContinuation: Bool { get }
}
extension WireDecoder {
    var wantsContinuation: Bool { false }
}

enum WireText {
    static let searching = "Buscando en la web…"
    static func cutShort() -> AsterError { AsterError(.network, L("La respuesta se cortó antes de terminar. Vuelve a intentarlo.")) }
}

/// A call whose arguments are still arriving.
struct PendingCall: Sendable {
    var id: String
    var name: String
    var json = ""
    var finished: ToolCall { ToolCall(id: id, name: name, arguments: ToolCall.arguments(from: json)) }
}

/// Citations repeat for every sentence they support; the person needs each source once.
struct CitationFilter: Sendable {
    private var seen: Set<String> = []
    mutating func accept(url: String?, title: String?) -> Citation? {
        guard let url, !url.isEmpty, seen.insert(url).inserted else { return nil }
        let title = title.flatMap { $0.isEmpty ? nil : $0 } ?? URL(string: url)?.host ?? url
        return Citation(title: title, url: url)
    }
}

enum WireSchema {
    /// Object schemas need `type` and `properties` for every provider, tools without arguments included.
    static func parameters(_ schema: JSONValue) -> JSONValue {
        guard case .object(var object) = schema else { return ["type": "object", "properties": [:]] }
        if object["type"] == nil { object["type"] = "object" }
        if object["properties"] == nil { object["properties"] = [:] }
        return .object(object)
    }
    /// Whether every object closes its properties and requires all of them, as strict modes demand.
    static func isStrict(_ schema: JSONValue) -> Bool {
        switch schema {
        case .array(let items): return items.allSatisfy(isStrict)
        case .object(let object):
            if case .object(let properties)? = object["properties"] {
                let required = Set((object["required"]?.array ?? []).compactMap(\.string))
                guard object["additionalProperties"] == .bool(false), required == Set(properties.keys) else { return false }
            }
            return object.values.allSatisfy(isStrict)
        default: return true
        }
    }
    /// The subset Anthropic compiles: closed objects, without numeric or length limits.
    static func closed(_ schema: JSONValue) -> JSONValue {
        switch schema {
        case .array(let items): return .array(items.map(closed))
        case .object(var object):
            if case .object(let properties)? = object["properties"] {
                object["properties"] = .object(properties.mapValues(closed))
                object["additionalProperties"] = false
            }
            for key in ["items", "anyOf", "allOf", "$defs", "definitions"] {
                if case .object(let named)? = object[key], key.hasPrefix("$") || key == "definitions" { object[key] = .object(named.mapValues(closed)) }
                else if let value = object[key] { object[key] = closed(value) }
            }
            for limit in ["minimum", "maximum", "exclusiveMinimum", "exclusiveMaximum", "multipleOf", "minLength", "maxLength", "maxItems", "uniqueItems", "nullable"] { object[limit] = nil }
            if let count = object["minItems"]?.int, count > 1 { object["minItems"] = 1 }
            return .object(object)
        default: return schema
        }
    }
    /// For models without a structured mode.
    static func instruction(_ schema: JSONValue) -> String {
        "Answer only with one JSON value that follows this JSON Schema, with no other text and no code fence:\n" + schema.text()
    }
}

/// Limits count hidden reasoning too: a 40-token title would come back empty from a model that thinks.
enum OutputLimit {
    static func tokens(_ requested: Int?, effort: Effort?, record: ModelRecord?) -> Int? {
        guard var limit = requested else { return nil }
        if record?.info.capabilities.contains(.reasoning) == true {
            switch effort { case .minimal: limit += 1024; case .low: limit += 4096; case .high: limit += 16_384; case .max: limit += 32_768; case .medium, nil: limit += 8192 }
        }
        return min(limit, record?.info.maxOutput ?? limit)
    }
}
