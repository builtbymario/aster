import AsterKit
import Foundation
import Testing
@testable import AsterAI

/// A provider that does what each test says, one step per request.
private final class ScriptedProvider: ModelProvider {
    enum Step: Sendable {
        case answer(String, TokenUsage = TokenUsage(input: 10, output: 5))
        case fail(AsterError)
        case failAfter(String, AsterError)
        /// Writes and then stays open until it is cancelled.
        case hang(String)
    }
    let id: String, kind: ConnectionKind, models_: [ModelInfo]
    private let steps: Locked<[Step]>
    private let state = Locked((requests: 0, open: 0, highest: 0))
    init(_ id: String, _ kind: ConnectionKind, models: [ModelInfo], _ steps: [Step]) { self.id = id; self.kind = kind; models_ = models; self.steps = Locked(steps) }
    var requests: Int { state.withLock { $0.requests } }
    var highest: Int { state.withLock { $0.highest } }
    var open: Int { state.withLock { $0.open } }
    func models() async throws -> [ModelInfo] { models_ }
    func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, Error> {
        let step = steps.withLock { $0.count > 1 ? $0.removeFirst() : $0.first ?? .answer("ok") }
        state.withLock { $0.requests += 1; $0.open += 1; $0.highest = max($0.highest, $0.open) }
        return AsyncThrowingStream { continuation in
            let work = Task {
                defer { state.withLock { $0.open -= 1 } }
                switch step {
                case .answer(let text, let usage):
                    // Lets the other requests of the test arrive.
                    for _ in 0..<20 { await Task.yield() }
                    continuation.yield(.text(text)); continuation.yield(.usage(usage)); continuation.yield(.finished(.stop)); continuation.finish()
                case .fail(let error): continuation.finish(throwing: error)
                case .failAfter(let text, let error): continuation.yield(.text(text)); continuation.finish(throwing: error)
                case .hang(let text):
                    continuation.yield(.text(text))
                    while !Task.isCancelled { try? await Task.sleep(for: .seconds(60)) }
                    continuation.finish()
                }
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }
}

private struct World {
    let router: ModelRouter, storage: ModelStorage, providers: [String: ScriptedProvider], sleeps: Locked<[TimeInterval]>, clock: Locked<Date>

    static func model(_ id: String, _ name: String = "m", price: ModelPricing? = ModelPricing(input: 10, output: 10)) -> ModelInfo {
        ModelInfo(ref: ModelRef(provider: id, model: name), name: name, capabilities: [.tools], pricing: price)
    }
    init(_ providers: [ScriptedProvider], gate: StubGate = StubGate(), audit: any AuditLog = NoAuditLog()) async throws {
        let factory = ProviderFactory(transport: ScriptedTransport([]), secrets: MemorySecrets(), presets: [])
        let storage = ModelStorage(), store = ConnectionStore(storage: storage, factory: factory)
        for provider in providers {
            factory.register(ProviderPreset(provider.id, provider.id, kind: provider.kind, wire: .custom, baseURL: "", auth: .custom)) { _ in provider }
            try await store.add(Connection(id: provider.id, preset: provider.id, name: provider.id, kind: provider.kind))
        }
        let sleeps = Locked<[TimeInterval]>([]), clock = Locked(Date())
        let time = RouterTime(now: { clock.current }, sleep: { seconds in sleeps.withLock { $0.append(seconds) }; clock.withLock { $0 += seconds }; try Task.checkCancellation() }, random: { 0.5 })
        let catalog = ModelCatalog(connections: store)
        await catalog.refresh()
        router = ModelRouter(catalog: catalog, connections: store, gate: gate, audit: audit, time: time)
        self.storage = storage; self.providers = Dictionary(uniqueKeysWithValues: providers.map { ($0.id, $0) }); self.sleeps = sleeps; self.clock = clock
    }
    func ask(_ id: String, _ model: String = "m") async -> Result<[ModelEvent], AsterError> { await ask(.exact(ModelRef(provider: id, model: model))) }
    func ask(_ route: ModelRoute, _ request: ModelRequest = ModelRequest(model: "", messages: [ChatMessage(role: .user, text: "Hola")], maxOutputTokens: 100)) async -> Result<[ModelEvent], AsterError> {
        var events: [ModelEvent] = []
        do { for try await event in router.stream(request, using: route, context: UsageContext(feature: "chat")) { events.append(event) }; return .success(events) }
        catch let error as AsterError { return .failure(error) } catch { return .failure(AsterError(.internalError, "\(error)")) }
    }
}
private extension Result where Success == [ModelEvent], Failure == AsterError {
    var text: String? { (try? get())?.text }
    var code: AsterError.Code? { if case .failure(let error) = self { return error.code }; return nil }
}
private let down = AsterError(.server, "down")

private actor Journal: AuditLog {
    var events: [AuditEvent] = []
    func append(_ event: AuditEvent) { events.append(event) }
}

@Suite struct RouterTests {
    @Test func retriesThenAnswersAndRecordsOnce() async throws {
        let a = ScriptedProvider("a", .apiKey, models: [World.model("a")], [.fail(down), .fail(AsterError(.rateLimited, "", retryAfter: 4)), .answer("hola")])
        let world = try await World([a])
        #expect(await world.ask("a").text == "hola")
        #expect(world.sleeps.current == [0.5, 4.25])
        let record = try #require(world.storage.recorded.first)
        #expect(world.storage.recorded.count == 1 && record.usage == TokenUsage(input: 10, output: 5) && abs((record.cost ?? 0) - 0.00015) < 1e-9)
        #expect(record.firstTokenMS != nil && record.context.feature == "chat")
    }

    @Test func fallsBackOnlyBeforeTheFirstVisibleEvent() async throws {
        let model = [World.model("a")], other = [World.model("b")]
        let early = try await World([ScriptedProvider("a", .apiKey, models: model, [.fail(AsterError(.quotaExceeded, ""))]), ScriptedProvider("b", .apiKey, models: other, [.answer("de b")])])
        let events = try await early.ask("a").get()
        #expect(events.text == "de b" && events.activities.count == 1 && early.sleeps.current.isEmpty)
        let late = try await World([ScriptedProvider("a", .apiKey, models: model, [.failAfter("ho", down)]), ScriptedProvider("b", .apiKey, models: other, [.answer("de b")])])
        #expect(await late.ask("a").code == .server)
        #expect(late.providers["b"]?.requests == 0 && late.providers["a"]?.requests == 1)
        // A prompt that does not fit, does not fit anywhere.
        let long = try await World([ScriptedProvider("a", .apiKey, models: model, [.fail(AsterError(.contextTooLong, ""))]), ScriptedProvider("b", .apiKey, models: other, [.answer("de b")])])
        #expect(await long.ask("a").code == .contextTooLong)
        #expect(long.providers["b"]?.requests == 0)
    }

    @Test(arguments: [(ConnectionKind.local, ConnectionKind.apiKey, false), (.onDevice, .plan, false), (.hub, .apiKey, false), (.plan, .apiKey, false), (.apiKey, .plan, true), (.apiKey, .local, false), (.local, .onDevice, true)])
    func neverFallsSomewhereLessPrivateOrPaid(_ from: ConnectionKind, _ to: ConnectionKind, _ allowed: Bool) async throws {
        let world = try await World([ScriptedProvider("a", from, models: [World.model("a")], [.fail(down)]), ScriptedProvider("b", to, models: [World.model("b")], [.answer("b")])])
        #expect(await world.ask("a").text == (allowed ? "b" : nil))
        if from == .plan {
            try await world.router.save(.init(allowsPaidFallback: true))
            #expect(await world.ask("a").text == "b")
        }
    }

    @Test func policyComesFirstAndIsAudited() async throws {
        let journal = Journal()
        let gate = StubGate { model, vendor, kind in model.provider == "a" && vendor == "a" && kind == .apiKey ? "No permitido." : nil }
        let world = try await World([ScriptedProvider("a", .apiKey, models: [World.model("a", "claude-opus-9")], []), ScriptedProvider("b", .apiKey, models: [World.model("b", "gpt-9-astra")], [.answer("b")])], gate: gate, audit: journal)
        #expect(await world.ask("a", "claude-opus-9").code == .blockedByPolicy)
        // An automatic route skips what the company does not allow.
        #expect(await world.ask(.automatic(.deep)).text == "b")
        #expect(world.providers["a"]?.requests == 0)
        let events = await journal.events
        #expect(events.map(\.action) == ["policy.block", "policy.block", "model.request"] && events.last?.outcome == "ok")
        #expect(!events.contains { $0.target.contains("Hola") || $0.detail.values.contains { $0.contains("Hola") } })
    }

    @Test func manyAtOnceCannotPassTheBudgetTogether() async throws {
        // Each request reserves about 0.001 $ and costs 0.001 $; the month allows four.
        let usage = TokenUsage(input: 1, output: 99)
        let a = ScriptedProvider("a", .apiKey, models: [World.model("a")], [.answer("x", usage)]), local = ScriptedProvider("l", .local, models: [World.model("l", "n", price: nil)], [.answer("local")])
        let world = try await World([a, local])
        try await world.router.save(.init(monthlyBudgetUSD: 0.0042))
        let results = await withTaskGroup(of: AsterError.Code?.self) { group in
            for _ in 0..<30 { group.addTask { await world.ask("a").code } }
            return await group.reduce(into: [AsterError.Code?]()) { $0.append($1) }
        }
        #expect(results.filter { $0 == nil }.count == 4 && results.filter { $0 == .budgetExceeded }.count == 26)
        #expect(try await world.router.spentThisMonth() <= 0.0042)
        #expect(await world.ask("l", "n").text == "local")
    }

    @Test func theCompanyBudgetNeedsAPrice() async throws {
        var policy = ManagedPolicy()
        policy.monthlyBudgetUSD = 5
        let make = { ScriptedProvider("a", .apiKey, models: [World.model("a", price: nil)], [.answer("x")]) }
        #expect(await (try await World([make()], gate: StubGate(policy: policy))).ask("a").code == .budgetExceeded)
        let personal = try await World([make()])
        try await personal.router.save(.init(monthlyBudgetUSD: 5))
        #expect(await personal.ask("a").text == "x")
    }

    @Test func aConnectionThatKeepsFailingIsLeftAloneAndTriedAgain() async throws {
        let a = ScriptedProvider("a", .apiKey, models: [World.model("a")], Array(repeating: .fail(down), count: 6) + [.answer("volvió")])
        let world = try await World([a])
        #expect(await world.ask("a").code == .server)
        #expect(await world.ask("a").code == .server)
        #expect(a.requests == 5)
        #expect(await world.ask("a").code == .server)
        #expect(a.requests == 5)
        world.clock.withLock { $0 += 31 }
        // One probe fails and closes it again; the next one works.
        #expect(await world.ask("a").code == .server)
        #expect(a.requests == 6)
        world.clock.withLock { $0 += 31 }
        #expect(await world.ask("a").text == "volvió")
        // Having no internet does not count as a failure of the provider.
        let offline = ScriptedProvider("o", .apiKey, models: [World.model("o")], Array(repeating: .fail(AsterError(.network, "")), count: 30) + [.answer("ya")])
        let train = try await World([offline])
        for _ in 0..<10 { #expect(await train.ask("o").code == .network) }
        #expect(await train.ask("o").text == "ya")
    }

    @Test func limitsRequestsPerConnection() async throws {
        let a = ScriptedProvider("a", .plan, models: [World.model("a")], [.answer("x")])
        let world = try await World([a])
        await withTaskGroup(of: Void.self) { group in for _ in 0..<12 { group.addTask { #expect(await world.ask("a").text == "x") } } }
        #expect(a.requests == 12 && a.highest <= 2)
    }

    @Test func cancellingStopsTheProviderFreesTheSlotAndCounts() async throws {
        let a = ScriptedProvider("a", .onDevice, models: [World.model("a")], [.hang("texto a medias"), .answer("después")])
        let world = try await World([a])
        let route = ModelRoute.exact(ModelRef(provider: "a", model: "m")), request = ModelRequest(model: "", messages: [ChatMessage(role: .user, text: "Hola")])
        let reader = Task { for try await event in world.router.stream(request, using: route, context: UsageContext(feature: "chat")) { if case .text = event { return true } }; return false }
        #expect(try await reader.value)
        // The only slot is free again, so the next request is served.
        #expect(await world.ask("a").text == "después")
        #expect(a.highest <= 2 && world.storage.recorded.count == 2)
        #expect(world.storage.recorded.contains { $0.usage.output == "texto a medias".utf8.count / 4 })
    }

    @Test func automaticRoutesChooseWhoCanDoTheWork() async throws {
        let blind = ScriptedProvider("a", .apiKey, models: [World.model("a", "claude-opus-9")], [.answer("a")])
        var seeing = World.model("b", "gpt-9-astra"); seeing.capabilities = [.tools, .vision]
        let world = try await World([blind, ScriptedProvider("b", .apiKey, models: [seeing], [.answer("b")])])
        #expect(try await world.router.resolve(.automatic(.deep)).provider == "a")
        let photo = ModelRequest(model: "", messages: [ChatMessage(role: .user, parts: [.image(Blob(name: "f", mimeType: "image/png", data: Data([1])))])])
        #expect(await world.ask(.automatic(.deep), photo).text == "b")
        let empty = try await World([])
        #expect(await empty.ask(.automatic(.fast)).code == .notConfigured)
    }

    @Test func benchmarksRun() async throws {
        let results = try await AIBenchmark.run()
        for result in results { print("BENCH \(result.name) median \(result.medianMS) p95 \(result.p95MS) budget \(result.budgetMS ?? 0)") }
        #expect(results.count == 6 && results.allSatisfy { $0.samples > 0 })
    }
}
