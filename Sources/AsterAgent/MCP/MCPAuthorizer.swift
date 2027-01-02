import AsterKit
import AsterPolicy
import Foundation

/// The address rules in force; `localHosts` are hosts of this network the person wrote on purpose. `PolicyEngine.webGuard(localHosts:)`.
public typealias AddressRules = @Sendable (_ localHosts: Set<String>) async -> WebAddressGuard

/// Shows a sign-in page and waits for the person to come back from it.
public protocol SignInBrowser: Sendable {
    /// Where the service sends the person back: a loopback address or a scheme of the app.
    func redirectURI() async throws -> URL
    /// Opens the page and returns the address the service came back to, complete.
    func open(_ page: URL, redirect: URL) async throws -> URL
}

/// OAuth 2.1 for connected services: finds the sign-in server, registers Aster, signs in with PKCE and renews tokens.
actor MCPAuthorizer {
    /// What a finished sign-in leaves. Lives whole in the secret store.
    private struct Grant: Codable, Sendable {
        var issuer: String, resource: String, tokenEndpoint: URL, client: Client
        var access: String, refresh: String?, expires: Date?, scope: String?
    }
    private struct Client: Codable, Sendable { var id: String; var secret: String?; var usesBasic = false }
    /// The sign-in server, from its own published description.
    private struct Issuer: Sendable {
        var issuer: String, authorize: URL, token: URL, registration: URL?
        var methods: [String], scopes: [String], acceptsMetadataClient: Bool, sendsIssuer: Bool
    }

    private let secrets: any SecretStore
    private let transport: any HTTPTransport
    private let rules: AddressRules
    private let resolve: @Sendable (String) async -> [String]
    private let clock: AgentClock
    /// A public document that describes Aster to sign-in servers, when the company publishes one.
    private let clientDocument: URL?
    private var renewing: [UUID: Task<String?, any Error>] = [:]

    init(secrets: any SecretStore, transport: any HTTPTransport, rules: @escaping AddressRules, resolve: @escaping @Sendable (String) async -> [String], clock: AgentClock, clientDocument: URL?) {
        self.secrets = secrets; self.transport = transport; self.rules = rules; self.resolve = resolve; self.clock = clock; self.clientDocument = clientDocument
    }

    // MARK: Tokens

    /// A token that should work, renewed when it is about to end or the server has just refused it. Nil when nobody has signed in.
    func token(for server: MCPServer, rejected: String?) async throws -> String? {
        if let running = renewing[server.id] { return try await running.value }
        guard let grant = try await grant(server) else { return nil }
        let isFresh = grant.expires.map { $0 > clock.now().addingTimeInterval(60) } ?? true
        if grant.access != rejected, isFresh { return grant.access }
        if let running = renewing[server.id] { return try await running.value }
        // One renewal at a time: a second use of the same refresh token would close the session.
        let work = Task { try await renew(grant, server) }
        renewing[server.id] = work
        defer { renewing[server.id] = nil }
        return try await work.value
    }
    private func grant(_ server: MCPServer) async throws -> Grant? {
        guard let text = try await secrets.secret(server.grantAccount), let grant = try? JSONDecoder().decode(Grant.self, from: Data(text.utf8)) else { return nil }
        // The address changed since the sign-in: that token belongs to another service.
        return server.address.map { Self.covers(grant.resource, $0) } == true ? grant : nil
    }
    private func renew(_ grant: Grant, _ server: MCPServer) async throws -> String? {
        guard let refresh = grant.refresh else { return nil }
        do {
            let answer = try await post(["grant_type": "refresh_token", "refresh_token": refresh, "resource": grant.resource], to: grant.tokenEndpoint, client: grant.client, server)
            return try await save(answer, issuer: grant.issuer, resource: grant.resource, endpoint: grant.tokenEndpoint, client: grant.client, scope: grant.scope, refresh: refresh, server).access
        } catch let error as AsterError where error.code == .unauthorized { try await secrets.setSecret(nil, for: server.grantAccount); return nil }
    }
    func signOut(_ server: MCPServer) async throws { try await secrets.setSecret(nil, for: server.grantAccount) }
    func isSignedIn(_ server: MCPServer) async -> Bool { (try? await grant(server)) != nil }

    // MARK: Sign-in

    /// `challenge` is the `WWW-Authenticate` of the server's refusal, which says where to sign in and for what.
    func signIn(_ server: MCPServer, challenge: String, browser: any SignInBrowser) async throws {
        guard let address = server.address else { throw AsterError(.unsupported, L("Este servidor no usa inicio de sesión.")) }
        let (resource, issuers, resourceScopes) = try await protectedResource(server, address, challenge), issuer = try await signInServer(issuers, server)
        let redirect = try await browser.redirectURI(), previous = try await grant(server)?.scope
        let scope = Self.scope(asked: Self.parameters(challenge)["scope"], supported: resourceScopes, previous: previous, server: issuer.scopes)
        let client = try await client(server, issuer, redirect: redirect, scope: scope)
        let verifier = Self.random(), state = Self.random()
        var items = ["response_type": "code", "client_id": client.id, "redirect_uri": redirect.absoluteString, "state": state, "resource": resource,
                     "code_challenge": Self.base64URL(SHA256.hash(Array(verifier.utf8))), "code_challenge_method": "S256"]
        if let scope { items["scope"] = scope }
        guard var page = URLComponents(url: issuer.authorize, resolvingAgainstBaseURL: false) else { throw Self.invalid }
        page.percentEncodedQuery = [page.percentEncodedQuery, FormEncoding.encode(items)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "&")
        guard let pageURL = page.url else { throw Self.invalid }
        let back = try await browser.open(pageURL, redirect: redirect), code = try Self.code(in: back, redirect: redirect, state: state, issuer: issuer)
        let answer = try await post(["grant_type": "authorization_code", "code": code, "redirect_uri": redirect.absoluteString, "code_verifier": verifier, "resource": resource], to: issuer.token, client: client, server)
        _ = try await save(answer, issuer: issuer.issuer, resource: resource, endpoint: issuer.token, client: client, scope: scope, refresh: nil, server)
    }

    /// The code in the address the service came back to, once it is certain that it answers this sign-in and comes from this server.
    private static func code(in back: URL, redirect: URL, state: String, issuer: Issuer) throws -> String {
        let items = Dictionary((URLComponents(url: back, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
        let mismatch = AsterError(.invalidResponse, L("La respuesta del inicio de sesión no corresponde a esta petición. Vuelve a empezar."))
        guard back.scheme == redirect.scheme, back.host == redirect.host, back.port == redirect.port, back.path == redirect.path, items["state"] == state else { throw mismatch }
        // Without this check one service could pass off its code as another's.
        if let from = items["iss"] { guard from == issuer.issuer else { throw mismatch } } else if issuer.sendsIssuer { throw mismatch }
        if let error = items["error"] {
            throw error == "access_denied" ? AsterError(.denied, L("Has cancelado el inicio de sesión.")) : AsterError(.unauthorized, LF("El servicio no ha aceptado el inicio de sesión: %@", MCPText.clean(items["error_description"] ?? error, limit: 200)))
        }
        guard let code = items["code"], !code.isEmpty else { throw mismatch }
        return code
    }
    private static func scope(asked: String?, supported: [String], previous: String?, server: [String]) -> String? {
        var scopes = (asked ?? supported.joined(separator: " ")).split(separator: " ").map(String.init)
        guard !scopes.isEmpty else { return nil }
        // A permission that was missing is added to the ones already given.
        for extra in (previous ?? "").split(separator: " ").map(String.init) + (server.contains("offline_access") ? ["offline_access"] : []) where !scopes.contains(extra) { scopes.append(extra) }
        return scopes.joined(separator: " ")
    }

    // MARK: Discovery

    private func protectedResource(_ server: MCPServer, _ address: URL, _ challenge: String) async throws -> (resource: String, issuers: [String], scopes: [String]) {
        var places = [Self.wellKnown(address, "oauth-protected-resource"), Self.wellKnown(address, "oauth-protected-resource", path: "")]
        if let stated = Self.parameters(challenge)["resource_metadata"].flatMap(URL.init) { places.insert(stated, at: 0) }
        for place in places.compactMap({ $0 }) {
            guard let document = try await json(place, server) else { continue }
            guard let resource = document["resource"]?.string, Self.covers(resource, address) else { throw AsterError(.invalidResponse, L("El servicio describe otra dirección en su inicio de sesión. No es seguro continuar.")) }
            let issuers = document["authorization_servers"]?.array?.compactMap(\.string) ?? []
            if !issuers.isEmpty { return (resource, issuers, document["scopes_supported"]?.array?.compactMap(\.string) ?? []) }
        }
        // Services from before that document existed sign people in at their own address.
        guard var origin = URLComponents(url: address, resolvingAgainstBaseURL: false) else { throw Self.invalid }
        let resource = Self.canonical(address)
        origin.path = ""; origin.query = nil; origin.fragment = nil
        return (resource, [origin.string ?? ""], [])
    }
    private func signInServer(_ issuers: [String], _ server: MCPServer) async throws -> Issuer {
        for issuer in issuers.prefix(3) {
            guard let base = URL(string: issuer) else { continue }
            let path = base.path == "/" ? "" : base.path
            let places = [Self.wellKnown(base, "oauth-authorization-server"), Self.wellKnown(base, "openid-configuration")] + (path.isEmpty ? [] : [URL(string: issuer + (issuer.hasSuffix("/") ? "" : "/") + ".well-known/openid-configuration")])
            for place in places.compactMap({ $0 }) {
                guard let document = try await json(place, server) else { continue }
                guard document["issuer"]?.string == issuer || document["issuer"]?.string == issuer + "/" && path.isEmpty else { continue }
                func endpoint(_ name: String) async throws -> URL? {
                    guard let text = document[name]?.string else { return nil }
                    return try await rules(Self.local(server)).check(text)
                }
                guard let authorize = try await endpoint("authorization_endpoint"), let token = try await endpoint("token_endpoint") else { continue }
                guard document["code_challenge_methods_supported"]?.array?.contains("S256") == true else { throw AsterError(.unsupported, L("El inicio de sesión de este servicio no tiene la protección necesaria (PKCE).")) }
                return Issuer(issuer: document["issuer"]?.string ?? issuer, authorize: authorize, token: token, registration: try await endpoint("registration_endpoint"),
                              methods: document["token_endpoint_auth_methods_supported"]?.array?.compactMap(\.string) ?? ["client_secret_basic"], scopes: document["scopes_supported"]?.array?.compactMap(\.string) ?? [],
                              acceptsMetadataClient: document["client_id_metadata_document_supported"]?.bool == true, sendsIssuer: document["authorization_response_iss_parameter_supported"]?.bool == true)
            }
        }
        throw AsterError(.unsupported, L("No encuentro cómo iniciar sesión en este servicio. Mira en su documentación si necesita una clave."))
    }
    /// Who Aster is for that server: the application the person registered, a public document, or a registration made now.
    private func client(_ server: MCPServer, _ issuer: Issuer, redirect: URL, scope: String?) async throws -> Client {
        if let id = server.clientID, !id.isEmpty {
            let secret = try await secrets.secret(server.clientSecretAccount)
            return Client(id: id, secret: secret, usesBasic: secret != nil && !issuer.methods.contains("client_secret_post"))
        }
        if issuer.acceptsMetadataClient, let document = clientDocument { return Client(id: document.absoluteString) }
        guard let registration = issuer.registration else { throw AsterError(.notConfigured, L("Este servicio pide una aplicación registrada. Créala en su web y escribe su identificador en la conexión.")) }
        var body: JSONValue = ["client_name": "Aster", "redirect_uris": [.string(redirect.absoluteString)], "grant_types": ["authorization_code", "refresh_token"], "response_types": ["code"], "token_endpoint_auth_method": "none", "application_type": "native"]
        if let scope { body = body.setting("scope", .string(scope)) }
        let (response, data) = try await send(HTTPRequest.json("POST", registration, headers: ["Accept": "application/json"], body), server)
        guard (200..<300).contains(response.status), let answer = try? JSONValue(parsing: data), let id = answer["client_id"]?.string else {
            throw AsterError(.notConfigured, L("El servicio no deja que Aster se registre solo. Crea una aplicación en su web y escribe su identificador en la conexión."))
        }
        return Client(id: id, secret: answer["client_secret"]?.string, usesBasic: answer["token_endpoint_auth_method"]?.string == "client_secret_basic")
    }

    // MARK: Requests

    /// Every address here came from a server, so each one is checked before it is opened.
    private func send(_ request: HTTPRequest, _ server: MCPServer) async throws -> (HTTPResponse, Data) {
        let rules = await rules(Self.local(server)), host = request.url.host(percentEncoded: false) ?? ""
        _ = try rules.check(request.url.absoluteString)
        guard request.url.scheme == "https" || Self.local(server).contains(host) else { throw AsterError(.blockedByPolicy, L("El inicio de sesión de este servicio no usa una conexión segura.")) }
        for found in await resolve(host) { if let reason = rules.refusal(resolved: found, for: host) { throw AsterError(.blockedByPolicy, reason) } }
        var request = request
        request.followRedirects = false; request.idleTimeout = 30
        return try await transport.send(request, limit: 1 << 20)
    }
    private func json(_ url: URL, _ server: MCPServer) async throws -> JSONValue? {
        let (response, data) = try await send(HTTPRequest("GET", url, headers: ["Accept": "application/json"]), server)
        return response.status == 200 ? try? JSONValue(parsing: data) : nil
    }
    private func post(_ items: [String: String], to url: URL, client: Client, _ server: MCPServer) async throws -> JSONValue {
        var items = items, headers = ["Content-Type": "application/x-www-form-urlencoded", "Accept": "application/json"]
        if let secret = client.secret, client.usesBasic { headers["Authorization"] = "Basic " + Data("\(FormEncoding.escape(client.id)):\(FormEncoding.escape(secret))".utf8).base64EncodedString() }
        else { items["client_id"] = client.id; if let secret = client.secret { items["client_secret"] = secret } }
        let (response, data) = try await send(HTTPRequest("POST", url, headers: headers, body: Data(FormEncoding.encode(items).utf8)), server), answer = try? JSONValue(parsing: data)
        if (200..<300).contains(response.status), let answer, answer["access_token"]?.string?.isEmpty == false { return answer }
        if (400..<500).contains(response.status), response.status != 429 { throw AsterError(.unauthorized, LF("El servicio no ha aceptado el inicio de sesión: %@", MCPText.clean(answer?["error"]?.string ?? "\(response.status)", limit: 100))) }
        throw AsterError(.server, LF("El inicio de sesión del servicio ha respondido con el error %@.", "\(response.status)"))
    }
    private func save(_ answer: JSONValue, issuer: String, resource: String, endpoint: URL, client: Client, scope: String?, refresh: String?, _ server: MCPServer) async throws -> Grant {
        guard let access = answer["access_token"]?.string, answer["token_type"]?.string.map({ $0.lowercased() == "bearer" }) ?? true else { throw Self.invalid }
        let grant = Grant(issuer: issuer, resource: resource, tokenEndpoint: endpoint, client: client, access: access, refresh: answer["refresh_token"]?.string ?? refresh,
                          expires: answer["expires_in"]?.number.map { clock.now().addingTimeInterval($0) }, scope: answer["scope"]?.string ?? scope)
        try await secrets.setSecret(String(decoding: try JSONEncoder().encode(grant), as: UTF8.self), for: server.grantAccount)
        return grant
    }

    // MARK: Small pieces

    private static var invalid: AsterError { AsterError(.invalidResponse, L("El inicio de sesión del servicio no sigue la norma.")) }
    private static func local(_ server: MCPServer) -> Set<String> { server.address?.host(percentEncoded: false).map { [$0] } ?? [] }
    private static func random() -> String { var generator = SystemRandomNumberGenerator(); return base64URL((0..<32).map { _ in UInt8.random(in: 0...255, using: &generator) }) }
    static func base64URL(_ bytes: some Sequence<UInt8>) -> String { Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }

    /// `https://host/.well-known/name/path`
    static func wellKnown(_ url: URL, _ name: String, path: String? = nil) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let tail = path ?? parts.path
        parts.path = "/.well-known/" + name + (tail == "/" ? "" : tail); parts.query = nil; parts.fragment = nil
        return parts.url
    }
    static func canonical(_ url: URL) -> String {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
        parts.fragment = nil; parts.scheme = parts.scheme?.lowercased(); parts.host = parts.host?.lowercased()
        if parts.path == "/" { parts.path = "" }
        return parts.string ?? url.absoluteString
    }
    /// Whether a token for `resource` is meant for `address`: same place, same path or one above.
    static func covers(_ resource: String, _ address: URL) -> Bool {
        guard let resource = URL(string: resource), resource.scheme?.lowercased() == address.scheme?.lowercased(), resource.host?.lowercased() == address.host?.lowercased(), resource.port == address.port else { return false }
        let path = resource.path.hasSuffix("/") ? String(resource.path.dropLast()) : resource.path
        return path.isEmpty || address.path == path || address.path.hasPrefix(path + "/")
    }
    /// The `name="value"` pairs of a `WWW-Authenticate` header.
    static func parameters(_ header: String) -> [String: String] {
        var result: [String: String] = [:], rest = Substring(header)
        while let equal = rest.firstIndex(of: "=") {
            let name = rest[..<equal].split(whereSeparator: { $0 == " " || $0 == "," }).last.map(String.init)?.lowercased() ?? ""
            rest = rest[rest.index(after: equal)...]
            var value = ""
            if rest.first == "\"" {
                rest = rest.dropFirst()
                while let next = rest.popFirst(), next != "\"" { if next == "\\", let escaped = rest.popFirst() { value.append(escaped) } else { value.append(next) } }
            } else { value = String(rest.prefix { $0 != "," && $0 != " " }); rest = rest.dropFirst(value.count) }
            if !name.isEmpty, result[name] == nil { result[name] = value }
        }
        return result
    }
}
