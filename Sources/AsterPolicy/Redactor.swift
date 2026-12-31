import AsterKit
import Foundation

/// The shape of a placeholder: `[EMAIL_12]`.
enum Placeholder {
    private static let names = Set(SensitiveKind.allCases.map { Array($0.rawValue.utf8) })
    /// "[", eight letters, "\\_", nine digits and "]".
    static let longest = 21

    /// End of the placeholder that starts at `start`, or nil.
    static func end(in bytes: some RandomAccessCollection<UInt8>, from start: Int) -> Int? {
        let base = bytes.startIndex
        func at(_ i: Int) -> UInt8 { i < bytes.count ? bytes[bytes.index(base, offsetBy: i)] : 0 }
        guard at(start) == UInt8(ascii: "[") else { return nil }
        var i = start + 1
        while i - start <= 9, (65...90).contains(at(i)) { i += 1 }
        guard at(i) == UInt8(ascii: "_"), names.contains((start + 1..<i).map(at)) else { return nil }
        i += 1
        let digits = i
        while i - digits < 9, (48...57).contains(at(i)) { i += 1 }
        return i > digits && at(i) == UInt8(ascii: "]") ? i + 1 : nil
    }
}

/// Swaps sensitive values for placeholders. The same value always gets the same placeholder and two
/// values never share one while the app runs, so answers restore correctly across a conversation.
/// The originals live only in memory.
public final class Redactor: Sendable {
    private struct Names {
        var placeholders: [String: String] = [:], counters: [SensitiveKind: Int] = [:]
        mutating func placeholder(for value: String, _ kind: SensitiveKind) -> String {
            if let known = placeholders[value] { return known }
            // Forgetting old values is safe because numbers are never used again.
            if placeholders.count >= 20_000 { placeholders.removeAll() }
            counters[kind, default: 0] += 1
            let name = "[\(kind.rawValue)_\(counters[kind, default: 0])]"
            placeholders[value] = name
            return name
        }
    }
    private let names = Locked(Names())

    public init() {}

    public func redact(_ text: String, _ scope: SensitiveScope = .all) -> Redaction {
        guard !scope.isEmpty else { return Redaction(text: text) }
        let findings = SensitiveData.find(text, scope)
        guard !findings.isEmpty else { return Redaction(text: text) }
        var source = text, out: [UInt8] = [], replacements: [String: String] = [:]
        source.withUTF8 { bytes in
            out.reserveCapacity(bytes.count)
            var last = 0
            names.withLock { names in
                for finding in findings {
                    let value = String(decoding: bytes[finding.range], as: UTF8.self), name = names.placeholder(for: value, finding.kind)
                    replacements[name] = value
                    out += bytes[last..<finding.range.lowerBound]; out += name.utf8
                    last = finding.range.upperBound
                }
            }
            out += bytes[last...]
        }
        return Redaction(text: String(decoding: out, as: UTF8.self), replacements: replacements)
    }
}

/// Puts the original values back while an answer streams in, even when a placeholder arrives cut
/// in two. Holds back at most the few characters that could still become one.
public struct StreamRestorer: Sendable {
    private let originals: [String: String]
    private var held: [UInt8] = []

    /// Merge the `replacements` of every redacted message of the request.
    public init(_ originals: [String: String]) { self.originals = originals }

    public mutating func push(_ chunk: String) -> String {
        if originals.isEmpty || (held.isEmpty && !chunk.utf8.contains(UInt8(ascii: "["))) { return chunk }
        held += chunk.utf8
        var keep = held.count
        if let open = held.suffix(Placeholder.longest).lastIndex(of: UInt8(ascii: "[")), Self.mayContinue(held[open...].dropFirst()) { keep = open }
        defer { held.removeFirst(keep) }
        return restored(held[..<keep])
    }
    /// What was held back, when the answer ends.
    public mutating func flush() -> String { defer { held = [] }; return restored(held[...]) }

    public func restore(_ text: String) -> String { originals.isEmpty || !text.utf8.contains(UInt8(ascii: "[")) ? text : restored(Array(text.utf8)[...]) }
    public func restore(_ value: JSONValue) -> JSONValue {
        if originals.isEmpty { return value }
        switch value {
        case .string(let text): return .string(restore(text))
        case .array(let items): return .array(items.map(restore))
        case .object(let object): return .object(object.mapValues(restore))
        default: return value
        }
    }

    /// Markdown writers escape the underscore: `[EMAIL\_1]`.
    private static func mayContinue(_ tail: ArraySlice<UInt8>) -> Bool {
        tail.allSatisfy { (65...90).contains($0) || (48...57).contains($0) || $0 == UInt8(ascii: "_") || $0 == UInt8(ascii: "\\") }
    }
    /// One pass from left to right that never looks again at what it wrote: an original may itself
    /// look like a placeholder.
    private func restored(_ bytes: ArraySlice<UInt8>) -> String {
        var out: [UInt8] = [], i = bytes.startIndex
        out.reserveCapacity(bytes.count)
        while i < bytes.endIndex {
            if bytes[i] == UInt8(ascii: "["), let close = bytes[i...].prefix(Placeholder.longest).firstIndex(of: UInt8(ascii: "]")) {
                let name = String(decoding: bytes[i...close].filter { $0 != UInt8(ascii: "\\") }, as: UTF8.self)
                if let value = originals[name] { out += value.utf8; i = close + 1; continue }
            }
            out.append(bytes[i]); i += 1
        }
        return String(decoding: out, as: UTF8.self)
    }
}
