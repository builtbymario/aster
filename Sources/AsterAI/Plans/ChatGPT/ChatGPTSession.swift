import AsterKit
import Foundation

/// Keeps one ChatGPT account signed in. Everybody who needs a token asks here, so an expired one is
/// renewed once however many requests find it expired: OpenAI cancels a session whose renewal token
/// is used twice.
actor ChatGPTSession {
    private let account: String
    private let secrets: any SecretStore
    private let transport: any HTTPTransport
    private let configuration: PlanConfiguration
    private let userAgent: String
    private var credential: ChatGPTCredential?
    private var isLoaded = false
    /// The renewed tokens did not reach the Keychain: try again before they are lost.
    private var isUnsaved = false
    private var renewal: Task<String, any Error>?

    init(account: String, secrets: any SecretStore, transport: any HTTPTransport, configuration: PlanConfiguration, userAgent: String) {
        self.account = account; self.secrets = secrets; self.transport = transport; self.configuration = configuration; self.userAgent = userAgent
    }

    /// What is known of the account, without asking anyone.
    func current() async throws -> ChatGPTCredential? {
        if !isLoaded {
            let saved = ChatGPTCredential(try await secrets.secret(account))
            // Someone else may have finished loading, or signed in, while the Keychain answered.
            if !isLoaded { credential = saved; isLoaded = true }
        }
        return credential
    }

    // MARK: Tokens

    /// A token that works now. `rejected` is one the API has just refused.
    func token(rejected: String? = nil) async throws -> String {
        if isUnsaved, let credential { try? await save(credential) }
        // Read after every wait: an older copy would spend its renewal token a second time.
        guard let credential = try await current(), credential.isSignedIn else { throw Self.signedOut }
        guard credential.allowsPlan else {
            throw AsterError(.unauthorized, L("Entraste en ChatGPT sin dar permiso para usar tu plan. Dáselo en Ajustes › Modelos y planes o usa una clave de API."))
        }
        if let renewal { return try await renewal.value }
        if let access = credential.accessToken, access != rejected, let expires = credential.expires, expires > configuration.time.now().addingTimeInterval(60) { return access }
        // Not a child task: the first to ask may give up while the others still wait.
        let work = Task { try await renew(credential) }
        renewal = work
        return try await work.value
    }
    private static var signedOut: AsterError { AsterError(.unauthorized, L("La sesión de ChatGPT ha terminado. Vuelve a entrar en Ajustes › Modelos y planes.")) }

    private func renew(_ old: ChatGPTCredential) async throws -> String {
        defer { renewal = nil }
        let request = try ChatGPT.form(ChatGPT.issuer + "/api/accounts/oauth/token", [
            ("grant_type", "refresh_token"), ("client_id", old.clientID), ("refresh_token", old.refreshToken ?? ""), ("resource", ChatGPT.api),
        ], userAgent: userAgent)
        let (response, body) = try await transport.send(request, limit: 1 << 20)
        let answer = (try? JSONValue(parsing: body)) ?? .null
        // Signed out, or in again, while this was on its way: its answer is not wanted.
        guard credential?.refreshToken == old.refreshToken else { throw Self.signedOut }
        guard response.status == 200 else {
            var next = old
            guard Self.isFinal(answer) else {
                // The session is still good: a bad moment must not sign anyone out.
                throw AsterError(.server, L("ChatGPT no ha podido renovar la sesión ahora mismo. Vuelve a intentarlo en unos minutos."))
            }
            next.forget(keepingHint: true)
            try? await save(next)
            throw Self.signedOut
        }
        var next = old
        try next.take(answer, now: configuration.time.now())
        try? await save(next)
        guard let token = next.accessToken else { throw Self.signedOut }
        return token
    }
    private static let finalErrors: Set<String> = ["invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired", "refresh_token_invalidated", "refresh_token_reused"]
    private static func isFinal(_ answer: JSONValue) -> Bool {
        [answer["error"]?.string, answer.at("error", "code")?.string, answer.at("error", "type")?.string, answer["code"]?.string].contains { $0.map(finalErrors.contains) ?? false }
    }
    /// Memory first: the old tokens stop working the moment the new ones exist.
    private func save(_ next: ChatGPTCredential) async throws {
        credential = next; isLoaded = true; isUnsaved = true
        try await secrets.setSecret(try next.text(), for: account)
        if credential == next { isUnsaved = false }
    }

    // MARK: Signing in and out

    func signIn(host: String) async throws {
        let earlier = try await current()
        let flow = ChatGPTSignIn(transport: transport, configuration: configuration, userAgent: userAgent, host: host)
        let next = try await flow.run(earlier: earlier, asksAgain: earlier.map { $0.isSignedIn && !$0.allowsPlan } ?? false)
        try await save(next)
    }
    /// Whether OpenAI confirmed the end of the session. The tokens leave this Mac in any case; the
    /// client stays, so the same account does not appear as a new app the next time.
    func signOut() async throws -> Bool {
        guard var next = try await current(), let token = next.refreshToken else { return true }
        let client = next.clientID
        next.forget(keepingHint: false)
        try await save(next)
        let request = try ChatGPT.form(ChatGPT.issuer + "/api/accounts/oauth/revoke", [("token", token), ("token_type_hint", "refresh_token"), ("client_id", client)], userAgent: userAgent)
        return (try? await transport.send(request, limit: 1 << 16).0.status) == 200
    }
}
