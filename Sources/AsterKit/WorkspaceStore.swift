import Foundation

public enum StoreChange: Sendable, Hashable {
    case conversation(UUID)
    /// A message was added, changed or removed in this conversation.
    case messages(UUID)
    case projects, memories, tasks, responsibilities, feed, usage, settings
    case run(UUID)
}

public struct SearchHit: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable { case message, conversation, memory, task, project }
    public var kind: Kind
    public var id: UUID
    /// The conversation to open, for messages.
    public var conversation: UUID?
    public var title: String
    /// A short extract with matches between « and ».
    public var snippet: String
    public var date: Date
    public init(kind: Kind, id: UUID, conversation: UUID? = nil, title: String, snippet: String, date: Date) {
        self.kind = kind; self.id = id; self.conversation = conversation; self.title = title; self.snippet = snippet; self.date = date
    }
}

public struct UsageTotal: Sendable, Hashable {
    /// Day (yyyy-MM-dd), model ref, provider, feature or project id, depending on the grouping.
    public var key: String
    public var requests: Int
    public var usage: TokenUsage
    public var cost: Double
    public init(key: String, requests: Int, usage: TokenUsage, cost: Double) { self.key = key; self.requests = requests; self.usage = usage; self.cost = cost }
}
public enum UsageGrouping: String, Sendable, Hashable { case day, model, provider, feature, project }

/// The workspace on disk. Every write is durable when the call returns and touches only the rows it
/// changes; the interface listens to `changes()` and reloads just what changed.
/// `save` inserts or replaces by id. Lists are newest first unless stated.
public protocol WorkspaceStore: Sendable {
    func changes() -> AsyncStream<StoreChange>

    func conversations(kind: ConversationKind?, project: UUID?, archived: Bool, limit: Int, before: Date?) async throws -> [Conversation]
    func conversation(_ id: UUID) async throws -> Conversation?
    func save(_ conversation: Conversation) async throws
    func deleteConversation(_ id: UUID) async throws

    /// Oldest first; the newest `limit` messages before `before`.
    func messages(in conversation: UUID, limit: Int, before: Date?) async throws -> [ChatMessage]
    /// Also updates the conversation's `updated` date.
    func save(_ message: ChatMessage, in conversation: UUID) async throws
    /// Saves the conversation and these messages together. The database does it all or nothing.
    func save(_ messages: [ChatMessage], in conversation: Conversation) async throws
    func deleteMessages(_ ids: [UUID], in conversation: UUID) async throws

    func projects(archived: Bool) async throws -> [Project]
    func save(_ project: Project) async throws
    func deleteProject(_ id: UUID) async throws

    /// Memories of the project plus the general ones; nil returns only general ones.
    func memories(project: UUID?) async throws -> [Memory]
    /// The most relevant memories for a text, best first.
    func memories(matching text: String, project: UUID?, limit: Int) async throws -> [Memory]
    func save(_ memory: Memory) async throws
    func deleteMemory(_ id: UUID) async throws

    func tasks(project: UUID?, includeDone: Bool) async throws -> [TaskItem]
    func save(_ task: TaskItem) async throws
    func deleteTask(_ id: UUID) async throws

    func responsibilities() async throws -> [Responsibility]
    func save(_ responsibility: Responsibility) async throws
    func deleteResponsibility(_ id: UUID) async throws

    func feed(state: FeedCard.State?, limit: Int) async throws -> [FeedCard]
    /// Returns false, and changes nothing, when an open card or one from the last 24 h has the same fingerprint and a different id.
    @discardableResult func save(_ card: FeedCard) async throws -> Bool

    func runs(feature: String?, limit: Int, before: Date?) async throws -> [RunRecord]
    func save(_ run: RunRecord) async throws

    func record(_ usage: UsageRecord) async throws
    func usage(from: Date, to: Date, by: UsageGrouping) async throws -> [UsageTotal]

    func search(_ text: String, limit: Int) async throws -> [SearchHit]

    /// Small settings and caches, stored as JSON under a key.
    func value<T: Codable & Sendable>(_ type: T.Type, for key: String) async throws -> T?
    func set<T: Codable & Sendable>(_ value: T?, for key: String) async throws
}

extension WorkspaceStore {
    public func save(_ messages: [ChatMessage], in conversation: Conversation) async throws {
        try await save(conversation)
        for message in messages { try await save(message, in: conversation.id) }
    }
}

/// Append-only record of what Aster did, chained by hash so removing or editing an entry shows.
public protocol AuditLog: Sendable {
    func append(_ event: AuditEvent) async
}
public struct NoAuditLog: AuditLog { public init() {}; public func append(_ event: AuditEvent) async {} }

/// Keys and tokens. The Keychain on macOS.
public protocol SecretStore: Sendable {
    func secret(_ account: String) async throws -> String?
    func setSecret(_ value: String?, for account: String) async throws
}
