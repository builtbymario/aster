import AsterKit
import Foundation

extension Lumi {
    // MARK: Making cards

    /// One card per matter, three at most: a flood of mail becomes two cards and a summary of the rest.
    func cards(_ r: Responsibility, _ subjects: [Verdicts.Subject], _ found: Gathered) -> [(FeedCard, [String], Date?)] {
        let now = host.now()
        var result = subjects.prefix(subjects.count > 3 ? 2 : 3).map { s -> (FeedCard, [String], Date?) in
            let items = s.items.map { found.news[$0].item }
            let card = FeedCard(kind: .update, title: s.title, body: s.summary, actions: items.first.map { CardActions.standard(for: $0, autonomy: autonomy(r)) } ?? [], importance: s.importance, responsibility: r.id,
                                sources: Self.sources(items), fingerprint: Self.fingerprint(r, items.first.map(Self.subject) ?? s.title), created: now, why: why(r, items))
            return (card, topics(r, items), s.deadline)
        }
        if subjects.count > 3 {
            let rest = subjects.dropFirst(2), items = rest.flatMap(\.items).map { found.news[$0].item }
            result.append((FeedCard(kind: .update, title: LF("%@ asuntos más en «%@»", String(rest.count), r.title.line(50)), body: rest.prefix(8).map { "- " + $0.title }.joined(separator: "\n"), importance: min(rest.first?.importance ?? 0.4, 0.6),
                                    responsibility: r.id, sources: Self.sources(items), fingerprint: Self.fingerprint(r, "rest|" + today), created: now, why: why(r, items)), ["resp:" + r.id.uuidString], nil))
        }
        // Only somebody the person asked about is worth telling when all they sent is orders for an assistant.
        if !found.hostile.isEmpty, !(r.scope?.people.isEmpty ?? true) {
            let items = found.hostile.map(\.item), who = Array(Set(items.compactMap { $0.from?.line(60) })).sorted().prefix(3).joined(separator: ", ")
            result.append((FeedCard(kind: .update, title: LF("Mensaje sospechoso de %@", who.isEmpty ? L("alguien") : who), body: L("Contiene órdenes dirigidas a un asistente. No las he leído ni seguido: ábrelo con cuidado."), importance: 0.5,
                                    responsibility: r.id, sources: Self.sources(items), fingerprint: Self.fingerprint(r, "hostile|" + who), created: now, why: why(r, items)), topics(r, items), nil))
        }
        return result
    }

    func card(from c: Report.Card, _ r: Responsibility, _ conversation: UUID, _ citations: [Citation], _ found: Gathered) -> (FeedCard, [String], Date?) {
        var seen = Set<String>()
        let sources = (citations + Self.sources(found.news.map(\.item))).filter { seen.insert($0.url).inserted }.prefix(8)
        let card = FeedCard(kind: c.kind, title: c.title, body: c.body, actions: c.actions, importance: c.importance, responsibility: r.id, conversation: conversation, sources: Array(sources),
                            fingerprint: Self.fingerprint(r, c.subject), created: host.now(), why: why(r, found.news.map(\.item)))
        return (card, topics(r, found.news.map(\.item)), c.deadline)
    }

    /// Written from what happened, not by the model that chose the card.
    private func why(_ r: Responsibility, _ items: [SignalItem]) -> String {
        let work = LF("Por tu encargo «%@».", r.title.line(80))
        guard let first = items.first else { return work }
        let one = first.from.map { LF("%@ de %@", Self.names([first.kind]).capitalizedFirst, $0.line(60)) } ?? Self.names([first.kind]).capitalizedFirst
        return work + " " + (items.count == 1 ? LF("Origen: %@.", one) : LF("Origen: %@ y %@ más.", one, String(items.count - 1)))
    }
    private static func sources(_ items: [SignalItem]) -> [Citation] {
        items.prefix(6).map { Citation(title: $0.title.line(100), url: "aster://signal/" + $0.kind.rawValue + "/" + ($0.id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")) }
    }
    private static func fingerprint(_ r: Responsibility, _ subject: String) -> String { "lumi|" + r.id.uuidString + "|" + StableHash.text(subject.plain) }
    /// Mails of one thread are one matter.
    private static func subject(_ item: SignalItem) -> String {
        guard item.kind == .mail else { return item.kind.rawValue + "|" + item.id }
        var title = item.title.plain.trimmed
        while let prefix = ["re:", "rv:", "fw:", "fwd:", "aw:"].first(where: title.hasPrefix) { title = String(title.dropFirst(prefix.count)).trimmed }
        return "mail|" + title + "|" + (item.from ?? "").plain
    }

    // MARK: Attention

    private func topics(_ r: Responsibility, _ items: [SignalItem]) -> [String] {
        let senders = Set(items.compactMap(\.from).map { "from:" + $0.plain.line(100) }), kinds = Set(items.map { "kind:" + $0.kind.rawValue })
        return ["resp:" + r.id.uuidString] + Array(senders.sorted().prefix(5)) + kinds.sorted()
    }
    func affinity(_ item: SignalItem, _ r: Responsibility) -> Double { item.from.map { ledger.feedback.value("from:" + $0.plain.line(100), now: host.now()) } ?? 0 }

    private func decide(_ card: FeedCard, topics: [String], deadline: Date?, requested: Bool = false, now: Date) async -> AttentionDecision {
        let presence = await host.presence()
        return Attention.decide(AttentionInput(importance: card.importance, kind: card.kind, deadline: deadline, now: now, presence: presence, quietUntil: preferences.quietHours?.end(at: now, zone: planner.zone),
                                               allowUrgentInQuiet: preferences.quietHours?.allowUrgent ?? true, level: preferences.notifications, ceiling: preferences.ceiling, interruptions: ledger.interruptions,
                                               affinity: ledger.feedback.affinity(topics, now: now), requested: requested))
    }

    /// Saves the cards of one run and decides together whether they interrupt. News about an open matter updates its card.
    func deliver(_ cards: [(card: FeedCard, topics: [String], deadline: Date?)], requested: Bool = false) async {
        guard !cards.isEmpty else { return }
        let now = host.now(), open = (try? await store.feed(state: .open, limit: 300)) ?? []
        var decided: [(FeedCard, AttentionDecision, Date?)] = []
        for (new, topics, deadline) in cards {
            var card = new
            if let same = open.first(where: { $0.fingerprint == card.fingerprint && $0.id != card.id }) {
                if same.title == card.title && same.body == card.body { continue }
                card.id = same.id
            }
            // The store refuses a card the person closed less than a day ago.
            guard (try? await store.save(card)) == true else { continue }
            ledger.remember(card.id, topics: topics)
            decided.append((card, await decide(card, topics: topics, deadline: deadline, requested: requested, now: now), deadline))
        }
        await settle(decided, now: now)
    }
    func deliver(_ card: FeedCard, topics: [String], requested: Bool = false) async { await deliver([(card, topics, nil)], requested: requested) }

    /// Carries out decisions; several interruptions at once become one that counts the others.
    private func settle(_ decided: [(card: FeedCard, decision: AttentionDecision, deadline: Date?)], now: Date) async {
        guard !decided.isEmpty else { return }
        var loud: [(card: FeedCard, sound: Bool)] = []
        for (card, decision, deadline) in decided {
            ledger.held.removeAll { $0.card == card.id }
            switch decision.delivery {
            case .interrupt(let sound): loud.append((card, sound))
            case .digest: ledger.held.append(HeldCard(card: card.id, deadline: deadline, reconsider: decision.reconsider, ready: [.quietHours, .busy, .away, .tooSoon].contains(decision.reason)))
            case .silent: break
            }
            publish(.card(card, decision))
        }
        if ledger.held.count > 200 { ledger.held.removeFirst(ledger.held.count - 200) }
        if var top = loud.max(by: { $0.card.importance < $1.card.importance }) {
            if loud.count > 1 { top.card.body = (top.card.body.isEmpty ? "" : top.card.body + "\n") + (loud.count == 2 ? L("Y otro asunto más en Lumi.") : LF("Y %@ asuntos más en Lumi.", String(loud.count - 1))) }
            if top.card.kind != .brief { ledger.interruptions.append(now) }
            await host.notify(top.card, sound: loud.contains { $0.sound })
            await audit.append(AuditEvent(date: now, action: "lumi.notify", actor: "lumi", target: top.card.id.uuidString, outcome: "shown", detail: ["kind": top.card.kind.rawValue, "cards": String(loud.count)]))
        }
        try? await saveLedger()
    }

    /// Cards that waited for a better moment: their time has come, or the person is back.
    func reconsider(_ now: Date, everything: Bool) async -> [Wake] {
        let due = ledger.held.filter { ($0.reconsider ?? .distantFuture) <= now || everything && $0.ready }
        if !due.isEmpty {
            let open = Dictionary(((try? await store.feed(state: .open, limit: 300)) ?? []).map { ($0.id, $0) }, uniquingKeysWith: { $1 })
            var decided: [(FeedCard, AttentionDecision, Date?)] = []
            for held in due {
                ledger.held.removeAll { $0.card == held.card }
                guard let card = open[held.card] else { continue }
                decided.append((card, await decide(card, topics: ledger.topics[card.id] ?? [], deadline: held.deadline, now: now), held.deadline))
            }
            await settle(decided, now: now)
        }
        return ledger.held.compactMap { $0.reconsider.map { Wake(date: $0, tolerance: 60) } }
    }

    // MARK: Briefs

    /// Writes the brief now and leaves it in the feed. nil when there is nothing worth saying.
    @discardableResult public func brief(_ kind: BriefKind) async throws -> FeedCard? {
        try await load()
        policy = await gate.managed()
        guard policy.allowLumi != false else { throw AsterError(.blockedByPolicy, L("Tu organización no permite usar Lumi.")) }
        return try await brief(kind, requested: true)
    }

    private func brief(_ kind: BriefKind, requested: Bool) async throws -> FeedCard? {
        let now = host.now()
        var m = Briefing.Material()
        if preferences.signals.contains(.calendar) { for source in sources where source.kind == .calendar { m.events += (try? await source.items(since: now)) ?? [] } }
        m.tasks = try await store.tasks(project: nil, includeDone: false)
        let open = try await store.feed(state: .open, limit: 300), waiting = Set(ledger.held.map(\.card)), since = ledger.lastBrief ?? now.addingTimeInterval(-86_400)
        m.decisions = open.filter { $0.kind == .decision }; m.waiting = open.filter { waiting.contains($0.id) && $0.kind != .brief }
        m.runs = try await store.runs(feature: "lumi", limit: 50, before: nil).filter { $0.started >= since }
        m.quietChecks = ledger.quietChecks
        guard let card = Briefing.card(kind, m, name: preferences.name, now: now, zone: planner.zone) else { return nil }
        // Told now; only a date that gets close can bring one back.
        ledger.held.removeAll { $0.deadline == nil || $0.reconsider == nil }
        ledger.lastBrief = now; ledger.quietChecks = 0
        await deliver(card, topics: ["kind:brief"], requested: requested)
        return card
    }

    /// Sends a brief that is due and returns when the next ones are.
    func briefs(_ now: Date) async -> [Wake] {
        var wakes: [Wake] = []
        for (kind, time, window) in [(BriefKind.morning, preferences.morningBrief, 4 * 3600.0), (.evening, preferences.eveningBrief, 3 * 3600.0)] {
            guard let time else { continue }
            let day = civil.moment(now).day
            for d in day...day + 7 where time.weekdays.isEmpty || time.weekdays.contains(CivilTime.weekday(d)) {
                let date = civil.date(day: d, minute: time.minute)
                if date > now { wakes.append(Wake(date: date, tolerance: 120)); break }
                // Nobody is there: it goes out when they come back, unless it is no longer the moment.
                guard ledger.briefs[kind.rawValue] != today, now < date.addingTimeInterval(window), planner.presence != .away else { continue }
                ledger.briefs[kind.rawValue] = today
                try? await saveLedger()
                _ = try? await brief(kind, requested: false)
            }
        }
        return wakes
    }

    // MARK: Suggestions

    /// Once a day, when it is awake anyway, looks for a habit worth taking over; proposes one a week at most.
    func proposeHabit(_ now: Date) async {
        guard preferences.suggestions, planner.presence == .active, preferences.quietHours?.end(at: now, zone: planner.zone) == nil, now.timeIntervalSince(ledger.suggestion.checked ?? .distantPast) > 86_400,
              now.timeIntervalSince(ledger.suggestion.proposed ?? .distantPast) > 7 * 86_400 else { return }
        ledger.suggestion.checked = now
        let chats = (try? await store.conversations(kind: .chat, project: nil, archived: false, limit: 400, before: nil)) ?? []
        guard let habit = Suggestions.habit(in: chats, existing: Array(items.values), state: ledger.suggestion, now: now, zone: planner.zone) else { try? await saveLedger(); return }
        ledger.suggestion.proposed = now
        let card = FeedCard(kind: .suggestion, title: LF("¿Me encargo de «%@»?", habit.title), body: LF("Podría hacerlo así: %@. Lo revisas antes de crearlo.", habit.sentence),
                            actions: [.init(title: L("Revisar encargo"), prompt: LumiCommand.create(habit.sentence).text), .init(title: L("No me lo propongas más"), prompt: LumiCommand.never(habit.key).text)],
                            importance: 0.45, fingerprint: "lumi|habit|" + habit.key, created: now, why: LF("Lo has pedido %@ veces a la misma hora en las últimas semanas.", String(habit.times)))
        await deliver(card, topics: ["kind:suggestion"])
    }
}
