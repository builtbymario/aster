import AsterKit
import Foundation

/// A tool made of a schema, a sentence for the person and a function. Arguments are checked against
/// the schema first, so the function only sees values of the right shape.
struct LocalTool: AgentTool {
    typealias Work = @Sendable (Arguments, ToolContext) async throws -> ToolOutput
    let spec: ToolSpec
    let returnsExternalContent: Bool
    private let title: @Sendable (Arguments) -> String
    private let exactEffect: (@Sendable (Arguments) -> ToolEffect)?
    private let work: Work

    init(_ name: String, _ description: String, effect: ToolEffect, _ fields: [Field] = [],
         external: Bool? = nil, exactEffect: (@Sendable (Arguments) -> ToolEffect)? = nil, title: @escaping @Sendable (Arguments) -> String, work: @escaping Work) {
        spec = ToolSpec(name: name, description: description, parameters: Schema.object(fields), effect: effect)
        returnsExternalContent = external ?? (effect == .readExternal)
        self.title = title; self.exactEffect = exactEffect; self.work = work
    }
    func describe(_ arguments: JSONValue) -> String { title(Arguments(arguments)) }
    func effect(_ arguments: JSONValue) -> ToolEffect { exactEffect?(Arguments(arguments)) ?? spec.effect }
    func run(_ arguments: JSONValue, context: ToolContext) async throws -> ToolOutput {
        let clean = Schema.withoutNulls(arguments)
        try Schema.check(clean, against: spec.parameters)
        return try await work(Arguments(clean), context)
    }
}

/// One argument of a tool.
struct Field: Sendable {
    let name: String
    let schema: JSONValue
    var required = true
    var optional: Field { var copy = self; copy.required = false; return copy }

    static func text(_ name: String, _ description: String, max: Int = 2_000) -> Field {
        .init(name: name, schema: ["type": "string", "description": .string(description), "maxLength": .int(max)])
    }
    static func integer(_ name: String, _ description: String, _ range: ClosedRange<Int>) -> Field {
        .init(name: name, schema: ["type": "integer", "description": .string(description), "minimum": .int(range.lowerBound), "maximum": .int(range.upperBound)])
    }
    static func flag(_ name: String, _ description: String) -> Field { .init(name: name, schema: ["type": "boolean", "description": .string(description)]) }
    static func choice(_ name: String, _ description: String, _ values: [String]) -> Field {
        .init(name: name, schema: ["type": "string", "description": .string(description), "enum": .array(values.map(JSONValue.string))])
    }
    static func list(_ name: String, _ description: String, of items: JSONValue, max: Int) -> Field {
        .init(name: name, schema: ["type": "array", "description": .string(description), "items": items, "maxItems": .int(max)])
    }
}

/// The arguments of one call, already checked.
struct Arguments: Sendable {
    let value: JSONValue
    init(_ value: JSONValue) { self.value = value }
    subscript(name: String) -> JSONValue? { value[name].flatMap { $0.isNull ? nil : $0 } }
    /// The text, or an empty string: for sentences shown to the person.
    func text(_ name: String) -> String { self[name]?.string ?? "" }
    func optional(_ name: String) -> String? { self[name]?.string.flatMap { $0.isEmpty ? nil : $0 } }
    func required(_ name: String) throws -> String {
        guard let text = optional(name)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { throw AsterError(.invalidInput, LF("Falta «%@».", name)) }
        return text
    }
    func int(_ name: String, _ fallback: Int) -> Int { self[name]?.int ?? fallback }
    func flag(_ name: String) -> Bool { self[name]?.bool ?? false }
    func strings(_ name: String) -> [String] { self[name]?.array?.compactMap(\.string) ?? [] }
    func id(_ name: String) throws -> UUID {
        guard let id = UUID(uuidString: try required(name)) else { throw AsterError(.invalidInput, LF("«%@» no es un identificador válido. Usa el que devuelve la lista.", name)) }
        return id
    }
}

/// The part of JSON Schema the built-in tools use. Errors say which argument is wrong and what is accepted.
enum Schema {
    static func object(_ fields: [Field]) -> JSONValue {
        ["type": "object", "properties": .object(Dictionary(fields.map { ($0.name, $0.schema) }, uniquingKeysWith: { $1 })),
         "required": .array(fields.filter(\.required).map { .string($0.name) }), "additionalProperties": false]
    }
    /// Several providers send null for an optional argument that was left out.
    static func withoutNulls(_ value: JSONValue) -> JSONValue {
        guard case .object(let members) = value else { return value.isNull ? .object([:]) : value }
        return .object(members.filter { !$0.value.isNull })
    }

    static func check(_ value: JSONValue, against schema: JSONValue, path: String = "", depth: Int = 0) throws {
        guard depth < 12 else { throw AsterError(.invalidInput, L("Los argumentos están demasiado anidados.")) }
        let name = path.isEmpty ? L("argumentos") : path
        if let options = schema["enum"]?.array, !options.contains(value) {
            throw AsterError(.invalidInput, LF("«%@» debe ser uno de: %@.", name, options.map { $0.string ?? $0.text() }.joined(separator: ", ")))
        }
        let types = schema["type"]?.string.map { [$0] } ?? schema["type"]?.array?.compactMap(\.string) ?? []
        guard types.isEmpty || types.contains(where: { matches(value, $0) }) else {
            throw AsterError(.invalidInput, LF("«%@» debe ser de tipo %@.", name, types.joined(separator: " | ")))
        }
        switch value {
        case .string(let text):
            if let limit = schema["maxLength"]?.int, text.count > limit { throw AsterError(.invalidInput, LF("«%@» supera el máximo de %@ caracteres.", name, "\(limit)")) }
        case .int, .double:
            if let low = schema["minimum"]?.number, let high = schema["maximum"]?.number, let number = value.number, number < low || number > high {
                throw AsterError(.invalidInput, LF("«%@» debe estar entre %@ y %@.", name, schema["minimum"]?.text() ?? "", schema["maximum"]?.text() ?? ""))
            }
        case .array(let items):
            if let limit = schema["maxItems"]?.int, items.count > limit { throw AsterError(.invalidInput, LF("«%@» admite como máximo %@ elementos.", name, "\(limit)")) }
            if let itemSchema = schema["items"] { for (index, item) in items.enumerated() { try check(item, against: itemSchema, path: "\(path)[\(index)]", depth: depth + 1) } }
        case .object(let members):
            let properties = schema["properties"]?.object ?? [:]
            for key in schema["required"]?.array?.compactMap(\.string) ?? [] where members[key] == nil { throw AsterError(.invalidInput, LF("Falta «%@».", path.isEmpty ? key : "\(path).\(key)")) }
            for (key, member) in members.sorted(by: { $0.key < $1.key }) {
                if let property = properties[key] { try check(member, against: property, path: path.isEmpty ? key : "\(path).\(key)", depth: depth + 1) }
                else if schema["additionalProperties"] == false { throw AsterError(.invalidInput, LF("«%@» no existe. Argumentos válidos: %@.", key, properties.keys.sorted().joined(separator: ", "))) }
            }
        default: break
        }
    }
    private static func matches(_ value: JSONValue, _ type: String) -> Bool {
        switch (type, value) {
        case ("string", .string), ("boolean", .bool), ("array", .array), ("object", .object), ("null", .null), ("number", .int), ("number", .double): true
        case ("integer", _): value.string == nil && value.int != nil
        default: false
        }
    }
}

extension String {
    /// The first `limit` characters, with an ellipsis when something was left out.
    func clipped(_ limit: Int) -> String {
        guard let end = index(startIndex, offsetBy: limit, limitedBy: endIndex), end != endIndex else { return self }
        return self[..<end].trimmingCharacters(in: .whitespaces) + "…"
    }
    /// On one line, for lists and cards.
    var oneLine: String { split(whereSeparator: \.isWhitespace).joined(separator: " ") }
}
