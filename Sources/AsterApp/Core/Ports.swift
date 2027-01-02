import AsterKit
import Foundation

// What the interface needs beyond AsterKit's contracts. `AppCore.live()` adapts the real modules
// to these protocols; `AppCore.preview()` answers with sample data.

/// Every way to reach a model, with what it offers now.
nonisolated struct ModelConnection: Identifiable, Hashable, Sendable {
    enum Status: Hashable, Sendable { case ready, checking, failed(String) }
    /// The value used in `ModelRef.provider`.
    var id: String
    var name: String
    /// "anthropic", "openai", "ollama"… for the policy.
    var vendor: String
    var kind: ConnectionKind
    var status: Status = .ready
    var models: [ModelInfo] = []
    var quota: QuotaSnapshot?
    /// OpenAI asks apps that use a ChatGPT plan to say so where the person writes, next to this page.
    var usagePage: URL? { vendor == "chatgpt" ? URL(string: "https://chatgpt.com/settings/usage") : nil }
}
nonisolated protocol ModelDirectory: Sendable {
    func connections() async -> [ModelConnection]
    /// Asks every connection again.
    func refresh() async
    /// Why an automatic choice takes that model, in one sentence.
    func reason(for ref: ModelRef, tier: ModelTier) async -> String?
    func changes() -> AsyncStream<Void>
}

/// One event or dated task of the day.
nonisolated struct AgendaItem: Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var start: Date
    var end: Date?
    var allDay = false
    var place = ""
    /// A video call or the event itself.
    var link: URL?
}
nonisolated protocol AgendaProviding: Sendable {
    /// nil when the person has not given access to the calendar.
    func events(from: Date, to: Date) async -> [AgendaItem]?
    func changes() -> AsyncStream<Void>
}

/// A file made or used by a conversation or a project.
nonisolated struct FileEntry: Identifiable, Hashable, Sendable {
    var url: URL
    var bytes: Int
    var modified: Date
    var id: URL { url }
    var name: String { url.lastPathComponent }
}
nonisolated protocol FileShelf: Sendable {
    func files(project: UUID) async -> [FileEntry]
    func add(_ urls: [URL], project: UUID) async throws
    func remove(_ file: FileEntry, project: UUID) async throws
}

nonisolated struct MissionStep: Identifiable, Hashable, Sendable {
    var id: UUID
    var title: String
    /// Who does it: "Investigación", "Revisión".
    var assignee: String
    var status: RunStatus
    var cost: Double?
}
nonisolated struct MissionPlan: Hashable, Sendable {
    var steps: [MissionStep] = []
    /// US dollars so far; nil when nothing reports a price.
    var cost: Double?
    var budget: Double?
    var files: [FileEntry] = []
    var paused = false
    /// Why it waits or what it could not respect, for the person.
    var notice: String?
}
nonisolated protocol MissionControlling: Sendable {
    func plan(of conversation: UUID) async -> MissionPlan?
    func changes(of conversation: UUID) -> AsyncStream<Void>
    func pause(_ conversation: UUID) async
    func resume(_ conversation: UUID) async
    /// The most it may spend, in US dollars; nil for no limit.
    func limit(_ conversation: UUID, to budget: Double?) async
}

/// Instructions the person can call by name with "/".
nonisolated struct SkillInfo: Identifiable, Hashable, Sendable {
    /// "informe": what is typed after the slash.
    var id: String
    var title: String
    var summary: String
}
/// A request that a connector offers ready to send, also called with "/".
nonisolated struct ReadyRequest: Hashable, Sendable {
    var connector: UUID
    var name: String
    var title: String
    var summary: String
}
nonisolated protocol SkillListing: Sendable {
    func skills() async -> [SkillInfo]
    func instructions(for skill: String) async -> String?
    /// Those of the connectors that are on.
    func requests() async -> [ReadyRequest]
    /// For the message box: somebody else wrote it, so the person reads it before sending it.
    func text(of request: ReadyRequest) async throws -> String
}

nonisolated protocol Dictating: Sendable {
    /// Partial texts while the person speaks; ends when they stop or call `stop`.
    func listen() -> AsyncThrowingStream<String, Error>
    func stop() async
}
