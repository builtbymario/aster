import AsterKit
import Foundation
import Observation

/// The models available now, shared by the picker and by every label that names one.
@Observable final class ModelShelf {
    private(set) var connections: [ModelConnection] = []
    private(set) var loaded = false
    private(set) var refreshing = false
    /// What each automatic choice would use now.
    private(set) var automatic: [ModelTier: Automatic] = [:]
    nonisolated struct Automatic: Equatable, Sendable { var ref: ModelRef; var reason: String? }
    @ObservationIgnored private let directory: any ModelDirectory
    init(directory: any ModelDirectory) { self.directory = directory }

    func follow() async {
        let changes = directory.changes()
        connections = await directory.connections()
        loaded = true
        for await _ in changes { connections = await directory.connections() }
    }
    func refresh() async {
        guard !refreshing else { return }
        refreshing = true; defer { refreshing = false }
        await directory.refresh()
        connections = await directory.connections()
    }
    /// The router decides: it also knows the rules of the company and the plans that have run out.
    func findAutomatic(_ router: any ModelRouting) async {
        for tier in ModelTier.allCases {
            let ref = try? await router.resolve(.automatic(tier))
            var found: Automatic?
            if let ref { found = Automatic(ref: ref, reason: await directory.reason(for: ref, tier: tier)) }
            if automatic[tier] != found { automatic[tier] = found }
        }
    }
    /// The connection whose plan the next message uses, when it has something to say about it. The router
    /// is asked about an automatic choice only if such a connection exists.
    func plan(for route: ModelRoute, router: any ModelRouting) async -> ModelConnection? {
        let plans = connections.filter { $0.usagePage != nil }
        guard !plans.isEmpty else { return nil }
        let ref: ModelRef? = if case .exact(let ref) = route { ref } else { try? await router.resolve(route) }
        return plans.first { $0.id == ref?.provider }
    }
    func info(_ ref: ModelRef) -> ModelInfo? { connections.first { $0.id == ref.provider }?.models.first { $0.ref == ref } }
    func name(_ ref: ModelRef) -> String { info(ref)?.name ?? ref.model }
    func name(_ route: ModelRoute) -> String { switch route { case .exact(let ref): name(ref); case .automatic(let tier): tier.name } }
}

nonisolated extension ModelTier {
    var name: String { switch self { case .fast: L("Rápido"); case .balanced: L("Equilibrado"); case .deep: L("Profundo"); case .onDevice: L("Solo en este Mac") } }
    var detail: String {
        switch self {
        case .fast: L("Respuestas inmediatas para cosas sencillas")
        case .balanced: L("El mejor para el día a día")
        case .deep: L("Piensa más: planes, análisis y revisiones")
        case .onDevice: L("Nada sale de tu ordenador")
        }
    }
    var symbol: String { switch self { case .fast: "bolt"; case .balanced: "circle.lefthalf.filled"; case .deep: "brain"; case .onDevice: "laptopcomputer" } }
}
nonisolated extension Effort {
    var name: String { switch self { case .minimal: L("Mínimo"); case .low: L("Bajo"); case .medium: L("Medio"); case .high: L("Alto"); case .max: L("Máximo") } }
}

/// What the picker lists for a search. Pure.
nonisolated struct ModelMenu: Equatable, Sendable {
    struct Group: Identifiable, Equatable, Sendable { var connection: ModelConnection; var models: [ModelInfo]; var id: String { connection.id } }
    var tiers: [ModelTier]
    var favourites: [ModelInfo]
    var groups: [Group]
    /// Everything that can be chosen, from top to bottom, for the arrow keys. A favourite appears twice on screen but once here.
    var routes: [ModelRoute]

    init(_ connections: [ModelConnection], query: String, favourites: Set<ModelRef>) {
        let searching = !query.allSatisfy(\.isWhitespace)
        tiers = Fuzzy.rank(ModelTier.allCases, query: query) { $0.name }
        // While searching, one result per model: the group already shows the star.
        self.favourites = searching ? [] : connections.flatMap(\.models).filter { favourites.contains($0.ref) }
        groups = connections.compactMap { connection in
            let models = Fuzzy.rank(connection.models, query: query) { $0.name + " " + $0.ref.model + " " + connection.name }
            return models.isEmpty && searching ? nil : Group(connection: connection, models: models)
        }
        var seen: Set<ModelRoute> = []
        routes = (tiers.map(ModelRoute.automatic) + (self.favourites + groups.flatMap(\.models)).map { .exact($0.ref) }).filter { seen.insert($0).inserted }
    }
}
