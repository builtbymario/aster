import AsterKit
import Foundation

/// Checks a value against the part of JSON Schema that tools and structured answers use: `type`,
/// `required`, `properties`, `items`, `enum` and size limits. Returns what is wrong in words a model can act on.
enum SchemaCheck {
    static func problems(_ value: JSONValue, _ schema: JSONValue, path: String = "") -> [String] {
        let name = path.isEmpty ? "the value" : "`" + path + "`"
        if let allowed = schema["enum"]?.array, !allowed.contains(value) {
            return [name + " must be one of " + allowed.map { $0.text() }.joined(separator: ", ")]
        }
        let types = schema["type"]?.string.map { [$0] } ?? schema["type"]?.array?.compactMap(\.string) ?? []
        if !types.isEmpty, !types.contains(where: { matches(value, $0) }) { return [name + " must be " + types.joined(separator: " or ")] }
        switch value {
        case .object(let object): return check(object, schema, path)
        case .array(let array):
            if let most = schema["maxItems"]?.int, array.count > most { return [name + " has more than \(most) items"] }
            if let least = schema["minItems"]?.int, array.count < least { return [name + " needs at least \(least) items"] }
            guard let items = schema["items"] else { return [] }
            return array.enumerated().flatMap { problems($1, items, path: path + "[\($0)]") }
        default: return []
        }
    }
    private static func check(_ object: [String: JSONValue], _ schema: JSONValue, _ path: String) -> [String] {
        let prefix = path.isEmpty ? "" : path + "."
        let required = (schema["required"]?.array ?? []).compactMap(\.string)
        let missing = required.filter { object[$0] == nil }.map { "`" + prefix + $0 + "` is missing" }
        let properties = schema["properties"]?.object ?? [:]
        let wrong = object.sorted { $0.key < $1.key }.flatMap { key, value -> [String] in
            guard let rule = properties[key] else { return [] }
            // Many models write null for an argument they mean to leave out.
            if value.isNull, !required.contains(key) { return [] }
            return problems(value, rule, path: prefix + key)
        }
        return missing + wrong
    }
    private static func matches(_ value: JSONValue, _ type: String) -> Bool {
        switch (type, value) {
        case ("object", .object), ("array", .array), ("string", .string), ("boolean", .bool), ("null", .null), ("number", .int), ("number", .double): true
        case ("integer", _): value.int != nil
        case ("object", _), ("array", _), ("string", _), ("boolean", _), ("null", _), ("number", _): false
        default: true
        }
    }
}

extension JSONValue {
    /// The last complete JSON object in a model's answer, with or without a code fence or words around it.
    init?(lastObjectIn text: String) { guard let found = Self.objects(in: text).last else { return nil }; self = found.value }

    /// The top-level objects in a text and where each begins, as a UTF-8 offset.
    static func objects(in text: String) -> [(value: JSONValue, offset: Int)] {
        let bytes = Array(text.utf8)
        var found: [(JSONValue, Int)] = [], index = 0, attempts = 0
        // The limit keeps a text full of unmatched braces from taking quadratic time.
        while attempts < 64, let from = bytes[index...].firstIndex(of: UInt8(ascii: "{")) {
            attempts += 1
            if let end = closing(bytes, from: from), let value = try? JSONValue(parsing: Data(bytes[from...end])) {
                found.append((value, from)); index = end + 1
            } else { index = from + 1 }
        }
        return found
    }
    private static func closing(_ bytes: [UInt8], from: Int) -> Int? {
        var depth = 0, quoted = false, escaped = false
        for index in from..<bytes.count {
            let byte = bytes[index]
            if escaped { escaped = false; continue }
            if quoted { if byte == UInt8(ascii: "\\") { escaped = true } else if byte == UInt8(ascii: "\"") { quoted = false }; continue }
            switch byte {
            case UInt8(ascii: "\""): quoted = true
            case UInt8(ascii: "{"): depth += 1
            case UInt8(ascii: "}"): depth -= 1; if depth == 0 { return index }
            default: break
            }
        }
        return nil
    }
}
