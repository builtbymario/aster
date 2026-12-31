import AsterKit
import Foundation

/// A complete workspace in memory: benchmarks measure the engine without the disk, and tests use it.
actor MemoryWorkspace: WorkspaceStore {
    private var conversationsByID: [UUID: Conversation] = [:]
    private var messagesByConversation: [UUID: [ChatMessage]] = [:]
    private var projectsByID: [UUID: Project] = [:]
    private var memoriesByID: [UUID: Memory] = [:]
    private var tasksByID: [UUID: TaskItem] = [:]
    private var responsibilitiesByID: [UUID: Responsibility] = [:]
    private var cards: [FeedCard] = []
    private var runsByID: [UUID: RunRecord] = [:]
    private var usageRecords: [UsageRecord] = []
    private var values: [String: Data] = [:]

    init() {}

    nonisolated func changes() -> AsyncStream<StoreChange> { AsyncStream { $0.finish() } }

    func conversations(kind: ConversationKind?, project: UUID?, archived: Bool, limit: Int, before: Date?) -> [Conversation] {
        let matching = conversationsByID.values.filter {
            (kind == nil || $0.kind == kind) && (project == nil || $0.project == project) && $0.archived == archived && $0.updated < (before ?? .distantFuture)
        }
        return Array(matching.sorted { $0.updated > $1.updated }.prefix(limit))
    }
    func conversation(_ id: UUID) -> Conversation? { conversationsByID[id] }
    func save(_ conversation: Conversation) { conversationsByID[conversation.id] = conversation }
    func deleteConversation(_ id: UUID) { conversationsByID[id] = nil; messagesByConversation[id] = nil }

    func messages(in conversation: UUID, limit: Int, before: Date?) -> [ChatMessage] {
        let all = messagesByConversation[conversation] ?? []
        guard let before else { return Array(all.suffix(limit)) }
        return Array(all.filter { $0.date < before }.suffix(limit))
    }
    func save(_ message: ChatMessage, in conversation: UUID) {
        var all = messagesByConversation.removeValue(forKey: conversation) ?? []
        if let index = all.lastIndex(where: { $0.id == message.id }) { all[index] = message } else {
            all.insert(message, at: (all.lastIndex { $0.date <= message.date }).map { $0 + 1 } ?? 0)
        }
        messagesByConversation[conversation] = all
        conversationsByID[conversation]?.updated = message.date
    }
    func deleteMessages(_ ids: [UUID], in conversation: UUID) { messagesByConversation[conversation]?.removeAll { ids.contains($0.id) } }

    func projects(archived: Bool) -> [Project] { projectsByID.values.filter { $0.archived == archived }.sorted { $0.created > $1.created } }
    func save(_ project: Project) { projectsByID[project.id] = project }
    func deleteProject(_ id: UUID) { projectsByID[id] = nil }

    func memories(project: UUID?) -> [Memory] { memoriesByID.values.filter { $0.project == nil || $0.project == project }.sorted { $0.updated > $1.updated } }
    func memories(matching text: String, project: UUID?, limit: Int) -> [Memory] {
        let words = Set(text.folded.split(separator: " ").filter { $0.count > 3 })
        let scored = memories(project: project).map { ($0, words.intersection($0.text.folded.split(separator: " ")).count) }.filter { $0.1 > 0 }
        return Array(scored.sorted { $0.1 > $1.1 }.map(\.0).prefix(limit))
    }
    func save(_ memory: Memory) { memoriesByID[memory.id] = memory }
    func deleteMemory(_ id: UUID) { memoriesByID[id] = nil }

    func tasks(project: UUID?, includeDone: Bool) -> [TaskItem] {
        tasksByID.values.filter { (project == nil || $0.project == project) && (includeDone || !$0.done) }.sorted { $0.created > $1.created }
    }
    func save(_ task: TaskItem) { tasksByID[task.id] = task }
    func deleteTask(_ id: UUID) { tasksByID[id] = nil }

    func responsibilities() -> [Responsibility] { responsibilitiesByID.values.sorted { $0.created > $1.created } }
    func save(_ responsibility: Responsibility) { responsibilitiesByID[responsibility.id] = responsibility }
    func deleteResponsibility(_ id: UUID) { responsibilitiesByID[id] = nil }

    func feed(state: FeedCard.State?, limit: Int) -> [FeedCard] { Array(cards.filter { state == nil || $0.state == state }.sorted { $0.created > $1.created }.prefix(limit)) }
    func save(_ card: FeedCard) -> Bool {
        let repeated = cards.contains { $0.id != card.id && $0.fingerprint == card.fingerprint && ($0.state == .open || card.created.timeIntervalSince($0.created) < 86_400) }
        if repeated { return false }
        cards.removeAll { $0.id == card.id }
        cards.append(card)
        return true
    }

    func runs(feature: String?, limit: Int, before: Date?) -> [RunRecord] {
        Array(runsByID.values.filter { (feature == nil || $0.feature == feature) && $0.started < (before ?? .distantFuture) }.sorted { $0.started > $1.started }.prefix(limit))
    }
    func save(_ run: RunRecord) { runsByID[run.id] = run }

    func record(_ usage: UsageRecord) { usageRecords.append(usage) }
    func usage(from: Date, to: Date, by: UsageGrouping) -> [UsageTotal] {
        let groups = Dictionary(grouping: usageRecords.filter { $0.date >= from && $0.date <= to }) { record -> String in
            switch by {
            case .day: String(record.date.ISO8601Format().prefix(10))
            case .model: record.ref.description
            case .provider: record.ref.provider
            case .feature: record.context.feature
            case .project: record.context.project?.uuidString ?? ""
            }
        }
        return groups.map { key, records in
            UsageTotal(key: key, requests: records.count, usage: records.reduce(TokenUsage()) { $0 + $1.usage }, cost: records.reduce(0) { $0 + ($1.cost ?? 0) })
        }.sorted { $0.key < $1.key }
    }

    func search(_ text: String, limit: Int) -> [SearchHit] {
        let needle = text.folded
        let hits = messagesByConversation.flatMap { conversation, messages -> [SearchHit] in
            let title = conversationsByID[conversation]?.title ?? ""
            return messages.filter { $0.text.folded.contains(needle) }.map {
                SearchHit(kind: .message, id: $0.id, conversation: conversation, title: title, snippet: $0.text.shortened(to: 160), date: $0.date)
            }
        }
        return Array(hits.sorted { $0.date > $1.date }.prefix(limit))
    }

    func value<T: Codable & Sendable>(_ type: T.Type, for key: String) throws -> T? { try values[key].map { try JSONDecoder().decode(type, from: $0) } }
    func set<T: Codable & Sendable>(_ value: T?, for key: String) throws { values[key] = try value.map { try JSONEncoder().encode($0) } }
    /// The keys in use, to check that nothing is left behind.
    var keys: [String] { values.keys.sorted() }
}
