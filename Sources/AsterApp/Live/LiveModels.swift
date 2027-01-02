import AsterAI
import AsterKit
import Foundation

/// What each connection offers now.
nonisolated struct LiveModels: ModelDirectory {
    let catalog: ModelCatalog, router: ModelRouter

    func connections() async -> [ModelConnection] {
        let quotas = router.latestQuotas
        return await catalog.all().map { listing in
            let status: ModelConnection.Status = listing.problem.map { .failed($0.message) } ?? (listing.updated == nil && listing.models.isEmpty ? .checking : .ready)
            return ModelConnection(id: listing.id, name: listing.connection.name, vendor: listing.connection.preset, kind: listing.connection.kind, status: status,
                                   models: listing.models.map(\.info), quota: quotas[listing.id])
        }
    }
    func refresh() async {
        await catalog.refresh(force: true)
        for listing in await catalog.all() { _ = try? await router.refreshQuota(listing.id) }
    }
    func reason(for ref: ModelRef, tier: ModelTier) async -> String? { await catalog.picks(for: tier).first { $0.ref == ref }?.reason }
    func changes() -> AsyncStream<Void> {
        let models = catalog.changes(), quotas = router.quotaChanges()
        return AsyncStream { feed in
            let work = [Task { for await _ in models { feed.yield() } }, Task { for await _ in quotas { feed.yield() } }]
            feed.onTermination = { _ in work.forEach { $0.cancel() } }
        }
    }
}

nonisolated struct LiveConnections: ConnectionManaging {
    let store: ConnectionStore, catalog: ModelCatalog, router: ModelRouter, directory: PlanDirectory

    func discover() async -> [FoundProvider] {
        async let servers = store.findLocalServers()
        let installed = await directory.entries().filter { $0.connection == nil && $0.status == .installed }.map {
            FoundProvider(id: $0.id, name: $0.name, detail: L("Instalado en este Mac"), way: .plan($0))
        }
        return await servers.map { FoundProvider(id: $0.id, name: $0.connection.name, detail: LF("En marcha, con %@ modelos", "\($0.models)"), way: .ready($0.connection)) } + installed
    }
    func check(_ connection: Connection, key: String?) async throws -> Int { try await store.check(connection, key: key).models }
    func add(_ connection: Connection, key: String?) async throws {
        let added = try await store.add(connection, key: key)
        await catalog.refresh(added.id, force: true)
    }
    func remove(_ id: String) async throws {
        guard try await directory.disconnect(connection: id) else {
            throw AsterError(.network, L("La conexión se ha quitado de Aster, pero OpenAI no ha confirmado el cierre de sesión. Ciérrala también en los ajustes de ChatGPT."))
        }
    }
    func plans() async -> [PlanEntry] { await directory.entries() }
    func signIn(plan: String) async throws {
        let connection = try await directory.connect(plan)
        await catalog.refresh(connection.id, force: true)
    }
    func setBackground(_ isAllowed: Bool, connection id: String) async throws { try await directory.setBackground(isAllowed, connection: id) }
    func tiers() async -> [ModelTier: ModelRef] {
        var chosen: [ModelTier: ModelRef] = [:]
        for tier in ModelTier.allCases { if let pick = await catalog.pick(for: tier), pick.isChosen { chosen[tier] = pick.ref } }
        return chosen
    }
    func choose(_ ref: ModelRef?, for tier: ModelTier) async throws { try await catalog.choose(ref, for: tier) }
    func settings() async -> ModelRouter.Settings { await router.settings() }
    func save(_ settings: ModelRouter.Settings) async throws { try await router.save(settings) }
    func spentThisMonth() async throws -> Double { try await router.spentThisMonth() }
}
