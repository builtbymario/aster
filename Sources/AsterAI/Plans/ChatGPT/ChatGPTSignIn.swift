import AsterKit
import Foundation

/// What is kept for one ChatGPT account, always as a whole and only in the `SecretStore`.
struct ChatGPTCredential: Sendable, Codable, Hashable, CustomStringConvertible {
    /// Issued by OpenAI to this app for this account. It outlives the sign-in.
    var clientID: String
    var subject: String
    var email: String?
    var scopes: Set<String> = []
    /// Kept while signed in, so signing in again goes to the same account.
    var idToken: String?
    var accessToken: String?
    var refreshToken: String?
    var expires: Date?

    var isSignedIn: Bool { refreshToken != nil }
    var allowsPlan: Bool { scopes.contains(ChatGPT.planScope) }
    /// Never the tokens, wherever this gets printed.
    var description: String { "ChatGPTCredential(signedIn: \(isSignedIn), plan: \(allowsPlan))" }

    init(clientID: String, subject: String, email: String?) { self.clientID = clientID; self.subject = subject; self.email = email }
    init?(_ text: String?) {
        guard let text, let value = try? JSONDecoder().decode(Self.self, from: Data(text.utf8)) else { return nil }
        self = value
    }
    func text() throws -> String { String(decoding: try JSONEncoder().encode(self), as: UTF8.self) }

    /// Takes the tokens of an answer. Without a new refresh token the session could not go on.
    mutating func take(_ answer: JSONValue, now: Date) throws {
        guard let access = answer["access_token"]?.string, let refresh = answer["refresh_token"]?.string, !access.isEmpty, !refresh.isEmpty else {
            throw AsterError(.invalidResponse, L("ChatGPT ha respondido sin los datos de la sesión. Vuelve a intentarlo."))
        }
        accessToken = access; refreshToken = refresh
        expires = now.addingTimeInterval(answer["expires_in"]?.number ?? 3600)
        if let granted = answer["scope"]?.string { scopes = Set(granted.split(separator: " ").map(String.init)) }
    }
    mutating func forget(keepingHint: Bool) {
        accessToken = nil; refreshToken = nil; expires = nil
        if !keepingHint { idToken = nil }
    }
}

/// Sign in with ChatGPT for open-source apps, as in developers.openai.com/siwc/token-sharing-open-source
/// (checked 2026-12-31). Every address is one OpenAI publishes; none belongs to another client.
enum ChatGPT {
    static let issuer = "https://auth.openai.com"
    static let api = "https://api.openai.com/v1"
    static let usagePage = "https://chatgpt.com/settings/usage"
    static let planScope = "chatgpt.tokens.use.direct"
    static let scopes = "openid profile email offline_access resource.invoke " + planScope
    /// The entrance for apps that are not registered yet. The answer brings the client issued to this one.
    static let newClient = "dynamic_agent_client"
    static let hostAccount = "plan.chatgpt.host"

    static func url(_ text: String) throws -> URL {
        guard let url = URL(string: text) else { throw AsterError(.internalError, text) }
        return url
    }
    static func form(_ url: String, _ fields: [(String, String)], userAgent: String) throws -> HTTPRequest {
        var body = URLComponents()
        body.queryItems = fields.map { URLQueryItem(name: $0, value: $1) }
        // `URLComponents` leaves "+" alone, which a form reads as a space.
        let text = (body.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
        return HTTPRequest("POST", try Self.url(url), headers: ["Content-Type": "application/x-www-form-urlencoded", "Accept": "application/json", "User-Agent": userAgent],
                           body: Data(text.utf8), idleTimeout: 30, followRedirects: false)
    }
}

/// One trip to the browser and back.
struct ChatGPTSignIn: Sendable {
    let transport: any HTTPTransport
    let configuration: PlanConfiguration
    let userAgent: String
    /// Identifies this Mac to OpenAI without saying whose it is.
    let host: String

    /// Long enough to find a password or a phone for the second factor.
    private static let patience = Duration.seconds(600)

    /// Signs in for the first time, or again with the account of `earlier`. `asksAgain` shows the consent
    /// screen once more, for whoever left the plan out the first time.
    func run(earlier: ChatGPTCredential? = nil, asksAgain: Bool = false) async throws -> ChatGPTCredential {
        if configuration.isCommercialEdition, configuration.chatGPTClientID == nil {
            throw AsterError(.notConfigured, L("A esta edición de Aster le falta el identificador de cliente que OpenAI da a quien la distribuye; mientras tanto, usa Codex o una clave de API."))
        }
        let known = earlier?.clientID ?? configuration.chatGPTClientID
        let attempt = Attempt(state: configuration.time.random(), nonce: configuration.time.random(), verifier: configuration.time.random(), client: known)
        let receiver = try LoopbackReceiver(path: "/auth/callback") { $0["state"] == attempt.state }
        let redirect = "http://127.0.0.1:\(receiver.port)/auth/callback"
        guard await configuration.openURL(try page(attempt, redirect: redirect, earlier: earlier, asksAgain: asksAgain)) else {
            throw AsterError(.internalError, L("No se ha podido abrir el navegador. Elige uno predeterminado en los Ajustes del Sistema y vuelve a intentarlo."))
        }
        let timer = Task { [clock = configuration.time.clock] in
            guard (try? await clock.sleep(for: Self.patience)) != nil else { return }
            receiver.fail(AsterError(.timeout, L("El inicio de sesión ha caducado. Vuelve a empezarlo desde Aster.")))
        }
        defer { timer.cancel() }
        let (code, client) = try attempt.read(try await receiver.wait())
        return try await exchange(code, client: client, attempt: attempt, redirect: redirect, earlier: earlier)
    }

    struct Attempt: Sendable {
        var state: String
        var nonce: String
        var verifier: String
        /// nil the first time: OpenAI issues one.
        var client: String?
        var challenge: String { Data(SHA256.hash(Data(verifier.utf8))).base64URL }

        /// The code and the client it was given to.
        func read(_ query: [String: String]) throws -> (code: String, client: String) {
            guard query["state"] == state else { throw AsterError(.unauthorized, L("La respuesta no corresponde a este inicio de sesión. Vuelve a empezarlo desde Aster.")) }
            if let issuer = query["iss"], issuer != ChatGPT.issuer { throw AsterError(.unauthorized, L("La respuesta no corresponde a este inicio de sesión. Vuelve a empezarlo desde Aster.")) }
            if let problem = query["error"] {
                if problem == "access_denied" { throw AsterError(.denied, L("No has concedido el acceso a ChatGPT. Puedes volver a intentarlo cuando quieras.")) }
                throw AsterError(.unauthorized, LF("ChatGPT no ha completado el inicio de sesión (%@). Vuelve a intentarlo.", String(problem.prefix(60))))
            }
            let issued = query["client_id"].flatMap { $0.isEmpty || $0 == ChatGPT.newClient ? nil : $0 }
            guard let code = query["code"], !code.isEmpty, let client = client ?? issued, issued == nil || issued == client else {
                throw AsterError(.invalidResponse, L("ChatGPT no ha terminado de registrar Aster. Vuelve a intentar el inicio de sesión."))
            }
            return (code, client)
        }
    }

    /// Carries a hint about the person: it goes to the browser and nowhere else.
    func page(_ attempt: Attempt, redirect: String, earlier: ChatGPTCredential?, asksAgain: Bool) throws -> URL {
        var fields = [
            ("response_type", "code"), ("client_id", attempt.client ?? ChatGPT.newClient), ("redirect_uri", redirect), ("scope", ChatGPT.scopes), ("resource", ChatGPT.api),
            ("state", attempt.state), ("nonce", attempt.nonce), ("code_challenge", attempt.challenge), ("code_challenge_method", "S256"), ("ext_agent_host_id", host),
        ]
        if attempt.client == nil { fields.append(("agent_name_hint", configuration.appName)) }
        if let hint = earlier?.idToken { fields.append(("id_token_hint", hint)) }
        if asksAgain { fields.append(("prompt", "consent")) }
        var parts = URLComponents(url: try ChatGPT.url(ChatGPT.issuer + "/api/accounts/authorize"), resolvingAgainstBaseURL: false)
        parts?.queryItems = fields.map { URLQueryItem(name: $0, value: $1) }
        guard let url = parts?.url else { throw AsterError(.internalError, "authorize") }
        return url
    }

    private func exchange(_ code: String, client: String, attempt: Attempt, redirect: String, earlier: ChatGPTCredential?) async throws -> ChatGPTCredential {
        let request = try ChatGPT.form(ChatGPT.issuer + "/api/accounts/oauth/token", [
            ("grant_type", "authorization_code"), ("client_id", client), ("code", code), ("code_verifier", attempt.verifier), ("redirect_uri", redirect), ("resource", ChatGPT.api),
        ], userAgent: userAgent)
        let (response, body) = try await transport.send(request, limit: 1 << 20)
        guard response.status == 200, let answer = try? JSONValue(parsing: body), let token = answer["id_token"]?.string else {
            throw response.status >= 500 ? AsterError(.server, L("ChatGPT no responde ahora mismo. Vuelve a intentarlo en unos minutos."))
                : AsterError(.unauthorized, L("ChatGPT no ha aceptado el inicio de sesión. Vuelve a empezarlo desde Aster."))
        }
        let (status, keys) = try await transport.send(HTTPRequest("GET", try ChatGPT.url(ChatGPT.issuer + "/.well-known/jwks.json"), headers: ["User-Agent": userAgent], idleTimeout: 30, followRedirects: false), limit: 1 << 20)
        guard status.status == 200, let set = try? JSONValue(parsing: keys) else { throw AsterError(.server, L("ChatGPT no responde ahora mismo. Vuelve a intentarlo en unos minutos.")) }
        let now = configuration.time.now()
        let identity = try IDToken(token, keys: set, expected: .init(issuer: ChatGPT.issuer, audience: client, nonce: attempt.nonce, now: now))
        if let earlier, earlier.subject != identity.subject {
            throw AsterError(.unauthorized, L("Has entrado con otra cuenta de ChatGPT. Entra con la misma, o añade la otra como una conexión nueva."))
        }
        var credential = ChatGPTCredential(clientID: client, subject: identity.subject, email: identity.email)
        credential.idToken = token
        try credential.take(answer, now: now)
        return credential
    }
}
