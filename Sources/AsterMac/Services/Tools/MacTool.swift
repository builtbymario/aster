import AsterKit
import Foundation

/// A tool made of a schema, a sentence for the person and a function. The engine has already checked
/// the arguments against the schema; the limits that protect the Mac are checked again here.
struct MacTool: AgentTool {
    typealias Work = @Sendable (ToolArguments, ToolContext) async throws -> ToolOutput
    let spec: ToolSpec
    let returnsExternalContent: Bool
    private let title: @Sendable (ToolArguments) -> String
    private let exactEffect: @Sendable (ToolArguments) -> ToolEffect?
    private let work: Work

    /// `external`: the output holds text written by others, although the tool also changes something.
    init(_ name: String, _ description: String, _ effect: ToolEffect, _ inputs: [ToolInput] = [], external: Bool? = nil,
         exactEffect: @escaping @Sendable (ToolArguments) -> ToolEffect? = { _ in nil }, title: @escaping @Sendable (ToolArguments) -> String, work: @escaping Work) {
        let properties = JSONValue.object(Dictionary(inputs.map { ($0.name, $0.schema) }, uniquingKeysWith: { $1 }))
        spec = ToolSpec(name: name, description: description, parameters: ["type": "object", "properties": properties, "required": .array(inputs.filter(\.required).map { .string($0.name) }), "additionalProperties": false], effect: effect)
        returnsExternalContent = external ?? (effect == .readExternal)
        self.exactEffect = exactEffect; self.title = title; self.work = work
    }
    func describe(_ arguments: JSONValue) -> String { title(ToolArguments(arguments)) }
    func effect(_ arguments: JSONValue) -> ToolEffect { exactEffect(ToolArguments(arguments)) ?? spec.effect }
    func run(_ arguments: JSONValue, context: ToolContext) async throws -> ToolOutput { try await work(ToolArguments(arguments), context) }
}

/// One argument of a tool.
struct ToolInput: Sendable {
    let name: String
    let schema: JSONValue
    var required = true
    var optional: ToolInput { var copy = self; copy.required = false; return copy }

    static func text(_ name: String, _ description: String) -> ToolInput { .init(name: name, schema: ["type": "string", "description": .string(description)]) }
    static func date(_ name: String, _ description: String) -> ToolInput { text(name, description + ". AAAA-MM-DD o AAAA-MM-DDTHH:MM, hora local") }
    static func integer(_ name: String, _ description: String, _ range: ClosedRange<Int>) -> ToolInput {
        .init(name: name, schema: ["type": "integer", "description": .string(description), "minimum": .int(range.lowerBound), "maximum": .int(range.upperBound)])
    }
    static func flag(_ name: String, _ description: String) -> ToolInput { .init(name: name, schema: ["type": "boolean", "description": .string(description)]) }
    static func choice(_ name: String, _ description: String, _ values: [String]) -> ToolInput {
        .init(name: name, schema: ["type": "string", "description": .string(description), "enum": .array(values.map(JSONValue.string))])
    }
    static func texts(_ name: String, _ description: String) -> ToolInput {
        .init(name: name, schema: ["type": "array", "description": .string(description), "items": ["type": "string"]])
    }
}

struct ToolArguments: Sendable {
    let value: JSONValue
    init(_ value: JSONValue) { self.value = value }

    /// The text as written, or an empty string.
    func text(_ name: String) -> String { value[name]?.string ?? "" }
    func optional(_ name: String) -> String? {
        let text = text(name).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
    func required(_ name: String) throws -> String {
        guard let text = optional(name) else { throw AsterError(.invalidInput, LF("Falta «%@».", name)) }
        return text
    }
    func texts(_ name: String) -> [String] { (value[name]?.array ?? []).compactMap(\.string).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
    func flag(_ name: String) -> Bool { value[name]?.bool ?? false }
    /// Out of range values are brought to the nearest limit.
    func int(_ name: String, _ fallback: Int, _ range: ClosedRange<Int>) -> Int { min(max(value[name]?.int ?? fallback, range.lowerBound), range.upperBound) }
    func date(_ name: String) throws -> (date: Date, hasTime: Bool)? {
        guard let text = optional(name) else { return nil }
        guard let found = DateText.parse(text) else { throw AsterError(.invalidInput, LF("«%@» no es una fecha válida. Usa AAAA-MM-DD o AAAA-MM-DDTHH:MM.", text)) }
        return found
    }
    func requiredDate(_ name: String) throws -> (date: Date, hasTime: Bool) {
        guard let date = try date(name) else { throw AsterError(.invalidInput, LF("Falta «%@».", name)) }
        return date
    }
    /// For titles: a readable date, or the text itself when it is not one.
    func readableDate(_ name: String) -> String {
        guard let text = optional(name) else { return "" }
        return DateText.parse(text).map { DateText.readable($0.date, allDay: !$0.hasTime) } ?? text
    }
}

extension String {
    /// The first `limit` characters on one line, for titles and lists.
    func brief(_ limit: Int = 80) -> String {
        let line = split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > limit ? line.prefix(limit).trimmingCharacters(in: .whitespaces) + "…" : line
    }
    /// The first `limit` characters, saying that there is more.
    func capped(_ limit: Int) -> String { count > limit ? prefix(limit) + "\n" + LF("[Quedan %@ caracteres sin mostrar.]", "\(count - limit)") : self }
}
