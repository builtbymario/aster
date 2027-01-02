import AsterKit
import Foundation

/// Hides personal data in everything that leaves the Mac. The gate gives the same value the same
/// placeholder every time, so equal history gives equal bytes. AsterPolicy's `StreamRestorer` undoes it.
actor OutgoingRedactor {
    private let gate: any PolicyGate
    private var known: [String: String] = [:], files: [Blob: Blob] = [:]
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

    private func redact(_ blob: Blob) async -> Blob {
        if let done = files[blob] { return done }
        let redaction: FileRedaction = await gate.redact(blob)
        originals.merge(redaction.replacements) { $1 }
        files[blob] = redaction.file
        return redaction.file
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
        case .toolResult(var result):
            result.output = await redact(result.output)
            let images = result.images
            result.images = []
            for image in images {
                let shown = await redact(image)
                if let text = shown.text { result.output += "\n" + text } else { result.images.append(shown) }
            }
            return .toolResult(result)
        case .file(let blob), .image(let blob):
            let shown = await redact(blob)
            guard shown.mimeType != blob.mimeType, let text = shown.text else { return part.replacing(shown) }
            return .text(Prompts.external(text, source: blob.name))
        // Signed blocks go back unchanged.
        case .citation, .opaque: return part
        }
    }
}

private extension ContentPart {
    func replacing(_ blob: Blob) -> ContentPart { if case .image = self { .image(blob) } else { .file(blob) } }
}
