import AsterKit
import Foundation
import Testing
@testable import AsterAI

private let start = Date(timeIntervalSince1970: 1_790_000_000)
private func tokens() throws -> JSONValue { try JSONValue(parsing: fixture("chatgpt-id-tokens.json")) }

/// What the browser and OpenAI do during a sign-in, without either.
private struct FakeOpenAI: Sendable {
    var token = "valid"
    var scope = ChatGPT.scopes
    var callback: @Sendable ([String: String]) -> [String: String] = { ["code": "code-1", "state": $0["state"] ?? "", "client_id": "oaiapp_test", "iss": ChatGPT.issuer] }
    let pages = Locked<[[String: String]]>([])

    func answer(_ request: HTTPRequest) -> ScriptedTransport.Answer? {
        guard let tokens = try? tokens() else { return nil }
        switch request.url.path {
        case "/.well-known/jwks.json": return .json(["keys": tokens["keys"] ?? .null])
        case "/api/accounts/oauth/token":
            return .json(["access_token": "access-1", "refresh_token": "refresh-1", "id_token": tokens[token] ?? .null, "expires_in": 3600, "scope": .string(scope), "token_type": "Bearer"])
        default: return nil
        }
    }
    func configuration() -> PlanConfiguration {
        let pages = pages, callback = callback
        var configuration = PlanConfiguration(appVersion: "1.0", folder: FileManager.default.temporaryDirectory, environment: [:], openURL: { url in
            let query = fields(url.query)
            pages.withLock { $0.append(query) }
            Task { await visit(query["redirect_uri"] ?? "", callback(query)) }
            return true
        })
        let names = Locked(["state-1", "nonce-1", "verifier-1"])
        configuration.time = PlanTime(now: { start }, clock: NeverClock(), random: { names.withLock { $0.isEmpty ? "more" : $0.removeFirst() } })
        return configuration
    }
}
private func fields(_ query: String?) -> [String: String] {
    var parts = URLComponents()
    parts.percentEncodedQuery = query
    return Dictionary((parts.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
}
private func form(_ request: HTTPRequest?) -> [String: String] { fields(request?.body.map { String(decoding: $0, as: UTF8.self) }) }
@discardableResult private func visit(_ address: String, _ query: [String: String]) async -> Int? {
    var parts = URLComponents(string: address)
    parts?.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
    guard let url = parts?.url else { return nil }
    return try? await URLSessionTransport().send(HTTPRequest("GET", url, idleTimeout: 5)).0.status
}
private func signIn(_ fake: FakeOpenAI, earlier: ChatGPTCredential? = nil, change: (inout PlanConfiguration) -> Void = { _ in }) async throws -> (ChatGPTCredential, [HTTPRequest]) {
    let transport = ScriptedTransport { fake.answer($0) }
    var configuration = fake.configuration()
    change(&configuration)
    let flow = ChatGPTSignIn(transport: transport, configuration: configuration, userAgent: "aster/1.0", host: "urn:uuid:test")
    return (try await flow.run(earlier: earlier), transport.requests)
}
private func signedIn(expires: TimeInterval = 3600, scopes: Set<String> = [ChatGPT.planScope]) throws -> MemorySecrets {
    var credential = ChatGPTCredential(clientID: "oaiapp_test", subject: "user-1", email: nil)
    credential.accessToken = "access-1"; credential.refreshToken = "refresh-1"; credential.idToken = "hint"
    credential.expires = start.addingTimeInterval(expires); credential.scopes = scopes
    return MemorySecrets(["connection.chatgpt": try credential.text()])
}
private func session(_ secrets: any SecretStore, _ transport: any HTTPTransport) -> ChatGPTSession {
    ChatGPTSession(account: "connection.chatgpt", secrets: secrets, transport: transport, configuration: FakeOpenAI().configuration(), userAgent: "aster/1.0")
}
private func provider(_ secrets: any SecretStore, _ transport: any HTTPTransport, fields: [String: String] = [:]) -> ChatGPTProvider {
    var connection = Connection(preset: ChatGPTProvider.preset)
    connection.fields = fields
    let context = ProviderFactory.Context(connection: connection, preset: ChatGPTProvider.preset, transport: transport, secrets: secrets, directory: ModelDirectory(), userAgent: "aster/1.0")
    return ChatGPTProvider(context, session: session(secrets, transport))
}
private func code(_ work: () async throws -> Void) async -> AsterError.Code? {
    do { try await work(); return nil } catch { return (error as? AsterError)?.code }
}

@Suite struct IDTokenTests {
    private func read(_ name: String) throws -> IDToken {
        let all = try tokens()
        return try IDToken(all[name]?.string ?? "", keys: ["keys": all["keys"] ?? .null], expected: .init(issuer: ChatGPT.issuer, audience: "oaiapp_test", nonce: "nonce-1", now: start))
    }
    @Test func acceptsTokensSignedWithAPublishedKey() throws {
        let token = try read("valid")
        #expect(token.subject == "user-1" && token.email == "ana@example.com")
        #expect(try read("larger").subject == "user-1")
    }
    @Test(arguments: ["nonce", "audience", "issuer", "expired", "wrongKey", "algorithm", "missing"])
    func refuses(_ name: String) { #expect(throws: AsterError.self) { try read(name) } }
    @Test func refusesAnyChangedByte() throws {
        let all = try tokens(), parts = (all["valid"]?.string ?? "").split(separator: ".").map(String.init)
        let jwk = all["keys"]?[0]
        let key = try #require(RSAKey(modulus: Data(base64URL: jwk?["n"]?.string ?? "") ?? Data(), exponent: Data([1, 0, 1])))
        let message = Data((parts[0] + "." + parts[1]).utf8), signature = try #require(Data(base64URL: parts[2]))
        #expect(key.verifies(signature, of: message))
        for index in [0, 100, 255] {
            var changed = signature
            changed[index] ^= 1
            #expect(!key.verifies(changed, of: message))
        }
        #expect(!key.verifies(signature, of: message + Data([0])))
        #expect(!key.verifies(signature.dropLast(), of: message))
        #expect(!key.verifies(Data(repeating: 0xff, count: 256), of: message))
        #expect(RSAKey(modulus: Data(repeating: 0xff, count: 64), exponent: Data([3])) == nil)
    }
}

@Suite struct ChatGPTSignInTests {
    @Test func registersTheAppAndKeepsTheIssuedClient() async throws {
        let fake = FakeOpenAI()
        let (credential, requests) = try await signIn(fake)
        #expect(credential.clientID == "oaiapp_test" && credential.subject == "user-1" && credential.isSignedIn && credential.allowsPlan)
        #expect(credential.expires == start.addingTimeInterval(3600))
        let page = try #require(fake.pages.current.first)
        #expect(page["client_id"] == "dynamic_agent_client" && page["agent_name_hint"] == "Aster" && page["ext_agent_host_id"] == "urn:uuid:test")
        #expect(page["code_challenge_method"] == "S256" && page["code_challenge"] == Data(SHA256.hash(Data("verifier-1".utf8))).base64URL)
        #expect(page["redirect_uri"]?.hasPrefix("http://127.0.0.1:") == true)
        let exchange = form(requests.first)
        #expect(exchange["code"] == "code-1" && exchange["code_verifier"] == "verifier-1" && exchange["client_id"] == "oaiapp_test" && exchange["redirect_uri"] == page["redirect_uri"])
    }
    @Test func ignoresACallWithAnotherStateAndGoesOn() async throws {
        let refused = Locked<Int?>(nil)
        var fake = FakeOpenAI()
        fake.callback = { _ in [:] }
        let (credential, _) = try await signIn(fake) { configuration in
            configuration.openURL = { url in
                let page = fields(url.query), address = page["redirect_uri"] ?? ""
                Task {
                    let status = await visit(address, ["code": "stolen", "state": "other", "client_id": "oaiapp_test"])
                    refused.withLock { $0 = status }
                    await visit(address, ["code": "code-1", "state": page["state"] ?? "", "client_id": "oaiapp_test"])
                }
                return true
            }
        }
        #expect(refused.current == 400 && credential.isSignedIn)
    }
    @Test func explainsWhatWentWrong() async throws {
        func outcome(_ change: @escaping @Sendable (inout [String: String]) -> Void, token: String = "valid", earlier: ChatGPTCredential? = nil) async -> AsterError.Code? {
            var fake = FakeOpenAI()
            let normal = fake.callback
            fake.callback = { var query = normal($0); change(&query); return query }
            fake.token = token
            let ready = fake
            return await code { _ = try await signIn(ready, earlier: earlier) }
        }
        #expect(await outcome { $0["error"] = "access_denied"; $0["code"] = nil } == .denied)
        #expect(await outcome { $0["client_id"] = nil } == .invalidResponse)
        #expect(await outcome { $0["iss"] = "https://auth.example.com" } == .unauthorized)
        #expect(await outcome({ _ in }, token: "nonce") == .unauthorized)
        let same = ChatGPTCredential(clientID: "oaiapp_test", subject: "user-1", email: nil)
        #expect(await outcome({ $0["client_id"] = nil }, earlier: same) == nil)
        #expect(await outcome({ $0["client_id"] = "oaiapp_else" }, earlier: same) == .invalidResponse)
        #expect(await outcome({ _ in }, token: "otherAccount", earlier: same) == .unauthorized)
    }
    @Test func aCommercialEditionNeedsItsOwnClient() async throws {
        #expect(await code { _ = try await signIn(FakeOpenAI()) { $0.isCommercialEdition = true } } == .notConfigured)
        let fake = FakeOpenAI()
        _ = try await signIn(fake) { $0.isCommercialEdition = true; $0.chatGPTClientID = "oaiapp_test" }
        #expect(fake.pages.current.first?["client_id"] == "oaiapp_test" && fake.pages.current.first?["agent_name_hint"] == nil)
    }
    @Test func stopsWaitingWhenCancelledOrLate() async throws {
        var silent = FakeOpenAI().configuration()
        silent.openURL = { _ in true }
        let flow = ChatGPTSignIn(transport: ScriptedTransport([]), configuration: silent, userAgent: "", host: "")
        let waiting = Task { try await flow.run() }
        waiting.cancel()
        #expect(await code { _ = try await waiting.value } == .denied)
        silent.time.clock = ImmediateClock()
        let late = ChatGPTSignIn(transport: ScriptedTransport([]), configuration: silent, userAgent: "", host: "")
        #expect(await code { _ = try await late.run() } == .timeout)
    }
}

@Suite struct ChatGPTSessionTests {
    private static let renewed = ScriptedTransport.Answer.json(["access_token": "access-2", "refresh_token": "refresh-2", "expires_in": 3600])

    @Test func renewsOnceForEverybody() async throws {
        let secrets = try signedIn(expires: 10), transport = ScriptedTransport([Self.renewed]), session = session(secrets, transport)
        let all = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<20 { group.addTask { try await session.token() } }
            return try await group.reduce(into: Set<String>()) { $0.insert($1) }
        }
        #expect(all == ["access-2"] && transport.requests.count == 1)
        #expect(form(transport.requests.first)["refresh_token"] == "refresh-1" && form(transport.requests.first)["scope"] == nil)
        let saved = ChatGPTCredential(secrets.all["connection.chatgpt"])
        #expect(saved?.refreshToken == "refresh-2" && saved?.allowsPlan == true && saved?.idToken == "hint")
    }
    @Test func aRevokedSessionAsksToSignInAgainAndKeepsItsClient() async throws {
        let secrets = try signedIn(expires: 10), transport = ScriptedTransport([.json(["error": "invalid_grant"], status: 400)]), session = session(secrets, transport)
        #expect(await code { _ = try await session.token() } == .unauthorized)
        #expect(await code { _ = try await session.token() } == .unauthorized)
        #expect(transport.requests.count == 1)
        let saved = ChatGPTCredential(secrets.all["connection.chatgpt"])
        #expect(saved?.isSignedIn == false && saved?.accessToken == nil && saved?.clientID == "oaiapp_test")
    }
    @Test func aBadMomentSignsNobodyOut() async throws {
        let secrets = try signedIn(expires: 10), transport = ScriptedTransport([.json([:], status: 503), .json(["error": "invalid_client"], status: 401), Self.renewed]), session = session(secrets, transport)
        #expect(await code { _ = try await session.token() } == .server)
        #expect(await code { _ = try await session.token() } == .server)
        #expect(try await session.token() == "access-2")
    }
    @Test func keepsWorkingWhenTheKeychainFailsAndSavesLater() async throws {
        let secrets = FragileSecrets(try signedIn(expires: 10)), transport = ScriptedTransport([Self.renewed]), session = session(secrets, transport)
        secrets.fails.withLock { $0 = true }
        #expect(try await session.token() == "access-2")
        #expect(ChatGPTCredential(secrets.base.all["connection.chatgpt"])?.refreshToken == "refresh-1")
        secrets.fails.withLock { $0 = false }
        #expect(try await session.token() == "access-2" && transport.requests.count == 1)
        #expect(ChatGPTCredential(secrets.base.all["connection.chatgpt"])?.refreshToken == "refresh-2")
    }
    @Test func signsOutHereEvenIfOpenAIDoesNotAnswer() async throws {
        let secrets = try signedIn(), transport = ScriptedTransport([.json([:], status: 500)]), session = session(secrets, transport)
        #expect(try await !session.signOut())
        let saved = ChatGPTCredential(secrets.all["connection.chatgpt"])
        #expect(saved?.isSignedIn == false && saved?.idToken == nil && saved?.clientID == "oaiapp_test")
        #expect(form(transport.requests.first)["token"] == "refresh-1")
        #expect(await code { _ = try await session.token() } == .unauthorized)
    }
    @Test func neverPrintsTokens() throws {
        let credential = try #require(ChatGPTCredential(signedIn().all["connection.chatgpt"]))
        #expect(!"\(credential)".contains("access-1") && !"\(credential)".contains("refresh-1"))
    }
}

@Suite struct ChatGPTProviderTests {
    private static let answer = """
    data: {"type":"response.output_text.delta","delta":"Hola"}

    data: {"type":"response.output_item.done","output_index":1,"item":{"type":"function_call","name":"search","namespace":"aster","call_id":"call_1","arguments":"{\\"q\\":1}"}}

    data: {"type":"response.completed","response":{"usage":{"input_tokens":9,"output_tokens":3}}}


    """
    private func collect(_ provider: ChatGPTProvider, _ request: ModelRequest) async throws -> [ModelEvent] {
        var events: [ModelEvent] = []
        for try await event in provider.stream(request) { events.append(event) }
        return events
    }
    private static let hello = ModelRequest(model: "gpt-6", messages: [ChatMessage(role: .user, text: "Hola")], maxOutputTokens: 50, cacheKey: "k")

    @Test func sendsOnlyWhatTheRouteAccepts() async throws {
        let transport = ScriptedTransport([.init(body: Data(Self.answer.utf8))])
        var request = Self.hello
        request.instructions = "Sé breve."
        request.tools = [ToolSpec(name: "search", description: "", parameters: [:], effect: .readLocal)]
        request.webSearch = true
        request.messages += [ChatMessage(role: .assistant, parts: [.toolCall(ToolCall(id: "call_0", name: "search", arguments: [:]))]), ChatMessage(role: .tool, parts: [.toolResult(ToolResult(callID: "call_0", name: "search", output: "ok"))])]
        let events = try await collect(provider(try signedIn(), transport), request)
        #expect(events.text == "Hola" && events.calls.map(\.name) == ["search"] && events.last == .finished(.toolCalls) && events.usage?.input == 9)
        let sent = try #require(transport.requests.first), body = sent.json
        #expect(sent.url.absoluteString == "https://api.openai.com/v1/responses" && sent.headers["Authorization"] == "Bearer access-1")
        #expect(body["store"] == false && body["stream"] == true && body["instructions"] == "Sé breve.")
        for field in ["max_output_tokens", "metadata", "previous_response_id", "prompt_cache_key", "user"] { #expect(body[field] == nil) }
        #expect(body.dig("tools", 0, "type") == "namespace" && body.dig("tools", 0, "tools", 0, "name") == "search" && body.dig("tools", 1, "type") == "web_search")
        #expect(body["input"]?.array?.first { $0["type"] == "function_call" }?["namespace"] == "aster")
    }
    @Test func listsTheVisibleModelsInOrder() async throws {
        let list: JSONValue = ["models": [["slug": "b", "display_name": "B", "visibility": "list"], ["slug": "x", "display_name": "X", "visibility": "hide"], ["slug": "a", "display_name": "A", "visibility": "list"]]]
        #expect(try await provider(try signedIn(), ScriptedTransport([.json(list)])).models().map(\.name) == ["B", "A"])
    }
    @Test func renewsARefusedTokenOnce() async throws {
        let refused = ScriptedTransport.Answer.json(["detail": "expired"], status: 401)
        let renewed = ScriptedTransport.Answer.json(["access_token": "access-2", "refresh_token": "refresh-2", "expires_in": 3600])
        let good = ScriptedTransport([refused, renewed, .init(body: Data(Self.answer.utf8))])
        #expect(try await collect(provider(try signedIn(), good), Self.hello).text == "Hola")
        #expect(good.requests.last?.headers["Authorization"] == "Bearer access-2")
        let bad = ScriptedTransport([refused, renewed, refused])
        #expect(await code { _ = try await collect(provider(try signedIn(), bad), Self.hello) } == .unauthorized)
        #expect(bad.requests.count == 3)
    }
    @Test func explainsThePlanLimits() async throws {
        func outcome(_ answer: ScriptedTransport.Answer) async throws -> AsterError.Code? {
            let provider = provider(try signedIn(), ScriptedTransport([answer]))
            return await code { _ = try await collect(provider, Self.hello) }
        }
        func problem(_ code: String) -> JSONValue { ["error": ["code": .string(code), "message": "no"]] }
        #expect(try await outcome(.json(problem("subscription_sharing_usage_limit_exceeded"), status: 429)) == .quotaExceeded)
        #expect(try await outcome(.json(problem("subscription_sharing_user_not_eligible"), status: 403)) == .denied)
        #expect(try await outcome(.json(problem("subscription_sharing_unsupported_capability"), status: 400)) == .unsupported)
        #expect(try await outcome(.json(problem("subscription_sharing_usage_unavailable"), status: 503)) == .server)
        #expect(try await outcome(.json(["detail": "region"], status: 403)) == .denied)
        let late = "data: {\"type\":\"response.failed\",\"response\":{\"error\":{\"code\":\"subscription_sharing_usage_limit_exceeded\",\"message\":\"no\"}}}\n\n"
        #expect(try await outcome(.init(body: Data(late.utf8))) == .quotaExceeded)
        #expect(try await outcome(.init(body: Data("data: {\"type\":\"response.output_text.delta\",\"delta\":\"H\"}\n\n".utf8))) == .network)
    }
    @Test func needsConsentForThePlanAndForTheBackground() async throws {
        let transport = ScriptedTransport([])
        #expect(await code { _ = try await collect(provider(try signedIn(scopes: ["openid"]), transport), Self.hello) } == .unauthorized)
        #expect(transport.requests.isEmpty)
        #expect(provider(try signedIn(), transport).refusal(for: UsageContext(feature: "lumi")) != nil)
        #expect(provider(try signedIn(), transport).refusal(for: UsageContext(feature: "chat")) == nil)
        #expect(provider(try signedIn(), transport, fields: ["background": "yes"]).refusal(for: UsageContext(feature: "lumi")) == nil)
    }
}
