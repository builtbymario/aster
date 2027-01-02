import AsterKit
import Foundation
import Observation

/// The lists that several screens share, kept in step with the store. Reloads only what changed.
@Observable final class Library {
    private(set) var conversations: [Conversation] = []
    private(set) var projects: [Project] = []
    private(set) var tasks: [TaskItem] = []
    /// Open cards, newest first.
    private(set) var feed: [FeedCard] = []
    /// Work in progress, newest first.
    private(set) var running: [RunRecord] = []
    private(set) var loaded = false
    private(set) var hasMore = false
    /// The last thing that failed, for the interface to show once.
    var failure: String?

    /// Hidden while the person can still undo the deletion.
    private var deleting: Set<UUID> = []
    @ObservationIgnored private let store: any WorkspaceStore
    @ObservationIgnored private var dirty: Set<Slice> = []
    @ObservationIgnored private var reloading = false
    @ObservationIgnored private var limit = 80
    /// Lets open conversations follow what others write.
    @ObservationIgnored var observer: ((StoreChange) -> Void)?
    private enum Slice: CaseIterable { case conversations, projects, tasks, feed, running }

    init(store: any WorkspaceStore) { self.store = store }

    var visible: [Conversation] { conversations.filter { !deleting.contains($0.id) } }
    var pinned: [Conversation] { visible.filter(\.pinned) }
    var recent: [Conversation] { visible.filter { !$0.pinned } }
    var decisions: [FeedCard] { feed.filter { $0.kind == .decision } }
    func project(_ id: UUID?) -> Project? { id.flatMap { id in projects.first { $0.id == id } } }
    func conversation(_ id: UUID) -> Conversation? { conversations.first { $0.id == id } }

    /// Loads everything once and then follows the store until the task is cancelled.
    func follow() async {
        let changes = store.changes()
        await reload(Set(Slice.allCases))
        loaded = true
        for await change in changes {
            observer?(change)
            switch change {
            case .conversation, .messages: mark(.conversations)
            case .projects: mark(.projects)
            case .tasks: mark(.tasks)
            case .feed: mark(.feed)
            case .run: mark(.running)
            default: break
            }
        }
    }
    private func mark(_ slice: Slice) {
        dirty.insert(slice)
        guard !reloading else { return }
        reloading = true
        Task {
            while !dirty.isEmpty { let next = dirty; dirty = []; await reload(next) }
            reloading = false
        }
    }
    private func reload(_ slices: Set<Slice>) async {
        do {
            for slice in slices {
                switch slice {
                case .conversations:
                    let all = try await store.conversations(kind: nil, project: nil, archived: false, limit: limit, before: nil)
                    hasMore = all.count == limit
                    assign(\.conversations, all.filter { $0.kind == .chat || $0.kind == .mission })
                case .projects: assign(\.projects, try await store.projects(archived: false))
                case .tasks: assign(\.tasks, try await store.tasks(project: nil, includeDone: false))
                case .feed: assign(\.feed, try await store.feed(state: .open, limit: 40))
                case .running:
                    assign(\.running, try await store.runs(feature: nil, limit: 40, before: nil).filter { $0.status == .running || $0.status == .waitingForUser })
                }
            }
        } catch { report(error) }
    }
    /// Skips equal values, so views that read a list do not redraw for nothing.
    private func assign<T: Equatable>(_ path: ReferenceWritableKeyPath<Library, T>, _ value: T) { if self[keyPath: path] != value { self[keyPath: path] = value } }

    func loadMore() { limit += 80; mark(.conversations) }
    func report(_ error: Error) { if !(error is CancellationError) { failure = error.localizedDescription } }

    // MARK: Changes the person makes

    func change(_ id: UUID, _ edit: @escaping (inout Conversation) -> Void) {
        perform { [store] in
            guard var conversation = try await store.conversation(id) else { return }
            edit(&conversation)
            try await store.save(conversation)
        }
    }
    func rename(_ id: UUID, to title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { change(id) { $0.title = title } }
    }
    func save(_ project: Project) { perform { [store] in try await store.save(project) } }
    func save(_ task: TaskItem) { perform { [store] in try await store.save(task) } }
    func deleteTask(_ id: UUID) { perform { [store] in try await store.deleteTask(id) } }
    func close(_ card: FeedCard, as state: FeedCard.State) {
        var card = card; card.state = state
        perform { [store, card] in try await store.save(card) }
    }

    /// Hides the conversation at once. `confirmDeletion` removes it for good; `undoDeletion` brings it back.
    func beginDeletion(_ id: UUID) { deleting.insert(id) }
    func undoDeletion(_ id: UUID) { deleting.remove(id) }
    /// Returns whether it was deleted.
    @discardableResult func confirmDeletion(_ id: UUID) async -> Bool {
        guard deleting.contains(id) else { return false }
        do { try await store.deleteConversation(id) } catch { deleting.remove(id); report(error); return false }
        conversations.removeAll { $0.id == id }
        deleting.remove(id)
        return true
    }
    private func perform(_ work: @escaping () async throws -> Void) {
        Task { do { try await work() } catch { report(error) } }
    }
}
