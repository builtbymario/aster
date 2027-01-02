import AsterAgent
import AsterAI
import AsterKit
import AsterMac
import AsterPolicy
import AsterStore
import Foundation

nonisolated struct LivePrivacy: PrivacyManaging {
    let store: WorkspaceDatabase, limits: PersonalLimits, policy: PolicyEngine, grants: FileGrants, secrets: KeychainSecrets

    func preferences() async -> PrivacyPreferences {
        let settings = await limits.current
        return PrivacyPreferences(hideSecrets: settings.hideSecrets, hidePersonalData: settings.hidePersonalData, retentionDays: try? await store.value(Int.self, for: SavedKey.retention))
    }
    func save(_ preferences: PrivacyPreferences) async throws {
        try await limits.change { $0.hideSecrets = preferences.hideSecrets; $0.hidePersonalData = preferences.hidePersonalData }
        // 0 keeps everything: a stored nil cannot be told from a choice that was never made.
        try await store.set(preferences.retentionDays ?? 0, for: SavedKey.retention)
        try await tidy()
    }
    /// Deletes what is older than the person, or their company, wants to keep.
    func tidy() async throws {
        let own = try await store.value(Int.self, for: SavedKey.retention).flatMap { $0 > 0 ? $0 : nil }
        guard let days = [own, await policy.managed().retentionDays].compactMap({ $0 }).min() else { return }
        try await store.applyRetention(days: days)
    }
    func folders() async -> [FolderGrant] { await grants.folders().map { FolderGrant(id: $0.id, url: $0.url, writable: $0.writable, missing: $0.missing) } }
    func addFolder(_ url: URL, writable: Bool) async throws { try await grants.add(url, writable: writable) }
    func removeFolder(_ id: UUID) async throws { try await grants.remove(id) }
    func rules() async -> [SavedRule] { policy.rules() }
    func revoke(_ id: SavedRule.ID) async throws { try await policy.revoke(id) }
    func export(to url: URL) async throws { _ = try await store.exportEverything(to: url) }
    func deleteEverything() async throws {
        try await store.deleteEverything()
        try await policy.revokeAll()
        try await secrets.deleteEverything()
    }
}

/// Signs in with the browser and waits for it on a loopback address of this Mac.
actor LoopbackSignIn: SignInBrowser {
    private let openPage: @Sendable (URL) async -> Bool
    /// The answer has to carry the value the sign-in page was opened with.
    private var waiting: [URL: (receiver: LoopbackReceiver, state: Locked<String?>)] = [:]
    init(openPage: @escaping @Sendable (URL) async -> Bool) { self.openPage = openPage }

    func redirectURI() async throws -> URL {
        let state = Locked<String?>(nil)
        let receiver = try LoopbackReceiver(path: "/callback") { query in state.current.map { $0 == query["state"] } ?? false }
        guard let address = URL(string: "http://127.0.0.1:\(receiver.port)/callback") else { throw AsterError(.internalError, L("No se ha podido preparar el inicio de sesión en este Mac. Cierra otras apps y vuelve a intentarlo.")) }
        waiting[address] = (receiver, state)
        return address
    }
    func open(_ page: URL, redirect: URL) async throws -> URL {
        guard let (receiver, state) = waiting.removeValue(forKey: redirect), let expected = URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "state" })?.value, !expected.isEmpty else {
            throw AsterError(.invalidResponse, L("El servicio no ha preparado bien el inicio de sesión. Vuelve a intentarlo."))
        }
        state.withLock { $0 = expected }
        guard await openPage(page) else { receiver.fail(AsterError(.internalError, L("No se ha podido abrir el navegador."))); throw AsterError(.internalError, L("No se ha podido abrir el navegador.")) }
        let query = try await withThrowingTaskGroup(of: LoopbackReceiver.Query.self) { group in
            group.addTask { try await receiver.wait() }
            group.addTask {
                try await Task.sleep(for: .seconds(600))
                throw AsterError(.timeout, L("El inicio de sesión ha tardado demasiado. Vuelve a intentarlo."))
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw CancellationError() }
            return first
        }
        return redirect.appending(queryItems: query.map { URLQueryItem(name: $0.key, value: $0.value) })
    }
}

nonisolated struct LiveConnectors: ConnectorManaging {
    let manager: MCPManager

    func connectors() async -> [ConnectorInfo] {
        await manager.status().map { status in
            let state: ConnectorInfo.Status = switch status.state { case .needsSignIn: .needsSignIn; case .failed(let reason): .failed(reason); case .off, .idle, .connecting, .ready: .ready }
            return ConnectorInfo(server: status.server, status: state, tools: status.tools.filter { $0.review == .approved }.map(Self.tool), toReview: status.toReview.map(Self.tool))
        }
    }
    func catalogue() async -> [ConnectorOffer] {
        ConnectorCatalog.all.compactMap { entry in
            let needs: ConnectorOffer.Need = switch entry.signIn { case .browser: .browser; case .browserWithOwnApplication: .clientID; case .token: .token }
            return URL(string: entry.address).map { ConnectorOffer(id: entry.id, name: entry.name, summary: entry.summary, address: $0, needs: needs, note: entry.note, documentation: URL(string: entry.documentation)) }
        }
    }
    func connect(_ offer: ConnectorOffer, secret: String?, clientID: String?) async throws {
        guard let entry = ConnectorCatalog.all.first(where: { $0.id == offer.id }) else { throw AsterError(.notFound, L("Este servicio ya no está en la lista.")) }
        let secret = secret?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "", clientID = clientID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isComplete = switch entry.signIn { case .browser: true; case .token: !secret.isEmpty; case .browserWithOwnApplication: !clientID.isEmpty }
        guard isComplete, let server = entry.server(clientID: clientID.isEmpty ? nil : clientID) else { throw AsterError(.invalidInput, L("Falta el dato que pide el servicio.")) }
        try await manager.save(server, values: entry.signIn == .token ? ["Authorization": "Bearer " + secret] : [:], clientSecret: entry.signIn == .browserWithOwnApplication && !secret.isEmpty ? secret : nil)
        if entry.signIn != .token { try await manager.signIn(server.id) } else { try await manager.connect(server.id) }
    }
    func save(_ server: MCPServer) async throws { try await manager.save(server) }
    func add(json: String) async throws -> Int {
        let found = try MCPImporter.parse(json), usable = found.filter { $0.problem == nil }
        guard !usable.isEmpty else { throw AsterError(.invalidInput, found.first?.problem ?? L("No hay ningún conector en este texto.")) }
        for item in usable { try await manager.save(item.server, values: item.values) }
        return usable.count
    }
    func approve(_ id: UUID, tools: Set<String>) async throws { try await manager.approve(id, tools: tools) }
    func signIn(_ id: UUID) async throws { try await manager.signIn(id) }
    func remove(_ id: UUID) async throws { try await manager.remove(id) }

    private static func tool(_ tool: MCPToolInfo) -> ConnectorTool {
        ConnectorTool(name: tool.name, summary: tool.description, effect: tool.saysReadOnly ? .readExternal : tool.saysDestructive ? .irreversible : .writeExternal, previous: tool.previousDescription)
    }
}

/// The search service for models without their own.
nonisolated struct LiveSearch: WebSearching {
    let store: any WorkspaceStore, secrets: any SecretStore
    func service() async -> WebSearchService? { try? await store.value(WebSearchChoice.self, for: SavedKey.search)?.service }
    func save(_ service: WebSearchService?, key: String?) async throws {
        guard let service else { return try await store.set(WebSearchChoice?.none, for: SavedKey.search) }
        if let key, !key.isEmpty { try await secrets.setSecret(key, for: WebSearchChoice.account(service)) }
        try await store.set(WebSearchChoice(service: service), for: SavedKey.search)
    }
}

nonisolated struct LivePhone: PhonePairing {
    let host: RemoteHost, store: any WorkspaceStore
    private static let life: TimeInterval = 600

    func relay() async -> String? { try? await store.value(String.self, for: SavedKey.relay) }
    func setRelay(_ address: String) async throws {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        // The same check a pairing makes, before there is one.
        guard (try? RemotePairing(relay: address, name: "")) != nil else { throw AsterError(.invalidInput, L("Escribe la dirección de un servidor que empiece por wss://.")) }
        try await store.set(address, for: SavedKey.relay)
    }

    func phones() async -> [PairedPhone] {
        guard let pairing = try? await host.pairing(), let seen = await host.lastSeen() else { return [] }
        return [PairedPhone(id: pairing.id, name: L("iPhone"), lastSeen: seen)]
    }
    func invite() async throws -> PairingInvitation {
        guard let relay = await relay(), !relay.isEmpty else { throw AsterError(.notConfigured, L("Escribe primero la dirección de tu servidor de enlace.")) }
        let pairing = try await host.pair(relay: relay, name: ProcessInfo.processInfo.hostName), expires = Date(timeIntervalSinceNow: Self.life)
        // A code left on a screen or in a photo must not open this Mac later.
        Task { [host] in
            try? await Task.sleep(for: .seconds(Self.life))
            if let current = try? await host.pairing(), current.id == pairing.id, await host.lastSeen() == nil { try? await host.unpair() }
        }
        return PairingInvitation(link: try pairing.code, expires: expires)
    }
    func waitForPhone() async throws -> PairedPhone {
        for await status in await host.changes() where status == .online { if let phone = await phones().first { return phone } }
        throw CancellationError()
    }
    func remove(_ id: String) async throws { try await host.unpair() }
}

/// The company this Mac works for: its installed settings, its Hub and the models it serves.
nonisolated struct LiveCompany: CompanyManaging {
    let hub: HubClient, managed: ManagedPreferences, policy: PolicyEngine, connections: ConnectionStore, catalog: ModelCatalog, audit: AuditDatabase, follower: HubFollower, work: HubWork, version: String
    let openPage: @Sendable (URL) async -> Bool
    private static let connection = "hub"

    func state() async -> CompanyState? {
        let account = await hub.account(), signed = await hub.policy(), mdm = managed.read().policy
        guard account != nil || mdm != nil else { return nil }
        var merged = ManagedPolicy.merge([mdm, signed?.policy].compactMap { $0 })
        if merged.organization == nil { merged.organization = account?.organization.name }
        return CompanyState(policy: merged, hub: account?.hub, person: account?.user.name ?? "", team: account?.user.team ?? "", checked: signed?.issued)
    }
    func enroll(hub address: URL, code: String) async throws {
        // The audit so far is the person's: the company only gets what happens from here on.
        try await AuditFeed.startNow(audit)
        let account = try await hub.enroll(hub: address, code: code, device: HubDevice(name: ProcessInfo.processInfo.hostName, appVersion: version))
        try await refresh()
        if try await connections.connection(Self.connection) != nil { try await connections.remove(Self.connection) }
        try await connections.add(Connection(id: Self.connection, preset: "hub", name: account.organization.name, kind: .hub, baseURL: account.hub.absoluteString, secretAccount: HubClient.tokenAccount))
        await catalog.refresh(Self.connection, force: true)
        await follower.start()
    }
    func signIn(hub address: URL) async throws {
        guard try await hub.info(hub: address).sso else { throw AsterError(.unsupported, L("Este servidor no permite entrar con la cuenta de empresa. Pide un código a tu administrador.")) }
        guard await openPage(HubAddress.signIn(hub: address)) else { throw AsterError(.internalError, L("No se ha podido abrir el navegador.")) }
    }
    func refresh() async throws { policy.update(hub: try await hub.refreshPolicy().policy) }
    func leave() async throws {
        try await hub.signOut()
        // Lumi goes on here with what the Hub was doing.
        try await work.bringHome()
        policy.update(hub: nil)
        try await connections.remove(Self.connection)
        await catalog.refresh()
    }
}
