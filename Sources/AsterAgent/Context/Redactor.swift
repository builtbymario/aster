import AsterKit
import Foundation

/// Hides personal data before it leaves the Mac and puts it back in what the model answers.
/// The gate numbers placeholders per text; here every text of a conversation shares one numbering, so
/// "[EMAIL_1]" always means the same address and equal history gives equal bytes.
actor Redactor {
    private let gate: any PolicyGate
    private var known: [String: String] = [:]
    private var placeholders: [String: String] = [:]
    private var counters: [String: Int] = [:]
    private(set) var originals: [String: String] = [:]
    init(gate: any PolicyGate) { self.gate = gate }

    func redact(_ text: String) async -> String {
        guard !text.isEmpty else { return text }
        if let done = known[text] { return done }
        let redaction = await gate.redact(text)
        let result = redaction.replacements.isEmpty ? redaction.text : renamed(redaction)
        known[text] = result
        return result
    }

    private func renamed(_ redaction: Redaction) -> String {
        let order = redaction.replacements.compactMap { key, original in redaction.text.range(of: key).map { ($0.lowerBound, key, original) } }.sorted { $0.0 < $1.0 }
        let shared = order.map { ($0.1, placeholder(for: $0.2, like: $0.1)) }
        guard shared.contains(where: { $0.0 != $0.1 }) else { return redaction.text }
        // Through marks first, so that swapping [EMAIL_1] and [EMAIL_2] does not merge them.
        let marked = shared.enumerated().reduce(redaction.text) { $0.replacingOccurrences(of: $1.element.0, with: "\u{0}\($1.offset)\u{0}") }
        return shared.enumerated().reduce(marked) { $0.replacingOccurrences(of: "\u{0}\($1.offset)\u{0}", with: $1.element.1) }
    }
    private func placeholder(for original: String, like key: String) -> String {
        if let used = placeholders[original] { return used }
        let kind = String(key.filter(\.isLetter))
        counters[kind, default: 0] += 1
        let name = "[" + (kind.isEmpty ? "DATA" : kind) + "_\(counters[kind, default: 1])]"
        placeholders[original] = name; originals[name] = original
        return name
    }

    func redact(_ value: JSONValue) async -> JSONValue {
        switch value {
        case .string(let text): return .string(await redact(text))
        case .int, .double:
            // A card or document number may come as a number.
            let text = value.text(), hidden = await redact(text)
            return hidden == text ? value : .string(hidden)
        case .array(let items):
            var output: [JSONValue] = []
            for item in items { output.append(await redact(item)) }
            return .array(output)
        case .object(let object):
            var output = object
            for (key, item) in object.sorted(by: { $0.key < $1.key }) { output[key] = await redact(item) }
            return .object(output)
        default: return value
        }
    }
    func redact(_ messages: [ChatMessage]) async -> [ChatMessage] {
        var output = messages
        for index in output.indices {
            for part in output[index].parts.indices { output[index].parts[part] = await redact(output[index].parts[part]) }
        }
        return output
    }
    private func redact(_ part: ContentPart) async -> ContentPart {
        switch part {
        case .text(let text): return .text(await redact(text))
        case .reasoning(let text): return .reasoning(await redact(text))
        case .toolCall(var call): call.arguments = await redact(call.arguments); return .toolCall(call)
        case .toolResult(var result): result.output = await redact(result.output); return .toolResult(result)
        case .file(var blob):
            guard blob.mimeType.hasPrefix("text/") || blob.mimeType == "application/json", let text = String(data: blob.data, encoding: .utf8) else { return part }
            blob.data = Data(await redact(text).utf8)
            return .file(blob)
        // Signed blocks go back unchanged; pictures cannot be searched here.
        case .image, .citation, .opaque: return part
        }
    }
}

/// Puts the originals back while text streams in, holding only what may be half a placeholder.
struct StreamRestorer: Sendable {
    private let originals: [String: String]
    private let longest: Int
    private var held = ""
    init(_ originals: [String: String]) { self.originals = originals; longest = originals.keys.map(\.utf8.count).max() ?? 0 }

    mutating func push(_ text: String) -> String {
        guard longest > 0 else { return text }
        if held.isEmpty, !text.utf8.contains(UInt8(ascii: "[")) { return text }
        held += text
        guard let open = held.lastIndex(of: "["), !held[open...].contains("]"), held[open...].utf8.count < longest else { return flush() }
        let ready = restore(String(held[..<open]))
        held = String(held[open...])
        return ready
    }
    mutating func flush() -> String { defer { held = "" }; return restore(held) }

    func restore(_ text: String) -> String {
        guard longest > 0, text.utf8.contains(UInt8(ascii: "[")) else { return text }
        return originals.reduce(text) { $0.replacingOccurrences(of: $1.key, with: $1.value) }
    }
    func restore(_ value: JSONValue) -> JSONValue {
        guard longest > 0 else { return value }
        switch value {
        case .string(let text): return .string(restore(text))
        case .array(let items): return .array(items.map(restore))
        case .object(let object): return .object(object.mapValues(restore))
        default: return value
        }
    }
}
