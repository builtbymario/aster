import AsterKit
import Foundation

/// Talks to the company's Aster Hub (docs/hub-api.md): enrollment, signed policy, audit and the
/// work Lumi does there. Nothing here polls: the app decides when to refresh.
public actor HubClient {
    private let transport: any HTTPTransport
    private let secrets: any SecretStore
    private let storage: PolicyStorage<HubState>
    private let environment: HubEnvironment
    private var state: HubState?
    private var loaded = false
    private var token: String?
    private var refreshing: Task<String, any Error>?
    private var uploading = false
    /// Where the token is kept, also for the connection to the models of the Hub.
    public static let tokenAccount = "hub.token"

    public init(transport: any HTTPTransport, secrets: any SecretStore, storage: PolicyStorage<HubState>, environment: HubEnvironment = .init()) {
        self.transport = transport; self.secrets = secrets; self.storage = storage; self.environment = environment
    }

    // MARK: Account

    /// nil when this Mac is not enrolled.
    public func account() async -> HubAccount? { await current()?.account }

    public func info(hub: URL) async throws -> HubInfo { try decode(HubInfo.self, await send(HTTPRequest("GET", try checked(hub).appending(path: "v1/info"), idleTimeout: 20)).1) }

    /// Exchanges a one-time code for a device token and fetches the first policy.
    /// If the policy cannot be fetched yet, `ManagedPolicy.careful` applies until it can.
    @discardableResult public func enroll(hub: URL, code: String, device: HubDevice) async throws -> HubAccount {
        let hub = try checked(hub), code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { throw AsterError(.invalidInput, L("Escribe el código de alta que te ha dado tu empresa.")) }
        struct Answer: Decodable { var token: String, expires: Date, user: HubAccount.User, organization: HubAccount.Organization, policy_key: String }
        let body: JSONValue = ["code": .string(code), "device": ["name": .string(device.name), "platform": .string(device.platform), "app_version": .string(device.appVersion)]]
        let answer = try decode(Answer.self, await send(.json("POST", hub.appending(path: "v1/enroll"), body)).1)
        guard let key = Data(base64Encoded: answer.policy_key), key.count == 32, !answer.token.isEmpty else { throw Self.unreadable }
        if await current() != nil { try await signOut() }
        try await secrets.setSecret(answer.token, for: Self.tokenAccount)
        token = answer.token
        let account = HubAccount(hub: hub, user: answer.user, organization: answer.organization, policyKey: key, tokenIssued: environment.now(), tokenExpires: answer.expires)
        try await keep(HubState(account: account))
        _ = try? await refreshPolicy()
        return account
    }

    /// Tells the Hub and forgets the account. Works offline: the Hub also expires the token on its own.
    public func signOut() async throws {
        guard await current() != nil else { return }
        _ = try? await call("POST", "v1/signout")
        refreshing?.cancel(); refreshing = nil; token = nil
        try await secrets.setSecret(nil, for: Self.tokenAccount)
        state = nil
        try await storage.save(nil)
    }

    /// The device token, renewed when little of its life is left. Also for the Hub's model connection.
    public func accessToken() async throws -> String {
        guard let account = await current()?.account else { throw Self.notEnrolled }
        let held = try await heldToken(), now = environment.now()
        let life = account.tokenExpires.timeIntervalSince(account.tokenIssued)
        guard now > account.tokenIssued.addingTimeInterval(life * 0.75) else { return held }
        do { return try await renew() } catch {
            // Offline with a token that still works: keep using it.
            if now < account.tokenExpires, (error as? AsterError)?.isTransient == true { return held }
            throw error
        }
    }
    private func heldToken() async throws -> String {
        if let token { return token }
        guard let saved = try await secrets.secret(Self.tokenAccount), !saved.isEmpty else { throw Self.signInAgain }
        token = saved
        return saved
    }
    /// One renewal at a time: a second one would revoke the token the first just got.
    private func renew() async throws -> String {
        if let refreshing { return try await refreshing.value }
        let task = Task { try await self.requestToken() }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value
    }
    private func requestToken() async throws -> String {
        guard let account = await current()?.account else { throw Self.notEnrolled }
        struct Answer: Decodable { var token: String, expires: Date }
        let request = HTTPRequest("POST", account.hub.appending(path: "v1/token/refresh"), headers: ["Authorization": "Bearer " + (try await heldToken())], idleTimeout: 30)
        let answer = try decode(Answer.self, await send(request).1)
        guard !answer.token.isEmpty, state?.account.hub == account.hub, !Task.isCancelled else { throw Self.unreadable }
        try await secrets.setSecret(answer.token, for: Self.tokenAccount)
        token = answer.token
        try await update { $0.account.tokenIssued = self.environment.now(); $0.account.tokenExpires = answer.expires }
        return answer.token
    }

    // MARK: Policy

    /// The last verified policy. nil when not enrolled. It never gets looser by expiring, by losing
    /// the connection or because the saved copy was edited.
    public func policy() async -> HubPolicy? {
        guard let state = await current() else { return nil }
        guard let signed = state.policy, let payload = try? open(signed, state.account) else { return HubPolicy(policy: .careful, issued: nil, expires: nil, verified: false) }
        return HubPolicy(policy: named(payload.policy, state.account), issued: payload.issued, expires: payload.expires, verified: true)
    }

    /// Asks for the policy, checks its signature and keeps it. On any error the previous one stays.
    @discardableResult public func refreshPolicy() async throws -> HubPolicy {
        guard let before = await current() else { throw Self.notEnrolled }
        let old = before.policy.flatMap { try? open($0, before.account) }
        // Without a valid saved copy the tag would only bring a useless "not modified".
        let headers = old == nil ? [:] : before.policy?.etag.map { ["If-None-Match": $0] } ?? [:]
        let (response, data) = try await call("GET", "v1/policy", headers: headers)
        if response.status != 304 {
            struct Answer: Decodable { var payload: String, signature: String }
            let answer = try decode(Answer.self, data)
            guard let signature = Data(base64Encoded: answer.signature) else { throw Self.badSignature }
            let signed = HubState.Signed(payload: answer.payload, signature: signature, etag: response.headers["etag"])
            let new = try open(signed, before.account)
            // An old policy is still correctly signed; accepting it would undo a restriction.
            if let old, (new.version ?? 0, new.issued) < (old.version ?? 0, old.issued) { throw AsterError(.invalidResponse, L("El Hub ha enviado una política anterior a la que ya tienes. Se mantiene la actual.")) }
            try await update { $0.policy = signed }
        }
        guard let policy = await policy() else { throw Self.notEnrolled }
        return policy
    }

    private struct Payload: Decodable { var policy: ManagedPolicy, issued: Date, expires: Date, version: Int?, user: String?, organization: HubAccount.Organization? }
    /// Reads a signed policy: the signature first, the contents after, and only from the signed text.
    private func open(_ signed: HubState.Signed, _ account: HubAccount) throws -> Payload {
        guard try environment.verifier.verify(Data(signed.payload.utf8), signed.signature, account.policyKey) else { throw Self.badSignature }
        let payload = try decode(Payload.self, Data(signed.payload.utf8))
        // Somebody else's policy is also correctly signed.
        guard payload.user == nil || payload.user == account.user.id, payload.organization == nil || payload.organization?.id == account.organization.id else { throw Self.badSignature }
        return payload
    }
    private func named(_ policy: ManagedPolicy, _ account: HubAccount) -> ManagedPolicy {
        var policy = policy
        policy.organization = policy.organization ?? account.organization.name
        policy.hubURL = account.hub.absoluteString
        return policy
    }

    // MARK: Audit

    /// Sends what the Hub does not have yet, in batches, and remembers how far it got. Sending the
    /// same entry twice is harmless. Returns at once when another upload is running.
    @discardableResult public func uploadAudit(from source: AuditSource) async throws -> AuditUpload {
        guard !uploading, await current() != nil else { return AuditUpload() }
        uploading = true
        defer { uploading = false }
        var result = AuditUpload(), size = 500
        while true {
            let batch = try await source(await current()?.auditCursor, size)
            guard let last = batch.last else { return result }
            do {
                try await retrying { try await self.post(batch) }
                result.sent += batch.count
            } catch let error as AsterError where error.code == .invalidInput {
                // Halve until the entry the Hub cannot read is alone; then leave it behind.
                if batch.count > 1 { size = batch.count / 2; continue }
                result.refused += 1
            }
            try await update { $0.auditCursor = last.id }
            if batch.count < size, size == 500 { return result }
            size = min(500, size * 2)
        }
    }
    private func post(_ events: [HubAuditEvent]) async throws {
        struct Body: Encodable { var events: [HubAuditEvent] }
        _ = try await call("POST", "v1/audit", body: Self.encoder.encode(Body(events: events)))
    }
    private func retrying(_ attempts: Int = 5, _ body: () async throws -> Void) async throws {
        for attempt in 1... {
            do { return try await body() } catch let error as AsterError where error.isTransient && attempt < attempts {
                // Asked to wait longer than this, better come back another time.
                if let wait = error.retryAfter, wait > 120 { throw error }
                let backoff = min(60, pow(2, Double(attempt - 1))) * (0.5 + environment.jitter() / 2)
                try await environment.sleep(max(error.retryAfter ?? 0, backoff))
            }
        }
    }

    // MARK: Lumi in the Hub

    public func responsibilities() async throws -> [Responsibility] { try list("responsibilities", await call("GET", "v1/responsibilities").1) }
    @discardableResult public func create(_ responsibility: Responsibility) async throws -> Responsibility {
        try decode(Responsibility.self, await call("POST", "v1/responsibilities", body: Self.encoder.encode(responsibility)).1)
    }
    @discardableResult public func update(_ responsibility: Responsibility) async throws -> Responsibility {
        // The Hub keeps what a change does not name, so what was taken away has to be said.
        guard case .object(var fields) = try JSONValue(parsing: Self.encoder.encode(responsibility)) else { throw Self.unreadable }
        for name in ["ends", "route", "scope"] where fields[name] == nil { fields[name] = .null }
        return try decode(Responsibility.self, await call("PATCH", Self.path(responsibility.id), body: JSONValue.object(fields).data()).1)
    }
    public func deleteResponsibility(_ id: UUID) async throws { _ = try await call("DELETE", Self.path(id)) }
    public func runResponsibility(_ id: UUID) async throws { _ = try await call("POST", Self.path(id) + "/run") }

    public func feed(since: Date?) async throws -> [FeedCard] {
        try list("cards", await call("GET", "v1/feed", query: since.map { [.init(name: "since", value: Self.format($0))] } ?? []).1)
    }
    public func setFeedCard(_ id: UUID, _ state: FeedCard.State) async throws {
        _ = try await call("POST", "v1/feed/" + id.uuidString.lowercased(), body: JSONValue.object(["state": .string(state.rawValue)]).data())
    }
    private static func path(_ id: UUID) -> String { "v1/responsibilities/" + id.uuidString.lowercased() }

    // MARK: Requests

    private func call(_ method: String, _ path: String, query: [URLQueryItem] = [], headers: [String: String] = [:], body: Data? = nil) async throws -> (HTTPResponse, Data) {
        guard let hub = await current()?.account.hub else { throw Self.notEnrolled }
        var url = hub.appending(path: path)
        if !query.isEmpty { url.append(queryItems: query) }
        func request(_ token: String) -> HTTPRequest {
            var all = headers
            all["Authorization"] = "Bearer " + token
            if body != nil { all["Content-Type"] = "application/json" }
            return HTTPRequest(method, url, headers: all, body: body, idleTimeout: 30)
        }
        let token = try await accessToken()
        do { return try await send(request(token)) } catch let error as AsterError where error.code == .unauthorized && path != "v1/signout" {
            // Another renewal may have finished meanwhile; if not, try one.
            let newer = self.token == token ? try? await renew() : self.token
            guard let newer, newer != token else { throw Self.signInAgain }
            return try await send(request(newer))
        }
    }
    private func send(_ request: HTTPRequest) async throws -> (HTTPResponse, Data) {
        let answer: (HTTPResponse, Data)
        // A redirect would carry the token to a host nobody checked.
        var request = request
        request.followRedirects = false
        do { answer = try await transport.send(request, limit: 8 << 20) } catch let error as AsterError { throw error } catch is CancellationError { throw CancellationError() } catch {
            throw AsterError(.network, L("No se puede conectar con el Hub. Comprueba la conexión."))
        }
        guard (200..<300).contains(answer.0.status) || answer.0.status == 304 else { throw Self.failure(answer.0, answer.1) }
        return answer
    }
    static func failure(_ response: HTTPResponse, _ data: Data) -> AsterError {
        let error = (try? JSONValue(parsing: data))?["error"]
        let named = error?["code"]?.string.flatMap { code -> AsterError.Code? in
            let parts = code.split(separator: "_").map(String.init)
            return AsterError.Code(rawValue: (parts.prefix(1) + parts.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() }).joined())
        }
        let byStatus: AsterError.Code = switch response.status {
        case 401: .unauthorized
        case 402: .budgetExceeded
        case 403: .denied
        case 404: .notFound
        case 408, 504: .timeout
        case 400, 409, 413, 415, 422: .invalidInput
        case 429: .rateLimited
        case 500...: .server
        default: .invalidResponse
        }
        let told = error?["message"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let message = told.isEmpty ? LF("El Hub ha respondido con el error %@. Inténtalo más tarde o avisa a tu administrador.", String(response.status)) : String(told.prefix(300))
        let wait = error?["retry_after"]?.number ?? response.headers["retry-after"].flatMap(Double.init)
        return AsterError(named ?? byStatus, message, retryAfter: wait.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil })
    }
    private func checked(_ hub: URL) throws -> URL {
        guard let url = HubAddress.url(hub.absoluteString) else { throw AsterError(.invalidInput, L("La dirección del Hub no es válida. Debe empezar por https://.")) }
        return url
    }

    // MARK: State

    private func current() async -> HubState? {
        if !loaded {
            let saved = try? await storage.load()
            // Another call may have loaded or enrolled while this one waited.
            if !loaded { state = saved; loaded = true }
        }
        return state
    }
    private func keep(_ new: HubState) async throws { state = new; loaded = true; try await storage.save(new) }
    private func update(_ body: (inout HubState) -> Void) async throws {
        guard var new = state else { return }
        body(&new)
        try await keep(new)
    }

    // MARK: JSON

    private static let encoder: JSONEncoder = { let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; return encoder }()
    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer(), text = try container.decode(String.self)
            if let date = (try? Date(text, strategy: .iso8601)) ?? (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not an ISO 8601 date")
        }
        return decoder
    }()
    private static func format(_ date: Date) -> String { date.formatted(.iso8601) }
    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try Self.decoder.decode(type, from: data) } catch { throw Self.unreadable }
    }
    /// `{"cards": […]}` or the bare list.
    private func list<T: Decodable>(_ key: String, _ data: Data) throws -> [T] {
        if let wrapped = try? Self.decoder.decode([String: [T]].self, from: data), let items = wrapped[key] { return items }
        return try decode([T].self, data)
    }

    private static var notEnrolled: AsterError { .init(.notConfigured, L("Este Mac no está conectado al Hub de tu empresa.")) }
    private static var signInAgain: AsterError { .init(.unauthorized, L("La sesión con el Hub ha caducado o la han retirado. Vuelve a conectar este Mac.")) }
    private static var unreadable: AsterError { .init(.invalidResponse, L("El Hub ha respondido algo que Aster no entiende. Puede necesitar una actualización.")) }
    private static var badSignature: AsterError { .init(.invalidResponse, L("La política del Hub no lleva una firma válida. Se mantiene la anterior; avisa a tu administrador.")) }
}
