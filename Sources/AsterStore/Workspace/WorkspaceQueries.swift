import AsterKit
import Foundation

/// The reads of the workspace, over one connection. Values this version does not know fall back to
/// the safest option, so one odd row never empties a list.
struct WorkspaceQueries {
    let db: Connection
    init(_ db: Connection) { self.db = db }

    // MARK: Conversations

    private static let conversation = """
        SELECT c.id, c.kind, c.title, c.project, d.provider, d.model, c.route_tier, c.effort, c.status, c.created, c.updated, c.pinned, c.archived, c.unread, c.exposed
        FROM conversations c LEFT JOIN models d ON d.n = c.route_model
        """
    private func readConversation(_ r: Row) -> Conversation? {
        guard let id = r.uuid(0) else { return nil }
        return Conversation(id: id, kind: ConversationKind(rawValue: r.text(1)) ?? .chat, title: r.text(2), project: r.uuid(3), route: route(r, 4),
                            effort: r.optional(7, r.text).flatMap(Effort.init), status: RunStatus(rawValue: r.text(8)) ?? .stopped, created: r.date(9), updated: r.date(10),
                            pinned: r.bool(11), archived: r.bool(12), unread: r.bool(13), exposed: r.bool(14))
    }
    private func route(_ r: Row, _ i: Int32) -> ModelRoute? {
        if let model = modelRef(r, i) { return .exact(model) }
        return r.optional(i + 2, r.text).flatMap(ModelTier.init).map(ModelRoute.automatic)
    }
    private func modelRef(_ r: Row, _ i: Int32) -> ModelRef? { r.isNull(i) ? nil : ModelRef(provider: r.text(i), model: r.text(i + 1)) }

    func conversation(_ id: UUID) throws -> Conversation? { try db.first(Self.conversation + " WHERE c.id = ?", id, read: readConversation) ?? nil }
    func conversations(kind: ConversationKind?, project: UUID?, archived: Bool, limit: Int, before: Date?) throws -> [Conversation] {
        var filter = Filter("c.archived = ?", archived)
        if let kind { filter.add("c.kind = ?", kind.rawValue) }
        if let project { filter.add("c.project = ?", project) }
        if let before { filter.add("c.updated < ?", before) }
        return try db.all(Self.conversation + filter.sql + " ORDER BY c.updated DESC, c.n DESC LIMIT ?", filter.values + [max(0, limit)], read: readConversation).compactMap { $0 }
    }
    func pinnedConversations() throws -> [Conversation] {
        try db.all(Self.conversation + " WHERE c.archived = 0 AND c.pinned = 1 ORDER BY c.updated DESC, c.n DESC", read: readConversation).compactMap { $0 }
    }

    // MARK: Messages

    func messages(in conversation: UUID, limit: Int, before: Date?) throws -> [ChatMessage] {
        let sql = """
            SELECT m.id, m.role, m.date, m.text, m.parts, d.provider, d.model FROM messages m LEFT JOIN models d ON d.n = m.model
            WHERE m.conversation = (SELECT n FROM conversations WHERE id = ?) AND m.date < ? ORDER BY m.date DESC, m.n DESC LIMIT ?
            """
        let newest = try db.all(sql, conversation, before?.timeIntervalSinceReferenceDate ?? .infinity, max(0, limit)) { r -> ChatMessage? in
            guard let id = r.uuid(0) else { return nil }
            return ChatMessage(id: id, role: Role(rawValue: r.text(1)) ?? .user, parts: try MessageCodec.decode(text: r.text(3), parts: r.optional(4, r.data), blob: blob), date: r.date(2), model: modelRef(r, 5))
        }
        return newest.reversed().compactMap { $0 }
    }
    func blob(_ hash: Data) throws -> Data? { try db.first("SELECT data FROM blobs WHERE hash = ?", hash) { $0.data(0) } }

    // MARK: Projects, memories and tasks

    func projects(archived: Bool) throws -> [Project] {
        try db.all("SELECT id, name, goal, instructions, symbol, created, archived FROM projects WHERE archived = ? ORDER BY created DESC, n DESC", archived) { r -> Project? in
            r.uuid(0).map { Project(id: $0, name: r.text(1), goal: r.text(2), instructions: r.text(3), symbol: r.text(4), created: r.date(5), archived: r.bool(6)) }
        }.compactMap { $0 }
    }
    static let memory = "SELECT m.id, m.text, m.project, m.source, m.created, m.updated FROM memories m"
    static func readMemory(_ r: Row) -> Memory? {
        r.uuid(0).map { Memory(id: $0, text: r.text(1), project: r.uuid(2), source: Memory.Source(rawValue: r.text(3)) ?? .learned, created: r.date(4), updated: r.date(5)) }
    }
    func memories(project: UUID?) throws -> [Memory] {
        try db.all(Self.memory + " WHERE m.project IS NULL OR m.project = ? ORDER BY m.updated DESC, m.n DESC", project, read: Self.readMemory).compactMap { $0 }
    }
    func tasks(project: UUID?, includeDone: Bool) throws -> [TaskItem] {
        var filter = Filter()
        if let project { filter.add("project = ?", project) }
        if !includeDone { filter.add("done = ?", false) }
        return try db.all("SELECT id, title, notes, due, done, project, conversation, created FROM tasks" + filter.sql + " ORDER BY created DESC, n DESC", filter.values) { r -> TaskItem? in
            r.uuid(0).map { TaskItem(id: $0, title: r.text(1), notes: r.text(2), due: r.optional(3, r.date), done: r.bool(4), project: r.uuid(5), conversation: r.uuid(6), created: r.date(7)) }
        }.compactMap { $0 }
    }

    // MARK: Lumi

    func responsibilities() throws -> [Responsibility] {
        let sql = """
            SELECT r.id, r.title, r.brief, r.wakes, r.autonomy, r.project, d.provider, d.model, r.route_tier, r.enabled, r.created, r.ends, r.last_run, r.next_run, r.notes, r.scope, r.hub, r.problem
            FROM responsibilities r LEFT JOIN models d ON d.n = r.route_model ORDER BY r.created DESC, r.n DESC
            """
        return try db.all(sql) { r -> Responsibility? in
            guard let id = r.uuid(0) else { return nil }
            let trigger = try? JSONDecoder().decode(Trigger.self, from: r.data(3))
            let scope = try? JSONDecoder().decode(ResponsibilityScope.self, from: r.data(15))
            // Without a readable trigger, or without its limits, it must not wake up on its own.
            let readable = trigger != nil && (scope != nil || r.isNull(15))
            var item = Responsibility(id: id, title: r.text(1), brief: r.text(2), trigger: trigger ?? .signal([]), autonomy: Autonomy(rawValue: r.text(4)) ?? .observe, project: r.uuid(5),
                                  route: route(r, 6), enabled: r.bool(9) && readable, created: r.date(10), ends: r.optional(11, r.date), lastRun: r.optional(12, r.date),
                                  nextRun: r.optional(13, r.date), notes: r.text(14), scope: scope)
            item.hub = r.bool(16) ? true : nil; item.problem = r.optional(17, r.text)
            return item
        }.compactMap { $0 }
    }
    func feed(state: FeedCard.State?, limit: Int) throws -> [FeedCard] {
        var filter = Filter()
        if let state { filter.add("state = ?", state.rawValue) }
        let sql = "SELECT id, kind, title, body, actions, importance, state, responsibility, conversation, sources, fingerprint, created, why FROM feed" + filter.sql + " ORDER BY created DESC, n DESC LIMIT ?"
        return try db.all(sql, filter.values + [max(0, limit)]) { r -> FeedCard? in
            guard let id = r.uuid(0) else { return nil }
            return FeedCard(id: id, kind: FeedCard.Kind(rawValue: r.text(1)) ?? .update, title: r.text(2), body: r.text(3), actions: list(r, 4), importance: r.double(5),
                            state: FeedCard.State(rawValue: r.text(6)) ?? .open, responsibility: r.uuid(7), conversation: r.uuid(8), sources: list(r, 9), fingerprint: r.text(10), created: r.date(11), why: r.optional(12, r.text))
        }.compactMap { $0 }
    }
    private func list<T: Decodable>(_ r: Row, _ i: Int32) -> [T] { r.isNull(i) ? [] : (try? JSONDecoder().decode([T].self, from: r.data(i))) ?? [] }

    // MARK: Activity and usage

    func runs(feature: String?, limit: Int, before: Date?) throws -> [RunRecord] {
        var filter = Filter()
        if let feature { filter.add("feature = ?", feature) }
        if let before { filter.add("started < ?", before) }
        let sql = "SELECT n, id, feature, title, status, started, ended, conversation, responsibility, summary FROM runs" + filter.sql + " ORDER BY started DESC, n DESC LIMIT ?"
        return try db.all(sql, filter.values + [max(0, limit)]) { r -> RunRecord? in
            guard let id = r.uuid(1) else { return nil }
            return RunRecord(id: id, feature: r.text(2), title: r.text(3), status: RunStatus(rawValue: r.text(4)) ?? .stopped, started: r.date(5), ended: r.optional(6, r.date),
                             conversation: r.uuid(7), responsibility: r.uuid(8), steps: try steps(of: r.int(0)), summary: r.text(9))
        }.compactMap { $0 }
    }
    private func steps(of run: Int) throws -> [RunStep] {
        try db.all("SELECT id, date, title, detail, status, milliseconds FROM run_steps WHERE run = ? ORDER BY position", run) { r -> RunStep? in
            r.uuid(0).map { RunStep(id: $0, date: r.date(1), title: r.text(2), detail: r.text(3), status: RunStatus(rawValue: r.text(4)) ?? .stopped, milliseconds: r.optional(5, r.double)) }
        }.compactMap { $0 }
    }

    /// From `from` up to, but not including, `to`. Days go newest first; the rest, most expensive first.
    func usage(from: Date, to: Date, by grouping: UsageGrouping) throws -> [UsageTotal] {
        // 978307200: seconds between 1970 and 2001, the reference of every stored date.
        let key = switch grouping {
        case .day: "strftime('%Y-%m-%d', u.date + 978307200, 'unixepoch', 'localtime')"
        case .model: "d.provider || '/' || d.model"
        case .provider: "d.provider"
        case .feature: "u.feature"
        case .project: "u.project"
        }
        let order = grouping == .day ? "1 DESC" : "7 DESC, 2 DESC, 1"
        let sql = """
            SELECT \(key), count(*), sum(u.input), sum(u.output), sum(u.cached), sum(u.cache_write), total(u.cost)
            FROM usage u JOIN models d ON d.n = u.model WHERE u.date >= ? AND u.date < ? GROUP BY 1 ORDER BY \(order)
            """
        return try db.all(sql, from, to) { r in
            UsageTotal(key: grouping == .project ? r.uuid(0)?.uuidString ?? "" : r.text(0), requests: r.int(1),
                       usage: TokenUsage(input: r.int(2), output: r.int(3), cachedInput: r.int(4), cacheWrite: r.int(5)), cost: r.double(6))
        }
    }

    func setting(_ key: String) throws -> Data? { try db.first("SELECT value FROM settings WHERE key = ?", key) { $0.data(0) } }
}

/// The conditions of a query that has optional filters.
struct Filter {
    private var conditions: [String] = []
    private(set) var values: [(any SQLBindable)?] = []
    init() {}
    init(_ condition: String, _ value: any SQLBindable) { add(condition, value) }
    mutating func add(_ condition: String, _ value: any SQLBindable) { conditions.append(condition); values.append(value) }
    /// For texts that begin like `prefix`, compared byte by byte: no wildcard is special.
    mutating func add(_ column: String, beginsWith prefix: String) { conditions.append("substr(\(column), 1, length(?)) = ?"); values += [prefix, prefix] }
    var sql: String { conditions.isEmpty ? "" : " WHERE " + conditions.joined(separator: " AND ") }
}
