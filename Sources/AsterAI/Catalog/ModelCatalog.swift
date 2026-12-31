import AsterKit
import Foundation

/// Every model of every connection, asked live and kept for a few hours, plus the person's favourites
/// and which model does each kind of work.
public actor ModelCatalog {
    /// One connection and what it offers now.
    public struct Listing: Sendable, Hashable, Identifiable {
        public var connection: Connection
        public var models: [ModelRecord]
        /// When the provider last answered; nil before the first time.
        public var updated: Date?
        /// Why the last attempt failed. The models of the time before are still here.
        public var problem: AsterError?
        public var id: String { connection.id }
    }
    /// The model that does a kind of work, and why.
    public struct Pick: Sendable, Hashable {
        public var ref: ModelRef
        /// One sentence for the person.
        public var reason: String
        /// The person chose it.
        public var isChosen: Bool
    }
    struct CachedList: Sendable, Codable {
        var records: [ModelRecord]
        var etag: String?
        var date: Date
    }

    private let connections: ConnectionStore
    private let storage: ModelStorage
    private let bundled: BundledCatalog
    private let now: @Sendable () -> Date
    private let broadcast = Broadcast<Void>()
    private var listings: [Listing] = []
    /// As the providers gave them, before completing.
    private var lists: [String: CachedList] = [:]
    private var refreshing: [String: Task<Void, Never>] = [:]
    private var attempts: [String: Date] = [:]
    private var preferences: Preferences?
    private struct Preferences: Codable, Sendable {
        var favourites: [ModelRef] = []
        var tiers: [String: ModelRef] = [:]
    }
    private static let preferencesKey = "ai.models.preferences"
    private static let lifetime: TimeInterval = 6 * 3600
    /// After a failure, how long to leave a provider alone.
    private static let retry: TimeInterval = 60
    static func cacheKey(_ connection: String) -> String { "ai.models.list." + connection }

    public init(connections: ConnectionStore) { self.init(connections: connections, bundled: .shared) }
    init(connections: ConnectionStore, bundled: BundledCatalog, now: @escaping @Sendable () -> Date = { Date() }) {
        self.connections = connections; storage = connections.storage; self.bundled = bundled; self.now = now
    }

    // MARK: Models

    /// Listings, models, favourites or tiers changed.
    public nonisolated func changes() -> AsyncStream<Void> { broadcast.stream() }

    /// What is known now, without the network. `everything` adds models that do not chat.
    public func all(everything: Bool = false) async -> [Listing] {
        await synchronize()
        return listings.map { listing in
            var listing = listing
            if !everything { listing.models.removeAll { !$0.isChat || $0.deprecated } }
            return listing
        }
    }
    /// Asks the providers again when their list is old, or always with `force`. One that fails keeps its last list.
    public func refresh(_ connection: String? = nil, force: Bool = false) async {
        await synchronize()
        let tasks = listings.filter { (connection == nil || $0.id == connection) && (force && $0.connection.enabled || isDue($0)) }.map { listing in
            // Two windows asking at once share one request.
            if let running = refreshing[listing.id] { return running }
            let task = Task { await self.ask(listing.connection) }
            refreshing[listing.id] = task
            return task
        }
        for task in tasks { await task.value }
    }
    private func isDue(_ listing: Listing) -> Bool {
        guard listing.connection.enabled, listing.updated.map({ now().timeIntervalSince($0) > Self.lifetime }) ?? true else { return false }
        return attempts[listing.id].map { now().timeIntervalSince($0) > Self.retry } ?? true
    }
    public func record(_ ref: ModelRef) async -> ModelRecord? {
        await synchronize()
        return connections.factory.directory.record(ref)
    }

    private func ask(_ connection: Connection) async {
        let old = lists[connection.id]
        attempts[connection.id] = now()
        var problem: AsterError?, fresh: CachedList?
        do {
            let provider = try await connections.provider(connection.id)
            if let listing = provider as? any ModelListing {
                let answer = try await listing.list(etag: old?.etag)
                if let records = answer.records { fresh = CachedList(records: records, etag: answer.etag, date: now()) } else if var same = old { same.date = now(); fresh = same }
            } else { fresh = CachedList(records: try await provider.models().map { ModelRecord($0, isDescribed: !$0.capabilities.isEmpty) }, etag: nil, date: now()) }
        } catch let error as AsterError { problem = error } catch { problem = AsterError(.network, LF("«%@» no respondió. Vuelve a intentarlo.", connection.name)) }
        refreshing[connection.id] = nil
        // The connection may have changed or gone while it answered.
        guard let index = listings.firstIndex(where: { $0.connection == connection }) else { return }
        if let fresh {
            lists[connection.id] = fresh
            listings[index].updated = fresh.date
            try? await storage.set(fresh, for: Self.cacheKey(connection.id))
        }
        if let index = listings.firstIndex(where: { $0.connection == connection }) { listings[index].problem = problem }
        rebuild()
    }

    /// Follows the connections: forgets the removed ones and loads the cache of the new ones.
    private func synchronize() async {
        let current = (try? await connections.all()) ?? []
        guard current != listings.map(\.connection) else { return }
        var loaded: [String: CachedList] = [:]
        for connection in current where !listings.contains(where: { $0.connection == connection }) {
            loaded[connection.id] = try? await storage.value(CachedList.self, for: Self.cacheKey(connection.id))
        }
        let known = Dictionary(listings.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        listings = current.map { connection in
            if let same = known[connection.id], same.connection == connection { return same }
            lists[connection.id] = loaded[connection.id]
            attempts[connection.id] = nil
            return Listing(connection: connection, models: [], updated: loaded[connection.id]?.date)
        }
        lists = lists.filter { entry in current.contains { $0.id == entry.key } }
        rebuild()
    }

    /// Joins what each provider says with the bundled facts and OpenRouter's public descriptions.
    private func rebuild() {
        let market = marketplace()
        for index in listings.indices {
            let connection = listings[index].connection
            let preset = connections.factory.preset(connection.preset)
            let section = preset?.catalog ?? connection.preset
            var records = lists[connection.id]?.records ?? []
            if preset?.models == .catalog { records = bundled.records(section).map { $0.moved(to: connection.id) } }
            let listed = Set(records.map(\.info.ref.model))
            records += connection.models.filter { !listed.contains($0) }.map {
                ModelRecord(ModelInfo(ref: ModelRef(provider: connection.id, model: $0), name: ModelNames.readable($0)), isDescribed: false)
            }
            records = records.map { record in
                var record = bundled.complete(record, provider: section, kind: connection.kind)
                if connection.kind == .apiKey, connection.preset != "openrouter", !record.isDescribed || record.info.pricing == nil, let seen = market[Self.maker(connection.preset) + "/" + ModelNames.normal(record.info.ref.model)] {
                    record = record.completed(with: seen)
                }
                if connection.kind != .apiKey, connection.kind != .hub { record.info.pricing = nil }
                return record
            }
            listings[index].models = records
            connections.factory.directory.replace(records, connection: connection.id)
        }
        broadcast.send(())
    }
    /// OpenRouter describes new models of every vendor before an update of Aster can.
    private func marketplace() -> [String: ModelRecord] {
        guard let source = listings.first(where: { $0.connection.preset == "openrouter" && $0.connection.enabled }), let list = lists[source.id] else { return [:] }
        let day = Date.ISO8601FormatStyle().year().month().day().format(list.date)
        return list.records.reduce(into: [:]) { table, record in
            guard let vendor = record.vendor, !record.info.ref.model.contains(":") else { return }
            var record = record
            if record.info.pricing != nil { record.priceSource = "openrouter.ai"; record.priceDate = day }
            table[vendor + "/" + ModelNames.normal(record.info.ref.model)] = record
        }
    }
    private static func maker(_ preset: String) -> String {
        ["gemini": "google", "xai": "x-ai", "mistral": "mistralai", "moonshot": "moonshotai", "zai": "z-ai", "alibaba": "qwen"][preset] ?? preset
    }

    // MARK: Favourites and kinds of work

    public func favourites() async -> [ModelRef] { await loadPreferences().favourites }
    public func setFavourite(_ ref: ModelRef, _ isFavourite: Bool) async throws {
        try await changePreferences { $0.favourites.removeAll { $0 == ref }; if isFavourite { $0.favourites.append(ref) } }
    }
    /// The model the person wants for a kind of work; nil goes back to the automatic pick.
    public func choose(_ ref: ModelRef?, for tier: ModelTier) async throws { try await changePreferences { $0.tiers[tier.rawValue] = ref } }
    public func pick(for tier: ModelTier) async -> Pick? { await picks(for: tier).first }

    /// Models for a kind of work, best first. The person's choice leads while it exists.
    public func picks(for tier: ModelTier) async -> [Pick] {
        await synchronize()
        // With something to offer, old lists are renewed in the background; with nothing, it is worth waiting.
        if listings.contains(where: isDue) {
            if listings.contains(where: { $0.connection.enabled && !$0.models.isEmpty }) { Task { await refresh() } } else { await refresh() }
        }
        let chosen = await loadPreferences().tiers[tier.rawValue]
        var picks = candidates(for: tier).map { Pick(ref: $0.record.info.ref, reason: reason($0, tier: tier), isChosen: false) }
        if let chosen, let listing = listings.first(where: { $0.id == chosen.provider && $0.connection.enabled }), listing.models.contains(where: { $0.info.ref == chosen }) {
            picks.removeAll { $0.ref == chosen }
            picks.insert(Pick(ref: chosen, reason: L("Lo elegiste tú."), isChosen: true), at: 0)
        }
        return picks
    }
    /// The same model at other connections.
    func equivalents(of ref: ModelRef) async -> [ModelRef] {
        await synchronize()
        let name = ModelNames.normal(ref.model)
        return listings.filter { $0.connection.enabled && $0.id != ref.provider }.compactMap { listing in
            listing.models.first { ModelNames.normal($0.info.ref.model) == name && !$0.info.ref.model.contains(":") }?.info.ref
        }
    }

    private struct Candidate {
        var record: ModelRecord
        var connection: Connection
        var group: Int
        var match: (index: Int, version: [Int])?
        var position: Int
    }
    private func candidates(for tier: ModelTier) -> [Candidate] {
        var all: [Candidate] = []
        for listing in listings where listing.connection.enabled {
            let isHere = listing.connection.kind == .onDevice || (listing.connection.kind == .local && address(of: listing.connection).map(LocalNetwork.isThisMac) == true)
            for record in listing.models where record.isChat && !record.deprecated {
                let isRemote = record.traits.contains("remote")
                if tier == .onDevice, !isHere || isRemote { continue }
                // What the company or a plan already pays goes first. Plans run through other apps, which start slowly.
                let group = switch listing.connection.kind {
                case .hub: 0
                case .plan: tier == .fast ? 2 : 1
                case .apiKey: tier == .fast ? 1 : 2
                case .local: isRemote ? 3 : 4
                case .onDevice: 5
                }
                all.append(Candidate(record: record, connection: listing.connection, group: group + (record.acceptsTools ? 0 : 10), match: bundled.pattern(for: record.info.ref.model, tier: tier), position: all.count))
            }
        }
        return all.sorted { a, b in
            if a.group != b.group { return a.group < b.group }
            if a.match?.index != b.match?.index { return (a.match?.index ?? .max) < (b.match?.index ?? .max) }
            if let x = a.match?.version, let y = b.match?.version, x != y { return y.lexicographicallyPrecedes(x) }
            // The vendor itself before a reseller, and the short name before a dated copy.
            if (a.record.vendor == nil) != (b.record.vendor == nil) { return a.record.vendor == nil }
            if a.match != nil, a.record.info.ref.model.count != b.record.info.ref.model.count { return a.record.info.ref.model.count < b.record.info.ref.model.count }
            if a.match == nil, let x = a.record.info.released, let y = b.record.info.released, x != y { return x > y }
            return a.position < b.position
        }
    }
    private func address(of connection: Connection) -> String? { (connection.baseURL ?? connections.factory.preset(connection.preset)?.baseURL).flatMap { URL(string: $0)?.host } }

    private func reason(_ candidate: Candidate, tier: ModelTier) -> String {
        let why: String = switch candidate.connection.kind {
        case .hub: L("lo ofrece tu empresa")
        case .plan: L("ya lo cubre tu plan")
        case .local where !candidate.record.traits.contains("remote"): L("funciona en tu equipo, sin coste")
        case .onDevice: L("funciona en este Mac, sin conexión")
        default:
            if candidate.match == nil { L("es el más reciente de esta conexión") }
            else { switch tier { case .fast: L("responde rápido y cuesta poco"); case .deep: L("está pensado para trabajo difícil"); default: L("equilibra calidad y precio") } }
        }
        return LF("%@ de «%@»: %@.", candidate.record.info.name, candidate.connection.name, why)
    }

    private func loadPreferences() async -> Preferences {
        if let preferences { return preferences }
        let stored = (try? await storage.value(Preferences.self, for: Self.preferencesKey)) ?? Preferences()
        if preferences == nil { preferences = stored }
        return preferences ?? stored
    }
    private func changePreferences(_ change: (inout Preferences) -> Void) async throws {
        var new = await loadPreferences()
        change(&new)
        preferences = new
        broadcast.send(())
        try await storage.set(new, for: Self.preferencesKey)
    }
}

extension ModelRecord {
    func moved(to connection: String) -> ModelRecord { var copy = self; copy.info.ref.provider = connection; return copy }
}
