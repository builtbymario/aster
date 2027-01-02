import AsterKit
import Foundation

/// The responsibilities that the company's Hub looks after, also with this Mac off. It keeps them the
/// same on both sides and brings what the Hub finds: two short requests a round, and nothing in between.
public actor HubWork {
    /// What both sides had after the last round. It tells which of them changed something since.
    public struct Agreement: Sendable, Codable, Hashable {
        var items: [UUID: Responsibility] = [:]
        /// Cards still open in the Hub.
        var cards: Set<UUID> = []
        /// The date of the newest card, by the clock of the Hub.
        var newest: Date?
    }
    private let hub: HubClient, store: any WorkspaceStore, storage: PolicyStorage<Agreement>
    private let sleep: @Sendable (TimeInterval) async throws -> Void, deliver: @Sendable ([FeedCard]) async -> Void
    private var last: Task<Void, any Error>?, soon: Task<Void, Never>?

    /// `deliver` shows the cards that the Hub made, which are not in the store yet.
    public init(hub: HubClient, store: any WorkspaceStore, storage: PolicyStorage<Agreement>, sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
                deliver: @escaping @Sendable ([FeedCard]) async -> Void) {
        self.hub = hub; self.store = store; self.storage = storage; self.sleep = sleep; self.deliver = deliver
    }

    /// One round in both directions. Rounds never overlap.
    public func sync() async throws {
        let before = last
        let round = Task { _ = await before?.result; try await exchange() }
        last = round
        try await round.value
    }
    /// Something changed here. It waits for the person to stop writing: the Hub looks at a new address at once.
    /// Without network the next round sends it.
    public func changed() {
        soon?.cancel()
        soon = Task { [sleep] in if (try? await sleep(4)) != nil, !Task.isCancelled { try? await push() } }
    }
    /// Sends what the person has changed. Costs nothing when that is not in the Hub.
    public func push() async throws {
        let mine = try await ours(), agreed = try await storage.load()?.items ?? [:]
        guard Set(mine.keys) != Set(agreed.keys) || mine.contains(where: { id, item in agreed[id].map(item.isEdited) ?? true }) else { return }
        try await sync()
    }
    public func looksAfter(_ id: UUID) async throws -> Bool { try await ours()[id] != nil }
    /// Asks the Hub to look now and waits half a minute at most for what it finds.
    public func run(_ id: UUID) async throws {
        try await sync()
        guard try await storage.load()?.items[id] != nil else { throw AsterError(.invalidInput, try await ours()[id]?.problem ?? L("Este encargo no está en el Hub.")) }
        let before = try await ours()[id]?.lastRun
        try await hub.runResponsibility(id)
        for _ in 0..<15 {
            try await sleep(2)
            try await sync()
            if try await ours()[id]?.lastRun != before { return }
        }
    }
    /// This Mac left the company: Lumi goes on here with what the Hub was doing.
    public func bringHome() async throws {
        for var item in try await ours().values { item.hub = nil; item.problem = nil; try await store.save(item) }
        if try await storage.load() != nil { try await storage.save(nil) }
    }

    // MARK: One round

    private func exchange() async throws {
        var agreed = try await storage.load() ?? Agreement()
        let before = agreed
        try await exchangeItems(&agreed)
        if agreed != before { try await storage.save(agreed) }
        let items = agreed
        try await exchangeCards(&agreed)
        if agreed != items { try await storage.save(agreed) }
    }

    private func exchangeItems(_ agreed: inout Agreement) async throws {
        let mine = try await ours(), theirs = Dictionary(try await hub.responsibilities().map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        for id in Set(mine.keys).union(theirs.keys).union(agreed.items.keys) {
            do {
                switch (mine[id], theirs[id]) {
                case (let here?, let there?):
                    let old = agreed.items[id] ?? there
                    agreed.items[id] = try await keep(here.isEdited(from: old) ? hub.update(here.toSend(old: old, now: there)) : there, over: here)
                case (let here?, nil) where agreed.items[id] == nil:
                    agreed.items[id] = try await keep(hub.create(here.toSend(old: here, now: here)), over: here)
                case (var here?, nil):
                    // Somebody removed it there. It stays here, stopped: losing it must be the person's choice.
                    here.hub = nil; here.enabled = false; here.problem = L("Ya no está en el Hub. Reanúdalo para seguir en este Mac.")
                    try await store.save(here); agreed.items[id] = nil
                case (nil, let there?) where agreed.items[id] == nil: agreed.items[id] = try await keep(there, over: nil)
                case (nil, .some): try await hub.deleteResponsibility(id); agreed.items[id] = nil
                case (nil, nil): agreed.items[id] = nil
                }
            } catch let error as AsterError where [.invalidInput, .unsupported, .blockedByPolicy].contains(error.code) {
                // Only the person can put it right; the rest of the round goes on.
                if var here = mine[id], here.problem != error.message { here.problem = error.message; try await store.save(here) }
            }
        }
    }
    /// Saves what the Hub has, unless the person changed it meanwhile: the next round sends that.
    private func keep(_ theirs: Responsibility, over here: Responsibility?) async throws -> Responsibility {
        var item = theirs
        item.hub = true; item.project = here?.project
        // The Hub trims; the space somebody has just typed stays.
        if let here {
            if here.title.trimmed == item.title { item.title = here.title }
            if here.brief.trimmed == item.brief { item.brief = here.brief }
        }
        let now = try await store.responsibilities().first { $0.id == item.id }
        if now == here, now != item { try await store.save(item) }
        return item
    }

    private func exchangeCards(_ agreed: inout Agreement) async throws {
        let known = Dictionary(try await store.feed(state: nil, limit: 1000).map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        // First what was answered here, so the list below already has it.
        for id in agreed.cards where known[id]?.state != .open {
            do { if let state = known[id]?.state { try await hub.setFeedCard(id, state) } } catch let error as AsterError where error.code == .notFound {}
            agreed.cards.remove(id)
        }
        var fresh: [FeedCard] = []
        for card in try await hub.feed(since: agreed.newest) {
            agreed.newest = max(agreed.newest ?? card.created, card.created)
            if card.state == .open {
                if agreed.cards.insert(card.id).inserted, known[card.id] == nil { fresh.append(card) }
            } else {
                agreed.cards.remove(card.id)
                if var here = known[card.id], here.state == .open { here.state = card.state; try await store.save(here) }
            }
        }
        if !fresh.isEmpty { await deliver(fresh) }
    }

    private func ours() async throws -> [UUID: Responsibility] {
        Dictionary(try await store.responsibilities().filter { $0.hub == true }.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
    }
}

private extension Responsibility {
    /// Whether the person changed something: dates of runs, problems and projects belong to one side only.
    func isEdited(from other: Responsibility) -> Bool {
        func own(_ item: Responsibility) -> Responsibility {
            var item = item
            item.lastRun = nil; item.nextRun = nil; item.problem = nil; item.project = nil; item.hub = nil; item.created = .distantPast
            item.title = item.title.trimmed; item.brief = item.brief.trimmed; item.notes = item.notes.trimmed
            return item
        }
        return own(self) != own(other)
    }
    /// The Hub's Lumi writes notes too: hers stay unless the person touched them.
    func toSend(old: Responsibility, now: Responsibility) -> Responsibility {
        var item = self
        item.lastRun = nil; item.nextRun = nil; item.problem = nil; item.project = nil; item.hub = true
        if notes == old.notes { item.notes = now.notes }
        return item
    }
}
private extension String { var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) } }
