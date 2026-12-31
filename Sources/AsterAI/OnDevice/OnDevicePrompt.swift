import AsterKit
import Foundation

/// Turns a request into what a small on-device model takes: one text and, for data, a simple schema.
/// Plain values, so it is tested on every platform.
enum OnDevicePrompt {
    /// Apple's smallest window. Room is left for the answer.
    static let window = 4096
    private static let longest = 3000

    static func text(_ request: ModelRequest) throws -> String {
        guard request.tools.isEmpty else { throw AsterError(.unsupported, L("El modelo de este Mac no puede usar herramientas. Elige otro modelo.")) }
        let turns = request.messages.compactMap { message -> (role: Role, text: String)? in
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : (message.role, text)
        }
        guard let last = turns.last else { throw AsterError(.invalidInput, L("No hay nada que enviar. Escribe un mensaje.")) }
        let earlier = turns.dropLast().map { ($0.role == .assistant ? "Assistant: " : "User: ") + $0.text }
        let prompt = earlier.isEmpty ? last.text : "Conversation so far:\n" + earlier.joined(separator: "\n") + "\n\nAnswer this:\n" + last.text
        // Spanish takes about three and a half characters per token in this model.
        guard (prompt.count + request.instructions.count) * 2 / 7 <= longest else {
            throw AsterError(.contextTooLong, L("El texto es demasiado largo para el modelo de este Mac. Acórtalo o elige otro modelo."))
        }
        return prompt
    }
}

/// The part of JSON Schema that guided generation can express.
indirect enum GuidedSchema: Sendable, Hashable {
    struct Property: Sendable, Hashable { var name: String; var description: String?; var schema: GuidedSchema; var isOptional: Bool }
    case object(name: String, description: String?, [Property])
    case array(GuidedSchema, minimum: Int?, maximum: Int?)
    case choice(name: String, [String])
    case string, integer, number, boolean

    init(_ schema: JSONValue, name: String = "Answer") throws {
        if let options = schema["enum"]?.array?.compactMap(\.string), !options.isEmpty { self = .choice(name: name, options); return }
        switch schema["type"]?.string {
        case "object":
            let required = Set((schema["required"]?.array ?? []).compactMap(\.string))
            // Names must be unique in the whole schema, so they carry their path.
            let properties = try (schema["properties"]?.object ?? [:]).sorted { $0.key < $1.key }.map { key, value in
                Property(name: key, description: value["description"]?.string, schema: try GuidedSchema(value, name: name + "_" + key), isOptional: !required.contains(key))
            }
            self = .object(name: name, description: schema["description"]?.string, properties)
        case "array": self = .array(try GuidedSchema(schema["items"] ?? ["type": "string"], name: name + "_item"), minimum: schema["minItems"]?.int, maximum: schema["maxItems"]?.int)
        case "string": self = .string
        case "integer": self = .integer
        case "number": self = .number
        case "boolean": self = .boolean
        default: throw AsterError(.unsupported, L("El modelo de este Mac no puede dar la respuesta en ese formato. Elige otro modelo."))
        }
    }
}
