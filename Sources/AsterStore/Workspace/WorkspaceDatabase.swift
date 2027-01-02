import AsterKit
import Foundation

/// The workspace on disk: `aster.sqlite`. See `WorkspaceStore` for what each call promises.
public final class WorkspaceDatabase: WorkspaceStore {
    let database: Database
    /// Set when the file was damaged at opening: tell the person with its `message`.
    public let recovery: StoreRecovery?
    private let hub = ChangeHub()
    let now: @Sendable () -> Date

    private init(database: Database, recovery: StoreRecovery?, now: @escaping @Sendable () -> Date) { self.database = database; self.recovery = recovery; self.now = now }
    deinit { hub.finish() }

    /// Opens or creates the file. A damaged file is set aside, what can be read is copied to a new
    /// one, and `recovery` says so.
    public static func open(at url: URL, now: @escaping @Sendable () -> Date = { Date() }) async throws -> WorkspaceDatabase {
        try await offPool {
            let (connection, recovery) = try DatabaseFile.open(url, schema: WorkspaceSchema.current, now: now())
            return WorkspaceDatabase(database: Database(connection: connection, url: url), recovery: recovery, now: now)
        }
    }
    /// Nothing touches the disk. For tests and previews.
    public static func inMemory(now: @escaping @Sendable () -> Date = { Date() }) throws -> WorkspaceDatabase {
        WorkspaceDatabase(database: Database(connection: try DatabaseFile.inMemory(WorkspaceSchema.current), url: nil), recovery: nil, now: now)
    }
    /// Finishes pending writes and closes the file; later calls fail. Call it before quitting.
    public func close() async { await database.close(); hub.finish() }

    /// Everything in `body` is saved together or not at all, and listeners hear about it once.
    @discardableResult public func transaction<T: Sendable>(_ body: @escaping @Sendable (WorkspaceTransaction) throws -> T) async throws -> T {
        try await database.write({ [now] connection in
            let transaction = WorkspaceTransaction(connection, now: now())
            let result = try body(transaction)
            return (result, transaction.changes)
        }, committed: { [hub] in hub.send($0.1) }).0
    }
    func read<T: Sendable>(_ body: @escaping @Sendable (WorkspaceQueries) throws -> T) async throws -> T { try await database.read { try body(WorkspaceQueries($0)) } }

    public func changes() -> AsyncStream<StoreChange> { hub.stream() }

    public func conversations(kind: ConversationKind?, project: UUID?, archived: Bool, limit: Int, before: Date?) async throws -> [Conversation] {
        try await read { try $0.conversations(kind: kind, project: project, archived: archived, limit: limit, before: before) }
    }
    /// Pinned conversations that are not archived: the first page of `conversations` may not reach them.
    public func pinnedConversations() async throws -> [Conversation] { try await read { try $0.pinnedConversations() } }
    public func conversation(_ id: UUID) async throws -> Conversation? { try await read { try $0.conversation(id) } }
    public func save(_ conversation: Conversation) async throws { try await transaction { try $0.save(conversation) } }
    public func deleteConversation(_ id: UUID) async throws { try await transaction { try $0.deleteConversation(id) } }

    public func messages(in conversation: UUID, limit: Int, before: Date?) async throws -> [ChatMessage] { try await read { try $0.messages(in: conversation, limit: limit, before: before) } }
    public func save(_ message: ChatMessage, in conversation: UUID) async throws { try await transaction { try $0.save(message, in: conversation) } }
    public func save(_ messages: [ChatMessage], in conversation: Conversation) async throws {
        try await transaction { t in
            try t.save(conversation)
            for message in messages { try t.save(message, in: conversation.id) }
        }
    }
    public func deleteMessages(_ ids: [UUID], in conversation: UUID) async throws { try await transaction { try $0.deleteMessages(ids, in: conversation) } }

    public func projects(archived: Bool) async throws -> [Project] { try await read { try $0.projects(archived: archived) } }
    public func save(_ project: Project) async throws { try await transaction { try $0.save(project) } }
    public func deleteProject(_ id: UUID) async throws { try await transaction { try $0.deleteProject(id) } }

    public func memories(project: UUID?) async throws -> [Memory] { try await read { try $0.memories(project: project) } }
    public func memories(matching text: String, project: UUID?, limit: Int) async throws -> [Memory] {
        guard let query = SearchQuery.anyOf(text) else { return [] }
        return try await read { [now] in try $0.memories(matching: query, project: project, limit: limit, now: now()) }
    }
    public func save(_ memory: Memory) async throws { try await transaction { try $0.save(memory) } }
    public func deleteMemory(_ id: UUID) async throws { try await transaction { try $0.deleteMemory(id) } }

    public func tasks(project: UUID?, includeDone: Bool) async throws -> [TaskItem] { try await read { try $0.tasks(project: project, includeDone: includeDone) } }
    public func save(_ task: TaskItem) async throws { try await transaction { try $0.save(task) } }
    public func deleteTask(_ id: UUID) async throws { try await transaction { try $0.deleteTask(id) } }

    public func responsibilities() async throws -> [Responsibility] { try await read { try $0.responsibilities() } }
    public func save(_ responsibility: Responsibility) async throws { try await transaction { try $0.save(responsibility) } }
    public func deleteResponsibility(_ id: UUID) async throws { try await transaction { try $0.deleteResponsibility(id) } }

    public func feed(state: FeedCard.State?, limit: Int) async throws -> [FeedCard] { try await read { try $0.feed(state: state, limit: limit) } }
    @discardableResult public func save(_ card: FeedCard) async throws -> Bool { try await transaction { try $0.save(card) } }

    public func runs(feature: String?, limit: Int, before: Date?) async throws -> [RunRecord] { try await read { try $0.runs(feature: feature, limit: limit, before: before) } }
    public func save(_ run: RunRecord) async throws { try await transaction { try $0.save(run) } }

    public func record(_ usage: UsageRecord) async throws { try await transaction { try $0.record(usage) } }
    public func usage(from: Date, to: Date, by grouping: UsageGrouping) async throws -> [UsageTotal] { try await read { try $0.usage(from: from, to: to, by: grouping) } }

    public func search(_ text: String, limit: Int) async throws -> [SearchHit] { try await read { [now] in try $0.search(text, limit: limit, now: now()) } }

    public func value<T: Codable & Sendable>(_ type: T.Type, for key: String) async throws -> T? {
        guard let data = try await read({ try $0.setting(key) }) else { return nil }
        do { return try JSONDecoder().decode(type, from: data) } catch { throw AsterError(.storage, LF("No se puede leer el ajuste «%@».", key)) }
    }
    public func set<T: Codable & Sendable>(_ value: T?, for key: String) async throws {
        let data = try value.map { try JSONEncoder().encode($0) }
        try await transaction { try $0.set(data, for: key) }
    }
}
