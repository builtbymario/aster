import AsterKit
import Foundation
import Testing
@testable import AsterPolicy

/// Replays what a real Hub answered (services/hub/testing/record.mjs) and checks that the client
/// asks exactly what that Hub accepted.
private actor RecordedHub: HTTPTransport {
    var left = HubAnswers.all
    var change: @Sendable (HubExchange) -> HubExchange = { $0 }
    func set(_ change: @escaping @Sendable (HubExchange) -> HubExchange) { self.change = change }
    func again(_ path: String) { left += HubAnswers.all.filter { $0.path == path } }

    nonisolated func open(_ request: HTTPRequest) async throws -> (HTTPResponse, AsyncThrowingStream<Data, Error>) {
        let entry = try await next(request)
        return (HTTPResponse(status: entry.status, headers: entry.etag.isEmpty ? [:] : ["ETag": entry.etag]), AsyncThrowingStream { $0.yield(Data(entry.answer.utf8)); $0.finish() })
    }
    private func next(_ request: HTTPRequest) throws -> HubExchange {
        let known = request.headers["If-None-Match"] != nil
        let index = try #require(left.firstIndex { $0.method == request.method && $0.path == request.url.path() && ($0.path != "/v1/policy" || ($0.status == 304) == known) }, "\(request.method) \(request.url)")
        let entry = left.remove(at: index)
        if !entry.request.isEmpty {
            let sent = try JSONValue(parsing: #require(request.body)), accepted = try JSONValue(parsing: Data(entry.request.utf8))
            #expect(sent == accepted, "\(entry.path)")
        }
        return change(entry)
    }
}

private actor Keychain: SecretStore {
    var values: [String: String] = [:]
    func secret(_ account: String) -> String? { values[account] }
    func setSecret(_ value: String?, for account: String) { values[account] = value }
}

@Suite struct HubContractTests {
    /// CryptoKit on the Mac. Linux has none, so there OpenSSL checks the same signature.
    private static let verifier: SignatureVerifier = {
        #if canImport(CryptoKit)
        return SignatureVerifier.ed25519
        #else
        return SignatureVerifier { message, signature, key in
            let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let files = ["message", "signature", "key"].map { folder.appending(path: $0) }
            // The fixed header of an Ed25519 public key in DER.
            for (file, data) in zip(files, [message, signature, Data([0x30, 0x2A, 0x30, 0x05, 0x06, 0x03, 0x2B, 0x65, 0x70, 0x03, 0x21, 0x00]) + key]) { try data.write(to: file) }
            let openssl = Process()
            openssl.executableURL = URL(filePath: "/usr/bin/openssl")
            openssl.arguments = ["pkeyutl", "-verify", "-pubin", "-keyform", "DER", "-inkey", files[2].path(), "-rawin", "-in", files[0].path(), "-sigfile", files[1].path()]
            openssl.standardOutput = FileHandle.nullDevice; openssl.standardError = FileHandle.nullDevice
            try openssl.run()
            openssl.waitUntilExit()
            return openssl.terminationStatus == 0
        }
        #endif
    }()
    private let start = Date(timeIntervalSince1970: 1_798_794_000) // 2027-01-01 09:00 UTC
    private func client(_ hub: RecordedHub, _ keychain: Keychain = Keychain()) -> HubClient {
        HubClient(transport: hub, secrets: keychain, storage: .memory, environment: HubEnvironment(verifier: Self.verifier, now: { self.start }, sleep: { _ in }, jitter: { 0 }))
    }
    private func enroll(_ client: HubClient) async throws -> HubAccount {
        try await client.enroll(hub: #require(URL(string: "https://hub.empresa.example")), code: "ABCD-EFGH-JKMN", device: HubDevice(name: "Mac de Ana", appVersion: "1.0"))
    }

    @Test func enrollsAndTrustsTheSignedPolicy() async throws {
        let hub = RecordedHub(), keychain = Keychain(), client = client(hub, keychain)
        let info = try await client.info(hub: #require(URL(string: "https://hub.empresa.example")))
        #expect(info.name == "Café & Compañía / «Norte»" && info.enrollment.contains("code"))
        let account = try await enroll(client)
        #expect(account.user.name == "Ana Ruiz" && account.user.team == "Ventas" && account.organization.name == info.name && account.tokenExpires > start)
        let held = try #require(await client.policy()), policy = held.policy
        #expect(held.verified)
        #expect(policy.allowMacControl == false && policy.redactPersonalData == true && policy.blockedApps == ["com.example.banco"], "The team can only tighten the company's rules")
        #expect(policy.allowPersonalKeys == false && policy.blockedModels == ["*/*-mini"] && policy.maximumAutonomy == .ask && policy.retentionDays == 365 && policy.monthlyBudgetUSD == 40.5)
        #expect(try #require(held.expires).timeIntervalSince(#require(held.issued)) == 7 * 86_400)
        #expect(try await client.refreshPolicy() == held, "The Hub answers that nothing changed")
        #expect(await keychain.values["hub.token"] == "token-1")
    }

    @Test func aChangedPolicyIsNotAccepted() async throws {
        let changes: [@Sendable (HubExchange) -> HubExchange] = [
            { var entry = $0; if entry.path == "/v1/policy" { entry.answer = entry.answer.replacing(#"\"allowMacControl\":false"#, with: #"\"allowMacControl\":true"#) }; return entry },
            { var entry = $0; if entry.path == "/v1/enroll", let range = entry.answer.range(of: #""policy_key":""#) { entry.answer.replaceSubrange(range.upperBound..<entry.answer.index(range.upperBound, offsetBy: 2), with: entry.answer[range.upperBound] == "A" ? "BB" : "AA") }; return entry },
        ]
        for change in changes {
            let hub = RecordedHub(), client = client(hub)
            await hub.set(change)
            _ = try await enroll(client)
            let held = try #require(await client.policy())
            #expect(!held.verified && held.policy == named(.careful, held.policy))
            await hub.again("/v1/policy")
            await #expect(throws: AsterError.self) { try await client.refreshPolicy() }
        }
    }
    /// `careful` with the names the client adds.
    private func named(_ policy: ManagedPolicy, _ other: ManagedPolicy) -> ManagedPolicy { var policy = policy; policy.organization = other.organization; policy.hubURL = other.hubURL; return policy }

    @Test func assignmentsFeedAndAuditTravelBothWays() async throws {
        let hub = RecordedHub(), client = client(hub)
        _ = try await enroll(client)
        var wanted = Responsibility(id: try #require(UUID(uuidString: "0B6F7C1E-4C1B-4F0A-9C55-0123456789AB")), title: "Licitaciones", brief: "Avísame de plazos nuevos en https://web.example/obras.", trigger: .adaptive(minimum: 1800, maximum: 86_400), autonomy: .observe, created: start, scope: ResponsibilityScope(words: ["plazo"]))
        let created = try await client.create(wanted)
        #expect(created.nextRun != nil)
        wanted.nextRun = created.nextRun
        #expect(created == wanted)
        let listed = try #require(try await client.responsibilities().first)
        #expect(listed.id == wanted.id && listed.lastRun != nil && listed.scope == wanted.scope)
        let card = try #require(try await client.feed(since: nil).first)
        #expect(card.kind == .update && card.state == .open && card.responsibility == wanted.id && !card.title.isEmpty)
        try await client.setFeedCard(card.id, .done)
        wanted.id = try #require(UUID(uuidString: "1B6F7C1E-4C1B-4F0A-9C55-0123456789AB")); wanted.brief = "Sin dirección"; wanted.nextRun = nil
        let refused = wanted
        let error = await #expect(throws: AsterError.self) { try await client.create(refused) }
        #expect(error?.code == .invalidInput && error?.message.isEmpty == false)
        try await client.deleteResponsibility(listed.id)
        let event = AuditEvent(date: start, action: "tool.run", actor: "aster", target: "web", outcome: "ok", detail: ["host": "empresa.example"])
        let sent = try await client.uploadAudit { after, _ in after == nil ? [HubAuditEvent(id: "1", event: event)] : [] }
        #expect(sent == AuditUpload(sent: 1, refused: 0))
    }
}
