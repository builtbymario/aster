import Foundation

/// Reads JSON text into `JSONValue` in one pass over the bytes. Model streams carry one small JSON
/// document per token, and the generic `JSONDecoder` route tries every type for each value.
struct JSONReader {
    struct Failure: Error { var offset: Int }
    private let bytes: UnsafeBufferPointer<UInt8>
    private var at = 0
    private var depth = 0
    private static let maximumDepth = 512

    static func read(_ data: Data) throws -> JSONValue {
        try data.withUnsafeBytes { raw in
            var reader = JSONReader(bytes: raw.bindMemory(to: UInt8.self))
            if raw.count >= 3, raw[0] == 0xEF, raw[1] == 0xBB, raw[2] == 0xBF { reader.at = 3 }
            let value = try reader.value()
            reader.skipSpace()
            guard reader.at == raw.count else { throw Failure(offset: reader.at) }
            return value
        }
    }
    private init(bytes: UnsafeBufferPointer<UInt8>) { self.bytes = bytes }

    private mutating func skipSpace() {
        while at < bytes.count, bytes[at] == 0x20 || bytes[at] == 0x0A || bytes[at] == 0x0D || bytes[at] == 0x09 { at += 1 }
    }
    private func fail() -> Failure { Failure(offset: at) }

    private mutating func value() throws -> JSONValue {
        skipSpace()
        guard at < bytes.count else { throw fail() }
        switch bytes[at] {
        case UInt8(ascii: "{"): return try object()
        case UInt8(ascii: "["): return try array()
        case UInt8(ascii: "\""): return .string(try string())
        case UInt8(ascii: "t"): try word("true"); return .bool(true)
        case UInt8(ascii: "f"): try word("false"); return .bool(false)
        case UInt8(ascii: "n"): try word("null"); return .null
        default: return try number()
        }
    }
    private mutating func word(_ text: StaticString) throws {
        let count = text.utf8CodeUnitCount
        guard at + count <= bytes.count, let base = bytes.baseAddress, memcmp(base + at, text.utf8Start, count) == 0 else { throw fail() }
        at += count
    }
    private mutating func enter() throws { depth += 1; at += 1; if depth > Self.maximumDepth { throw fail() } }
    /// After a value: true at the closing byte, false after a comma.
    private mutating func ended(by close: UInt8) throws -> Bool {
        skipSpace()
        guard at < bytes.count else { throw fail() }
        defer { at += 1 }
        if bytes[at] == close { depth -= 1; return true }
        guard bytes[at] == UInt8(ascii: ",") else { throw fail() }
        return false
    }
    private mutating func object() throws -> JSONValue {
        try enter()
        var result: [String: JSONValue] = [:]
        skipSpace()
        if at < bytes.count, bytes[at] == UInt8(ascii: "}") { at += 1; depth -= 1; return .object(result) }
        while true {
            skipSpace()
            guard at < bytes.count, bytes[at] == UInt8(ascii: "\"") else { throw fail() }
            let key = try string()
            skipSpace()
            guard at < bytes.count, bytes[at] == UInt8(ascii: ":") else { throw fail() }
            at += 1
            result[key] = try value()
            if try ended(by: UInt8(ascii: "}")) { return .object(result) }
        }
    }
    private mutating func array() throws -> JSONValue {
        try enter()
        var result: [JSONValue] = []
        skipSpace()
        if at < bytes.count, bytes[at] == UInt8(ascii: "]") { at += 1; depth -= 1; return .array(result) }
        while true {
            result.append(try value())
            if try ended(by: UInt8(ascii: "]")) { return .array(result) }
        }
    }

    private mutating func string() throws -> String {
        at += 1
        let start = at
        while at < bytes.count {
            let byte = bytes[at]
            if byte == UInt8(ascii: "\"") {
                defer { at += 1 }
                return String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<at]), as: UTF8.self)
            }
            if byte == UInt8(ascii: "\\") { return try escapedString(from: start) }
            if byte < 0x20 { throw fail() }
            at += 1
        }
        throw fail()
    }
    private mutating func escapedString(from start: Int) throws -> String {
        var text = Array(bytes[start..<at])
        while at < bytes.count {
            let byte = bytes[at]
            at += 1
            if byte == UInt8(ascii: "\"") { return String(decoding: text, as: UTF8.self) }
            if byte < 0x20 { throw fail() }
            guard byte == UInt8(ascii: "\\") else { text.append(byte); continue }
            guard at < bytes.count else { throw fail() }
            let escape = bytes[at]
            at += 1
            switch escape {
            case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): text.append(escape)
            case UInt8(ascii: "n"): text.append(0x0A)
            case UInt8(ascii: "t"): text.append(0x09)
            case UInt8(ascii: "r"): text.append(0x0D)
            case UInt8(ascii: "b"): text.append(0x08)
            case UInt8(ascii: "f"): text.append(0x0C)
            case UInt8(ascii: "u"): text.append(contentsOf: Array(String(try unicodeEscape()).utf8))
            default: throw fail()
            }
        }
        throw fail()
    }
    /// The scalar of `\uXXXX`, joining surrogate pairs. A lone surrogate becomes U+FFFD, as models
    /// sometimes cut one in half.
    private mutating func unicodeEscape() throws -> Unicode.Scalar {
        let first = try hex4()
        if let scalar = Unicode.Scalar(first) { return scalar }
        guard first < 0xDC00, at + 1 < bytes.count, bytes[at] == UInt8(ascii: "\\"), bytes[at + 1] == UInt8(ascii: "u") else { return "\u{FFFD}" }
        let mark = at
        at += 2
        let second = try hex4()
        guard (0xDC00..<0xE000).contains(second), let scalar = Unicode.Scalar(0x10000 + ((first - 0xD800) << 10) + (second - 0xDC00)) else { at = mark; return "\u{FFFD}" }
        return scalar
    }
    private mutating func hex4() throws -> UInt32 {
        guard at + 4 <= bytes.count else { throw fail() }
        var value: UInt32 = 0
        for _ in 0..<4 {
            let byte = bytes[at]
            let digit: UInt8
            switch byte {
            case 0x30...0x39: digit = byte - 0x30
            case 0x41...0x46: digit = byte - 0x37
            case 0x61...0x66: digit = byte - 0x57
            default: throw fail()
            }
            value = value << 4 | UInt32(digit)
            at += 1
        }
        return value
    }

    private mutating func digits() -> Int {
        let start = at
        while at < bytes.count, (0x30...0x39).contains(bytes[at]) { at += 1 }
        return at - start
    }
    private mutating func number() throws -> JSONValue {
        let start = at
        if bytes[at] == UInt8(ascii: "-") { at += 1 }
        let leadingZero = at < bytes.count && bytes[at] == 0x30
        let whole = digits()
        guard whole > 0, !(leadingZero && whole > 1) else { throw fail() }
        var isInteger = true
        if at < bytes.count, bytes[at] == UInt8(ascii: ".") { at += 1; isInteger = false; guard digits() > 0 else { throw fail() } }
        if at < bytes.count, bytes[at] | 0x20 == UInt8(ascii: "e") {
            at += 1; isInteger = false
            if at < bytes.count, bytes[at] == UInt8(ascii: "+") || bytes[at] == UInt8(ascii: "-") { at += 1 }
            guard digits() > 0 else { throw fail() }
        }
        let text = String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<at]), as: UTF8.self)
        if isInteger, let value = Int(text) { return .int(value) }
        guard let value = Double(text), value.isFinite else { throw fail() }
        // 1.0 and 1 are the same number: keep one form so equal documents compare equal.
        return abs(value) < 9e15 && value.rounded() == value ? .int(Int(value)) : .double(value)
    }
}

/// Writes `JSONValue` compactly with sorted keys: the same value gives the same bytes on every platform.
struct JSONWriter {
    private(set) var bytes: [UInt8] = []

    static func write(_ value: JSONValue) -> Data {
        var writer = JSONWriter()
        writer.bytes.reserveCapacity(1024)
        writer.append(value)
        return Data(writer.bytes)
    }
    private mutating func append(_ value: JSONValue) {
        switch value {
        case .null: bytes.append(contentsOf: "null".utf8)
        case .bool(let flag): bytes.append(contentsOf: (flag ? "true" : "false").utf8)
        case .int(let number): bytes.append(contentsOf: String(number).utf8)
        case .double(let number): append(number)
        case .string(let text): append(text)
        case .array(let items):
            bytes.append(UInt8(ascii: "["))
            for (index, item) in items.enumerated() {
                if index > 0 { bytes.append(UInt8(ascii: ",")) }
                append(item)
            }
            bytes.append(UInt8(ascii: "]"))
        case .object(let members):
            bytes.append(UInt8(ascii: "{"))
            var first = true
            for (key, item) in members.sorted(by: { $0.key < $1.key }) {
                if !first { bytes.append(UInt8(ascii: ",")) }
                first = false
                append(key)
                bytes.append(UInt8(ascii: ":"))
                append(item)
            }
            bytes.append(UInt8(ascii: "}"))
        }
    }
    private mutating func append(_ number: Double) {
        guard number.isFinite else { bytes.append(contentsOf: "null".utf8); return }
        if abs(number) < 9e15, number.rounded() == number { bytes.append(contentsOf: String(Int(number)).utf8); return }
        bytes.append(contentsOf: number.description.utf8)
    }
    private mutating func append(_ text: String) {
        bytes.append(UInt8(ascii: "\""))
        var text = text
        text.withUTF8 { utf8 in
            var start = 0
            for index in utf8.indices where utf8[index] < 0x20 || utf8[index] == UInt8(ascii: "\"") || utf8[index] == UInt8(ascii: "\\") {
                bytes.append(contentsOf: utf8[start..<index])
                start = index + 1
                escape(utf8[index])
            }
            bytes.append(contentsOf: utf8[start...])
        }
        bytes.append(UInt8(ascii: "\""))
    }
    private mutating func escape(_ byte: UInt8) {
        bytes.append(UInt8(ascii: "\\"))
        switch byte {
        case 0x0A: bytes.append(UInt8(ascii: "n"))
        case 0x0D: bytes.append(UInt8(ascii: "r"))
        case 0x09: bytes.append(UInt8(ascii: "t"))
        case 0x08: bytes.append(UInt8(ascii: "b"))
        case 0x0C: bytes.append(UInt8(ascii: "f"))
        case UInt8(ascii: "\""), UInt8(ascii: "\\"): bytes.append(byte)
        default: bytes.append(contentsOf: "u00".utf8); bytes.append(contentsOf: [byte].hexString.utf8)
        }
    }
}
