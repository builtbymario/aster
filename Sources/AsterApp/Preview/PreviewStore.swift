import AsterKit
import Foundation

/// A workspace in memory for `--demo`, the screenshots and the tests. Nothing is written to disk.
actor PreviewStore: WorkspaceStore {
    private nonisolated let hub = Broadcast<StoreChange>()
    private var talks: [UUID: Conversation] = [:]
    private var texts: [UUID: [ChatMessage]] = [:]
    private var folders: [UUID: Project] = [:]
    private var notes: [UUID: Memory] = [:]
    private var todo: [UUID: TaskItem] = [:]
    private var cares: [UUID: Responsibility] = [:]
    private var cards: [UUID: FeedCard] = [:]
    private var records: [UUID: RunRecord] = [:]
    private var spent: [UsageRecord] = []
    private var values: [String: Data] = [:]

    nonisolated func changes() -> AsyncStream<StoreChange> { hub.stream() }

    /// Fills the workspace at once, without announcing each row.
    func seed(_ sample: PreviewData.Workspace) {
        for (talk, messages) in sample.conversations { talks[talk.id] = talk; texts[talk.id] = messages }
        for project in sample.projects { folders[project.id] = project }
        for memory in sample.memories { notes[memory.id] = memory }
        for task in sample.tasks { todo[task.id] = task }
        for responsibility in sample.responsibilities { cares[responsibility.id] = responsibility }
        for card in sample.feed { cards[card.id] = card }
        for run in sample.runs { records[run.id] = run }
        spent = sample.usage
    }

    func conversations(kind: ConversationKind?, project: UUID?, archived: Bool, limit: Int, before: Date?) -> [Conversation] {
        let end = before ?? .distantFuture
        return Array(talks.values.filter { (kind == nil || $0.kind == kind) && (project == nil || $0.project == project) && $0.archived == archived && $0.updated < end }
            .sorted { $0.updated > $1.updated }.prefix(limit))
    }
    func conversation(_ id: UUID) -> Conversation? { talks[id] }
    func save(_ conversation: Conversation) { talks[conversation.id] = conversation; hub.send(.conversation(conversation.id)) }
    func deleteConversation(_ id: UUID) { talks[id] = nil; texts[id] = nil; hub.send(.conversation(id)) }

    func messages(in conversation: UUID, limit: Int, before: Date?) -> [ChatMessage] {
        let all = texts[conversation] ?? []
        return Array((before.map { b in Array(all.prefix { $0.date < b }) } ?? all).suffix(limit))
    }
    func save(_ message: ChatMessage, in conversation: UUID) {
        var all = texts[conversation] ?? []
        if let index = all.lastIndex(where: { $0.id == message.id }) { all[index] = message } else { all.append(message) }
        texts[conversation] = all
        talks[conversation]?.updated = Date()
        hub.send(.messages(conversation))
    }
    func deleteMessages(_ ids: [UUID], in conversation: UUID) { texts[conversation]?.removeAll { ids.contains($0.id) }; hub.send(.messages(conversation)) }

    func projects(archived: Bool) -> [Project] { folders.values.filter { $0.archived == archived }.sorted { $0.created > $1.created } }
    func save(_ project: Project) { folders[project.id] = project; hub.send(.projects) }
    func deleteProject(_ id: UUID) { folders[id] = nil; hub.send(.projects) }

    func memories(project: UUID?) -> [Memory] { notes.values.filter { $0.project == nil || $0.project == project }.sorted { $0.updated > $1.updated } }
    func memories(matching text: String, project: UUID?, limit: Int) -> [Memory] { Array(Fuzzy.rank(memories(project: project), query: text) { $0.text }.prefix(limit)) }
    func save(_ memory: Memory) { notes[memory.id] = memory; hub.send(.memories) }
    func deleteMemory(_ id: UUID) { notes[id] = nil; hub.send(.memories) }

    func tasks(project: UUID?, includeDone: Bool) -> [TaskItem] {
        todo.values.filter { (project == nil || $0.project == project) && (includeDone || !$0.done) }.sorted { ($0.due ?? .distantFuture, $0.title) < ($1.due ?? .distantFuture, $1.title) }
    }
    func save(_ task: TaskItem) { todo[task.id] = task; hub.send(.tasks) }
    func deleteTask(_ id: UUID) { todo[id] = nil; hub.send(.tasks) }

    func responsibilities() -> [Responsibility] { cares.values.sorted { $0.created > $1.created } }
    func save(_ responsibility: Responsibility) { cares[responsibility.id] = responsibility; hub.send(.responsibilities) }
    func deleteResponsibility(_ id: UUID) { cares[id] = nil; hub.send(.responsibilities) }

    func feed(state: FeedCard.State?, limit: Int) -> [FeedCard] { Array(cards.values.filter { state == nil || $0.state == state }.sorted { $0.created > $1.created }.prefix(limit)) }
    func save(_ card: FeedCard) -> Bool {
        if cards.values.contains(where: { $0.id != card.id && $0.fingerprint == card.fingerprint && $0.state == .open }) { return false }
        cards[card.id] = card; hub.send(.feed); return true
    }
    func runs(feature: String?, limit: Int, before: Date?) -> [RunRecord] {
        let end = before ?? .distantFuture
        return Array(records.values.filter { (feature == nil || $0.feature == feature) && $0.started < end }.sorted { $0.started > $1.started }.prefix(limit))
    }
    func save(_ run: RunRecord) { records[run.id] = run; hub.send(.run(run.id)) }

    func record(_ usage: UsageRecord) { spent.append(usage); hub.send(.usage) }
    func usage(from: Date, to: Date, by grouping: UsageGrouping) -> [UsageTotal] {
        let days = DateFormatter(); days.dateFormat = "yyyy-MM-dd"; days.locale = Locale(identifier: "en_US_POSIX")
        let groups = Dictionary(grouping: spent.filter { $0.date >= from && $0.date < to }) { record -> String in
            switch grouping {
            case .day: days.string(from: record.date)
            case .model: record.ref.description
            case .provider: record.ref.provider
            case .feature: record.context.feature
            case .project: record.context.project?.uuidString ?? ""
            }
        }
        return groups.map { key, records in UsageTotal(key: key, requests: records.count, usage: records.reduce(TokenUsage()) { $0 + $1.usage }, cost: records.reduce(0) { $0 + ($1.cost ?? 0) }) }.sorted { $0.key < $1.key }
    }

    func search(_ text: String, limit: Int) -> [SearchHit] {
        let needle = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        guard !needle.isEmpty else { return [] }
        func matches(_ value: String) -> Bool { value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).contains(needle) }
        var hits: [SearchHit] = folders.values.filter { matches($0.name + " " + $0.goal) }.map { .init(kind: .project, id: $0.id, title: $0.name, snippet: $0.goal, date: $0.created) }
        hits += talks.values.filter { matches($0.title) }.map { .init(kind: .conversation, id: $0.id, conversation: $0.id, title: $0.title, snippet: "", date: $0.updated) }
        hits += todo.values.filter { matches($0.title + " " + $0.notes) }.map { .init(kind: .task, id: $0.id, title: $0.title, snippet: $0.notes, date: $0.created) }
        hits += notes.values.filter { matches($0.text) }.map { .init(kind: .memory, id: $0.id, title: $0.text, snippet: "", date: $0.updated) }
        for (id, messages) in texts {
            for message in messages.reversed() where hits.count < limit && matches(message.text) {
                hits.append(.init(kind: .message, id: message.id, conversation: id, title: talks[id]?.title ?? "", snippet: Self.snippet(message.text, around: text), date: message.date))
            }
        }
        return Array(hits.sorted { $0.date > $1.date }.prefix(limit))
    }
    private static func snippet(_ text: String, around needle: String) -> String {
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        guard let found = flat.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) else { return String(flat.prefix(120)) }
        let start = flat.index(found.lowerBound, offsetBy: -40, limitedBy: flat.startIndex) ?? flat.startIndex
        let end = flat.index(found.upperBound, offsetBy: 70, limitedBy: flat.endIndex) ?? flat.endIndex
        return (start > flat.startIndex ? "…" : "") + flat[start..<found.lowerBound] + "«" + flat[found] + "»" + flat[found.upperBound..<end] + (end < flat.endIndex ? "…" : "")
    }

    func value<T: Codable & Sendable>(_ type: T.Type, for key: String) throws -> T? { try values[key].map { try JSONDecoder().decode(type, from: $0) } }
    func set<T: Codable & Sendable>(_ value: T?, for key: String) throws { values[key] = try value.map { try JSONEncoder().encode($0) }; hub.send(.settings) }
}
