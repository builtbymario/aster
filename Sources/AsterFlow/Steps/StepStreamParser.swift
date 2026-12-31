import AsterKit
import Foundation

/// Turns a model's streamed text into steps, each one the instant its closing brace arrives. Prose,
/// code fences and list brackets around the objects are skipped.
public struct StepStreamParser: Sendable {
    public enum Item: Sendable, Hashable {
        case step(FlowStep)
        /// Not a valid step; the text says why, for the model.
        case invalid(String)
    }
    private var object: [UInt8] = []
    private var depth = 0, inString = false, escaped = false
    /// Longer than any honest step: a model stuck repeating itself must not fill the memory.
    private static let longest = 64 * 1024

    public init() {}

    public mutating func feed(_ text: String) -> [Item] {
        var items: [Item] = []
        for byte in text.utf8 {
            if depth == 0 {
                guard byte == UInt8(ascii: "{") else { continue }
                object.removeAll(keepingCapacity: true)
                object.append(byte); depth = 1; inString = false; escaped = false
                continue
            }
            object.append(byte)
            if inString {
                if escaped { escaped = false }
                else if byte == UInt8(ascii: "\\") { escaped = true }
                else if byte == UInt8(ascii: "\"") { inString = false }
                // JSON has no raw line breaks inside a text: the line was cut.
                else if byte == UInt8(ascii: "\n") { items.append(.invalid("a step was cut before its end")); depth = 0 }
                continue
            }
            switch byte {
            case UInt8(ascii: "\""): inString = true
            case UInt8(ascii: "{"): depth += 1
            case UInt8(ascii: "}"):
                depth -= 1
                if depth == 0 { items.append(Self.read(object)) }
            default: break
            }
            if object.count > Self.longest { items.append(.invalid("a step was too long")); depth = 0 }
        }
        return items
    }

    /// Call when the stream ends: an unfinished object is reported, never run.
    public mutating func finish() -> [Item] {
        defer { depth = 0; object = [] }
        return depth > 0 ? [.invalid("the last step was cut before its end")] : []
    }

    private static func read(_ bytes: [UInt8]) -> Item {
        guard let json = JSONReader.parse(bytes) else { return .invalid("a step was not valid JSON") }
        do { return .step(try FlowStep(json: json)) } catch { return .invalid(error.description) }
    }
}

/// A small strict JSON reader over bytes. Foundation's decoder tries every type through thrown
/// errors, which costs more than everything else Estela does with a step.
enum JSONReader {
    static func parse(_ bytes: [UInt8]) -> JSONValue? {
        var reader = Reader(bytes: bytes)
        guard let value = reader.value(depth: 0) else { return nil }
        reader.skipSpace()
        return reader.index == bytes.count ? value : nil
    }

    private struct Reader {
        let bytes: [UInt8]
        var index = 0
        private var current: UInt8? { index < bytes.count ? bytes[index] : nil }
        init(bytes: [UInt8]) { self.bytes = bytes }

        mutating func skipSpace() { while let c = current, c == 0x20 || c == 0x0A || c == 0x0D || c == 0x09 { index += 1 } }
        private mutating func take(_ byte: UInt8) -> Bool { skipSpace(); guard current == byte else { return false }; index += 1; return true }
        private mutating func word(_ text: StaticString, _ value: JSONValue) -> JSONValue? {
            let length = text.utf8CodeUnitCount
            guard index + length <= bytes.count, (0..<length).allSatisfy({ bytes[index + $0] == text.utf8Start[$0] }) else { return nil }
            index += length
            return value
        }

        mutating func value(depth: Int) -> JSONValue? {
            guard depth < 16 else { return nil }
            skipSpace()
            switch current {
            case UInt8(ascii: "{"):
                index += 1
                var object: [String: JSONValue] = [:]
                if take(UInt8(ascii: "}")) { return .object(object) }
                repeat {
                    skipSpace()
                    guard let key = string(), take(UInt8(ascii: ":")), let item = value(depth: depth + 1) else { return nil }
                    object[key] = item
                } while take(UInt8(ascii: ","))
                return take(UInt8(ascii: "}")) ? .object(object) : nil
            case UInt8(ascii: "["):
                index += 1
                var array: [JSONValue] = []
                if take(UInt8(ascii: "]")) { return .array(array) }
                repeat { guard let item = value(depth: depth + 1) else { return nil }; array.append(item) } while take(UInt8(ascii: ","))
                return take(UInt8(ascii: "]")) ? .array(array) : nil
            case UInt8(ascii: "\""): return string().map { .string($0) }
            case UInt8(ascii: "t"): return word("true", .bool(true))
            case UInt8(ascii: "f"): return word("false", .bool(false))
            case UInt8(ascii: "n"): return word("null", .null)
            default: return number()
            }
        }

        private mutating func number() -> JSONValue? {
            let start = index
            while let c = current, (0x30...0x39).contains(c) || c == 0x2D || c == 0x2B || c == 0x2E || c == 0x65 || c == 0x45 { index += 1 }
            guard index > start else { return nil }
            let text = String(decoding: bytes[start..<index], as: UTF8.self)
            if let int = Int(text) { return .int(int) }
            return Double(text).flatMap { $0.isFinite ? .double($0) : nil }
        }

        private mutating func string() -> String? {
            guard current == UInt8(ascii: "\"") else { return nil }
            index += 1
            var out: [UInt8] = []
            while let c = current {
                index += 1
                if c == UInt8(ascii: "\"") { return String(validating: out, as: UTF8.self) }
                guard c >= 0x20 else { return nil }
                guard c == UInt8(ascii: "\\") else { out.append(c); continue }
                guard let mark = current else { return nil }
                index += 1
                switch mark {
                case UInt8(ascii: "n"): out.append(0x0A)
                case UInt8(ascii: "t"): out.append(0x09)
                case UInt8(ascii: "r"): out.append(0x0D)
                case UInt8(ascii: "b"): out.append(0x08)
                case UInt8(ascii: "f"): out.append(0x0C)
                case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): out.append(mark)
                case UInt8(ascii: "u"):
                    guard var code = hex() else { return nil }
                    if (0xD800..<0xDC00).contains(code) {
                        guard current == UInt8(ascii: "\\"), index + 1 < bytes.count, bytes[index + 1] == UInt8(ascii: "u") else { return nil }
                        index += 2
                        guard let low = hex(), (0xDC00..<0xE000).contains(low) else { return nil }
                        code = 0x10000 + (code - 0xD800) << 10 + (low - 0xDC00)
                    }
                    guard let scalar = Unicode.Scalar(code) else { return nil }
                    out.append(contentsOf: Character(scalar).utf8)
                default: return nil
                }
            }
            return nil
        }
        private mutating func hex() -> UInt32? {
            guard index + 4 <= bytes.count else { return nil }
            defer { index += 4 }
            return UInt32(String(decoding: bytes[index..<index + 4], as: UTF8.self), radix: 16)
        }
    }
}
