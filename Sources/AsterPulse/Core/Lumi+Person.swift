import AsterKit
import Foundation

extension Lumi {
    // MARK: Cards

    /// Does what a card's button says. Lumi's own buttons act here; the others become a request in the card's conversation.
    @discardableResult public func perform(_ action: FeedCard.Action, on card: UUID) async throws -> LumiOutcome {
        try await load()
        policy = await gate.managed()
        guard policy.allowLumi != false else { throw AsterError(.blockedByPolicy, L("Tu organización no permite usar Lumi.")) }
        // Only what the saved card offers: nothing outside can invent a button.
        guard var saved = try await store.feed(state: nil, limit: 1000).first(where: { $0.id == card }), saved.actions.contains(action) else { throw AsterError(.notFound, L("Esa tarjeta ya no está.")) }
        guard active[card] == nil else { return .started }
        var outcome = LumiOutcome.done
        saved.state = .done
        switch LumiCommand(action.prompt) {
        case .run(let id)?:
            if items[id] == nil { await reload() }
            guard items[id] != nil else { throw AsterError(.notFound, L("Ese encargo ya no existe.")) }
            guard await affordable(0) else { throw AsterError(.budgetExceeded, budgetText) }
            begin(id, manual: true); outcome = .started
        case .create(let sentence)?: outcome = .review(try await draft(from: sentence))
        case .never(let key)?: ledger.suggestion.never.insert(key); saved.state = .dismissed; try await saveLedger()
        case nil:
            guard await affordable(0) else { throw AsterError(.budgetExceeded, budgetText) }
            try await request(action, on: saved); outcome = .started
        }
        _ = try await store.save(saved)
        ledger.held.removeAll { $0.card == card }
        return outcome
    }

    private func request(_ action: FeedCard.Action, on card: FeedCard) async throws {
        let now = host.now(), owner = card.responsibility.flatMap { items[$0] }
        var conversation: Conversation
        if let id = card.conversation, let own = try await store.conversation(id) { conversation = own } else {
            conversation = Conversation(kind: .lumi, title: card.title, project: owner?.project, created: now, updated: now)
        }
        // The card and its button may repeat what others wrote, so outside actions ask again here.
        conversation.exposed = true
        let shown = "The person tapped \"" + action.title + "\" on this card:\n" + SignalDigest.external(card.title + "\n" + card.body)
        try await store.save(conversation)
        let level = min(max(owner.map(autonomy) ?? .ask, .ask), policy.maximumAutonomy ?? .act)
        let turn = AgentTurn(conversation: conversation.id, message: ChatMessage(role: .user, parts: [.text(action.prompt), .note(shown)], date: now), route: owner?.route ?? .automatic(.balanced),
                             instructions: Work.companion(preferences, context: ""), webSearch: preferences.signals.contains(.web), feature: "lumi", autonomy: level, request: action.title,
                             ceiling: preferences.dailyBudget.map { RunCeiling(usd: max(0.01, $0 - ledger.spent)) })
        let record = RunRecord(feature: "lumi", title: action.title, started: now, conversation: conversation.id, responsibility: card.responsibility)
        try await store.save(record)
        active[card.id] = Active(run: record.id, planned: now, conversation: conversation.id, background: false, limit: now.addingTimeInterval(Double(preferences.maximumRunMinutes) * 60))
        active[card.id]?.task = Task { await self.carry(turn, record, card) }
        publish(.started(record)); await tick()
    }

    private func carry(_ turn: AgentTurn, _ start: RunRecord, _ card: FeedCard) async -> RunRecord {
        var record = start
        let result = await follow(turn, key: card.id, title: record.title)
        if let cost = result.cost { ledger.spent += cost }
        record.steps = result.steps; record.status = result.status; record.ended = host.now()
        record.summary = result.error?.message ?? result.answer?.text.line(300) ?? ""
        try? await store.save(record)
        let done = result.status == .completed
        if done || result.status == .failed {
            await deliver(FeedCard(kind: .update, title: LF(done ? "Hecho: %@" : "Sin terminar: %@", card.title.line(70)), body: result.error?.message ?? (result.answer?.text ?? "").block(600), importance: 0.7, responsibility: card.responsibility,
                                   conversation: turn.conversation, sources: result.citations, fingerprint: "lumi|asked|" + record.id.uuidString, created: host.now(), why: LF("Pulsaste «%@».", start.title)), topics: [])
        }
        await audit.append(AuditEvent(date: host.now(), action: "lumi.run", actor: "user", target: card.id.uuidString, outcome: record.status.rawValue, detail: ["steps": String(record.steps.count)]))
        await ended(card.id, record)
        return record
    }

    /// Cards that the company's Hub made. They interrupt by the same rules as Lumi's own; with Lumi off here they only wait in the feed.
    public func receive(_ cards: [FeedCard]) async {
        guard (try? await load()) != nil else { return }
        guard preferences.enabled else { for card in cards { _ = try? await store.save(card) }; return }
        await deliver(cards.map { card in (card, ["kind:web"] + (card.responsibility.map { ["resp:" + $0.uuidString] } ?? []), nil) })
    }

    /// Teaches Lumi what is worth an interruption.
    public func feedback(_ card: UUID, _ value: LumiFeedback) async throws {
        try await load()
        let now = host.now()
        if let topics = ledger.topics[card] { ledger.feedback.add(value, keys: topics, now: now) }
        ledger.held.removeAll { $0.card == card }
        try await saveLedger()
        guard value != .useful, var saved = try await store.feed(state: nil, limit: 1000).first(where: { $0.id == card }) else { return }
        saved.state = .dismissed
        _ = try await store.save(saved)
    }

    // MARK: Conversation

    /// The one continuous conversation with Lumi.
    public func homeConversation() async throws -> Conversation {
        try await load()
        if let id = ledger.home, let home = try await store.conversation(id) { return home }
        let now = host.now(), home = Conversation(kind: .lumi, title: preferences.name, created: now, updated: now, pinned: true)
        try await store.save(home)
        ledger.home = home.id
        try await saveLedger()
        return home
    }

    /// The turn that sends the person's message to Lumi, with who it is and what it is looking after.
    public func turn(for message: ChatMessage, route: ModelRoute? = nil, effort: Effort? = nil) async throws -> AgentTurn {
        var home = try await homeConversation(), message = message
        if items.isEmpty { await reload() }
        let now = host.now()
        let work = items.values.filter(\.enabled).sorted { $0.created < $1.created }.prefix(30).map { r in "- " + r.title.line(80) + (r.nextRun.map { " (next: " + civil.key($0) + " " + CivilTime.clock(civil.moment($0).minute) + ")" } ?? "") }
        let cards = try await store.feed(state: .open, limit: 8).filter { now.timeIntervalSince($0.created) < 3 * 86_400 }
        if !cards.isEmpty {
            // Cards may repeat what others wrote.
            message.parts.append(.note("Your recent cards:\n" + SignalDigest.external(cards.map { "- " + $0.title + ($0.body.isEmpty ? "" : ": " + $0.body.line(200)) }.joined(separator: "\n"))))
            if !home.exposed { home.exposed = true; try await store.save(home) }
        }
        return AgentTurn(conversation: home.id, message: message, route: route ?? home.route, effort: effort ?? home.effort,
                         instructions: Work.companion(preferences, context: work.isEmpty ? "" : "What you look after:\n" + work.joined(separator: "\n")), webSearch: preferences.signals.contains(.web), feature: "lumi", request: message.text)
    }

    // MARK: New responsibilities

    /// A responsibility made from a sentence, to review and save. Common schedules and events are read here
    /// without a model; only the rest asks the fast one.
    public func draft(from sentence: String) async throws -> Responsibility {
        try await load()
        policy = await gate.managed()
        guard policy.allowLumi != false else { throw AsterError(.blockedByPolicy, L("Tu organización no permite usar Lumi.")) }
        let text = sentence.block(2000), now = host.now(), zone = host.timeZone(), maximum = policy.maximumAutonomy ?? .act
        guard !text.isEmpty else { throw AsterError(.invalidInput, L("Escribe qué quieres que cuide.")) }
        if let ready = SentenceParser.parse(text, now: now, zone: zone, maximum: maximum) { return ready }
        let route = ModelRoute.automatic(.fast), ref = try await router.resolve(route)
        let hidden = await gate.redact(text)
        var request = DraftModel.request(hidden.text, now: now, zone: zone, language: Localization.language)
        request.model = ref.model
        var answer = "", usage: TokenUsage?
        for try await event in router.stream(request, using: route, context: UsageContext(feature: "lumi")) {
            if case .text(let t) = event { answer += t } else if case .usage(let u) = event { usage = u }
        }
        if let usage, let price = await router.info(for: ref)?.pricing { ledger.spent += usage.cost(price) }
        return try DraftModel.parse(hidden.restore(answer), sentence: text, now: now, zone: zone, maximum: maximum)
    }
}
