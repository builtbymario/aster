import AsterKit
import Foundation

/// Hides personal data in everything that leaves the Mac. The gate gives the same value the same
/// placeholder every time, so equal history gives equal bytes. AsterPolicy's `StreamRestorer` undoes it.
actor OutgoingRedactor {
    private let gate: any PolicyGate
    private var known: [String: String] = [:]
    private(set) var originals: [String: String] = [:]
    init(gate: any PolicyGate) { self.gate = gate }

    func redact(_ text: String) async -> String {
        guard !text.isEmpty else { return text }
        if let done = known[text] { return done }
        let redaction = await gate.redact(text)
        originals.merge(redaction.replacements) { $1 }
        known[text] = redaction.text
        return redaction.text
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
