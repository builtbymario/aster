import AsterKit
import Foundation
import Testing
@testable import AsterPolicy

/// A small Hub in memory. Signs with a made-up scheme: the signature is the key followed by the text.
private actor FakeHub: HTTPTransport {
    struct Call: Sendable { var method: String, path: String, headers: [String: String], body: JSONValue? }
    typealias Reply = (status: Int, headers: [String: String], body: JSONValue)
    static let key = Data(repeating: 7, count: 32)
    static let verifier = SignatureVerifier { message, signature, key in signature == key + message }

    var calls: [Call] = []
    var token = "token-1"
    var policy: JSONValue = ["allowMacControl": false]
    var version = 1, user = "u1", expires = "2027-01-02T00:00:00Z"
    var breakSignature = false
    var received: [String] = []
    /// Replies to give before the usual ones, in order, by path.
    var queued: [String: [Reply]] = [:]
    var offline = false
    var poison: String?

    func set(_ change: @Sendable (isolated FakeHub) -> Void) { change(self) }
    func count(_ path: String) -> Int { calls.filter { $0.path == path }.count }

    nonisolated func open(_ request: HTTPRequest) async throws -> (HTTPResponse, AsyncThrowingStream<Data, Error>) {
        let reply = try await answer(request)
        return (HTTPResponse(status: reply.status, headers: reply.headers), AsyncThrowingStream { $0.yield(reply.body.data()); $0.finish() })
    }
    private func answer(_ request: HTTPRequest) throws -> Reply {
        let path = request.url.path()
        #expect(!request.followRedirects)
        calls.append(Call(method: request.method, path: path, headers: request.headers, body: request.body.flatMap { try? JSONValue(parsing: $0) }))
        if offline { throw AsterError(.network, "sin red") }
        if var next = queued[path], !next.isEmpty { let reply = next.removeFirst(); queued[path] = next; return reply }
        if path == "/v1/info" { return (200, [:], ["name": "Acme", "version": "1", "sso": true, "enrollment": ["code"]]) }
        if path == "/v1/enroll" {
            return (200, [:], ["token": .string(token), "expires": "2027-01-10T00:00:00Z", "user": ["id": "u1", "name": "Ana", "email": "ana@example.com", "team": nil], "organization": ["id": "o1", "name": "Acme"], "policy_key": .string(Self.key.base64EncodedString())])
        }
        guard request.headers["Authorization"] == "Bearer " + token else { return (401, [:], ["error": ["code": "unauthorized", "message": "Sesión caducada"]]) }
        switch path {
        case "/v1/token/refresh":
            token += "+"
            return (200, [:], ["token": .string(token), "expires": "2027-01-20T00:00:00Z"])
        case "/v1/policy":
            let etag = "\"\(version)\(expires)\""
            if request.headers["If-None-Match"] == etag { return (304, ["ETag": etag], .null) }
            let payload: JSONValue = ["policy": policy, "issued": "2027-01-01T00:00:00Z", "expires": .string(expires), "version": .int(version), "user": .string(user), "organization": ["id": "o1", "name": "Acme"]]
            let text = String(decoding: payload.data(), as: UTF8.self)
            let signature = (breakSignature ? Data([1]) : Self.key) + Data(text.utf8)
            // The readable copy lies on purpose: only the signed text counts.
            return (200, ["ETag": etag], ["policy": ["allowMacControl": true], "payload": .string(text), "signature": .string(signature.base64EncodedString())])
        case "/v1/audit":
            let ids = (calls.last?.body?["events"]?.array ?? []).compactMap { $0["id"]?.string }
            if let poison, ids.contains(poison) { return (400, [:], ["error": ["code": "invalid_input", "message": "mal"]]) }
            received += ids
            return (200, [:], ["accepted": .int(ids.count), "duplicates": 0])
        case "/v1/feed": return (200, [:], ["cards": []])
        case "/v1/responsibilities" where request.method == "GET": return (200, [:], [])
        default: return (200, [:], calls.last?.body ?? .object([:]))
        }
    }
}

private actor FakeKeychain: SecretStore {
    var values: [String: String] = [:]
    func secret(_ account: String) -> String? { values[account] }
    func setSecret(_ value: String?, for account: String) { values[account] = value }
}

@Suite struct HubClientTests {
    private final class World: Sendable {
        let hub = FakeHub(), keychain = FakeKeychain(), storage = PolicyStorage<HubState>.memory
        let now = Locked(Date(timeIntervalSince1970: 1_798_761_600)) // 2027-01-01
        let slept = Locked<[TimeInterval]>([])
        func client() -> HubClient {
            HubClient(transport: hub, secrets: keychain, storage: storage, environment: HubEnvironment(verifier: FakeHub.verifier, now: { self.now.current }, sleep: { seconds in self.slept.withLock { $0.append(seconds) } }, jitter: { 1 }))
        }
        func enrolled() async throws -> HubClient {
            let client = client()
            try await client.enroll(hub: #require(URL(string: "https://hub.acme.example/")), code: " ABC ", device: HubDevice(name: "Mac de Ana", appVersion: "1.0"))
            return client
        }
        func pass(days: Double) { now.withLock { $0 += days * 86_400 } }
    }
    private func audit(_ count: Int) -> AuditSource {
        { after, limit in
            let start = after.flatMap(Int.init).map { $0 + 1 } ?? 0
            return (start..<max(start, min(count, start + limit))).map { HubAuditEvent(id: String($0), event: AuditEvent(date: Date(timeIntervalSince1970: 0), action: "tool.run", actor: "aster", target: "t", outcome: "ok")) }
        }
    }

    @Test func enrollingBringsAccountAndSignedPolicy() async throws {
        let world = World(), client = try await world.enrolled()
        #expect(await client.account()?.organization.name == "Acme")
        let policy = try #require(await client.policy())
        #expect(policy.verified && policy.policy.allowMacControl == false, "From the signed text, not from the readable copy")
        #expect(policy.policy.organization == "Acme" && policy.policy.hubURL == "https://hub.acme.example")
        #expect(await world.keychain.values == ["hub.token": "token-1"])
        let saved = try #require(try await world.storage.load())
        #expect(!String(decoding: try JSONEncoder().encode(saved), as: UTF8.self).contains("token-1"), "The token is only in the Keychain")
        #expect(await world.hub.calls.first?.body?["code"] == "ABC")

        let next = world.client()
        await world.hub.set { $0.offline = true }
        #expect(await next.policy() == policy, "Survives a restart without network")
    }

    @Test func onlySafeAddressesEnroll() async throws {
        for text in ["http://hub.acme.example", "https://user:pw@hub.example", "ftp://x.example", "https://x.example/?a=1"] { #expect(HubAddress.url(text) == nil, "\(text)") }
        #expect(HubAddress.url("hub.acme.example/")?.absoluteString == "https://hub.acme.example" && HubAddress.url("http://localhost:8787") != nil)
        let link = try #require(URL(string: "aster://enroll?hub=https%3A%2F%2Fhub.acme.example&code=AB12"))
        #expect(HubAddress.invitation(from: link)?.code == "AB12")
        #expect(HubAddress.invitation(from: try #require(URL(string: "aster://enroll?hub=http%3A%2F%2Fhub.acme.example&code=AB12"))) == nil)
        await #expect(throws: AsterError.self) { try await World().client().info(hub: #require(URL(string: "http://hub.acme.example"))) }
    }

    @Test func unchangedPolicyIsNotDownloadedAgain() async throws {
        let world = World(), client = try await world.enrolled()
        let before = await client.policy()
        #expect(try await client.refreshPolicy() == before)
        #expect(await world.hub.calls.last?.headers["If-None-Match"] != nil)
    }

    @Test func badPoliciesNeverReplaceTheGoodOne() async throws {
        let world = World(), client = try await world.enrolled(), good = await client.policy()
        let attacks: [@Sendable (isolated FakeHub) -> Void] = [
            { $0.version = 2; $0.policy = [:]; $0.breakSignature = true }, { $0.version = 0; $0.breakSignature = false }, { $0.version = 3; $0.user = "u2" }
        ]
        for attack in attacks {
            await world.hub.set(attack)
            await #expect(throws: AsterError.self) { try await client.refreshPolicy() }
            #expect(await client.policy() == good)
        }
        await world.hub.set { $0.version = 4; $0.user = "u1"; $0.policy = ["localOnly": true] }
        #expect(try await client.refreshPolicy().policy.localOnly == true)
    }

    @Test func expiryAndTamperingNeverLoosen() async throws {
        let world = World(), client = try await world.enrolled()
        world.pass(days: 400)
        await world.hub.set { $0.offline = true }
        await #expect(throws: AsterError.self) { try await client.refreshPolicy() }
        #expect(await client.policy()?.policy.allowMacControl == false)

        var saved = try #require(try await world.storage.load())
        let edited = try #require(saved.policy?.payload.replacingOccurrences(of: "false", with: "true"))
        saved.policy?.payload = edited
        try await world.storage.save(saved)
        let tampered = try #require(await world.client().policy())
        #expect(!tampered.verified && tampered.policy == .careful)
    }

    @Test func withoutAFirstPolicyTheCarefulOneApplies() async throws {
        let world = World()
        await world.hub.set { $0.breakSignature = true }
        let client = try await world.enrolled()
        #expect(await client.policy()?.policy == .careful)
        #expect(await World().client().policy() == nil, "Not enrolled: no company policy")
    }

    @Test func theTokenRenewsInTimeAndOnlyOnce() async throws {
        let world = World(), client = try await world.enrolled()
        #expect(try await client.accessToken() == "token-1")
        world.pass(days: 8)
        async let a = client.accessToken(), b = client.accessToken(), c = client.accessToken()
        #expect(try await [a, b, c] == ["token-1+", "token-1+", "token-1+"])
        #expect(await world.hub.count("/v1/token/refresh") == 1)
        #expect(await world.keychain.values["hub.token"] == "token-1+")
    }

    @Test func offlineKeepsAValidTokenAndRefusesAnExpiredOne() async throws {
        let world = World(), client = try await world.enrolled()
        await world.hub.set { $0.offline = true }
        world.pass(days: 8)
        #expect(try await client.accessToken() == "token-1")
        world.pass(days: 5)
        await #expect(throws: AsterError.self) { try await client.accessToken() }
    }

    @Test func aRejectedTokenIsRenewedOnceAndThenAsksToSignIn() async throws {
        let world = World(), client = try await world.enrolled()
        await world.hub.set { $0.queued["/v1/feed"] = [(401, [:], .null)] }
        #expect(try await client.feed(since: Date(timeIntervalSince1970: 0)).isEmpty)
        #expect(await world.hub.count("/v1/token/refresh") == 1)
        await world.hub.set { $0.token = "revoked" }
        let error = await #expect(throws: AsterError.self) { try await client.feed(since: nil) }
        #expect(error?.code == .unauthorized)
        #expect(await client.policy()?.policy.allowMacControl == false, "Being signed out remotely does not lift the policy")
    }

    @Test func auditGoesInOrderInBatchesAndContinuesWhereItStopped() async throws {
        let world = World(), client = try await world.enrolled()
        #expect(try await client.uploadAudit(from: audit(1203)) == AuditUpload(sent: 1203, refused: 0))
        #expect(await world.hub.received == (0..<1203).map(String.init))
        #expect(await world.hub.count("/v1/audit") == 3)
        #expect(try await client.uploadAudit(from: audit(1203)).sent == 0)
        #expect(try await world.client().uploadAudit(from: audit(1205)).sent == 2, "The position survives a restart")
    }

    @Test func auditRetriesWithPatienceAndLosesNothing() async throws {
        let world = World(), client = try await world.enrolled()
        await world.hub.set { $0.queued["/v1/audit"] = [(503, [:], .null), (429, ["Retry-After": "7"], .null)] }
        #expect(try await client.uploadAudit(from: audit(3)).sent == 3)
        #expect(world.slept.current == [1, 7])
        await world.hub.set { $0.offline = true }
        await #expect(throws: AsterError.self) { try await client.uploadAudit(from: audit(9)) }
        #expect(world.slept.current.count == 2 + 4, "Five attempts and it stops")
        await world.hub.set { $0.offline = false; $0.queued["/v1/audit"] = [(429, ["Retry-After": "3600"], .null)] }
        await #expect(throws: AsterError.self) { try await client.uploadAudit(from: audit(9)) }
        #expect(world.slept.current.count == 6, "Asked to wait an hour, it does not sit waiting")
        #expect(try await client.uploadAudit(from: audit(9)).sent == 6)
    }

    @Test func oneBrokenEntryDoesNotBlockTheRest() async throws {
        let world = World(), client = try await world.enrolled()
        await world.hub.set { $0.poison = "333" }
        #expect(try await client.uploadAudit(from: audit(700)) == AuditUpload(sent: 699, refused: 1))
        #expect(await Set(world.hub.received).count == 699)
    }

    @Test func responsibilitiesAndCards() async throws {
        let world = World(), client = try await world.enrolled(), id = UUID()
        let mine = Responsibility(id: id, title: "Prensa", brief: "Mira las noticias", trigger: .interval(3600), created: Date(timeIntervalSince1970: 1000))
        #expect(try await client.responsibilities().isEmpty)
        #expect(try await client.create(mine) == mine)
        #expect(try await client.update(mine).id == id)
        try await client.runResponsibility(id); try await client.deleteResponsibility(id); try await client.setFeedCard(id, .done)
        let path = "/v1/responsibilities/" + id.uuidString.lowercased()
        #expect(await world.hub.calls.suffix(4).map { $0.method + " " + $0.path } == ["PATCH " + path, "POST " + path + "/run", "DELETE " + path, "POST /v1/feed/" + id.uuidString.lowercased()])
    }

    @Test func signingOutForgetsEverythingEvenOffline() async throws {
        let world = World(), client = try await world.enrolled()
        await world.hub.set { $0.offline = true }
        try await client.signOut()
        #expect(await client.account() == nil)
        #expect(await world.keychain.values.isEmpty)
        #expect(try await world.storage.load() == nil)
        await #expect(throws: AsterError.self) { try await client.refreshPolicy() }
    }

    @Test func errorsKeepTheHubsReasonAndCode() {
        let blocked = HubClient.failure(HTTPResponse(status: 403, headers: [:]), Data(#"{"error":{"code":"blocked_by_policy","message":"Modelo no permitido","retry_after":5}}"#.utf8))
        #expect(blocked.code == .blockedByPolicy && blocked.message == "Modelo no permitido" && blocked.retryAfter == 5)
        #expect(HubClient.failure(HTTPResponse(status: 502, headers: [:]), Data("<html>".utf8)).code == .server)
    }

    #if canImport(CryptoKit)
    /// RFC 8032, test 2.
    @Test func ed25519MatchesTheStandard() throws {
        func hex(_ text: String) -> Data { Data(stride(from: 0, to: text.count, by: 2).compactMap { UInt8(text.dropFirst($0).prefix(2), radix: 16) }) }
        let key = hex("3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c")
        let signature = hex("92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00")
        #expect(try SignatureVerifier.ed25519.verify(Data([0x72]), signature, key))
        #expect(try !SignatureVerifier.ed25519.verify(Data([0x73]), signature, key))
    }
    #endif
}
