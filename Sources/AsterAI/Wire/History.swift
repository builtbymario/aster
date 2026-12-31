import AsterKit
import Foundation

/// Leaves a stored conversation in the shape every provider accepts: turns that alternate, each call
/// followed by its result, and nothing the model cannot read. Equal input gives equal output, so
/// prompt caches keep working.
struct History {
    enum Turn: Sendable {
        /// Text, images and files.
        case user([ContentPart])
        /// Text, tool calls and this provider's own blocks, in order.
        case assistant([ContentPart])
        /// One result per call of the turn before, in the order of the calls.
        case results([ToolResult])
    }
    struct Rules {
        /// The connection's id: only its own opaque blocks go back.
        var provider: String
        var model: String
        var record: ModelRecord?
        var callIDs = CallIDStyle.standard
        var readsPDF = true
        /// Keep an assistant turn at the end, to go on with it.
        var continues = false
        var seesImages: Bool { record.map { !$0.isDescribed || $0.info.capabilities.contains(.vision) } ?? true }
    }
    static let interrupted = "The tool did not finish: the work was interrupted before it answered."
    private let rules: Rules
    private var turns: [Turn] = []
    /// Calls that wait for their result: original id → where it goes, newest last.
    private var waiting: [String: [(turn: Int, slot: Int)]] = [:]
    private var usedIDs: Set<String> = []

    static func prepare(_ messages: [ChatMessage], _ rules: Rules) throws -> [Turn] {
        var history = History(rules: rules)
        for message in messages { history.add(message) }
        return try history.closed()
    }
    private init(rules: Rules) { self.rules = rules }

    private mutating func add(_ message: ChatMessage) {
        for result in message.toolResults { fill(result) }
        switch message.role {
        case .user, .tool: addUser(message.parts.compactMap(readable))
        case .assistant: addAssistant(message)
        }
    }

    private mutating func addUser(_ parts: [ContentPart]) {
        guard !parts.isEmpty else { return }
        if case .user(let earlier)? = turns.last { turns[turns.count - 1] = .user(earlier + parts) } else { turns.append(.user(parts)) }
    }

    private mutating func addAssistant(_ message: ChatMessage) {
        // Signed reasoning belongs to the model that wrote it.
        let isSameModel = message.model.map { $0.provider == rules.provider && $0.model == rules.model } ?? true
        var parts: [ContentPart] = [], calls: [ToolCall] = [], originals: [String] = [], isVisible = false
        for part in message.parts {
            switch part {
            case .text(let text) where !text.allSatisfy(\.isWhitespace): parts.append(part); isVisible = true
            case .toolCall(var call):
                originals.append(call.id)
                call.id = identifier(call.id)
                calls.append(call); parts.append(.toolCall(call)); isVisible = true
            case .opaque(rules.provider, _) where isSameModel: parts.append(part)
            default: break
            }
        }
        guard isVisible || (rules.continues && !parts.isEmpty) else { return }
        if case .assistant(let earlier)? = turns.last { turns[turns.count - 1] = .assistant(earlier + parts) } else { turns.append(.assistant(parts)) }
        guard !calls.isEmpty else { return }
        for (slot, original) in originals.enumerated() { waiting[original, default: []].append((turns.count, slot)) }
        turns.append(.results(calls.map { ToolResult(callID: $0.id, name: $0.name, output: Self.interrupted, isError: true) }))
    }

    /// Puts a result next to its call, even when it was stored later. Results nobody asked for are dropped.
    private mutating func fill(_ result: ToolResult) {
        guard let place = waiting[result.callID]?.popLast(), case .results(var results) = turns[place.turn] else { return }
        var result = result
        result.callID = results[place.slot].callID
        result.name = results[place.slot].name
        let images = result.images.filter { rules.seesImages && Self.imageTypes.contains($0.mimeType.lowercased()) }
        if images.count < result.images.count { result.output += "\n" + Self.omitted("\(result.images.count - images.count) image(s)") }
        result.images = images
        results[place.slot] = result
        turns[place.turn] = .results(results)
    }

    private mutating func closed() throws -> [Turn] {
        guard !turns.isEmpty else { throw AsterError(.invalidInput, L("No hay nada que enviar. Escribe un mensaje.")) }
        if case .assistant = turns[0] { turns.insert(.user([.text("(The conversation starts here.)")]), at: 0) }
        if case .assistant? = turns.last, !rules.continues { turns.append(.user([.text("Continue.")])) }
        return turns
    }

    // MARK: Parts

    static let imageTypes: Set<String> = ["image/jpeg", "image/png", "image/gif", "image/webp"]
    private static func omitted(_ what: String) -> String { "[\(what) left out: this model cannot read it.]" }

    private func readable(_ part: ContentPart) -> ContentPart? {
        switch part {
        case .text(let text): return text.allSatisfy(\.isWhitespace) ? nil : part
        case .image(let blob):
            return rules.seesImages && Self.imageTypes.contains(blob.mimeType.lowercased()) ? part : .text(Self.omitted("Image " + blob.name))
        case .file(let blob):
            if Self.imageTypes.contains(blob.mimeType.lowercased()) { return readable(.image(blob)) }
            if let text = Self.text(of: blob) { return .text("<file name=\"\(blob.name.replacingOccurrences(of: "\"", with: "'"))\">\n\(text)\n</file>") }
            return blob.mimeType == "application/pdf" && rules.readsPDF ? part : .text(Self.omitted("File \(blob.name) (\(blob.mimeType))"))
        case .reasoning, .toolCall, .toolResult, .citation, .opaque: return nil
        }
    }
    private static let textTypes: Set<String> = ["application/json", "application/xml", "application/yaml", "application/x-yaml", "application/toml", "application/javascript",
                                                 "application/x-sh", "application/sql", "application/x-ndjson", "application/rtf", "image/svg+xml"]
    static func text(of blob: Blob) -> String? {
        let type = blob.mimeType.lowercased()
        let isUnknown = type.isEmpty || type == "application/octet-stream"
        guard type.hasPrefix("text/") || textTypes.contains(type) || isUnknown else { return nil }
        if isUnknown, blob.data.contains(0) { return nil }
        return String(data: blob.data, encoding: .utf8) ?? (isUnknown ? nil : String(data: blob.data, encoding: .isoLatin1))
    }

    // MARK: Call ids

    /// Vendors disagree on what an id may contain, and some servers repeat "call_0" in every turn.
    private mutating func identifier(_ original: String) -> String {
        let base = Self.identifier(original, style: rules.callIDs)
        var candidate = base, attempt = 1
        while !usedIDs.insert(candidate).inserted {
            attempt += 1
            candidate = Self.identifier("\(original)#\(attempt)", style: rules.callIDs)
        }
        return candidate
    }
    static func identifier(_ original: String, style: CallIDStyle) -> String {
        let bytes = original.utf8
        func isAlphanumeric(_ byte: UInt8) -> Bool { (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) }
        switch style {
        case .standard:
            let isValid = (1...64).contains(bytes.count) && bytes.allSatisfy { isAlphanumeric($0) || $0 == UInt8(ascii: "_") || $0 == UInt8(ascii: "-") }
            return isValid ? original : "call_" + SHA256.hex(bytes).prefix(24)
        case .nineAlphanumerics:
            return bytes.count == 9 && bytes.allSatisfy(isAlphanumeric) ? original : String(SHA256.hex(bytes).prefix(9))
        }
    }
}

extension ToolCall {
    /// Arguments as the object every API requires in a stored call.
    var sentArguments: JSONValue {
        if case .object = arguments { return arguments }
        return ["invalid_json": arguments.string.map { .string($0) } ?? arguments]
    }
}
extension Blob {
    var base64: String { data.base64EncodedString() }
    var dataURL: String { "data:\(mimeType.lowercased());base64,\(base64)" }
}
extension ToolResult {
    /// Never empty: several APIs reject an empty result.
    var sentText: String { output.isEmpty ? "(no output)" : output }
}
