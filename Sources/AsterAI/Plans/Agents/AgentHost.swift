import AsterKit
import Foundation

/// Starts a program when somebody needs it, shares it, and closes it after a while without work.
final class AgentHost: Sendable {
    /// `closed` must be called when the program ends for whatever reason.
    typealias Launch = @Sendable (_ closed: @escaping @Sendable () -> Void) async throws -> any AgentLink
    static let patience = Duration.seconds(300)

    private struct State {
        var start: Task<any AgentLink, any Error>?
        /// Tells the current program from an earlier one that is still saying goodbye.
        var generation = 0
        var users = 0
        var idle: Task<Void, Never>?
    }
    private let launch: Launch
    private let clock: any Clock<Duration>
    private let state = Locked(State())
    init(clock: any Clock<Duration>, launch: @escaping Launch) { self.clock = clock; self.launch = launch }
    deinit { stop() }

    /// Pair every success with `release`.
    func acquire() async throws -> any AgentLink {
        let (start, generation) = state.withLock { state in
            state.users += 1
            state.idle?.cancel(); state.idle = nil
            if let start = state.start { return (start, state.generation) }
            state.generation += 1
            let generation = state.generation
            let start = Task { [launch, weak self] in try await launch { [weak self] in self?.closed(generation) } }
            state.start = start
            return (start, generation)
        }
        do { return try await start.value } catch {
            closed(generation)
            release()
            throw error
        }
    }
    func release() {
        state.withLock { state in
            state.users -= 1
            guard state.users == 0, state.start != nil else { return }
            state.idle = Task { [clock, weak self] in
                guard (try? await clock.sleep(for: Self.patience)) != nil else { return }
                self?.stop(onlyIfIdle: true)
            }
        }
    }
    private func closed(_ generation: Int) {
        state.withLock { if $0.generation == generation { $0.start = nil } }
    }
    func stop(onlyIfIdle: Bool = false) {
        let start = state.withLock { state -> Task<any AgentLink, any Error>? in
            guard !onlyIfIdle || state.users == 0 else { return nil }
            defer { state.start = nil }
            return state.start
        }
        if let start { Task { try? await start.value.stop() } }
    }
    var isRunning: Bool { state.withLock { $0.start != nil } }
}

/// The conversations an agent remembers, so each message goes once.
final class AgentThreads: Sendable {
    /// A message as it was sent: an edited one is another message.
    struct Mark: Sendable, Hashable {
        var id: UUID
        var text: Int
        init(_ message: ChatMessage) { id = message.id; text = message.text.hashValue }
    }
    struct Thread: Sendable {
        var id: String
        var link: UUID
        var setup: AgentSetup
        var sent: [Mark]
    }
    private static let limit = 8
    /// Oldest first.
    private let threads = Locked<[(key: String, thread: Thread)]>([])

    /// The thread that already knows everything but the last messages, and those messages. It leaves the
    /// table while it works, so two requests never share a turn.
    func take(_ key: String?, _ request: ModelRequest, setup: AgentSetup, link: any AgentLink) -> (Thread, [ChatMessage])? {
        guard let key else { return nil }
        let found = threads.withLock { list in list.firstIndex { $0.key == key }.map { list.remove(at: $0).thread } }
        guard let found, found.link == link.id else { return nil }
        let marks = request.messages.map(Mark.init), rest = request.messages.dropFirst(found.sent.count)
        guard found.setup == setup, marks.starts(with: found.sent), rest.first?.role == .assistant, rest.count > 1, rest.dropFirst().allSatisfy({ $0.role == .user }) else {
            link.close(found.id)
            return nil
        }
        return (found, Array(rest.dropFirst()))
    }
    func keep(_ thread: Thread, key: String, link: any AgentLink) {
        let old = threads.withLock { list -> [Thread] in
            let same = list.filter { $0.key == key }
            list.removeAll { $0.key == key }
            list.append((key, thread))
            let extra = list.prefix(max(0, list.count - Self.limit))
            list.removeFirst(extra.count)
            return (same + extra).map(\.thread)
        }
        for thread in old where thread.link == link.id { link.close(thread.id) }
    }
}
