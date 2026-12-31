import AsterKit
import Foundation

/// Builds what a model reads. The long, stable part goes first (identity, project, tools by name,
/// history as it was sent) and what changes travels inside each message, so provider caches keep working.
public struct ContextBuilder: Sendable {
    let store: any WorkspaceStore
    let now: @Sendable () -> Date
    var timeZone = TimeZone.current

    public init(store: any WorkspaceStore, now: @escaping @Sendable () -> Date = { Date() }) { self.store = store; self.now = now }

    func instructions(for conversation: Conversation, turn: String) async throws -> String {
        Prompts.instructions(project: try await project(conversation.project), turn: turn)
    }
    private func project(_ id: UUID?) async throws -> Project? {
        guard let id else { return nil }
        if let project = try await store.projects(archived: false).first(where: { $0.id == id }) { return project }
        return try await store.projects(archived: true).first { $0.id == id }
    }

    /// The date, the memories and tasks that matter for a message and were not said before, and what a skill adds.
    func note(for message: ChatMessage, in conversation: Conversation, history: [ChatMessage], addition: String?, tasks showTasks: Bool) async throws -> ContentPart {
        let earlier = history.flatMap(\.parts).compactMap { part -> JSONValue? in part.noteText == nil ? nil : part.payload }
        let said = Set(earlier.flatMap { $0["memories"]?.array ?? [] }.compactMap(\.string))
        var lines = ["Now: " + stamp(now())]

        let memories = try await relevant(to: message.text, project: conversation.project, first: earlier.isEmpty).filter { !said.contains(Self.version($0)) }
        if !memories.isEmpty { lines.append("What you remember about the person and their work:\n" + memories.map { "- " + $0.text.shortened(to: 600) }.joined(separator: "\n")) }

        var tasksKey = earlier.last { $0["tasks"] != nil }?["tasks"]?.string
        if showTasks {
            let open = try await store.tasks(project: conversation.project, includeDone: false)
                .sorted { ($0.due ?? .distantFuture, $0.created) < ($1.due ?? .distantFuture, $1.created) }.prefix(12)
            let list = open.map { "- " + $0.title.shortened(to: 200) + ($0.due.map { " (due " + stamp($0) + ")" } ?? "") }.joined(separator: "\n")
            let key = SHA256.hex(list.utf8)
            if key != tasksKey, !(list.isEmpty && tasksKey == nil) {
                lines.append(list.isEmpty ? "There are no open tasks now." : "Open tasks:\n" + list)
                tasksKey = key
            }
        }
        if let addition, !addition.trimmed.isEmpty { lines.append("For this message, the person chose these instructions:\n" + addition.trimmed) }

        var payload: [String: JSONValue] = ["text": .string(lines.joined(separator: "\n\n")), "memories": .array(memories.map { .string(Self.version($0)) })]
        payload["tasks"] = tasksKey.map { .string($0) }
        return .opaque(provider: ContentPart.noteProvider, .object(payload))
    }

    private func relevant(to text: String, project: UUID?, first: Bool) async throws -> [Memory] {
        guard first else { return try await store.memories(matching: text, project: project, limit: 6) }
        let all = try await store.memories(project: project)
        if all.count <= 24 { return all.sorted { $0.created < $1.created } }
        let matching = try await store.memories(matching: text, project: project, limit: 12)
        let chosen = Set(matching.map(\.id))
        return matching + all.filter { $0.source == .user && !chosen.contains($0.id) }.prefix(12)
    }
    /// Changes when the memory does, so a corrected one is said again.
    private static func version(_ memory: Memory) -> String { memory.id.uuidString + "@\(Int(memory.updated.timeIntervalSince1970))" }

    private func stamp(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let part = calendar.dateComponents([.year, .month, .day, .hour, .minute, .weekday], from: date)
        func two(_ value: Int?) -> String { (value ?? 0) < 10 ? "0\(value ?? 0)" : "\(value ?? 0)" }
        let days = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
        return "\(days[((part.weekday ?? 1) - 1) % 7]) \(part.year ?? 0)-\(two(part.month))-\(two(part.day)) \(two(part.hour)):\(two(part.minute)) \(timeZone.identifier)"
    }

    /// The last resort when a request still does not fit: shortens the longest results, oldest first.
    static func fit(_ messages: [ChatMessage], tokens limit: Int) -> [ChatMessage] {
        var output = messages, total = Tokens.estimate(messages)
        for size in [4_000, 1_000, 200] where total > limit {
            for index in output.indices where total > limit {
                let before = Tokens.estimate(output[index])
                output[index].parts = output[index].parts.map { part in
                    guard case .toolResult(var result) = part, result.output.utf8.count > size else { return part }
                    result.output = result.output.slice(from: 0, count: size) + "\n[… shortened to fit; read it again if you need more]"
                        + (result.output.hasSuffix("</external_data>") ? "\n</external_data>" : "")
                    return .toolResult(result)
                }
                total += Tokens.estimate(output[index]) - before
            }
        }
        return output
    }
}

private extension ContentPart {
    var payload: JSONValue? { if case .opaque(_, let value) = self { return value }; return nil }
}
