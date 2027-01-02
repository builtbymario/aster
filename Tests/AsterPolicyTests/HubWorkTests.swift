import AsterKit
import AsterStore
import Foundation
import Testing
@testable import AsterPolicy

/// The part of a Hub that looks after responsibilities, with its rules: it only reads pages, and a change keeps what it does not name.
private actor WorkHub: HTTPTransport {
    private(set) var items: [String: [String: JSONValue]] = [:]
    private(set) var cards: [(updated: Date, card: [String: JSONValue])] = []
    private(set) var calls: [String] = []
    var offline = false
    /// What the Hub does when somebody asks it to look now.
    var looks: @Sendable (isolated WorkHub, String) -> Void = { _, _ in }

    func set(_ change: @Sendable (isolated WorkHub) -> Void) { change(self) }
    func forgetCalls() -> [String] { defer { calls = [] }; return calls }
    func edit(_ id: UUID, _ change: [String: JSONValue]?) { let key = id.uuidString; items[key] = change.map { (items[key] ?? [:]).merging($0) { $1 } } }
    func add(_ card: FeedCard, state: FeedCard.State = .open, updated: Date? = nil) throws {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        guard case .object(var body) = try JSONValue(parsing: encoder.encode(card)) else { return }
        body["state"] = .string(state.rawValue)
        cards.removeAll { $0.card["id"] == body["id"] }
        cards.append((updated ?? card.created, body))
    }
    func state(_ card: FeedCard) -> String? { cards.first { $0.card["id"]?.string == card.id.uuidString }?.card["state"]?.string }

    nonisolated func open(_ request: HTTPRequest) async throws -> (HTTPResponse, AsyncThrowingStream<Data, Error>) {
        let (status, body) = try await answer(request)
        return (HTTPResponse(status: status, headers: [:]), AsyncThrowingStream { $0.yield(body.data()); $0.finish() })
    }
    private func answer(_ request: HTTPRequest) throws -> (Int, JSONValue) {
        let parts = request.url.path().split(separator: "/").map(String.init), key = parts.count > 2 ? parts[2].uppercased() : ""
        calls.append(request.method + " " + parts[1] + (parts.count > 3 ? "/" + parts[3] : ""))
        if offline { throw AsterError(.network, "sin red") }
        var sent: [String: JSONValue] = [:]
        if let data = request.body, case .object(let fields) = try JSONValue(parsing: data) { sent = fields }
        switch (request.method, parts[1]) {
        case ("GET", "responsibilities"): return (200, ["responsibilities": .array(items.values.map { .object($0) })])
        case ("POST", "responsibilities") where parts.count == 4: looks(self, key); return (200, [:])
        case ("POST", "responsibilities"), ("PATCH", "responsibilities"):
            guard sent["brief"]?.string?.contains("https://") == true else { return (400, ["error": ["code": "invalid_input", "message": "Añade una dirección web."]]) }
            for name in ["title", "brief", "notes"] { if let text = sent[name]?.string { sent[name] = .string(text.trimmingCharacters(in: .whitespacesAndNewlines)) } }
            let id = sent["id"]?.string ?? key, next: JSONValue = "2027-01-01T10:00:00Z"
            items[id] = (items[id] ?? [:]).merging(sent) { $1 }.merging(["nextRun": next]) { $1 }.filter { $1 != .null }
            return (200, .object(items[id] ?? [:]))
        case ("DELETE", "responsibilities"): items[key] = nil; return (200, [:])
        case ("GET", "feed"):
            let since = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "since" }?.value.flatMap { try? Date($0, strategy: .iso8601) } ?? .distantPast
            return (200, ["cards": .array(cards.filter { $0.updated > since }.map { .object($0.card) })])
        case ("POST", "feed"):
            guard let index = cards.firstIndex(where: { $0.card["id"]?.string == key }) else { return (404, ["error": ["code": "not_found", "message": "Ya no está."]]) }
            cards[index].card["state"] = sent["state"]; cards[index].updated += 1
            return (200, [:])
        default: return (404, ["error": ["code": "not_found", "message": "?"]])
        }
    }
}

private struct Token: SecretStore {
    func secret(_ account: String) -> String? { "token" }
    func setSecret(_ value: String?, for account: String) {}
}

@Suite struct HubWorkTests {
    /// One Mac of the person: its own store, the same Hub.
    private struct Mac {
        let store: WorkspaceDatabase, work: HubWork, shown = Locked<[FeedCard]>([])
        init(_ hub: WorkHub) async throws {
            let store = try WorkspaceDatabase.inMemory(), state = PolicyStorage<HubState>.memory, shown = shown
            let account = HubAccount(hub: try #require(URL(string: "https://hub.acme.example")), user: .init(id: "u", name: "Ana", email: nil, team: nil), organization: .init(id: "o", name: "Acme"), policyKey: Data(),
                                     tokenIssued: Date(timeIntervalSince1970: 0), tokenExpires: .distantFuture)
            try await state.save(HubState(account: account))
            self.store = store
            work = HubWork(hub: HubClient(transport: hub, secrets: Token(), storage: state), store: store, storage: .init(store: store, key: "hub.work"), sleep: { _ in }) { cards in
                shown.withLock { $0 += cards }
                for card in cards { _ = try? await store.save(card) }
            }
        }
        func item(_ id: UUID) async throws -> Responsibility? { try await store.responsibilities().first { $0.id == id } }
        func change(_ id: UUID, _ edit: (inout Responsibility) -> Void) async throws { var item = try #require(try await item(id)); edit(&item); try await store.save(item) }
    }
    private func assignment(_ brief: String = "Avísame de plazos en https://web.example/obras") -> Responsibility {
        var item = Responsibility(title: "Licitaciones", brief: brief, trigger: .interval(3600), ends: Date(timeIntervalSince1970: 1_900_000_000.7))
        item.hub = true
        return item
    }

    @Test func whatOneMacAsksTheOtherAlsoHas() async throws {
        let hub = WorkHub(), one = try await Mac(hub), two = try await Mac(hub), item = assignment()
        try await one.store.save(item)
        try await one.store.save(Responsibility(title: "De este Mac", brief: "b", trigger: .interval(3600)))
        try await one.work.push(); try await two.work.sync()
        #expect(await hub.items.count == 1)
        let there = try #require(try await two.item(item.id)), here = try #require(try await one.item(item.id))
        #expect(there.brief == item.brief && there.hub == true && there.nextRun != nil && there.nextRun == here.nextRun)

        try await two.change(item.id) { $0.title = "Obras"; $0.ends = nil; $0.enabled = false }
        try await two.work.push(); try await one.work.sync()
        let changed = try #require(try await one.item(item.id))
        #expect(changed.title == "Obras" && changed.ends == nil && !changed.enabled)

        _ = await hub.forgetCalls()
        try await one.work.push(); try await two.work.push()
        #expect(await hub.calls.isEmpty, "Nothing changed, nothing is sent")
    }

    @Test func thePersonsWordsAndTheNotesOfTheHubDoNotOverwriteEachOther() async throws {
        let hub = WorkHub(), mac = try await Mac(hub), item = assignment()
        try await mac.store.save(item); try await mac.work.sync()
        await hub.edit(item.id, ["notes": "Vistos tres plazos", "lastRun": "2027-01-01T09:00:00Z", "problem": "La página no responde."])
        try await mac.change(item.id) { $0.title = "Obras" }
        try await mac.work.sync()
        let result = try #require(try await mac.item(item.id))
        #expect(result.title == "Obras" && result.notes == "Vistos tres plazos" && result.lastRun != nil && result.problem == "La página no responde.")
        try await mac.change(item.id) { $0.notes = "" }
        try await mac.work.sync()
        #expect(await hub.items[item.id.uuidString]?["notes"] == "")
    }

    @Test func whoeverIsWritingIsNotInterrupted() async throws {
        let hub = WorkHub(), mac = try await Mac(hub), item = assignment()
        try await mac.store.save(item); try await mac.work.sync()
        try await mac.change(item.id) { $0.brief += " y " }
        try await mac.work.push()
        #expect(try await mac.item(item.id)?.brief == item.brief + " y ")
        #expect(await hub.items[item.id.uuidString]?["brief"]?.string == item.brief + " y")
        _ = await hub.forgetCalls()
        try await mac.work.push()
        #expect(await hub.calls.isEmpty, "A space at the end is not a change")
    }

    @Test func deletingHereOrBringingItBackDeletesThere() async throws {
        let hub = WorkHub(), mac = try await Mac(hub), gone = assignment(), back = assignment()
        try await mac.store.save(gone); try await mac.store.save(back); try await mac.work.sync()
        try await mac.store.deleteResponsibility(gone.id); try await mac.change(back.id) { $0.hub = nil }
        try await mac.work.push()
        #expect(await hub.items.isEmpty)
        #expect(try await mac.store.responsibilities().map(\.id) == [back.id])
    }

    @Test func whatDisappearsFromTheHubStaysHereStopped() async throws {
        let hub = WorkHub(), mac = try await Mac(hub), item = assignment()
        try await mac.store.save(item); try await mac.work.sync()
        await hub.edit(item.id, nil)
        try await mac.work.sync()
        let left = try #require(try await mac.item(item.id))
        #expect(left.hub == nil && !left.enabled && left.problem?.isEmpty == false)
    }

    @Test func aRefusalIsExplainedAndTheRestGoesOn() async throws {
        let hub = WorkHub(), mac = try await Mac(hub), wrong = assignment("Mira la prensa"), right = assignment()
        try await mac.store.save(wrong); try await mac.store.save(right)
        try await mac.work.sync()
        #expect(try await mac.item(wrong.id)?.problem == "Añade una dirección web.")
        #expect(try await mac.item(right.id)?.problem == nil)
        await #expect(throws: AsterError(.invalidInput, "Añade una dirección web.")) { try await mac.work.run(wrong.id) }
        try await mac.change(wrong.id) { $0.brief += " de https://prensa.example" }
        try await mac.work.push()
        #expect(try await mac.item(wrong.id)?.problem == nil)
        #expect(await hub.items.count == 2)
    }

    @Test func cardsArriveOnceAndTheirAnswerTravels() async throws {
        let hub = WorkHub(), one = try await Mac(hub), two = try await Mac(hub), start = Date(timeIntervalSince1970: 1_798_761_600)
        let first = FeedCard(kind: .update, title: "Plazo nuevo", fingerprint: "hub|1", created: start), second = FeedCard(kind: .update, title: "Otro plazo", fingerprint: "hub|2", created: start.addingTimeInterval(60))
        try await hub.add(first); try await hub.add(second)
        for mac in [one, two] { try await mac.work.sync(); try await mac.work.sync() }
        #expect(one.shown.current.map(\.title) == ["Plazo nuevo", "Otro plazo"] && two.shown.current.count == 2)

        var answered = try #require(try await one.store.feed(state: .open, limit: 10).first { $0.id == second.id })
        answered.state = .done; _ = try await one.store.save(answered)
        try await one.work.sync(); try await two.work.sync()
        #expect(await hub.state(second) == "done")
        #expect(try await two.store.feed(state: .open, limit: 10).map(\.id) == [first.id])
        _ = await hub.forgetCalls()
        try await one.work.sync()
        #expect(await hub.calls == ["GET responsibilities", "GET feed"], "The answer is not sent again")
    }

    @Test func lookingNowWaitsForWhatTheHubFinds() async throws {
        let hub = WorkHub(), mac = try await Mac(hub), item = assignment()
        let card = FeedCard(kind: .update, title: "Plazo nuevo", fingerprint: "hub|1", created: Date(timeIntervalSince1970: 1_798_761_600))
        await hub.set { $0.looks = { hub, key in hub.edit(UUID(uuidString: key) ?? UUID(), ["lastRun": "2027-01-01T09:00:00Z"]); try? hub.add(card) } }
        try await mac.store.save(item)
        try await mac.work.run(item.id)
        #expect(try await mac.item(item.id)?.lastRun != nil)
        #expect(mac.shown.current.map(\.id) == [card.id])
    }

    @Test func withoutNetworkNothingIsLostAndLeavingBringsTheWorkHome() async throws {
        let hub = WorkHub(), mac = try await Mac(hub), item = assignment()
        try await mac.store.save(item); try await mac.work.sync()
        await hub.set { $0.offline = true }
        try await mac.change(item.id) { $0.title = "Obras" }
        await #expect(throws: AsterError.self) { try await mac.work.push() }
        #expect(try await mac.item(item.id)?.title == "Obras")
        #expect(try await mac.work.looksAfter(item.id))
        await hub.set { $0.offline = false }
        try await mac.work.push()
        #expect(await hub.items[item.id.uuidString]?["title"] == "Obras")
        try await mac.work.bringHome()
        let home = try #require(try await mac.item(item.id))
        #expect(home.hub == nil && home.enabled && home.title == "Obras")
    }
}
