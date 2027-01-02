import AsterKit
import Foundation

extension MissionEngine {
    // MARK: Planning

    func plan(_ id: UUID) async {
        guard let mission = lives[id]?.mission else { return }
        do {
            let (items, single, answer) = try await draft(mission, settled: [])
            guard lives[id]?.mission.status == .planning else { return }
            charge(id, answer)
            lives[id]?.mission.single = single
            lives[id]?.mission.items = single ? [] : items
            lives[id]?.mission.status = .planned
        } catch {
            guard lives[id]?.mission.status == .planning, !Task.isCancelled else { return }
            let problem = asterError(error)
            if problem.code == .invalidResponse {
                // A model that cannot write a plan can still do the work.
                lives[id]?.mission.single = true
                lives[id]?.mission.status = .planned
            } else {
                lives[id]?.mission.status = .failed
                lives[id]?.mission.notice = problem.message
            }
        }
        // `start` writes and announces the mission already running: nobody sees a plan that waits for a yes it has.
        if lives[id]?.mission.status == .planned, lives[id]?.mission.startsWhenPlanned == true { try? await start(id) } else { await save(id) }
    }

    /// Plans what has not started again, with what the person just added. If it cannot, the old plan stays: the note is in every brief.
    func replan(_ id: UUID) async {
        guard let mission = lives[id]?.mission, lives[id]?.replanning == false else { return }
        lives[id]?.replanning = true
        defer { lives[id]?.replanning = false }
        guard let (items, _, answer) = try? await draft(mission, settled: mission.begun) else { return }
        charge(id, answer)
        guard var fresh = lives[id]?.mission, !items.isEmpty, fresh.status == mission.status else { return await save(id) }
        // A part may have failed for a moment while the planner was thinking: it is waiting, not new, and others count on it.
        _ = fresh.setItems(fresh.begun + items)
        fresh.single = false
        lives[id]?.mission = fresh
        await save(id)
    }

    private func draft(_ mission: Mission, settled: [MissionItem]) async throws -> (items: [MissionItem], single: Bool, answer: QuickModel.Answer) {
        var all: [any AgentTool] = []
        for provider in tools { all += await provider.tools() }
        let projects = mission.project == nil ? [] : try await store.projects(archived: false)
        let names = Set(all.map(\.spec.name)), keyed = settled.enumerated().map { (key: "done\($0.offset + 1)", item: $0.element) }
        let ids = Dictionary(uniqueKeysWithValues: keyed.map { ($0.key, $0.item.id) }), maximum = options.maximumItems
        let question = MissionPrompts.question(mission, project: projects.first { $0.id == mission.project }, now: ContextBuilder(store: store).stamp(clock.now()), tools: all, settled: keyed)
        let (value, answer) = try await quick.askJSON(question, instructions: MissionPrompts.planner(maximum: maximum), route: mission.route ?? .automatic(.deep), effort: .medium,
                                                      schema: MissionPrompts.schema, context: context(mission)) { value in
            if value["single"]?.bool == true, settled.isEmpty { return [] }
            return MissionGraph.problems(settled + MissionPrompts.items(value, tools: names, settled: ids), maximum: maximum + settled.count)
        }
        let items = MissionPrompts.items(value, tools: names, settled: ids)
        return (items, settled.isEmpty && (value["single"]?.bool == true || !MissionGraph.isWorthATeam(items)), answer)
    }
    private func charge(_ id: UUID, _ answer: QuickModel.Answer) {
        guard let before = lives[id]?.mission.overhead else { return }
        lives[id]?.mission.overhead = before + MissionSpend(usage: answer.usage, cost: answer.cost)
    }
    private func context(_ mission: Mission) -> UsageContext { UsageContext(feature: "mission", conversation: mission.id, project: mission.project) }

    // MARK: Launching

    /// Looks at the whole mission and starts whatever can start now. Safe to call at any time.
    func advance(_ id: UUID) async {
        guard let seen = lives[id]?.mission, seen.status == .running else { return }
        let power = await options.power(), estimates = await estimates(seen), now = clock.now()
        // From here to the end nothing waits, so two calls cannot launch the same part.
        guard var live = lives[id], live.mission.status == .running, live.lead == nil, !live.replanning else { return }
        if live.mission.single { return lead(id) { await self.workAlone(id) } }
        var changed = skipBlocked(&live.mission)
        if live.mission.budget.usd != nil, estimates.conclusion.cost == nil, live.mission.notice == nil {
            live.mission.notice = L("No se conoce el precio de este modelo: el límite en dólares no se puede aplicar.")
        }
        let width = switch power { case .full: live.width; case .battery: min(2, live.width); case .saving: 1 }
        var short = false
        for index in live.mission.items.indices {
            let item = live.mission.items[index]
            guard live.workers.count < width else { break }
            guard item.state == .pending, live.workers[item.id] == nil, live.retryAt[item.id] ?? now <= now,
                  item.dependencies.allSatisfy({ live.mission.item($0)?.state.hasResult == true }) else { continue }
            let reserve = estimates.parts[item.tier] ?? MissionSpend()
            guard live.fits(reserve + estimates.conclusion) else { short = true; continue }
            live.ceilings[item.id] = live.ceiling(setAside: estimates.conclusion)
            live.reserved[item.id] = reserve
            live.base[item.id] = item.spent
            live.mission.items[index].state = .running
            live.mission.items[index].started = item.started ?? now
            live.mission.items[index].conversation = item.conversation ?? UUID()
            live.workers[item.id] = Task { await self.work(id, item.id) }
            changed.insert(item.id)
        }
        let waits = live.mission.items.contains { live.retryAt[$0.id] ?? now > now && $0.state == .pending }
        if live.workers.isEmpty, short, !waits {
            for index in live.mission.items.indices where live.mission.items[index].state == .pending {
                live.mission.items[index].state = .skipped
                live.mission.items[index].problem = L("no se ha hecho: no cabía en el presupuesto.")
                changed.insert(live.mission.items[index].id)
            }
        }
        lives[id] = live
        for item in live.mission.items where changed.contains(item.id) { emit(id, .item(item)) }
        if live.mission.items.allSatisfy(\.state.isSettled) { lead(id) { await self.conclude(id) } }
        if !changed.isEmpty { await save(id, announce: false) }
    }
    /// A part whose needs failed will never have what it needs.
    private func skipBlocked(_ mission: inout Mission) -> Set<UUID> {
        var skipped: Set<UUID> = [], found = true
        while found {
            found = false
            for index in mission.items.indices where mission.items[index].state == .pending {
                guard let broken = mission.items[index].dependencies.compactMap(mission.item).first(where: { $0.state.isSettled && !$0.state.hasResult }) else { continue }
                mission.items[index].state = .skipped
                mission.items[index].problem = LF("no se ha hecho: necesitaba «%@».", broken.title)
                skipped.insert(mission.items[index].id)
                found = true
            }
        }
        return skipped
    }

    /// What to set aside before launching: what finished parts of the same kind really cost, or a cautious guess.
    private func estimates(_ mission: Mission) async -> (parts: [ModelTier: MissionSpend], conclusion: MissionSpend) {
        func guess(_ tier: ModelTier, tokens: Int) async -> MissionSpend {
            let usage = TokenUsage(input: tokens * 9 / 10, output: tokens / 10)
            guard let model = try? await models.resolve(mission.route ?? .automatic(tier)) else { return MissionSpend(usage: usage, cost: nil) }
            return MissionSpend(usage: usage, cost: await models.info(for: model)?.pricing.map(usage.cost))
        }
        guard mission.budget != MissionBudget() else { return ([:], MissionSpend()) }
        var parts: [ModelTier: MissionSpend] = [:]
        for tier in Set(mission.items.map(\.tier)) {
            let known = mission.items.filter { $0.tier == tier && $0.state.hasResult && $0.spent.usage.total > 0 }.map(\.spent)
            if known.isEmpty { parts[tier] = await guess(tier, tokens: tier == .fast ? 30_000 : tier == .deep ? 150_000 : 80_000) } else {
                let sum = known.reduce(MissionSpend()) { $0 + $1 }, count = known.count
                parts[tier] = MissionSpend(usage: TokenUsage(input: sum.usage.input / count, output: sum.usage.output / count), cost: sum.cost.map { $0 / Double(count) })
            }
        }
        return (parts, await guess(.deep, tokens: 20_000))
    }

    // MARK: One part

    func work(_ id: UUID, _ itemID: UUID) async {
        do {
            var message = try await opening(id, itemID)
            while let item = lives[id]?.mission.item(itemID), isWorking(id) {
                if item.result == nil {
                    let artifact = try await converse(id, item, message)
                    await update(id, itemID) { $0.result = artifact; $0.attempts = 0 }
                }
                guard let reasons = try await review(id, itemID) else { break }
                await update(id, itemID) { $0.result = nil; $0.sentBack = true; $0.state = .running }
                message = ChatMessage(role: .user, text: MissionPrompts.sentBack(reasons), date: clock.now())
            }
            eased(id)
        } catch { await failed(id, itemID, error) }
        lives[id]?.workers[itemID] = nil
        lives[id]?.reserved[itemID] = nil
        await advance(id)
    }
    private func isWorking(_ id: UUID) -> Bool { lives[id]?.mission.status == .running && !Task.isCancelled }

    /// The brief for a new part; nil to go on with one that was cut.
    private func opening(_ id: UUID, _ itemID: UUID) async throws -> ChatMessage? {
        guard let mission = lives[id]?.mission, let item = mission.item(itemID), let conversation = item.conversation else { throw CancellationError() }
        if try await store.messages(in: conversation, limit: 1, before: nil).isEmpty == false { return nil }
        // An agent that receives what others read outside is as exposed as they are.
        let inherited = item.dependencies.contains { mission.item($0)?.result?.exposed == true }
        let exposed = try await store.conversation(id)?.exposed == true || inherited
        let now = clock.now()
        // Archived: it belongs to the mission's inspector, not to the list of conversations.
        try await store.save(Conversation(id: conversation, kind: .mission, title: item.title, project: mission.project, created: now, updated: now, archived: true, exposed: exposed))
        return ChatMessage(role: .user, text: MissionPrompts.brief(item, of: mission), date: now)
    }

    /// Runs the agent of a part to its answer.
    private func converse(_ id: UUID, _ item: MissionItem, _ message: ChatMessage?) async throws -> MissionArtifact {
        guard let mission = lives[id]?.mission, let conversation = item.conversation else { throw CancellationError() }
        let turn = AgentTurn(conversation: conversation, message: message, route: mission.route ?? .automatic(item.tier), instructions: MissionPrompts.worker, tools: item.tools,
                             webSearch: mission.webSearch, feature: "mission", request: mission.request, ceiling: lives[id]?.ceilings[item.id])
        let base = item.spent
        let answer = try await follow(turn, of: id, item: item.id) { spent in
            guard let index = lives[id]?.mission.items.firstIndex(where: { $0.id == item.id }) else { return }
            lives[id]?.mission.items[index].spent = base + spent
        }
        let citations = answer.parts.compactMap { part -> Citation? in if case .citation(let citation) = part { return citation }; return nil }
        let exposed = try await store.conversation(conversation)?.exposed ?? true
        var artifact = MissionPrompts.artifact(answer.text, citations: citations, exposed: exposed)
        if let ceiling = turn.ceiling, let spent = lives[id]?.mission.item(item.id)?.spent, ceiling.isReached(by: spent, since: base) { artifact.missing.append(L("se detuvo al llegar al presupuesto.")) }
        return artifact
    }

    /// Runs one turn, passes its events on, counts what it spends and returns its last answer.
    private func follow(_ turn: AgentTurn, of id: UUID, item: UUID?, spend: (MissionSpend) -> Void) async throws -> ChatMessage {
        var last: ChatMessage?, status: RunStatus?
        for try await event in agent.run(turn) {
            emit(id, .agent(item: item, event))
            switch event {
            case .started(_, let model): if let item, lives[id]?.mission.item(item)?.model != model { await update(id, item) { $0.model = model } }
            case .toolStarted(_, let title): emit(id, .activity(item: item, title))
            case .activity(let text): emit(id, .activity(item: item, text))
            case .waiting(let request):
                if let item { await update(id, item) { $0.state = .waiting } }
                emit(id, .waiting(item: item, request))
            case .resumed: if let item { await update(id, item) { $0.state = .running } }
            case .saved(let message): if message.role == .assistant { last = message }
            case .usage(let usage, let cost):
                spend(MissionSpend(usage: usage, cost: cost))
                if let spent = lives[id]?.mission.spent { emit(id, .spent(spent)) }
                stopIfOverBudget(id, turn.conversation, item)
            case .finished(let ended): status = ended
            case .text, .reasoning, .toolProgress, .toolFinished: break
            }
        }
        guard status == .completed, let last, !last.text.isEmpty else { throw CancellationError() }
        return last
    }
    private func stopIfOverBudget(_ id: UUID, _ conversation: UUID, _ item: UUID?) {
        guard let mission = lives[id]?.mission, mission.isOverBudget else { return }
        if let index = mission.items.firstIndex(where: { $0.id == item }) { lives[id]?.mission.items[index].problem = L("se detuvo al llegar al presupuesto.") }
        // Not from here: stopping waits for the run that is delivering this event.
        if item != nil { Task { await agent.stop(conversation: conversation) } } else if mission.single { suspend(id, L("Se ha llegado al presupuesto. Súbelo para continuar.")) }
    }
    private func suspend(_ id: UUID, _ notice: String) { Task { await self.halt(id, as: .paused, notice: notice) } }

    /// Checks a result. Returns the reasons when it must be done again; nil when the part is over.
    private func review(_ id: UUID, _ itemID: UUID) async throws -> [String]? {
        guard let mission = lives[id]?.mission, let item = mission.item(itemID), let artifact = item.result, isWorking(id) else { throw CancellationError() }
        var verdict: MissionReview?
        if options.reviews, !item.check.isEmpty || !item.expected.isEmpty, !mission.isOverBudget {
            await update(id, itemID) { $0.state = .reviewing }
            let answer = try? await quick.askJSON(MissionPrompts.review(item, artifact), instructions: MissionPrompts.reviewer, route: mission.route ?? .automatic(.balanced), effort: .low,
                                                  schema: MissionPrompts.reviewSchema, context: context(mission))
            try Task.checkCancellation()
            // Without a reviewer the result stands, and `review` stays empty to show it.
            if let answer {
                charge(id, answer.answer)
                verdict = MissionReview(passed: answer.value["passed"]?.bool ?? false, reasons: (answer.value["reasons"]?.array ?? []).compactMap(\.string))
            }
        }
        if let verdict, !verdict.passed, !item.sentBack { return verdict.reasons.isEmpty ? [item.check] : verdict.reasons }
        await update(id, itemID) { $0.review = verdict; $0.state = verdict?.passed == false ? .flawed : .done; $0.problem = nil; $0.ended = clock.now() }
        return nil
    }

    private func failed(_ id: UUID, _ itemID: UUID, _ error: Error) async {
        // Paused or stopped: whoever did it decides what becomes of the part.
        guard let live = lives[id], live.mission.status == .running, let item = live.mission.item(itemID) else { return }
        if error is CancellationError {
            return await update(id, itemID) { $0.state = .failed; $0.problem = $0.problem ?? L("se detuvo antes de terminar."); $0.ended = clock.now() }
        }
        let problem = asterError(error)
        switch problem.code {
        case .quotaExceeded, .budgetExceeded, .unauthorized, .notConfigured:
            // The next part would fail the same way: the person has to act first.
            await update(id, itemID) { $0.state = .pending }
            suspend(id, problem.message)
        case _ where problem.isTransient && item.attempts < (problem.code == .rateLimited ? 6 : 3):
            if problem.code == .rateLimited { lives[id]?.width = max(1, live.width / 2); lives[id]?.streak = 0 }
            let wait = min(max(problem.retryAfter ?? 0, 5 * pow(2, Double(item.attempts))), 600)
            lives[id]?.retryAt[itemID] = clock.now().addingTimeInterval(wait)
            await update(id, itemID) { $0.state = .pending; $0.attempts += 1 }
            Task { try await clock.sleep(wait + 0.001); await self.advance(id) }
        default:
            await update(id, itemID) { $0.state = .failed; $0.problem = problem.message; $0.ended = clock.now() }
        }
    }
    /// Two parts in a row without trouble give one place back.
    private func eased(_ id: UUID) {
        guard var live = lives[id], live.width < options.parallel else { return }
        live.streak += 1
        if live.streak >= 2 { live.width += 1; live.streak = 0 }
        lives[id] = live
    }

    // MARK: Alone and at the end

    /// A small goal: one agent, in the mission's own conversation.
    func workAlone(_ id: UUID) async {
        guard let mission = lives[id]?.mission else { return }
        let first = mission.delivered ? nil : ChatMessage(id: mission.goalMessage, role: .user, text: mission.request, date: clock.now())
        lives[id]?.mission.delivered = true
        await save(id, announce: false)
        let turn = AgentTurn(conversation: id, message: first, route: mission.route ?? .automatic(.balanced), webSearch: mission.webSearch, feature: "mission", request: mission.request)
        await end(id, turn) { _ in nil }
    }

    /// The answer the person reads, with what is missing added by code.
    func conclude(_ id: UUID) async {
        guard let mission = lives[id]?.mission else { return }
        guard mission.items.contains(where: \.state.hasResult) else {
            let text = L("No he podido completar la misión.") + (MissionPrompts.account(mission) ?? "")
            try? await store.save(ChatMessage(role: .assistant, text: text, date: clock.now()), in: id)
            return await finish(id, .failed, L("Ninguna parte ha terminado."))
        }
        let results = mission.delivered ? nil : ChatMessage(role: .user, parts: [.note(MissionPrompts.results(mission))], date: clock.now())
        do {
            // Before the conclusion is written: it is made of what the agents read.
            if mission.items.contains(where: { $0.result?.exposed == true }), var conversation = try await store.conversation(id), !conversation.exposed {
                conversation.exposed = true
                try await store.save(conversation)
            }
        } catch { return await finish(id, .failed, asterError(error).message) }
        lives[id]?.mission.delivered = true
        await save(id, announce: false)
        let turn = AgentTurn(conversation: id, message: results, route: mission.route ?? .automatic(.deep), instructions: MissionPrompts.conclusion, tools: [], feature: "mission", request: mission.request)
        await end(id, turn, account: MissionPrompts.account)
    }

    private func end(_ id: UUID, _ turn: AgentTurn, account: (Mission) -> String?) async {
        let base = lives[id]?.mission.overhead ?? MissionSpend()
        do {
            var answer = try await follow(turn, of: id, item: nil) { lives[id]?.mission.overhead = base + $0 }
            guard let mission = lives[id]?.mission, mission.status == .running else { return }
            let missing = account(mission)
            if let missing {
                answer.parts.append(.text(missing))
                try await store.save(answer, in: id)
                emit(id, .agent(item: nil, .saved(answer)))
            }
            await finish(id, .completed, missing == nil ? nil : L("Terminada, con algo sin completar."))
        } catch {
            // Paused, stopped or alone and over budget: `halt` writes how it ends.
            guard let mission = lives[id]?.mission, mission.status == .running else { return }
            guard error is CancellationError else { return await finish(id, .failed, asterError(error).message) }
            if !(mission.single && mission.isOverBudget) { await finish(id, .stopped, nil) }
        }
    }
    private func finish(_ id: UUID, _ status: Mission.Status, _ notice: String?) async {
        guard lives[id]?.mission.status == .running else { return }
        lives[id]?.mission.status = status
        lives[id]?.mission.notice = notice
        lives[id]?.mission.ended = clock.now()
        await save(id)
        if let mission = lives[id]?.mission { await log(mission) }
    }
}

extension Mission {
    var isOverBudget: Bool {
        if let limit = budget.tokens, spent.usage.total >= limit { return true }
        if let limit = budget.usd, let cost = spent.cost, cost >= limit { return true }
        return false
    }
}
private extension RunCeiling {
    func isReached(by spent: MissionSpend, since base: MissionSpend) -> Bool {
        if let tokens, spent.usage.total - base.usage.total >= tokens { return true }
        if let usd, let now = spent.cost, let before = base.cost, now - before >= usd { return true }
        return false
    }
}
extension MissionEngine.Live {
    /// What a part launched now may spend: what is left after the others and the conclusion, less a margin to close.
    func ceiling(setAside: MissionSpend) -> RunCeiling? {
        guard mission.budget != MissionBudget() else { return nil }
        let taken = committed(setAside)
        return RunCeiling(usd: mission.budget.usd.flatMap { limit in taken.cost.map { max(0, limit - $0) * 0.8 } }, tokens: mission.budget.tokens.map { max(0, $0 - taken.tokens) * 8 / 10 })
    }
    /// Whether one more thing fits, counting what running parts may still spend.
    func fits(_ more: MissionSpend) -> Bool {
        let taken = committed(more)
        if let limit = mission.budget.tokens, taken.tokens > limit { return false }
        // With an unknown price only the token limit can be kept.
        if let limit = mission.budget.usd, let cost = taken.cost, cost > limit { return false }
        return true
    }
    private func committed(_ more: MissionSpend) -> (tokens: Int, cost: Double?) {
        var tokens = mission.spent.usage.total + more.usage.total, cost = mission.spent.cost.flatMap { spent in more.cost.map { spent + $0 } }
        for (id, reserve) in reserved {
            let used = mission.item(id)?.spent ?? MissionSpend(), before = base[id] ?? MissionSpend()
            tokens += max(0, reserve.usage.total - (used.usage.total - before.usage.total))
            cost = cost.map { $0 + max(0, (reserve.cost ?? 0) - ((used.cost ?? 0) - (before.cost ?? 0))) }
        }
        return (tokens, cost)
    }
}
