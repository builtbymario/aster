import AsterAI
import AsterKit
import AsterStore
import Foundation
import Testing
@testable import AsterPolicy

private let hub = ProcessInfo.processInfo.environment["ASTER_HUB"].flatMap(URL.init(string:))

/// Everything the Mac asks a Hub, over the network of this machine and against a real one. scripts/ci/hub-live.sh starts it.
@Suite(.enabled(if: hub != nil)) struct HubLiveTests {
    private actor Keys: SecretStore {
        private var values: [String: String] = [:]
        func secret(_ account: String) -> String? { values[account] }
        func setSecret(_ value: String?, for account: String) { values[account] = value }
    }
    /// What the company sees, by asking its Hub directly.
    private struct Company: Decodable { var audit: [String], cards: [String] }
    private func company(_ path: String = "") async throws -> Company {
        let address = try #require(ProcessInfo.processInfo.environment["ASTER_HUB_CONTROL"].flatMap { URL(string: $0 + "/" + path) })
        return try JSONDecoder().decode(Company.self, from: await get(HTTPRequest("GET", address)).body)
    }
    private func get(_ request: HTTPRequest) async throws -> (status: Int, body: Data) {
        let (response, pieces) = try await URLSessionTransport().open(request)
        var body = Data()
        for try await piece in pieces { body += piece }
        return (response.status, body)
    }

    @Test func aPersonJoinsWorksAndLeaves() async throws {
        let hub = try #require(hub), code = try #require(ProcessInfo.processInfo.environment["ASTER_HUB_CODE"])
        let store = try WorkspaceDatabase.inMemory(), keys = Keys(), transport = URLSessionTransport()
        let client = HubClient(transport: transport, secrets: keys, storage: PolicyStorage(store: store, key: "hub"))

        // Joining: the code works once and the policy comes signed.
        #expect(try await client.info(hub: hub).name == "Brisa Cafés")
        let account = try await client.enroll(hub: hub, code: code, device: HubDevice(name: "Mac de Ana", appVersion: "1.0"))
        #expect(account.user.name == "Ana Ruiz" && account.user.team == "Ventas")
        let policy = try #require(await client.policy())
        #if canImport(CryptoKit)
        #expect(policy.verified && policy.policy.maximumAutonomy == .ask && policy.policy.redactPersonalData == true)
        #else
        #expect(!policy.verified && policy.policy == .careful, "Without a way to check the signature, the careful policy applies")
        #endif
        let stranger = HubClient(transport: transport, secrets: Keys(), storage: .memory)
        await #expect(throws: AsterError.self) { try await stranger.enroll(hub: hub, code: code, device: HubDevice(name: "Otro", appVersion: "1.0")) }

        // Models: only the ones the company allows, with its prices, and no key on this Mac.
        let connections = ConnectionStore(store: store, factory: ProviderFactory(transport: transport, secrets: keys)), catalog = ModelCatalog(connections: connections)
        try await connections.add(Connection(id: "hub", preset: "hub", name: account.organization.name, kind: .hub, baseURL: account.hub.absoluteString, secretAccount: HubClient.tokenAccount))
        await catalog.refresh("hub", force: true)
        let listing = try #require(await catalog.all(everything: true).first)
        #expect(listing.problem == nil && listing.models.map(\.info.ref.model) == ["mistral/small"] && listing.models.first?.info.pricing != nil)
        #expect(try await answer(connections.provider("hub"), "mistral/small") == "Hola desde el Hub")
        await #expect(throws: AsterError.self) { try await answer(connections.provider("hub"), "mistral/secret") }
        #expect(try await connections.provider("hub").quota() != nil)

        // Work with the Mac off: the Hub takes the responsibility, looks, judges with its own model and leaves a card.
        let shown = Locked<[FeedCard]>([])
        let work = HubWork(hub: client, store: store, storage: .init(store: store, key: "hub.work"), sleep: { _ in try await Task.sleep(for: .milliseconds(100)) }) { cards in
            shown.withLock { $0 += cards }
            for card in cards { _ = try? await store.save(card) }
        }
        var item = Responsibility(title: "Licitaciones", brief: "Avísame de plazos en https://web.example/obras", trigger: .interval(3600))
        item.hub = true
        try await store.save(item)
        try await work.push()
        // It looks at a new address at once, to know what is not news.
        try await until { try await work.sync(); return try await store.responsibilities().first?.lastRun != nil }
        #expect(try await store.responsibilities().first?.problem == nil && shown.withLock { $0.isEmpty })
        _ = try await company("later")
        try await work.run(item.id)
        var card = try #require(shown.withLock { $0.first })
        #expect(card.title == "Nuevo plazo" && card.responsibility == item.id && card.sources.first?.url == "https://web.example/obras")
        card.state = .done
        try await store.save(card)
        try await work.sync()
        #expect(try await company().cards == ["done"])

        // Audit, and the way out: the token stops working there too.
        let event = HubAuditEvent(id: "1-a", event: AuditEvent(action: "tool.run", actor: "aster", target: "web", outcome: "ok"))
        #expect(try await client.uploadAudit { after, _ in after == nil ? [event] : [] }.sent == 1)
        let token = try #require(await keys.secret(HubClient.tokenAccount))
        try await client.signOut()
        #expect(await client.account() == nil)
        var late = HTTPRequest("GET", hub.appending(path: "v1/policy")); late.headers["Authorization"] = "Bearer " + token
        #expect(try await get(late).status == 401)
        let seen = try await company().audit
        #expect(seen.contains("tool.run") && seen.contains("lumi.run"))
    }

    private func answer(_ provider: any ModelProvider, _ model: String) async throws -> String {
        var text = ""
        for try await event in provider.stream(ModelRequest(model: model, messages: [ChatMessage(role: .user, text: "Hola")], maxOutputTokens: 200)) { if case .text(let part) = event { text += part } }
        return text
    }
    private func until(_ check: () async throws -> Bool) async throws {
        for _ in 0..<50 { if try await check() { return }; try await Task.sleep(for: .milliseconds(100)) }
        Issue.record("It never happened")
    }
}
