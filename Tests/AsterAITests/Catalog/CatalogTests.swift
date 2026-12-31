import AsterKit
import Foundation
import Testing
@testable import AsterAI

/// Providers by address, as the network would see them.
private func network(_ routes: [String: JSONValue]) -> ScriptedTransport {
    ScriptedTransport { request in routes[request.url.absoluteString].map { .json($0) } ?? .json(["error": ["message": "nope"]], status: 404) }
}
private let openAI: JSONValue = ["object": "list", "data": [["id": "gpt-6.3-astra"], ["id": "gpt-6-luna"], ["id": "gpt-6.2-sol"], ["id": "gpt-7-nova"], ["id": "text-embedding-3-large"], ["id": "gpt-6.3-astra-healthcare"]]]
private let anthropic: JSONValue = ["data": [
    ["id": "claude-opus-5-6", "display_name": "Claude Opus 5.6", "max_input_tokens": 1_000_000, "max_tokens": 128_000,
     "capabilities": ["image_input": ["supported": true], "structured_outputs": ["supported": true], "thinking": ["supported": true, "types": ["adaptive": ["supported": true]]],
                      "effort": ["supported": true, "low": ["supported": true], "medium": ["supported": true], "high": ["supported": true], "xhigh": ["supported": false], "max": ["supported": true]]]],
    ["id": "claude-haiku-5-5", "display_name": "Claude Haiku 5.5"],
], "has_more": false]

@Suite struct CatalogTests {
    private func make(_ routes: [String: JSONValue], _ presets: [String], now: @escaping @Sendable () -> Date = { Date() }) async throws -> (ModelCatalog, ConnectionStore, ScriptedTransport, MemorySecrets) {
        let transport = network(routes), secrets = MemorySecrets()
        let store = ConnectionStore(storage: ModelStorage(), factory: ProviderFactory(transport: transport, secrets: secrets))
        for id in presets { try await store.add(Connection(preset: try #require(ProviderPreset.builtIn(id))), key: id == "ollama" ? nil : "k") }
        return (ModelCatalog(connections: store, bundled: .shared, now: now), store, transport, secrets)
    }
    private static let routes = ["https://api.openai.com/v1/models": openAI, "https://api.anthropic.com/v1/models?limit=1000": anthropic]

    @Test func listsEverythingLiveAndCompletesWhatIsKnown() async throws {
        let (catalog, _, _, _) = try await make(Self.routes, ["openai", "anthropic"])
        await catalog.refresh()
        let shown = await catalog.all(), everything = await catalog.all(everything: true)
        #expect(shown[0].models.count == 5 && everything[0].models.count == 6)
        // A model newer than this version of Aster is there, with nothing invented about it.
        let new = try #require(shown[0].models.first { $0.info.ref.model == "gpt-7-nova" })
        #expect(new.info.pricing == nil && new.info.contextWindow == nil && !new.isDescribed)
        let known = try #require(await catalog.record(ModelRef(provider: "openai", model: "gpt-6.3-astra")))
        #expect(known.info.pricing?.input == 8 && known.info.capabilities.contains([.tools, .vision, .reasoning]) && known.priceSource == "models.dev" && known.priceDate == BundledCatalog.shared.date)
        // Past the size where the price changes, the whole request costs the higher price.
        #expect(known.cost(TokenUsage(input: 100_000)) == 0.8 && known.cost(TokenUsage(input: 300_000)) == 4.8)
        // What the provider says wins over the bundled facts.
        let opus = try #require(await catalog.record(ModelRef(provider: "anthropic", model: "claude-opus-5-6")))
        #expect(opus.wireEfforts == ["low", "medium", "high", "max"] && opus.info.efforts == [.low, .medium, .high, .max] && opus.traits.contains("adaptive"))
    }

    @Test func automaticPicksComeFromWhatIsConnected() async throws {
        let (catalog, store, _, _) = try await make(Self.routes, ["openai"])
        #expect(await catalog.pick(for: .deep)?.ref.model == "gpt-6.3-astra")
        #expect(await catalog.pick(for: .balanced)?.ref.model == "gpt-6.2-sol")
        #expect(await catalog.pick(for: .fast)?.ref.model == "gpt-6-luna")
        #expect(await catalog.pick(for: .onDevice) == nil)
        try await store.add(Connection(preset: try #require(ProviderPreset.builtIn("anthropic"))), key: "k")
        await catalog.refresh()
        let deep = try #require(await catalog.pick(for: .deep))
        #expect(deep.ref.description == "anthropic/claude-opus-5-6" && !deep.isChosen && deep.reason.contains("Claude Opus 5.6"))
        // The person's choice leads, and automatic comes back when they drop it.
        let sol = ModelRef(provider: "openai", model: "gpt-6.2-sol")
        try await catalog.choose(sol, for: .deep)
        #expect(await catalog.pick(for: .deep)?.ref == sol)
        #expect(await catalog.pick(for: .deep)?.isChosen == true)
        try await store.remove("openai")
        #expect(await catalog.pick(for: .deep)?.ref.provider == "anthropic")
        try await catalog.setFavourite(sol, true); try await catalog.setFavourite(sol, true)
        #expect(await catalog.favourites() == [sol])
    }

    @Test func versionsAreComparedAsNumbers() {
        #expect(TierPattern("gpt-*-astra").version(of: "gpt-6.3-astra") == [6, 3])
        #expect(TierPattern("gpt-*-astra").version(of: "gpt-6.3-astra-healthcare") == nil)
        #expect(TierPattern("claude-opus-*").version(of: "claude-opus-4-5-20251101") == [4, 5])
        #expect(TierPattern("claude-opus-*").version(of: "claude-opus-next") == nil)
        #expect(TierPattern("deepseek-flash").version(of: "deepseek-flash") == [])
        #expect(ModelNames.normal("anthropic/claude-opus-5.6") == "claude-opus-5-6" && ModelNames.normal("claude-opus-4-5-20251101") == "claude-opus-4-5" && ModelNames.normal("gpt-4o-2024-08-06") == "gpt-4o")
        for tier in [ModelTier.fast, .balanced, .deep] {
            for vendor in ["anthropic", "openai", "google", "xai", "mistral", "deepseek", "moonshotai", "zai", "minimax", "kimi-code-plan-global"] {
                #expect(BundledCatalog.shared.records(vendor).contains { !$0.deprecated && BundledCatalog.shared.pattern(for: $0.info.ref.model, tier: tier) != nil }, "\(vendor) has no \(tier) model")
            }
        }
    }

    @Test func failuresKeepTheLastListAndDoNotInsist() async throws {
        let clock = Locked(Date(timeIntervalSince1970: 1_800_000_000)), isDown = Locked(false)
        let transport = ScriptedTransport { request in
            if isDown.current { return .json(["error": ["message": "down"]], status: 503) }
            return request.headers["If-None-Match"] == "\"v1\"" ? .init(status: 304, headers: [:]) : .json(openAI, headers: ["etag": "\"v1\""])
        }
        let storage = ModelStorage(), factory = ProviderFactory(transport: transport, secrets: MemorySecrets())
        let store = ConnectionStore(storage: storage, factory: factory)
        try await store.add(Connection(preset: try #require(ProviderPreset.builtIn("openai"))), key: "k")
        let catalog = ModelCatalog(connections: store, bundled: .shared, now: { clock.current })
        await catalog.refresh(); await catalog.refresh()
        #expect(transport.requests.count == 1)
        clock.withLock { $0 += 7 * 3600 }
        await catalog.refresh()
        #expect(transport.requests.count == 2)
        #expect(await catalog.all()[0].models.count == 5)
        #expect(await catalog.all()[0].updated == clock.current)
        clock.withLock { $0 += 7 * 3600 }; isDown.withLock { $0 = true }
        await catalog.refresh(); await catalog.refresh()
        #expect(transport.requests.count == 3)
        #expect(await catalog.all()[0].models.count == 5)
        #expect(await catalog.all()[0].problem?.code == .server)
        // Another start of the app shows the list without the network.
        let again = ModelCatalog(connections: ConnectionStore(storage: storage, factory: factory))
        #expect(await again.all()[0].models.count == 5)
    }

    @Test func pagesAndShapesOfOtherVendors() async throws {
        let base = "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1000"
        func gemini(_ name: String) -> JSONValue { ["name": .string("models/" + name), "displayName": .string(name), "inputTokenLimit": 1_048_576, "outputTokenLimit": 65_536, "supportedGenerationMethods": ["generateContent"]] }
        let routes: [String: JSONValue] = [
            base: ["models": [gemini("gemini-4-carbon")], "nextPageToken": "a+b"], base + "&pageToken=a%2Bb": ["models": [gemini("gemini-3.6-flash"), gemini("gemini-embedding-2")]],
            "https://openrouter.ai/api/v1/models": ["data": [
                ["id": "openai/gpt-7-nova", "name": "OpenAI: GPT-7 Nova", "context_length": 2_000_000, "architecture": ["input_modalities": ["text", "image"], "output_modalities": ["text"]], "supported_parameters": ["tools"], "pricing": ["prompt": "0.000003", "completion": "0.000012"]],
                ["id": "openrouter/auto", "name": "Auto", "architecture": ["input_modalities": ["text"], "output_modalities": ["text"]], "pricing": ["prompt": "-1", "completion": "-1"]],
            ]],
            "https://api.openai.com/v1/models": openAI,
        ]
        let (catalog, _, _, _) = try await make(routes, ["gemini", "openrouter", "openai"])
        await catalog.refresh()
        let all = await catalog.all()
        #expect(all[0].models.map(\.info.ref.model) == ["gemini-4-carbon", "gemini-3.6-flash"])
        #expect(all[0].models[0].info.pricing?.input == 4)
        let resold = try #require(all[1].models.first { $0.info.ref.model == "openai/gpt-7-nova" })
        #expect(resold.info.pricing == ModelPricing(input: 3, output: 12) && resold.vendor == "openai")
        #expect(all[1].models.first { $0.info.ref.model == "openrouter/auto" }?.info.pricing == nil)
        // OpenRouter knows a model that the bundled catalog does not, and says where the price comes from.
        let direct = try #require(all[2].models.first { $0.info.ref.model == "gpt-7-nova" })
        #expect(direct.info.contextWindow == 2_000_000 && direct.info.capabilities.contains([.tools, .vision]) && direct.priceSource == "openrouter.ai")
    }

    @Test func ollamaTellsLocalModelsFromCloudOnes() async throws {
        let transport = ScriptedTransport { request in
            if request.url.path == "/api/tags" { return .json(["models": [["model": "qwen3:8b"], ["model": "big:120b-cloud", "remote_host": "https://ollama.com"]]]) }
            return .json(["capabilities": ["completion", "tools", "thinking"], "model_info": ["qwen3.context_length": 40_960]])
        }
        let store = ConnectionStore(storage: ModelStorage(), factory: ProviderFactory(transport: transport, secrets: MemorySecrets()))
        try await store.add(Connection(preset: try #require(ProviderPreset.builtIn("ollama"))))
        let catalog = ModelCatalog(connections: store), router = ModelRouter(catalog: catalog, connections: store, gate: StubGate())
        await catalog.refresh()
        #expect(await catalog.record(ModelRef(provider: "ollama", model: "qwen3:8b"))?.info.contextWindow == 40_960)
        #expect(await catalog.picks(for: .onDevice).map(\.ref.model) == ["qwen3:8b"])
        #expect(await router.kind(of: ModelRef(provider: "ollama", model: "qwen3:8b")) == .local)
        #expect(await router.kind(of: ModelRef(provider: "ollama", model: "big:120b-cloud")) == .apiKey)
    }

    // MARK: Connections

    @Test func secretsNeverReachTheWorkspace() async throws {
        let (_, store, transport, secrets) = try await make(Self.routes, ["openai"])
        var second = Connection(preset: try #require(ProviderPreset.builtIn("openai")))
        second.name = "Trabajo"
        second.headers = ["X-Team": "a", "X-Api-Token": "oculto"]
        second = try await store.add(second, key: " otra \n")
        #expect(second.id == "openai-2" && second.headers == ["X-Team": "a", "X-Api-Token": ""])
        let stored = try #require(try await store.storage.value(JSONValue.self, for: "ai.connections")).text()
        #expect(!stored.contains("oculto") && !stored.contains("otra"))
        _ = try await store.provider("openai-2").models()
        let sent = try #require(transport.requests.last)
        #expect(sent.headers["Authorization"] == "Bearer otra" && sent.headers["X-Api-Token"] == "oculto")
        try await store.remove("openai-2")
        #expect(secrets.all.keys.sorted() == ["connection.openai"])
        #expect(try await store.all().map(\.id) == ["openai"])
    }

    @Test func simultaneousChangesAreAllKept() async throws {
        let (_, store, _, _) = try await make([:], [])
        let preset = try #require(ProviderPreset.builtIn("groq"))
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<20 { group.addTask { try await store.add(Connection(preset: preset, id: "groq\(index)"), key: "k") } }
            try await group.waitForAll()
        }
        #expect(try await store.all().count == 20)
        #expect(try await store.storage.value([Connection].self, for: "ai.connections")?.count == 20)
    }

    @Test func checkingAsksWithoutSaving() async throws {
        let (_, store, transport, secrets) = try await make(Self.routes, [])
        let check = try await store.check(Connection(preset: try #require(ProviderPreset.builtIn("openai"))), key: "nueva")
        #expect(check.models == 6 && transport.requests.last?.headers["Authorization"] == "Bearer nueva")
        #expect(secrets.all.isEmpty)
        #expect(try await store.all().isEmpty)
        // A public list proves nothing: the key has to be used.
        let isPublic = ScriptedTransport { $0.method == "GET" ? .json(["data": [["id": "sonar"]]]) : .json(["error": ["message": "bad key"]], status: 401) }
        let other = ConnectionStore(storage: ModelStorage(), factory: ProviderFactory(transport: isPublic, secrets: MemorySecrets()))
        await #expect(throws: AsterError.self) { try await other.check(Connection(preset: try #require(ProviderPreset.builtIn("perplexity"))), key: "mala") }
    }

    @Test func looksAroundOnlyWhenAsked() async throws {
        let transport = ScriptedTransport { request in
            switch request.url.absoluteString {
            case "http://localhost:11434/api/tags": .json(["models": []])
            case "http://localhost:8080/v1/models": .json(["data": [["id": "local.gguf"]]])
            case "http://localhost:8000/v1/models": .json(["hello": "another server"])
            default: nil
            }
        }
        let store = ConnectionStore(storage: ModelStorage(), factory: ProviderFactory(transport: transport, secrets: MemorySecrets()))
        #expect(transport.requests.isEmpty)
        #expect(await store.findLocalServers().map(\.connection.preset) == ["ollama", "llamacpp"])
        #expect(transport.requests.allSatisfy { $0.url.host == "localhost" && $0.headers["Authorization"] == nil })
        #expect(store.environmentKeys(in: ["OPENAI_API_KEY": "sk", "GOOGLE_API_KEY": "g", "GROQ_API_KEY": ""]).map(\.variable) == ["OPENAI_API_KEY", "GOOGLE_API_KEY"])
    }

    @Test func anotherAddressIsAnotherVendorForThePolicy() throws {
        let factory = ProviderFactory(transport: ScriptedTransport([]), secrets: MemorySecrets())
        func vendor(_ preset: String, _ address: String?) throws -> String {
            var connection = Connection(preset: try #require(ProviderPreset.builtIn(preset)))
            connection.baseURL = address
            return factory.vendor(for: connection)
        }
        #expect(try vendor("openai", nil) == "openai" && vendor("openai", "https://api.openai.com/v1/") == "openai")
        #expect(try vendor("openai", "https://proxy.example.com/v1") == "proxy.example.com")
        #expect(try vendor("azure", "https://mi-empresa.openai.azure.com/openai/v1") == "azure" && vendor("azure", "https://openai.azure.com.evil.com/v1") == "openai.azure.com.evil.com")
    }
}
