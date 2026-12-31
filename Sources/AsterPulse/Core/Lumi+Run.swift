import AsterKit
import Foundation

struct TurnResult: Sendable {
    var status = RunStatus.failed
    var answer: ChatMessage?
    var citations: [Citation] = []
    var steps: [RunStep] = []
    var cost: Double?
    var error: AsterError?
}

/// What one run finds on its way down the funnel.
struct Gathered {
    var items: [SignalItem] = []
    var news: [NewItem] = []
    /// Items that give orders to an assistant: told by their sender, never read by a model.
    var hostile: [NewItem] = []
    var kinds: [SignalKind] = []
    /// Every source answered.
    var complete = true
    var error: AsterError?
    var isEmpty: Bool { news.isEmpty && hostile.isEmpty }
}

extension Lumi {
    // MARK: The funnel

    func execute(_ id: UUID, run: UUID, manual: Bool) async -> RunRecord {
        let now = host.now()
        guard let r = items[id] else { return RunRecord(id: run, feature: "lumi", title: "", status: .stopped, started: now, ended: now) }
        var record = RunRecord(id: run, feature: "lumi", title: r.title, started: now, responsibility: id)
        var state = (try? await store.value(WatchState.self, for: WatchState.key(id))) ?? WatchState()
        let kinds = watched(r)

        if let reminder = Reminder(r.brief), kinds.isEmpty {
            let card = FeedCard(kind: .update, title: reminder.text.line(90), importance: 0.9, responsibility: id, fingerprint: "lumi|" + id.uuidString + "|" + today, created: now, why: L("Me pediste que te lo recordara."))
            await deliver(card, topics: ["resp:" + id.uuidString], requested: manual)
            record.summary = reminder.text
            return await finish(r, &state, record, outcome: .news)
        }
        guard !kinds.isEmpty || !state.pending.isEmpty else { return await work(r, &state, record, Gathered(), nil, manual: manual) }

        let found = await gather(r, kinds, &state, now)
        if let error = found.error { return await fail(r, &state, record, error, manual: manual) }
        guard !found.isEmpty else {
            // The usual end: nothing new, no model, nothing to show.
            state.settle(found, now: now)
            ledger.quietChecks += 1
            record.summary = L("Sin novedades")
            return await finish(r, &state, record, outcome: .quiet, quiet: !manual)
        }
        record.steps.append(RunStep(date: now, title: LF("Revisó %@: %@ de interés", Self.names(found.kinds), String(found.news.count + found.hostile.count))))
        if let verdicts = plainNotice(r, found) { return await tell(r, &state, record, found, verdicts, manual: manual) }
        guard !found.news.isEmpty else { return await tell(r, &state, record, found, Verdicts(subjects: [], notes: nil), manual: manual) }
        return await sort(r, &state, record, found, manual: manual)
    }

    /// Reads the sources and keeps what is new and concerns this responsibility. No model.
    private func gather(_ r: Responsibility, _ kinds: [SignalKind], _ state: inout WatchState, _ now: Date) async -> Gathered {
        var result = Gathered(kinds: kinds), failure: AsterError?, worked = 0
        let firstLook = !state.started, waits = if case .signal = r.trigger { true } else { false }
        // The last good look, not the last run: a run that failed left its signals for the next one.
        let since = state.looked.map { $0.addingTimeInterval(-3600) } ?? (waits ? r.created : now.addingTimeInterval(-86_400))
        for source in sources where kinds.contains(source.kind) {
            do {
                var items = Array(try await source.items(since: since).prefix(SeenSet.limit * 5 / 6))
                if source.kind == .calendar { items += Self.cancelled(items, &state.upcoming, now) }
                result.items += items; worked += 1
            } catch { failure = Self.readable(error) }
        }
        if worked == 0, let failure { result.error = failure; return result }
        result.complete = failure == nil
        var news = state.seen.news(in: result.items)
        if firstLook, waits {
            // It was asked to tell about changes, so what was already there is not news.
            news = news.filter { [.mail, .files, .missionFinished, .web].contains($0.item.kind) && ($0.item.date ?? .distantPast) > r.created }
        }
        state.started = true
        let known = Set(news.map(\.item.id))
        news += state.pending.filter { !known.contains($0.id) }.map { NewItem(item: $0, changed: false) }
        news = news.filter { n in Relevance.passes(n.item, r.scope) && (!(r.scope?.people.isEmpty ?? true) || affinity(n.item, r) > FeedbackMemory.muted) }
        result.hostile = news.filter { Relevance.commandsAssistant($0.item) }
        result.news = result.hostile.isEmpty ? news : news.filter { !Relevance.commandsAssistant($0.item) }
        return result
    }

    /// Events that were ahead and are no longer in the calendar.
    private static func cancelled(_ items: [SignalItem], _ upcoming: inout [String: WatchState.Upcoming], _ now: Date) -> [SignalItem] {
        let present = Set(items.map(\.id))
        let gone = upcoming.filter { !present.contains($0.key) && $0.value.date > now }.map { SignalItem(id: $0.key + "#gone", kind: .calendar, title: LF("Cancelado: %@", $0.value.title), date: $0.value.date) }
        let ahead = items.filter { ($0.date ?? now) > now }.sorted { ($0.date ?? now) < ($1.date ?? now) }.prefix(200)
        upcoming = Dictionary(ahead.map { ($0.id, .init(title: $0.title.line(120), date: $0.date ?? now)) }, uniquingKeysWith: { $1 })
        return gone
    }

    /// "When Ana writes, tell me" was already answered by the filter: the match itself is the news.
    private func plainNotice(_ r: Responsibility, _ found: Gathered) -> Verdicts? {
        guard case .signal = r.trigger, autonomy(r) == .observe, let scope = r.scope, !scope.people.isEmpty, scope.words.isEmpty, found.news.count <= 3 else { return nil }
        return Self.literal(found.news, importance: 0.7)
    }
    private static func literal(_ news: [NewItem], importance: Double) -> Verdicts {
        Verdicts(subjects: news.enumerated().map { i, n in .init(items: [i], importance: importance, title: n.item.title.line(90), summary: ((n.item.from.map { $0 + ": " } ?? "") + n.item.detail).block(300), need: .tell) }, notes: nil)
    }

    /// The fast model says what matters. This is the first stage that costs anything, so it is claimed on disk before.
    private func sort(_ r: Responsibility, _ state: inout WatchState, _ record: RunRecord, _ found: Gathered, manual: Bool) async -> RunRecord {
        let now = host.now(), zone = planner.zone
        var record = record
        let (picked, omitted) = SignalDigest.pick(found.news, affinity: { self.affinity($0, r) }, now: now)
        if !omitted.isEmpty { record.steps.append(RunStep(date: now, title: LF("Leyó %@ y contó %@ más por remitente", String(picked.count), String(omitted.values.reduce(0, +))))) }
        do {
            let route = ModelRoute.automatic(.fast), ref = try await router.resolve(route)
            var request = Triage.request(r, items: picked, omitted: omitted, preferences: preferences, now: now, zone: zone, language: Localization.language)
            request.model = ref.model
            let price = await router.info(for: ref)?.pricing
            let size = (request.instructions.utf8.count + (request.messages.first?.text.utf8.count ?? 0)) / 4
            guard await affordable(price.map { TokenUsage(input: size, output: 400).cost($0) } ?? 0) else { return await outOfBudget(r, record, manual: manual) }
            try await claim(r, record, .triage, picked.map(\.item))
            let redaction = await gate.redact(request.messages.first?.text ?? "")
            request.messages = [ChatMessage(role: .user, text: redaction.text, date: now)]
            var answer = "", usage: TokenUsage?
            for try await event in router.stream(request, using: route, context: UsageContext(feature: "lumi", project: r.project)) {
                if case .text(let t) = event { answer += t } else if case .usage(let u) = event { usage = u }
            }
            if let price, let usage { ledger.spent += usage.cost(price) }
            let verdicts = try Triage.parse(redaction.restore(answer), items: picked, now: now, zone: zone)
            record.steps.append(RunStep(date: host.now(), title: verdicts.subjects.isEmpty ? L("Nada merece tu atención") : LF("Eligió %@ asuntos", String(verdicts.subjects.count)), milliseconds: host.now().timeIntervalSince(now) * 1000))
            if let notes = verdicts.notes { active[r.id]?.notes = notes }
            var kept = found; kept.news = picked
            if verdicts.subjects.contains(where: { $0.need != .tell }), autonomy(r) >= .prepare { return await work(r, &state, record, kept, verdicts, manual: manual) }
            return await tell(r, &state, record, kept, verdicts, manual: manual)
        } catch {
            let problem = Self.readable(error)
            // With names or words to look for, the match is worth telling even without a model.
            if let scope = r.scope, !scope.people.isEmpty || !scope.words.isEmpty, picked.count <= 3, !(error is CancellationError), !problem.isTransient {
                return await tell(r, &state, record, found, Self.literal(picked, importance: 0.6), manual: manual)
            }
            return await fail(r, &state, record, problem, manual: manual)
        }
    }

    private func tell(_ r: Responsibility, _ state: inout WatchState, _ record: RunRecord, _ found: Gathered, _ verdicts: Verdicts, manual: Bool) async -> RunRecord {
        var record = record
        state.settle(found, now: host.now())
        state.exposed = state.exposed || Self.isExternal(found.news)
        let cards = self.cards(r, verdicts.subjects, found)
        await deliver(cards, requested: manual)
        record.summary = cards.isEmpty ? L("Nada merecía tu atención") : cards.map(\.0.title).joined(separator: "; ").line(300)
        return await finish(r, &state, record, outcome: cards.isEmpty ? .minor : .news, dates: cards.compactMap(\.2))
    }

    // MARK: The full turn

    private func work(_ r: Responsibility, _ state: inout WatchState, _ record: RunRecord, _ found: Gathered, _ verdicts: Verdicts?, manual: Bool) async -> RunRecord {
        var record = record
        let now = host.now(), zone = planner.zone, level = autonomy(r), subjects = verdicts?.subjects ?? []
        let jobs = subjects.filter { $0.need != .tell }
        let tier: ModelTier = jobs.contains { $0.need == .deep } ? .deep : .balanced
        let route = r.route ?? .automatic(tier)
        guard await affordable(await estimate(state, route)) else { return await outOfBudget(r, record, manual: manual) }
        do {
            state.settle(found, now: now)
            state.exposed = state.exposed || Self.isExternal(found.news)
            let conversation = try await conversation(for: r, &state)
            try await store.set(state, for: WatchState.key(r.id))
            record.conversation = conversation.id
            try await claim(r, record, .work, jobs.flatMap(\.items).map { found.news[$0].item })
            active[r.id]?.conversation = conversation.id
            let needed = jobs.flatMap(\.items).sorted(), index = Dictionary(uniqueKeysWithValues: needed.enumerated().map { ($1, $0) })
            let local = jobs.map { job in var job = job; job.items = job.items.compactMap { index[$0] }; return job }
            let prompt = Work.prompt(r, notes: active[r.id]?.notes ?? r.notes, items: needed.map { found.news[$0] }, subjects: local, now: now, zone: zone)
            let turn = AgentTurn(conversation: conversation.id, message: ChatMessage(role: .user, parts: [.note(prompt)], date: now), route: route,
                                 instructions: Work.instructions(preferences, autonomy: level, language: Localization.language), webSearch: preferences.signals.contains(.web),
                                 feature: "lumi", autonomy: level, request: r.brief, ceiling: preferences.dailyBudget.map { RunCeiling(usd: max(0.01, $0 - ledger.spent)) })
            let result = await follow(turn, key: r.id, title: r.title)
            record.steps += result.steps
            if let cost = result.cost { ledger.spent += cost; state.averageCost = state.averageCost.map { $0 * 0.7 + cost * 0.3 } ?? cost }
            let (visible, report) = Report.read(result.answer?.text ?? "", title: r.title, now: now, zone: zone)
            await hideReport(result.answer, visible, conversation.id)
            if let exposed = try await store.conversation(conversation.id)?.exposed { state.exposed = state.exposed || exposed }

            let finished = result.status == .completed
            // What the fast model had already found is not lost when the work fails.
            let told = cards(r, finished ? subjects.filter { $0.need == .tell } : subjects, found)
            let made = finished ? report.cards.map { card(from: $0, r, conversation.id, result.citations, found) } : []
            await deliver(told + made, requested: manual)
            guard finished else {
                record.conversation = conversation.id
                return await fail(r, &state, record, result.error ?? AsterError(.internalError, L("El trabajo se ha cortado antes de terminar.")), status: result.status, manual: manual, told: !told.isEmpty)
            }
            if let notes = report.notes { active[r.id]?.notes = notes }
            record.summary = visible.isEmpty ? (made.first?.0.title ?? L("Hecho, sin nada que contarte")) : visible.line(300)
            let all = told + made
            return await finish(r, &state, record, outcome: all.isEmpty ? .minor : .news, dates: all.compactMap(\.2), hint: report.nextCheck)
        } catch { return await fail(r, &state, record, Self.readable(error), manual: manual) }
    }

    /// Runs a turn to its end, within its time, and notes each step.
    func follow(_ turn: AgentTurn, key: UUID, title: String) async -> TurnResult {
        let consumer = Task { () -> TurnResult in
            var result = TurnResult(), approval: FeedCard?
            do {
                for try await event in agent.run(turn) {
                    switch event {
                    case .toolStarted(let call, let title): result.steps.append(RunStep(id: UUID(), date: host.now(), title: title.line(160), detail: call.name, status: .running))
                    case .toolFinished(let output, let summary):
                        if let i = result.steps.lastIndex(where: { $0.status == .running && $0.detail == output.name }) {
                            result.steps[i].status = output.isError ? .failed : .completed; result.steps[i].milliseconds = host.now().timeIntervalSince(result.steps[i].date) * 1000
                            if let summary { result.steps[i].title = summary.line(160) }
                        }
                    case .waiting(let request): approval = await waits(key, request, title: title, turn: turn)
                    case .resumed: await resumes(key, approval); approval = nil
                    case .saved(let message):
                        guard message.role == .assistant else { break }
                        if !message.text.isEmpty { result.answer = message }
                        result.citations += message.parts.compactMap { if case .citation(let c) = $0 { c } else { nil } }
                    case .usage(_, let cost): result.cost = cost
                    case .finished(let status): result.status = status
                    default: break
                    }
                }
            } catch { result.error = Self.readable(error); result.status = error is CancellationError ? .stopped : .failed }
            if approval != nil { await resumes(key, approval) }
            if Task.isCancelled, result.status != .completed { result.status = .stopped }
            return result
        }
        active[key]?.consumer = consumer
        var result = await consumer.value
        if active[key]?.timedOut == true, result.status != .completed { result.status = .failed; result.error = AsterError(.timeout, LF("Ha pasado del tiempo máximo de %@ minutos y se ha parado.", String(preferences.maximumRunMinutes))) }
        return result
    }

    /// While it waits for the person its time does not run and other work goes on.
    private func waits(_ key: UUID, _ request: ApprovalRequest, title: String, turn: AgentTurn) async -> FeedCard {
        let now = host.now()
        if let run = active[key] { active[key]?.held = max(60, run.limit.timeIntervalSince(now)); active[key]?.limit = .distantFuture }
        let card = FeedCard(id: request.id, kind: .decision, title: request.title.line(90), body: request.reason.block(300), importance: 0.8, responsibility: items[key] == nil ? nil : key, conversation: turn.conversation,
                            fingerprint: "lumi|approval|" + request.id.uuidString, created: now, why: LF("%@ necesita tu permiso para seguir con «%@».", preferences.name, title.line(80)))
        await deliver(card, topics: [])
        await tick()
        return card
    }
    private func resumes(_ key: UUID, _ approval: FeedCard?) async {
        if let left = active[key]?.held { active[key]?.held = nil; active[key]?.limit = host.now().addingTimeInterval(left) }
        if var card = approval { card.state = .done; _ = try? await store.save(card) }
        await tick()
    }

    /// The report block is for Aster; the conversation keeps only what the person reads.
    private func hideReport(_ message: ChatMessage?, _ visible: String, _ conversation: UUID) async {
        guard var message, message.text.contains("<lumi>") else { return }
        message.parts = message.parts.filter { if case .text = $0 { false } else { true } } + [.text(visible.isEmpty ? L("Hecho, sin nada que contarte") : visible)]
        try? await store.save(message, in: conversation)
    }

    /// Each responsibility has its conversation, renewed after some runs: notes carry what matters and
    /// history does not grow in every request.
    private func conversation(for r: Responsibility, _ state: inout WatchState) async throws -> Conversation {
        if let id = state.conversation, state.runsInConversation < 8, var old = try await store.conversation(id) {
            state.runsInConversation += 1
            if state.exposed && !old.exposed { old.exposed = true; try await store.save(old) }
            return old
        }
        if let id = state.conversation, var old = try await store.conversation(id) { old.archived = true; try await store.save(old) }
        let now = host.now(), new = Conversation(kind: .lumi, title: r.title, project: r.project, created: now, updated: now, exposed: state.exposed)
        try await store.save(new)
        state.conversation = new.id; state.runsInConversation = 1
        return new
    }

    // MARK: Claims and endings

    /// From here a crash must not repeat what was done: the run and the next wake-up are on disk first.
    private func claim(_ r: Responsibility, _ record: RunRecord, _ stage: InFlight.Stage, _ items: [SignalItem]) async throws {
        let attempts = (ledger.inFlight[r.id]?.run == record.id ? ledger.inFlight[r.id]?.attempts : ledger.inFlight[r.id].map { $0.attempts + 1 }) ?? 1
        ledger.inFlight[r.id] = InFlight(run: record.id, started: record.started, stage: stage, attempts: attempts, items: items)
        try await saveLedger()
        if active[r.id]?.claimed != true { try await advance(r.id, ran: record.started, adaptive: nil); active[r.id]?.claimed = true }
        try await store.save(record)
        publish(.started(record))
    }

    /// Moves a responsibility past the run that started at `ran`, over whatever the person edited meanwhile.
    private func advance(_ id: UUID, ran: Date, adaptive: TimeInterval?) async throws {
        guard var r = try await store.responsibilities().first(where: { $0.id == id }) else { return }
        let planned = active[id]?.planned ?? ran
        if let notes = active[id]?.notes { r.notes = notes }
        r.lastRun = ran
        if case .signal = r.trigger { r.nextRun = nil } else {
            // Missed times are behind `ran`, so however many there were they become this one run.
            r.nextRun = Cadence.next(r, after: adaptive == nil ? max(ran, planned) : host.now(), anchor: planned, adaptive: adaptive, zone: planner.zone)
            if r.nextRun == nil { r.enabled = false }
        }
        items[id] = r
        try await store.save(r)
    }

    private func finish(_ r: Responsibility, _ state: inout WatchState, _ record: RunRecord, outcome: Cadence.Outcome, dates: [Date] = [], hint: TimeInterval? = nil, quiet: Bool = false) async -> RunRecord {
        var record = record
        let now = host.now()
        record.status = .completed; record.ended = now
        state.failures = 0
        // Only the dates of what deserved a card: with every meeting of the day it would look each quarter of an hour.
        state.nearest = (dates + [state.nearest].compactMap { $0 }).filter { $0 > now }.min()
        if case .adaptive(let low, let high) = r.trigger {
            state.interval = Cadence.adapt(state.interval, low: low, high: high, outcome: outcome, hint: hint, nearest: state.nearest, now: now, saving: planner.power.onBattery)
        }
        ledger.inFlight[r.id] = nil
        do {
            try await store.set(state, for: WatchState.key(r.id))
            try await advance(r.id, ran: record.started, adaptive: { if case .adaptive = r.trigger { state.interval } else { nil } }())
            try await saveLedger()
            // A look without news is counted, not listed: a timeline of nothing would hide the rest.
            if !quiet { try await store.save(record) }
        } catch { record.status = .failed; record.summary = Self.readable(error).message }
        if !quiet { await audit.append(AuditEvent(date: now, action: "lumi.run", actor: "lumi", target: r.id.uuidString, outcome: record.status.rawValue, detail: ["steps": String(record.steps.count), "autonomy": autonomy(r).rawValue])) }
        return record
    }

    private func fail(_ r: Responsibility, _ state: inout WatchState, _ record: RunRecord, _ error: AsterError, status: RunStatus = .failed, manual: Bool, told: Bool = false) async -> RunRecord {
        var record = record
        let now = host.now()
        record.status = status; record.ended = now; record.summary = error.message
        // Cut by quitting: the claim stays, and the next start decides like after a crash.
        if started || status == .completed { ledger.inFlight[r.id] = nil }
        if status == .failed { state.failures += 1 }
        try? await store.set(state, for: WatchState.key(r.id))
        try? await advance(r.id, ran: record.started, adaptive: nil)
        // Try again soon at first, then less and less; a signal waits in line the same way.
        if status == .failed, error.isTransient || state.failures == 1, state.failures <= 4, !told, var again = items[r.id] {
            let retry = now.addingTimeInterval(max(error.retryAfter ?? 0, 300 * pow(4, Double(state.failures - 1))))
            if case .signal = again.trigger { pending[r.id] = PendingSignal(first: retry, last: retry) }
            else if again.nextRun.map({ retry < $0 }) ?? true, again.ends.map({ $0 > retry || again.nextRun == nil }) ?? true {
                again.nextRun = retry; again.enabled = true
                if (try? await store.save(again)) != nil { items[r.id] = again }
            }
        } else if status == .failed, !told {
            let card = FeedCard(kind: .update, title: LF("No he podido con «%@»", r.title.line(60)), body: error.message, actions: [.init(title: L("Reintentar"), prompt: LumiCommand.run(r.id).text)], importance: 0.6,
                                responsibility: r.id, conversation: record.conversation, fingerprint: "lumi|failed|" + r.id.uuidString, created: now, why: L("Es un encargo tuyo y no se ha terminado."))
            await deliver(card, topics: ["resp:" + r.id.uuidString], requested: manual)
        }
        try? await saveLedger(); try? await store.save(record)
        await audit.append(AuditEvent(date: now, action: "lumi.run", actor: "lumi", target: r.id.uuidString, outcome: status.rawValue, detail: ["error": error.code.rawValue]))
        return record
    }

    /// After a crash or a forced quit: what only read is done again once; what may have acted is asked about.
    func recover() async {
        let cut = ledger.inFlight
        guard !cut.isEmpty else { return }
        let list = (try? await store.responsibilities()) ?? [], runs = (try? await store.runs(feature: "lumi", limit: 100, before: nil)) ?? [], now = host.now()
        for var run in runs where run.status == .running || run.status == .waitingForUser {
            run.status = .failed; run.ended = now; run.summary = L("Se cortó: Aster se cerró a mitad del trabajo.")
            try? await store.save(run)
        }
        for (id, flight) in cut {
            guard var r = list.first(where: { $0.id == id }) else { ledger.inFlight[id] = nil; continue }
            if flight.stage == .triage, flight.attempts < 2 {
                if case .signal = r.trigger { pending[id] = PendingSignal(first: now, last: now) } else { r.nextRun = now; r.enabled = true; try? await store.save(r) }
                continue
            }
            ledger.inFlight[id] = nil
            if var state = try? await store.value(WatchState.self, for: WatchState.key(id)) { state.pending = flight.items; try? await store.set(state, for: WatchState.key(id)) }
            let card = FeedCard(kind: .decision, title: LF("«%@» se quedó a medias", r.title.line(60)), body: L("Aster se cerró mientras trabajaba. No lo repito solo, por si algo ya estaba hecho."),
                                actions: [.init(title: L("Repetir ahora"), prompt: LumiCommand.run(id).text)], importance: 0.7, responsibility: id, fingerprint: "lumi|cut|" + flight.run.uuidString, created: now, why: L("Es un encargo tuyo y no se ha terminado."))
            await deliver(card, topics: ["resp:" + id.uuidString])
        }
        try? await saveLedger()
    }

    // MARK: Money

    /// What Lumi has spent today, by its own count or the store's, whichever is higher.
    func affordable(_ estimate: Double) async -> Bool {
        guard let limit = preferences.dailyBudget else { return true }
        let now = host.now(), total = (try? await store.usage(from: civil.startOfDay(now), to: now, by: .feature))?.first { $0.key == "lumi" }?.cost ?? 0
        ledger.spent = max(ledger.spent, total)
        return ledger.spent < limit && ledger.spent + estimate <= limit
    }
    private func estimate(_ state: WatchState, _ route: ModelRoute) async -> Double {
        if let known = state.averageCost { return known }
        guard let ref = try? await router.resolve(route), let price = await router.info(for: ref)?.pricing else { return 0 }
        return TokenUsage(input: 12_000, output: 1500).cost(price)
    }
    /// Nothing is marked as seen: tomorrow it looks at the same signals again.
    private func outOfBudget(_ r: Responsibility, _ record: RunRecord, manual: Bool) async -> RunRecord {
        var record = record
        let now = host.now()
        record.status = .stopped; record.ended = now; record.summary = budgetText
        budgetStop = today
        if case .signal = r.trigger { pending[r.id] = PendingSignal(first: now, last: now) }
        else if let run = active[r.id], run.claimed, var again = items[r.id] {
            again.nextRun = run.planned; again.enabled = true; items[r.id] = again
            try? await store.save(again)
        }
        ledger.inFlight[r.id] = nil
        if ledger.budgetNotice != today {
            ledger.budgetNotice = today
            let card = FeedCard(kind: .update, title: LF("%@ ha llegado a su límite de hoy", preferences.name.line(40)), body: budgetText, importance: 0.7, fingerprint: "lumi|budget|" + today, created: now, why: L("Pusiste un presupuesto diario."))
            await deliver(card, topics: [], requested: manual)
        }
        try? await saveLedger()
        if manual { try? await store.save(record) }
        return record
    }

    // MARK: Small things

    static func isExternal(_ news: [NewItem]) -> Bool { news.contains { ![.tasks, .reminders].contains($0.item.kind) } }
    static func names(_ kinds: [SignalKind]) -> String {
        kinds.map { kind in
            switch kind {
            case .calendar: L("agenda"); case .mail: L("correo"); case .reminders: L("recordatorios"); case .tasks: L("tareas")
            case .files: L("archivos"); case .missionFinished: L("misiones"); case .web: L("web")
            }
        }.joined(separator: ", ")
    }
    static func readable(_ error: any Error) -> AsterError { error as? AsterError ?? AsterError(.internalError, error is CancellationError ? L("Se ha parado.") : L("Algo ha fallado. Inténtalo otra vez.")) }
}
