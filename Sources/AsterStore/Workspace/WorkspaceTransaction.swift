import AsterKit
import Foundation

/// Several changes that are saved together or not at all. Only valid inside
/// `WorkspaceDatabase.transaction`, where it runs on the store's own queue.
public final class WorkspaceTransaction {
    let db: Connection
    let queries: WorkspaceQueries
    let now: Date
    private(set) var changes: [StoreChange] = []
    private var changed: Set<StoreChange> = []

    init(_ db: Connection, now: Date) { self.db = db; self.now = now; queries = WorkspaceQueries(db) }

    func note(_ change: StoreChange) { if changed.insert(change).inserted { changes.append(change) } }

    // MARK: Conversations and messages

    public func conversation(_ id: UUID) throws -> Conversation? { try queries.conversation(id) }
    public func messages(in conversation: UUID, limit: Int, before: Date? = nil) throws -> [ChatMessage] { try queries.messages(in: conversation, limit: limit, before: before) }

    public func save(_ c: Conversation) throws {
        let (model, tier) = try columns(c.route)
        // `exposed` never goes back to false, and a link to a deleted project is dropped.
        try db.run("""
            INSERT INTO conversations(id, kind, title, project, route_model, route_tier, effort, status, created, updated, pinned, archived, unread, exposed)
            VALUES (?, ?, ?, (SELECT id FROM projects WHERE id = ?), ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET kind = excluded.kind, title = excluded.title, project = excluded.project, route_model = excluded.route_model, route_tier = excluded.route_tier,
            effort = excluded.effort, status = excluded.status, created = excluded.created, updated = excluded.updated, pinned = excluded.pinned, archived = excluded.archived,
            unread = excluded.unread, exposed = max(exposed, excluded.exposed)
            """, c.id, c.kind.rawValue, c.title, c.project, model, tier, c.effort?.rawValue, c.status.rawValue, c.created, c.updated, c.pinned, c.archived, c.unread, c.exposed)
        note(.conversation(c.id))
    }
    /// Reads, changes and saves a conversation without losing what others changed meanwhile.
    public func updateConversation(_ id: UUID, _ change: (inout Conversation) -> Void) throws {
        guard var conversation = try queries.conversation(id) else { throw Self.missingConversation }
        change(&conversation)
        conversation.id = id
        try save(conversation)
    }
    public func deleteConversation(_ id: UUID) throws {
        guard try db.run("DELETE FROM conversations WHERE id = ?", id) > 0 else { return }
        note(.conversation(id)); note(.messages(id))
        try unlinkMissingConversations()
    }
    /// Tasks, cards and runs outlive the conversation they came from.
    func unlinkMissingConversations() throws {
        for (table, change) in [("tasks", StoreChange.tasks), ("feed", .feed)] {
            if try db.run("UPDATE \(table) SET conversation = NULL WHERE conversation IS NOT NULL AND conversation NOT IN (SELECT id FROM conversations)") > 0 { note(change) }
        }
        try db.run("UPDATE runs SET conversation = NULL WHERE conversation IS NOT NULL AND conversation NOT IN (SELECT id FROM conversations)")
    }

    public func save(_ message: ChatMessage, in conversation: UUID) throws {
        guard let owner = try db.first("SELECT n FROM conversations WHERE id = ?", conversation, read: { $0.int(0) }) else { throw Self.missingConversation }
        try insert(message, owner: owner)
        try db.run("UPDATE conversations SET updated = max(updated, ?) WHERE n = ?", now, owner)
        note(.messages(conversation)); note(.conversation(conversation))
    }
    static var missingConversation: AsterError { .init(.notFound, L("Esta conversación ya no existe.")) }

    func insert(_ message: ChatMessage, owner: Int) throws {
        let content = try MessageCodec.encode(message.parts)
        try db.run("""
            INSERT INTO messages(id, conversation, role, date, model, text, parts) VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET conversation = excluded.conversation, role = excluded.role, date = excluded.date, model = excluded.model, text = excluded.text, parts = excluded.parts
            """, message.id, owner, message.role.rawValue, message.date, try message.model.map(model), content.text, content.parts)
        guard content.parts != nil || !content.blobs.isEmpty else {
            // A plain text has no attachments; an earlier version of the message may have had them.
            try db.run("DELETE FROM message_blobs WHERE message = (SELECT n FROM messages WHERE id = ?)", message.id)
            return
        }
        guard let row = try db.first("SELECT n FROM messages WHERE id = ?", message.id, read: { $0.int(0) }) else { return }
        // New references first: a blob kept by the message is never deleted and written again.
        for (hash, data) in content.blobs {
            try db.run("INSERT INTO blobs(hash, data) VALUES (?, ?) ON CONFLICT(hash) DO NOTHING", hash, data)
            try db.run("INSERT OR IGNORE INTO message_blobs(message, hash) VALUES (?, ?)", row, hash)
        }
        for hash in try db.all("SELECT hash FROM message_blobs WHERE message = ?", row, read: { $0.data(0) }) where content.blobs[hash] == nil {
            try db.run("DELETE FROM message_blobs WHERE message = ? AND hash = ?", row, hash)
        }
    }
    public func deleteMessages(_ ids: [UUID], in conversation: UUID) throws {
        var deleted = 0
        for id in ids { deleted += try db.run("DELETE FROM messages WHERE id = ? AND conversation = (SELECT n FROM conversations WHERE id = ?)", id, conversation) }
        if deleted > 0 { note(.messages(conversation)) }
    }

    /// The number that stands for a model in other tables.
    private func model(_ ref: ModelRef) throws -> Int {
        let find = { try self.db.first("SELECT n FROM models WHERE provider = ? AND model = ?", ref.provider, ref.model) { $0.int(0) } }
        if let known = try find() { return known }
        try db.run("INSERT INTO models(provider, model) VALUES (?, ?)", ref.provider, ref.model)
        return try find() ?? 0
    }
    private func columns(_ route: ModelRoute?) throws -> (Int?, String?) {
        switch route {
        case .exact(let ref)?: (try model(ref), nil)
        case .automatic(let tier)?: (nil, tier.rawValue)
        case nil: (nil, nil)
        }
    }

    // MARK: Projects, memories and tasks

    public func save(_ p: Project) throws {
        try db.run("""
            INSERT INTO projects(id, name, goal, instructions, symbol, created, archived) VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET name = excluded.name, goal = excluded.goal, instructions = excluded.instructions, symbol = excluded.symbol, created = excluded.created, archived = excluded.archived
            """, p.id, p.name, p.goal, p.instructions, p.symbol, p.created, p.archived)
        note(.projects)
    }
    /// Its conversations, tasks and responsibilities stay, without a project. Its memories go with it:
    /// kept, they would start to apply everywhere.
    public func deleteProject(_ id: UUID) throws {
        let conversations = try db.all("SELECT id FROM conversations WHERE project = ?", id) { $0.uuid(0) }
        for (table, change) in [("tasks", StoreChange.tasks), ("responsibilities", .responsibilities), ("memories", .memories)] {
            if try db.first("SELECT 1 FROM \(table) WHERE project = ? LIMIT 1", id, read: { $0.int(0) }) != nil { note(change) }
        }
        guard try db.run("DELETE FROM projects WHERE id = ?", id) > 0 else { return }
        note(.projects)
        for conversation in conversations.compactMap({ $0 }) { note(.conversation(conversation)) }
    }

    public func save(_ m: Memory) throws {
        // Saving it without its project would make a private note of one project apply to all.
        if let project = m.project, try db.first("SELECT 1 FROM projects WHERE id = ?", project, read: { $0.int(0) }) == nil {
            throw AsterError(.notFound, L("El proyecto de este recuerdo ya no existe."))
        }
        try db.run("""
            INSERT INTO memories(id, text, project, source, created, updated) VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET text = excluded.text, project = excluded.project, source = excluded.source, created = excluded.created, updated = excluded.updated
            """, m.id, m.text, m.project, m.source.rawValue, m.created, m.updated)
        note(.memories)
    }
    public func deleteMemory(_ id: UUID) throws { if try db.run("DELETE FROM memories WHERE id = ?", id) > 0 { note(.memories) } }

    public func save(_ t: TaskItem) throws {
        try db.run("""
            INSERT INTO tasks(id, title, notes, due, done, project, conversation, created)
            VALUES (?, ?, ?, ?, ?, (SELECT id FROM projects WHERE id = ?), (SELECT id FROM conversations WHERE id = ?), ?)
            ON CONFLICT(id) DO UPDATE SET title = excluded.title, notes = excluded.notes, due = excluded.due, done = excluded.done, project = excluded.project,
            conversation = excluded.conversation, created = excluded.created
            """, t.id, t.title, t.notes, t.due, t.done, t.project, t.conversation, t.created)
        note(.tasks)
    }
    public func deleteTask(_ id: UUID) throws { if try db.run("DELETE FROM tasks WHERE id = ?", id) > 0 { note(.tasks) } }

    // MARK: Lumi

    public func save(_ r: Responsibility) throws {
        let (model, tier) = try columns(r.route)
        try db.run("""
            INSERT INTO responsibilities(id, title, brief, wakes, autonomy, project, route_model, route_tier, enabled, created, ends, last_run, next_run, notes, scope, hub, problem)
            VALUES (?, ?, ?, ?, ?, (SELECT id FROM projects WHERE id = ?), ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET title = excluded.title, brief = excluded.brief, wakes = excluded.wakes, autonomy = excluded.autonomy, project = excluded.project,
            route_model = excluded.route_model, route_tier = excluded.route_tier, enabled = excluded.enabled, created = excluded.created, ends = excluded.ends,
            last_run = excluded.last_run, next_run = excluded.next_run, notes = excluded.notes, scope = excluded.scope, hub = excluded.hub, problem = excluded.problem
            """, r.id, r.title, r.brief, try JSONEncoder().encode(r.trigger), r.autonomy.rawValue, r.project, model, tier, r.enabled, r.created, r.ends, r.lastRun, r.nextRun, r.notes, try r.scope.map { try JSONEncoder().encode($0) }, r.hub == true, r.problem)
        note(.responsibilities)
    }
    public func deleteResponsibility(_ id: UUID) throws { if try db.run("DELETE FROM responsibilities WHERE id = ?", id) > 0 { note(.responsibilities) } }

    @discardableResult public func save(_ c: FeedCard) throws -> Bool {
        let repeated = try db.first("SELECT 1 FROM feed WHERE fingerprint = ? AND id <> ? AND (state = 'open' OR created > ?) LIMIT 1", c.fingerprint, c.id, now.addingTimeInterval(-86400)) { $0.int(0) }
        guard repeated == nil else { return false }
        try db.run("""
            INSERT INTO feed(id, kind, title, body, actions, importance, state, responsibility, conversation, sources, fingerprint, created, why) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET kind = excluded.kind, title = excluded.title, body = excluded.body, actions = excluded.actions, importance = excluded.importance, state = excluded.state,
            responsibility = excluded.responsibility, conversation = excluded.conversation, sources = excluded.sources, fingerprint = excluded.fingerprint, created = excluded.created, why = excluded.why
            """, c.id, c.kind.rawValue, c.title, c.body, c.actions.isEmpty ? nil : try JSONEncoder().encode(c.actions), c.importance, c.state.rawValue, c.responsibility, c.conversation,
            c.sources.isEmpty ? nil : try JSONEncoder().encode(c.sources), c.fingerprint, c.created, c.why)
        note(.feed)
        return true
    }

    // MARK: Activity, usage and settings

    /// Writes only the steps that changed, so a long run costs the same at step 200 as at step 2.
    public func save(_ r: RunRecord) throws {
        try db.run("""
            INSERT INTO runs(id, feature, title, status, started, ended, conversation, responsibility, summary) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET feature = excluded.feature, title = excluded.title, status = excluded.status, started = excluded.started, ended = excluded.ended,
            conversation = excluded.conversation, responsibility = excluded.responsibility, summary = excluded.summary
            """, r.id, r.feature, r.title, r.status.rawValue, r.started, r.ended, r.conversation, r.responsibility, r.summary)
        guard let run = try db.first("SELECT n FROM runs WHERE id = ?", r.id, read: { $0.int(0) }) else { return }
        for (position, step) in r.steps.enumerated() {
            try db.run("""
                INSERT INTO run_steps(run, position, id, date, title, detail, status, milliseconds) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(run, position) DO UPDATE SET id = excluded.id, date = excluded.date, title = excluded.title, detail = excluded.detail, status = excluded.status, milliseconds = excluded.milliseconds
                WHERE id IS NOT excluded.id OR date IS NOT excluded.date OR title IS NOT excluded.title OR detail IS NOT excluded.detail OR status IS NOT excluded.status OR milliseconds IS NOT excluded.milliseconds
                """, run, position, step.id, step.date, step.title, step.detail, step.status.rawValue, step.milliseconds)
        }
        try db.run("DELETE FROM run_steps WHERE run = ? AND position >= ?", run, r.steps.count)
        note(.run(r.id))
    }
    public func record(_ u: UsageRecord) throws {
        try db.run("""
            INSERT INTO usage(id, date, model, feature, conversation, project, input, output, cached, cache_write, cost, first_token, total) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET date = excluded.date, model = excluded.model, feature = excluded.feature, conversation = excluded.conversation, project = excluded.project,
            input = excluded.input, output = excluded.output, cached = excluded.cached, cache_write = excluded.cache_write, cost = excluded.cost, first_token = excluded.first_token, total = excluded.total
            """, u.id, u.date, try model(u.ref), u.context.feature, u.context.conversation, u.context.project, u.usage.input, u.usage.output, u.usage.cachedInput, u.usage.cacheWrite, u.cost, u.firstTokenMS, u.totalMS)
        note(.usage)
    }
    func set(_ value: Data?, for key: String) throws {
        if let value { try db.run("INSERT INTO settings(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", key, value) }
        else { try db.run("DELETE FROM settings WHERE key = ?", key) }
        note(.settings)
    }
}
