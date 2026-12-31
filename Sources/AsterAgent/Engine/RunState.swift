import AsterKit
import Foundation

/// What a run needs to survive the app quitting. Saved when it starts, before each approval and
/// before every call that changes something; removed when it ends.
struct RunState: Codable, Sendable {
    struct Approval: Codable, Sendable { var callID: String; var request: ApprovalRequest }
    var conversation: UUID
    var started: Date
    var route: ModelRoute?
    var effort: Effort?
    var instructions: String
    var tools: Set<String>?
    var webSearch: Bool
    var feature: String
    var autonomy: Autonomy?
    var request: String?
    var ceiling: RunCeiling?
    /// Messages the person sent while it was running and the model has not seen yet.
    var queued: [ChatMessage] = []
    /// Calls with side effects that began: if the app dies now, whether they finished is unknown.
    var running: Set<String> = []
    var approval: Approval?

    init(_ turn: AgentTurn, started: Date) {
        conversation = turn.conversation; self.started = started; route = turn.route; effort = turn.effort; instructions = turn.instructions
        tools = turn.tools; webSearch = turn.webSearch; feature = turn.feature; autonomy = turn.autonomy; request = turn.request; ceiling = turn.ceiling
    }
    /// The turn to go on with: the saved one, with what the caller sets now on top.
    func resumed(by turn: AgentTurn) -> AgentTurn {
        AgentTurn(conversation: conversation, message: nil, route: turn.route ?? route, effort: turn.effort ?? effort,
                  instructions: turn.instructions.isEmpty ? instructions : turn.instructions, tools: turn.tools ?? tools,
                  webSearch: turn.webSearch || webSearch, feature: feature, autonomy: turn.autonomy ?? autonomy, request: turn.request ?? request, ceiling: turn.ceiling ?? ceiling)
    }
}

/// The runs in progress, in one row of the store.
actor RunRegistry {
    static let key = "agent.runs"
    private let store: any WorkspaceStore
    private var states: [UUID: RunState]?
    init(store: any WorkspaceStore) { self.store = store }

    func all() async throws -> [UUID: RunState] {
        if let states { return states }
        let loaded = try await store.value([RunState].self, for: Self.key) ?? []
        // Another call may have loaded and changed them while this one waited for the disk.
        if let states { return states }
        let table = Dictionary(loaded.map { ($0.conversation, $0) }, uniquingKeysWith: { $1 })
        states = table
        return table
    }
    func state(_ conversation: UUID) async throws -> RunState? { try await all()[conversation] }
    func put(_ state: RunState) async throws {
        _ = try await all()
        states?[state.conversation] = state
        try await write()
    }
    func update(_ conversation: UUID, _ change: @Sendable (inout RunState) -> Void) async throws {
        guard var state = try await all()[conversation] else { return }
        change(&state)
        states?[conversation] = state
        try await write()
    }
    func remove(_ conversation: UUID) async throws {
        guard try await all()[conversation] != nil else { return }
        states?[conversation] = nil
        try await write()
    }
    private func write() async throws {
        let list = (states ?? [:]).values.sorted { $0.started < $1.started }
        try await store.set(list.isEmpty ? nil : list, for: Self.key)
    }
}

/// Messages for a run that is already going, delivered at its next model call.
final class RunMailbox: @unchecked Sendable { // every access holds `lock`
    struct Letter: Sendable { var turn: AgentTurn; var message: ChatMessage; var reply: AsyncThrowingStream<AgentEvent, Error>.Continuation }
    private let lock = NSLock()
    private var letters: [Letter] = []
    private var closed = false

    /// False when the run is ending and will not look again.
    func put(_ letter: Letter) -> Bool { lock.withLock { if !closed { letters.append(letter) }; return !closed } }
    func take() -> [Letter] { lock.withLock { defer { letters = [] }; return letters } }
    /// Closes the mailbox only when it is empty, so that no message falls between the last look and the end.
    func closeIfEmpty() -> Bool { lock.withLock { closed = closed || letters.isEmpty; return closed } }
    func close() -> [Letter] { lock.withLock { closed = true; defer { letters = [] }; return letters } }
}
