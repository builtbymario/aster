import AsterKit
import Foundation

/// How the parts of a message are stored. The joined text goes in its own column, where search reads
/// it; most messages are a single text and need nothing else. The rest is compact JSON in which each
/// text part is only its length, and large attachments are references to the `blobs` table.
enum MessageCodec {
    static let inlineLimit = 32 << 10

    struct Encoded {
        var text: String
        var parts: Data?
        var blobs: [Data: Data] = [:]
    }

    private struct Attachment: Codable {
        var n: String
        var m: String
        var d: Data?
        /// SHA-256 of a large attachment.
        var h: Data?
    }
    private struct Result: Codable { var c: String; var n: String; var o: String; var i: [Attachment]?; var e: Bool? }
    private struct Call: Codable { var i: String; var n: String; var a: JSONValue }
    private struct Part: Codable {
        /// UTF-8 length of a piece of the text column.
        var t: Int?
        var reasoning: String?
        var image: Attachment?
        var file: Attachment?
        var call: Call?
        var result: Result?
        var cite: Citation?
        var provider: String?
        var opaque: JSONValue?
    }

    static func encode(_ parts: [ContentPart]) throws -> Encoded {
        if parts.count == 1, case .text(let text) = parts[0] { return Encoded(text: text, parts: nil) }
        var encoded = Encoded(text: "", parts: nil)
        func attach(_ blob: Blob) -> Attachment {
            guard blob.data.count > inlineLimit else { return Attachment(n: blob.name, m: blob.mimeType, d: blob.data) }
            let hash = Data(SHA256.hash(blob.data))
            encoded.blobs[hash] = blob.data
            return Attachment(n: blob.name, m: blob.mimeType, h: hash)
        }
        let stored = parts.map { part -> Part in
            switch part {
            case .text(let text): encoded.text += text; return Part(t: text.utf8.count)
            case .reasoning(let text): return Part(reasoning: text)
            case .image(let blob): return Part(image: attach(blob))
            case .file(let blob): return Part(file: attach(blob))
            case .toolCall(let call): return Part(call: Call(i: call.id, n: call.name, a: call.arguments))
            case .toolResult(let r): return Part(result: Result(c: r.callID, n: r.name, o: r.output, i: r.images.isEmpty ? nil : r.images.map(attach), e: r.isError ? true : nil))
            case .citation(let citation): return Part(cite: citation)
            case .opaque(let provider, let value): return Part(provider: provider, opaque: value)
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        encoded.parts = try encoder.encode(stored)
        return encoded
    }

    /// `blob` finds a large attachment by its hash. Damaged data falls back to the plain text.
    static func decode(text: String, parts: Data?, blob: (Data) throws -> Data?) rethrows -> [ContentPart] {
        guard let parts else { return [.text(text)] }
        guard let stored = try? JSONDecoder().decode([Part].self, from: parts) else { return text.isEmpty ? [] : [.text(text)] }
        func attachment(_ a: Attachment) throws -> Blob { Blob(name: a.n, mimeType: a.m, data: try a.d ?? a.h.flatMap(blob) ?? Data()) }
        let bytes = text.utf8
        var position = bytes.startIndex
        return try stored.compactMap { part in
            if let length = part.t {
                let end = bytes.index(position, offsetBy: length, limitedBy: bytes.endIndex) ?? bytes.endIndex
                defer { position = end }
                return .text(String(text[position..<end]))
            }
            if let reasoning = part.reasoning { return .reasoning(reasoning) }
            if let image = part.image { return .image(try attachment(image)) }
            if let file = part.file { return .file(try attachment(file)) }
            if let call = part.call { return .toolCall(ToolCall(id: call.i, name: call.n, arguments: call.a)) }
            if let r = part.result { return .toolResult(ToolResult(callID: r.c, name: r.n, output: r.o, images: try (r.i ?? []).map(attachment), isError: r.e ?? false)) }
            if let citation = part.cite { return .citation(citation) }
            if let provider = part.provider { return .opaque(provider: provider, part.opaque ?? .null) }
            return nil
        }
    }
}
