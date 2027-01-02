import AsterKit
import Foundation
import Testing
@testable import AsterAgent

/// A mission engine over the real agent engine, with a scripted model behind both.
private struct ScriptedMission {
    let engine: MissionEngine
    let agent: AgentEngine
    let store: MemoryWorkspace
    let gate: ScriptedPolicy
    init(_ models: ScriptedModels, tools: [any AgentTool] = [], store: MemoryWorkspace = MemoryWorkspace(), options: MissionOptions = MissionOptions(), approvals: ScriptedApprovals = ScriptedApprovals()) {
        self.store = store
        gate = ScriptedPolicy()
        let clock = ScriptedClock().clock, providers = [ScriptedTools(list: tools)]
        agent = AgentEngine(models: models, store: store, gate: gate, approvals: approvals, tools: providers, clock: clock)
        engine = MissionEngine(agent: agent, models: models, store: store, gate: gate, tools: providers, clock: clock, options: options)
    }
    func run(_ goal: String = "Compara hoteles", budget: MissionBudget = MissionBudget()) async throws -> Mission {
        let mission = try await engine.create(goal: goal, budget: budget, start: true)
        return try #require(await engine.settled(mission.id))
    }
    func plan(_ goal: String = "Compara hoteles", budget: MissionBudget = MissionBudget()) async throws -> Mission {
        let mission = try await engine.create(goal: goal, budget: budget)
        return try #require(await engine.settled(mission.id))
    }
    func until(_ id: UUID, _ condition: (Mission) -> Bool) async throws -> Mission {
        while true {
            if let mission = try await engine.mission(id), condition(mission) { return mission }
            try await Task.sleep(for: .milliseconds(1))
        }
    }
    func answer(_ mission: Mission) async -> String { await store.messages(in: mission.id, limit: 100, before: nil).last?.text ?? "" }
}

/// `a`, `b` and `c`, where `c` needs the other two unless told otherwise.
private func plan(_ parts: [(String, [String])] = [("a", []), ("b", []), ("c", ["a", "b"])], single: Bool = false, tools: [String] = []) -> String {
    let items: [JSONValue] = parts.map { id, needs in
        ["id": .string(id), "title": .string("Parte " + id), "brief": .string("Haz " + id), "needs": .array(needs.map { .string($0) }), "tier": "balanced",
         "tools": .array(tools.map { .string($0) }), "expected": "Un dato", "check": .string("Tiene " + id)]
    }
    return JSONValue.object(["single": .bool(single), "items": .array(items)]).text()
}
private let passes = #"{"passed":true,"reasons":[]}"#

private func quick(_ plan: String, review: @escaping @Sendable (String) -> String = { _ in passes }) -> @Sendable (ModelRequest, ModelRoute) -> String? {
    { request, _ in request.instructions.contains("You plan work") ? plan : review(request.messages[0].text) }
}
private func result(_ part: String, missing: String = "") -> [ScriptedModels.Step] {
    .say("Dato de \(part).\n```json\n{\"summary\":\"Resumen \(part)\",\"sources\":[{\"title\":\"T\",\"url\":\"https://\(part).example\"}],\"missing\":[\(missing.isEmpty ? "" : "\"\(missing)\"")]}\n```")
}
/// Which part a request belongs to; nil for the conclusion and for an agent that works alone.
private func part(_ request: ModelRequest) -> String? {
    guard let text = request.messages.first?.text, text.hasPrefix("Your part: Parte ") else { return nil }
    return String(text.dropFirst("Your part: Parte ".count).prefix(1))
}
private func team(_ plan: String = plan(), _ script: @escaping @Sendable (String, ModelRequest) -> [ScriptedModels.Step] = { part, _ in result(part) },
                  review: @escaping @Sendable (String) -> String = { _ in passes }) -> ScriptedModels {
    ScriptedModels(quick: quick(plan, review: review)) { request, _ in part(request).map { script($0, request) } ?? .say("El mejor es el Mar.") }
}

@Suite(.timeLimit(.minutes(1))) struct MissionTests {
    @Test func aSmallGoalIsDoneByOneAgent() async throws {
        let models = ScriptedModels(quick: quick(plan([], single: true))) { _, _ in .say("Son las tres.") }
        let test = ScriptedMission(models)
        let mission = try await test.run("¿Qué hora es en Tokio?")
        #expect(mission.status == .completed && mission.single && mission.items.isEmpty && models.requests.count == 1)
        #expect(await test.store.messages(in: mission.id, limit: 9, before: nil).map(\.text) == ["¿Qué hora es en Tokio?", "Son las tres."])
        #expect(await test.store.conversations(kind: .part, project: nil, archived: true, limit: 9, before: nil).isEmpty)
        // A short chain gains nothing from a team either.
        #expect(try await ScriptedMission(team(plan([("a", []), ("b", ["a"])]))).run().single)
    }

    @Test func partsRunAtOnceAndTheirResultsFeedTheNext() async throws {
        let both = ScriptedGate(), started = Locked<Set<String>>([])
        let models = team { part, _ in
            if part == "c" { return result("c") }
            // Each waits for the other: this ends only if they run at the same time.
            if started.withLock({ $0.insert(part); return $0.count }) == 2 { both.open() }
            return [.wait(both)] + result(part)
        }
        let test = ScriptedMission(models)
        let mission = try await test.run()
        #expect(mission.status == .completed && mission.items.allSatisfy { $0.state == .done && $0.review?.passed == true } && mission.notice == nil)
        #expect(mission.items[0].result?.summary == "Resumen a" && mission.items[0].result?.body == "Dato de a." && mission.items[0].result?.sources.first?.url == "https://a.example")
        let last = try #require(models.requests.first { part($0) == "c" }?.messages.first?.text)
        #expect(last.contains("Dato de a.") && last.contains("Resumen b"))
        #expect(!(models.requests.first { part($0) == "a" }?.messages.first?.text.contains("Dato de b") ?? true), "Each agent gets only what it needs")
        #expect(await test.answer(mission) == "El mejor es el Mar.")
        // Plan and three reviews at 120 tokens each, and four answers at 1,100.
        #expect(mission.spent.usage.total == 4 * 120 + 4 * 1_100 && (mission.spent.cost ?? 0) > 0)
        let record = await test.store.runs(feature: "mission", limit: 1, before: nil).first
        #expect(record?.status == .completed && record?.steps.count == 3 && record?.conversation == mission.id)
        #expect(await test.store.conversations(kind: nil, project: nil, archived: false, limit: 9, before: nil).map(\.kind) == [.mission], "Agents' conversations stay out of the list")
        #expect(await test.store.conversations(kind: .part, project: nil, archived: true, limit: 9, before: nil).count == 3)
        #expect(await test.store.keys == [MissionEngine.key(mission.id)])
    }

    @Test func thePlanIsShownAndCanBeEdited() async throws {
        let models = team(), test = ScriptedMission(models)
        var mission = try await test.plan()
        #expect(mission.status == .planned && mission.items.count == 3 && models.requests.isEmpty)
        var items = mission.items
        items[0].dependencies = [items[2].id]
        await #expect(throws: AsterError.self) { try await test.engine.edit(mission.id, items: items) }
        items = Array(mission.items.prefix(2))
        items[0].brief = "Haz a con precios"
        try await test.engine.edit(mission.id, items: items)
        try await test.engine.start(mission.id)
        mission = try #require(await test.engine.settled(mission.id))
        #expect(mission.status == .completed && mission.items.count == 2 && models.requests.contains { $0.messages[0].text.contains("con precios") })
    }

    @Test func aBadPlanIsSentBackAndThenOneAgentDoesIt() async throws {
        let asked = Locked<[String]>([])
        let circle = plan([("a", ["b"]), ("b", ["a"]), ("c", []), ("d", [])])
        let models = ScriptedModels(quick: { request, _ in asked.withLock { $0.append(request.messages[0].text) }; return circle }) { _, _ in .say("Hecho.") }
        let mission = try await ScriptedMission(models).run()
        #expect(mission.status == .completed && mission.single)
        #expect(asked.current.count == 2 && asked.current[1].contains("form a circle"))
    }

    @Test func aWeakResultGoesBackOnceWithReasons() async throws {
        let reviews = Locked(0)
        let models = team(plan([("a", []), ("b", [])]), review: { text in
            guard text.contains("Haz a") else { return passes }
            return reviews.withLock { $0 += 1; return $0 } == 1 ? #"{"passed":false,"reasons":["Falta el precio"]}"# : passes
        })
        let mission = try await ScriptedMission(models).run()
        #expect(mission.status == .completed && mission.items[0].state == .done && mission.notice == nil)
        let again = models.requests.last { part($0) == "a" }?.messages.last?.text ?? ""
        #expect(again.contains("Falta el precio") && models.requests.count { part($0) == "a" } == 2)
        // The second time the person is told instead.
        let stubborn = ScriptedMission(team(plan([("a", []), ("b", [])]), review: { $0.contains("Haz a") ? #"{"passed":false,"reasons":["Sin fuentes"]}"# : passes }))
        let flawed = try await stubborn.run()
        #expect(flawed.status == .completed && flawed.items[0].state == .flawed && flawed.notice != nil)
        #expect(await stubborn.answer(flawed).contains("Parte a: no cumple del todo lo pedido. Sin fuentes"))
    }

    @Test func whatFailedIsSaidAndCanBeRetried() async throws {
        let broken = Locked(true)
        let models = team(plan([("a", []), ("b", []), ("c", ["b"]), ("d", ["c"])])) { part, _ in
            part == "b" && broken.current ? [.fail(AsterError(.modelUnavailable, "Ese modelo ya no existe."))] : result(part, missing: part == "a" ? "el horario" : "")
        }
        let test = ScriptedMission(models)
        var mission = try await test.run()
        #expect(mission.status == .completed && mission.items.map(\.state) == [.done, .failed, .skipped, .skipped])
        let answer = await test.answer(mission)
        #expect(answer.hasPrefix("El mejor es el Mar.") && answer.contains("Lo que falta") && answer.contains("Parte b: Ese modelo ya no existe.") && answer.contains("Parte a: el horario") && answer.contains("necesitaba «Parte c»"))
        broken.withLock { $0 = false }
        try await test.engine.retry(mission.id, item: mission.items[1].id)
        mission = try #require(await test.engine.settled(mission.id))
        #expect(mission.items.allSatisfy { $0.state == .done } && models.requests.count { part($0) == "a" } == 1)
        #expect(await !test.answer(mission).contains("Parte b"))
    }

    @Test func nothingDoneIsAFailureAndNeedsNoModel() async throws {
        let models = team(plan([("a", []), ("b", [])])) { _, _ in [.fail(AsterError(.modelUnavailable, "No existe."))] }
        let test = ScriptedMission(models)
        let mission = try await test.run()
        #expect(mission.status == .failed && models.requests.count == 2)
        #expect(await test.answer(mission).contains("No he podido completar la misión."))
    }

    // MARK: Limits

    @Test func aPartThatDoesNotFitTheBudgetIsNotLaunched() async throws {
        // Each part sets 80,000 tokens aside and the conclusion 20,000: only one fits at first, and
        // then the real cost of the first one makes room for the rest.
        let roomy = try await ScriptedMission(team()).run(budget: MissionBudget(tokens: 110_000))
        #expect(roomy.status == .completed && roomy.items.allSatisfy { $0.state == .done })
        let models = team()
        let poor = try await ScriptedMission(models).run(budget: MissionBudget(tokens: 50_000))
        #expect(poor.status == .failed && poor.items.allSatisfy { $0.state == .skipped } && models.requests.isEmpty)
        let cheap = try await ScriptedMission(team()).run(budget: MissionBudget(usd: 0.01))
        #expect(cheap.status == .failed && cheap.items[0].problem?.contains("presupuesto") == true)
    }

    @Test func aPartThatNeverEndsClosesBeforeTheBudgetDoes() async throws {
        let models = team(plan([("a", []), ("b", [])])) { part, request in
            if part == "b" || request.messages.last?.text.contains("token limit") == true { return result(part) }
            return [.event(.toolCall(ToolCall(id: UUID().uuidString, name: "look", arguments: [:]))), .event(.usage(TokenUsage(input: 18_000, output: 2_000))), .event(.finished(.toolCalls))]
        }
        // The tool gives a new answer each time, so only the budget can end this.
        let test = ScriptedMission(models, tools: [ScriptedTool("look", .readLocal) { _ in ToolOutput(UUID().uuidString) }])
        let mission = try await test.run(budget: MissionBudget(tokens: 300_000))
        #expect(mission.status == .completed && mission.items.allSatisfy { $0.state == .done } && mission.spent.usage.total < 300_000)
        #expect(await test.answer(mission).contains("Parte a: se detuvo al llegar al presupuesto."))
    }

    @Test func rateLimitsSlowTheTeamDownAndPartsAreRetried() async throws {
        let failures = Locked(2)
        let models = team { part, _ in
            failures.withLock { left in defer { left -= 1 }; return left > 0 } ? [.fail(AsterError(.rateLimited, "Espera", retryAfter: 30))] : result(part)
        }
        let test = ScriptedMission(models)
        let mission = try await test.run()
        #expect(mission.status == .completed && mission.items.allSatisfy { $0.state == .done })
        #expect(models.requests.count == 6)
    }

    @Test func aProblemThatTouchesEveryPartPausesTheMission() async throws {
        let quota = Locked(true)
        let models = team { part, _ in quota.current ? [.fail(AsterError(.quotaExceeded, "Se acabó el plan."))] : result(part) }
        let test = ScriptedMission(models)
        var mission = try await test.run()
        #expect(mission.status == .paused && mission.notice == "Se acabó el plan." && mission.items.allSatisfy { $0.state == .pending })
        quota.withLock { $0 = false }
        try await test.engine.start(mission.id)
        mission = try #require(await test.engine.settled(mission.id))
        #expect(mission.status == .completed && mission.notice == nil)
    }

    @Test func savingPowerRunsOneAgentAtATime() async throws {
        let now = Locked((running: 0, most: 0))
        let models = team(plan([("a", []), ("b", []), ("c", []), ("d", [])])) { part, _ in
            [.perform { now.withLock { $0.running += 1; $0.most = max($0.most, $0.running) }; try? await Task.sleep(for: .milliseconds(3)); now.withLock { $0.running -= 1 } }] + result(part)
        }
        var options = MissionOptions()
        options.power = { .saving }
        #expect(try await ScriptedMission(models, options: options).run().status == .completed)
        #expect(now.current.most == 1)
    }

    // MARK: Pause, stop, restart, steer

    @Test func aPausedMissionGoesOnWhereItWas() async throws {
        let hold = ScriptedGate(), slow = Locked(true)
        let models = team { part, _ in part == "b" && slow.current ? [.event(.text("Voy por la mitad")), .wait(hold)] : result(part) }
        let test = ScriptedMission(models)
        let started = try await test.engine.create(goal: "Compara hoteles", start: true)
        _ = try await test.until(started.id) { $0.items.first?.state == .done }
        try await test.engine.pause(started.id)
        let paused = try #require(try await test.engine.mission(started.id))
        #expect(paused.status == .paused && paused.items.map(\.state) == [.done, .pending, .pending])
        #expect(await test.store.conversation(started.id)?.status == .waitingForUser)
        slow.withLock { $0 = false }
        try await test.engine.start(started.id)
        let mission = try #require(await test.engine.settled(started.id))
        #expect(mission.status == .completed && mission.items[1].conversation == paused.items[1].conversation)
        #expect(models.requests.count { part($0) == "a" } == 1, "What was done is not done again")
    }

    @Test func changingThePlanKeepsWhatWasBegunAndWhatItCost() async throws {
        let hold = ScriptedGate(), slow = Locked(true)
        let models = team { part, _ in part == "b" && slow.current ? [.event(.text("Voy por la mitad")), .wait(hold)] : result(part) }
        let test = ScriptedMission(models)
        let started = try await test.engine.create(goal: "Compara hoteles", start: true)
        _ = try await test.until(started.id) { $0.items.first?.state == .done }
        try await test.engine.pause(started.id)
        let paused = try #require(try await test.engine.mission(started.id))
        var items = paused.items
        items[2].brief += " Con precios."
        try await test.engine.edit(started.id, items: items)
        let same = try #require(try await test.engine.mission(started.id))
        #expect(same.items[1].conversation == paused.items[1].conversation && same.items[1].conversation != nil && same.spent == paused.spent)
        items[1].brief += " Solo en el centro."
        try await test.engine.edit(started.id, items: items)
        let changed = try #require(try await test.engine.mission(started.id))
        #expect(changed.items[1].conversation == nil && changed.spent == paused.spent, "A part with other work starts again")
        slow.withLock { $0 = false }
        try await test.engine.start(started.id)
        #expect(await test.engine.settled(started.id)?.status == .completed)
    }

    @Test func aPartThatWaitsToGoOnIsNotReplacedByANewPlan() throws {
        var waiting = MissionItem(title: "a", brief: "a"), fresh = MissionItem(title: "b", brief: "b")
        waiting.conversation = UUID(); waiting.spent = MissionSpend(usage: TokenUsage(input: 90, output: 10), cost: 0.5)
        fresh.dependencies = [waiting.id]
        var mission = Mission(id: UUID(), goal: "g", project: nil, status: .running, single: false, items: [waiting, fresh], budget: MissionBudget(), notes: [], route: nil, webSearch: true, notice: nil,
                              overhead: MissionSpend(), created: .now, ended: nil, goalMessage: UUID())
        #expect(mission.begun == [waiting])
        #expect(mission.setItems(mission.begun).isEmpty && mission.items == [waiting])
        #expect(mission.setItems([fresh]) == [waiting.conversation] && mission.spent.cost == 0.5)
    }

    @Test func aMissionSurvivesQuitting() async throws {
        let store = MemoryWorkspace(), begun = ScriptedGate(), never = ScriptedGate()
        let first = ScriptedMission(team { part, _ in part == "b" ? [.perform { begun.open() }, .wait(never)] : result(part) }, store: store)
        let started = try await first.engine.create(goal: "Compara hoteles", start: true)
        await begun.wait()
        _ = try await first.until(started.id) { $0.items.first?.state == .done }
        // The first engines are left as they are, as if the app had died. New ones find the store.
        while try await store.value(Mission.self, for: MissionEngine.key(started.id))?.items.first?.state != .done { await Task.yield() }
        let models = team(), second = ScriptedMission(models, store: store)
        _ = try await second.agent.recover()
        #expect(try await second.engine.recover().map(\.id) == [started.id])
        let mission = try #require(await second.engine.settled(started.id))
        #expect(mission.status == .completed && mission.items.allSatisfy { $0.state == .done } && models.requests.count { part($0) == "a" } == 0)
        withExtendedLifetime(first) {}
    }

    @Test func anApprovalInsideAMissionSurvivesQuittingToo() async throws {
        let store = MemoryWorkspace(), asked = ScriptedGate(), sent = Locked(0)
        let script: @Sendable (String, ModelRequest) -> [ScriptedModels.Step] = { part, request in
            part == "a" && !request.messages.contains { $0.role == .tool } ? .call(("1", "publish", [:])) : result(part)
        }
        let models = team(plan([("a", []), ("b", [])], tools: ["publish"]), script)
        let tools = [ScriptedTool("publish", .irreversible) { _ in sent.withLock { $0 += 1 }; return ToolOutput("ok") }]
        let first = ScriptedMission(models, tools: tools, store: store, approvals: ScriptedApprovals { _ in asked.open(); await ScriptedGate().wait(); return .deny })
        let started = try await first.engine.create(goal: "Publica el informe", start: true)
        await asked.wait()
        let approvals = ScriptedApprovals(), second = ScriptedMission(models, tools: tools, store: store, approvals: approvals)
        #expect(try await second.agent.recover().isEmpty, "The mission goes on with it, not the app")
        try await second.engine.recover()
        let mission = try #require(await second.engine.settled(started.id))
        #expect(mission.status == .completed && sent.current == 1 && approvals.asked.current.count == 1)
        withExtendedLifetime(first) {}
    }

    @Test func stoppingEndsEveryAgent() async throws {
        let never = ScriptedGate()
        let test = ScriptedMission(team { _, _ in [.wait(never)] })
        let started = try await test.engine.create(goal: "Compara hoteles", start: true)
        let running = try await test.until(started.id) { $0.items.count { $0.state == .running } == 2 }
        try await test.engine.stop(started.id)
        let mission = try #require(try await test.engine.mission(started.id))
        #expect(mission.status == .stopped && mission.items.allSatisfy { $0.state == .stopped } && mission.ended != nil)
        for conversation in running.items.compactMap(\.conversation) { #expect(await !test.agent.isRunning(conversation)) }
        try await test.engine.forget(started.id)
        #expect(await test.store.keys.isEmpty)
    }

    @Test func whatThePersonAddsReachesWorkersAndThePlan() async throws {
        let go = ScriptedGate(), plans = Locked(0), looked = ScriptedGate()
        let models = ScriptedModels(quick: { request, _ in
            guard request.instructions.contains("You plan work") else { return passes }
            return plans.withLock { $0 += 1; return $0 } == 1 ? plan(tools: ["look"]) : plan([("z", ["done1", "done2"])])
        }) { request, _ in
            guard let part = part(request) else { return .say("El mejor es el Mar.") }
            return part != "z" && !request.messages.contains { $0.role == .tool } ? .call((part, "look", [:])) : result(part)
        }
        let test = ScriptedMission(models, tools: [ScriptedTool("look", .readLocal) { _ in looked.open(); await go.wait(); return ToolOutput("visto") }])
        let started = try await test.engine.create(goal: "Compara hoteles", start: true)
        await looked.wait()
        _ = try await test.until(started.id) { $0.items.count { $0.state == .running } == 2 }
        try await test.engine.steer(started.id, "solo con piscina")
        go.open()
        let mission = try #require(await test.engine.settled(started.id))
        #expect(mission.status == .completed && mission.items.map(\.title) == ["Parte a", "Parte b", "Parte z"] && mission.notes == ["solo con piscina"])
        #expect(models.requests.contains { part($0) == "a" && $0.messages.last?.text.hasPrefix("solo con piscina") == true })
        #expect(models.requests.first { part($0) == "z" }?.messages[0].text.contains("solo con piscina") == true)
    }

    // MARK: Safety

    @Test func exposureAndTheRequestTravelWithTheWork() async throws {
        let approvals = ScriptedApprovals { _ in .deny }
        let models = team(plan([("a", []), ("b", []), ("c", ["a"])], tools: ["fetch", "publish"])) { part, request in
            let answered = request.messages.contains { $0.role == .tool }
            return part == "a" && !answered ? .call(("1", "fetch", [:])) : part == "c" && !answered ? .call(("2", "publish", [:])) : result(part)
        }
        let test = ScriptedMission(models, tools: [ScriptedTool("fetch", .readExternal), ScriptedTool("publish", .writeExternal)], approvals: approvals)
        let mission = try await test.run("Haz un informe")
        let review = try #require(test.gate.reviews.current.first { $0.tool.name == "publish" })
        #expect(review.state.exposed, "It never read the web, but it works with what another agent read")
        #expect(review.state.request == "Haz un informe", "A brief written by a model does not count as the person asking")
        #expect(review.state.feature == "mission" && approvals.asked.current.count == 1)
        #expect(await test.store.conversation(mission.id)?.exposed == true)
        #expect(models.requests.first { part($0) == "c" }?.messages[0].text.contains("<external_data source=\"result\">") == true)
    }

    @Test func anApprovalInsideAMissionIsSeenFromOutside() async throws {
        let models = team(plan([("a", []), ("b", [])], tools: ["publish"])) { part, request in
            part == "a" && !request.messages.contains { $0.role == .tool } ? .call(("1", "publish", [:])) : result(part)
        }
        let go = ScriptedGate(), test = ScriptedMission(models, tools: [ScriptedTool("publish", .irreversible)], approvals: ScriptedApprovals { _ in await go.wait(); return .allowOnce })
        let started = try await test.plan()
        let events = await test.engine.events(started.id)
        try await test.engine.start(started.id)
        var states: [MissionItem.State] = [], asked: ApprovalRequest?
        for await event in events {
            switch event {
            case .item(let item) where item.id == started.items[0].id: if states.last != item.state { states.append(item.state) }
            case .waiting(let item, let request): #expect(item == started.items[0].id); asked = request; go.open()
            case .mission(let mission) where mission.status == .completed:
                #expect(states == [.running, .waiting, .running, .reviewing, .done] && asked?.tool == "publish")
                return
            default: break
            }
        }
    }
}

@Suite struct AgentBenchmarkTests {
    @Test func measuresTheEngine() async throws {
        let results = try await AgentBenchmark.run()
        for result in results { print("BENCH", result.name, result.medianMS, result.p95MS) }
        #expect(results.map(\.name) == ["agent.turn", "agent.context.2000", "agent.stream.10000"])
    }
}
