import AsterKit
import Foundation

/// Keeps the full text of long results out of the conversation, where the model can read more of it.
actor OutputArchive {
    struct Entry: Codable, Sendable { var call: String; var bytes: Int }
    static let index = "agent.outputs"
    static let perConversation = 60, maximumBytes = 4_000_000
    private let store: any WorkspaceStore
    private var entries: [String: [Entry]]?
    init(store: any WorkspaceStore) { self.store = store }

    private static func key(_ conversation: String, _ call: String) -> String { "agent.output." + conversation + "." + call }
    private func table() async throws -> [String: [Entry]] {
        if let entries { return entries }
        let loaded = try await store.value([String: [Entry]].self, for: Self.index) ?? [:]
        if entries == nil { entries = loaded }
        return entries ?? loaded
    }

    /// The text for the conversation: the same when it is short, or its beginning and end with how to read the rest.
    func shorten(_ text: String, call: ToolCall, conversation: UUID, limit: Int) async throws -> String {
        let size = text.utf8.count
        guard size > limit else { return text }
        let owner = conversation.uuidString
        try await store.set(size > Self.maximumBytes ? String(text.slice(from: 0, count: Self.maximumBytes)) : text, for: Self.key(owner, call.id))
        var kept = try await table()[owner] ?? []
        kept.removeAll { $0.call == call.id }
        kept.append(Entry(call: call.id, bytes: size))
        while kept.count > Self.perConversation { try await store.set(String?.none, for: Self.key(owner, kept.removeFirst().call)) }
        entries?[owner] = kept
        try await store.set(entries, for: Self.index)
        let head = limit * 3 / 4, tail = limit / 4
        return text.slice(from: 0, count: head) + "\n\n[… \(size - head - tail) of \(size) characters not shown. Read more with \(ReadOutputTool.name): id \"\(call.id)\", from \(head), or find a word …]\n\n" + text.slice(from: size - tail, count: tail)
    }
    func text(call: String, conversation: UUID) async throws -> String? {
        try await store.value(String.self, for: Self.key(conversation.uuidString, call))
    }
    func forget(_ conversation: String) async throws {
        guard let old = try await table()[conversation] else { return }
        entries?[conversation] = nil
        for entry in old { try await store.set(String?.none, for: Self.key(conversation, entry.call)) }
        try await store.set(entries, for: Self.index)
    }
    /// Drops what belongs to conversations the person deleted.
    func prune() async throws {
        for conversation in try await table().keys {
            guard let id = UUID(uuidString: conversation), try await store.conversation(id) == nil else { continue }
            try await forget(conversation)
        }
    }
}

struct ReadOutputTool: AgentTool {
    static let name = "read_tool_output"
    let archive: OutputArchive
    let spec = ToolSpec(name: name, description: "Reads more of a long tool result that was shortened in this conversation: a part from a position, or the places where a word appears.", parameters: [
        "type": "object", "additionalProperties": false, "required": ["id"],
        "properties": [
            "id": ["type": "string", "description": "The id given where the result was cut."],
            "from": ["type": "integer", "description": "Position to start reading from. 0 by default."],
            "find": ["type": "string", "description": "Text to look for instead of reading from a position."],
        ],
    ], effect: .readLocal)
    func describe(_ arguments: JSONValue) -> String { L("Leer más de un resultado") }

    func run(_ arguments: JSONValue, context: ToolContext) async throws -> ToolOutput {
        guard let id = arguments["id"]?.string, let text = try await archive.text(call: id, conversation: context.conversation) else {
            throw AsterError(.notFound, L("Ese resultado ya no está guardado. Vuelve a pedirlo con su herramienta."))
        }
        let size = text.utf8.count, page = 12_000
        if let word = arguments["find"]?.string, !word.isEmpty { return ToolOutput(Self.matches(of: word, in: text)) }
        let from = min(max(0, arguments["from"]?.int ?? 0), size), end = min(size, from + page)
        return ToolOutput(text.slice(from: from, count: page) + (end < size ? "\n\n[Up to \(end) of \(size); continue from \(end)]" : "\n\n[End]"))
    }
    private static func matches(of word: String, in text: String) -> String {
        var found: [String] = [], start = text.startIndex
        while found.count < 20, let range = text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive], range: start..<text.endIndex) {
            let position = text.utf8.distance(from: text.startIndex, to: range.lowerBound)
            found.append("At \(position): …" + text.slice(from: position - 200, count: 500).replacingOccurrences(of: "\n", with: " ") + "…")
            start = range.upperBound
        }
        return found.isEmpty ? "No matches." : found.joined(separator: "\n\n")
    }
}
