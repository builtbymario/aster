import AsterKit
import Foundation

/// The only way from Aster to a model: chooses the connection, checks policy and budget, retries,
/// falls back and records what each request cost.
public final class ModelRouter: ModelRouting {
    /// What the person decides about spending.
    public struct Settings: Sendable, Codable, Hashable {
        /// US dollars. The company's limit, when lower, wins.
        public var monthlyBudgetUSD: Double?
        /// When a plan runs out, go on with an API key that costs money.
        public var allowsPaidFallback: Bool
        public init(monthlyBudgetUSD: Double? = nil, allowsPaidFallback: Bool = false) { self.monthlyBudgetUSD = monthlyBudgetUSD; self.allowsPaidFallback = allowsPaidFallback }
    }

    public let catalog: ModelCatalog
    private let connections: ConnectionStore
    private let storage: ModelStorage
    private let gate: any PolicyGate
    private let audit: any AuditLog
    private let time: RouterTime
    private let slots = RequestSlots()
    private let breaker = CircuitBreaker()
    private let ledger: BudgetLedger
    private let quotas = Locked<[String: QuotaSnapshot]>([:])
    private let quotaBroadcast = Broadcast<[String: QuotaSnapshot]>()
    private static let settingsKey = "ai.router.settings"
    private static let attempts = 3
    /// Longest pause worth making a person wait for.
    private static let patience: TimeInterval = 20

    public convenience init(catalog: ModelCatalog, connections: ConnectionStore, gate: any PolicyGate, audit: any AuditLog = NoAuditLog()) {
        self.init(catalog: catalog, connections: connections, gate: gate, audit: audit, time: RouterTime())
    }
    init(catalog: ModelCatalog, connections: ConnectionStore, gate: any PolicyGate, audit: any AuditLog, time: RouterTime) {
        self.catalog = catalog; self.connections = connections; storage = connections.storage; self.gate = gate; self.audit = audit; self.time = time
        ledger = BudgetLedger(storage: connections.storage)
    }

    // MARK: Settings, spending and quotas

    public func settings() async -> Settings { (try? await storage.value(Settings.self, for: Self.settingsKey)) ?? Settings() }
    public func save(_ settings: Settings) async throws { try await storage.set(settings, for: Self.settingsKey) }
    /// US dollars this month, as far as prices are known.
    public func spentThisMonth() async throws -> Double { try await ledger.total(now: time.now()) }
    /// What each connection last said is left, by connection id.
    public var latestQuotas: [String: QuotaSnapshot] { quotas.current }
    public func quotaChanges() -> AsyncStream<[String: QuotaSnapshot]> { quotaBroadcast.stream() }
    /// Asks a connection what is left. nil when it does not say.
    @discardableResult public func refreshQuota(_ connection: String) async throws -> QuotaSnapshot? {
        guard let snapshot = try await connections.provider(connection).quota() else { return nil }
        publish(snapshot, for: connection)
        return quotas.current[connection]
    }
    private func publish(_ new: QuotaSnapshot, for connection: String) {
        let all = quotas.withLock { all in
            var merged = new
            if let old = all[connection] {
                // Rate limits come in every answer; plan and balance, only when asked.
                merged.plan = new.plan ?? old.plan
                merged.balance = new.balance ?? old.balance
                merged.windows = new.windows + old.windows.filter { window in !new.windows.contains { $0.label == window.label } && (window.resets ?? .distantFuture) > new.date }
            }
            all[connection] = merged
            return all
        }
        quotaBroadcast.send(all)
    }

    // MARK: ModelRouting

    public func info(for ref: ModelRef) async -> ModelInfo? { await catalog.record(ref)?.info }
    public func kind(of ref: ModelRef) async -> ConnectionKind? {
        guard let provider = try? await connections.provider(ref.provider) else { return nil }
        return Self.kind(provider, await catalog.record(ref))
    }
    /// A cloud model behind a local server leaves this Mac like any other.
    private static func kind(_ provider: any ModelProvider, _ record: ModelRecord?) -> ConnectionKind {
        provider.kind == .local && record?.traits.contains("remote") == true ? .apiKey : provider.kind
    }
    public func resolve(_ route: ModelRoute) async throws -> ModelRef {
        try await targets(for: route, request: nil, context: UsageContext(feature: "system"))[0].ref
    }

    public func stream(_ request: ModelRequest, using route: ModelRoute, context: UsageContext) -> AsyncThrowingStream<ModelEvent, Error> {
        AsyncThrowingStream { continuation in
            let work = Task {
                do { try await run(request, route, context) { continuation.yield($0) }; continuation.finish() } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }

    // MARK: Choosing

    private struct Target: Sendable {
        var ref: ModelRef
        var provider: any ModelProvider
        var kind: ConnectionKind
        var record: ModelRecord?
        var connection: Connection
        var name: String { LF("%@ de «%@»", record?.info.name ?? ref.model, connection.name) }
    }

    /// The model to use and, after it, the ones that may replace it.
    private func targets(for route: ModelRoute, request: ModelRequest?, context: UsageContext) async throws -> [Target] {
        var found: [Target] = [], refusal: AsterError?
        func consider(_ ref: ModelRef) async throws {
            let target = try await target(ref)
            if let reason = await refused(target, context) { if refusal == nil { refusal = reason }; return }
            found.append(target)
        }
        switch route {
        case .exact(let ref):
            try await consider(ref)
            if let refusal { throw refusal }
            for other in await catalog.equivalents(of: ref) { try? await consider(other) }
        case .automatic(let tier):
            let picks = await catalog.picks(for: tier)
            for pick in picks {
                // One per connection is enough to fall back; the first must be able to do the work.
                guard found.count < 4 else { break }
                if found.contains(where: { $0.ref.provider == pick.ref.provider }) { continue }
                if !pick.isChosen, let request, await !canDo(request, pick.ref) { continue }
                do { try await consider(pick.ref) } catch let error as AsterError { if refusal == nil { refusal = error } }
            }
            if found.isEmpty, refusal == nil, let first = picks.first { try await consider(first.ref) }
        }
        guard let first = found.first else {
            throw refusal ?? AsterError(.notConfigured, route == .automatic(.onDevice) ? L("No hay ningún modelo en este Mac. Activa Apple Intelligence o instala Ollama y conéctalo en Ajustes › Modelos y planes.")
                                        : L("No hay ningún modelo conectado. Añade una conexión en Ajustes › Modelos y planes."))
        }
        let paid = await settings().allowsPaidFallback
        return [first] + found.dropFirst().filter { Self.mayReplace(first.kind, with: $0.kind, paid: paid) }
    }
    private func target(_ ref: ModelRef) async throws -> Target {
        guard let connection = try await connections.connection(ref.provider) else { throw AsterError(.notConfigured, LF("La conexión del modelo %@ ya no existe. Elige otro modelo.", ref.model)) }
        let provider = try await connections.provider(ref.provider), record = await catalog.record(ref)
        return Target(ref: ref, provider: provider, kind: Self.kind(provider, record), record: record, connection: connection)
    }
    private func canDo(_ request: ModelRequest, _ ref: ModelRef) async -> Bool {
        guard let record = await catalog.record(ref), record.isDescribed else { return true }
        let needsVision = request.messages.contains { $0.parts.contains { if case .image = $0 { return true }; return false } }
        return (request.tools.isEmpty || record.info.capabilities.contains(.tools)) && (!needsVision || record.info.capabilities.contains(.vision))
    }
    private func refused(_ target: Target, _ context: UsageContext) async -> AsterError? {
        if let reason = await gate.refusal(model: target.ref, vendor: connections.factory.vendor(for: target.connection), kind: target.kind) {
            await audit.append(AuditEvent(date: time.now(), action: "policy.block", actor: "aster", target: target.ref.description, outcome: "blocked", detail: ["feature": context.feature]))
            return AsterError(.blockedByPolicy, reason)
        }
        return target.provider.refusal(for: context).map { AsterError(.denied, $0) }
    }
    /// Data never goes somewhere less private, nor money gets spent, because something failed.
    private static func mayReplace(_ kind: ConnectionKind, with other: ConnectionKind, paid: Bool) -> Bool {
        switch kind {
        case .local, .onDevice: other == .local || other == .onDevice
        case .hub: other == .hub
        case .plan: other == .plan || (paid && other == .apiKey)
        case .apiKey: other == .apiKey || other == .plan
        }
    }

    // MARK: One request

    /// How far the person's answer has got.
    private struct Progress { var hasBegun = false }

    private func run(_ request: ModelRequest, _ route: ModelRoute, _ context: UsageContext, _ emit: (ModelEvent) -> Void) async throws {
        let targets = try await targets(for: route, request: request, context: context)
        var progress = Progress(), last: AsterError?
        connections: for (index, target) in targets.enumerated() {
            if index > 0 { emit(.activity(LF("Sigo con %@", target.name))) }
            for attempt in 1...Self.attempts {
                switch breaker.enter(target.ref.provider, now: time.now()) {
                case .ready: break
                case .paused(let wait) where wait <= Self.patience && index == targets.count - 1: try await time.sleep(wait + time.random() * 0.5)
                case .paused(let wait):
                    last = last ?? AsterError(.rateLimited, LF("«%@» recibe demasiadas peticiones tuyas ahora. Espera un momento y vuelve a intentarlo.", target.connection.name), retryAfter: wait)
                    continue connections
                case .broken(let wait):
                    last = last ?? AsterError(.server, LF("«%@» está fallando. Vuelve a intentarlo dentro de un momento o elige otro modelo.", target.connection.name), retryAfter: wait)
                    continue connections
                }
                do { return try await perform(request, target, context, &progress, emit) } catch let error as AsterError {
                    last = error
                    // Once something is on screen, starting again would repeat it.
                    if progress.hasBegun || !Self.isAboutConnection(error) { throw error }
                    guard error.isTransient, attempt < Self.attempts, let pause = pause(after: error, attempt: attempt) else { break }
                    if pause > 2 { emit(.activity(LF("«%@» está ocupado. Lo intento otra vez en %@ s.", target.connection.name, String(Int(pause.rounded(.up)))))) }
                    try await time.sleep(pause)
                }
            }
        }
        throw last ?? AsterError(.internalError, L("No se pudo hacer la petición. Vuelve a intentarlo."))
    }
    /// Whether another connection could do better. A prompt that is too long or refused fails everywhere.
    private static func isAboutConnection(_ error: AsterError) -> Bool {
        error.isTransient || [.quotaExceeded, .unauthorized, .modelUnavailable, .notConfigured].contains(error.code)
    }
    /// Seconds before trying again; nil when it is not worth waiting.
    private func pause(after error: AsterError, attempt: Int) -> TimeInterval? {
        // Everyone who was refused together must not come back together.
        let spread = time.random()
        if let wait = error.retryAfter { return wait <= Self.patience ? wait + spread * 0.5 : nil }
        return 0.5 * pow(2, Double(attempt - 1)) * (0.5 + spread)
    }

    private func perform(_ request: ModelRequest, _ target: Target, _ context: UsageContext, _ progress: inout Progress, _ emit: (ModelEvent) -> Void) async throws {
        let connection = target.ref.provider
        let reserved: Double
        do {
            reserved = try await reserve(request, target)
            do { try await slots.acquire(connection, limit: Self.limit(target.kind)) } catch { await ledger.settle(reserved: reserved, cost: 0); throw error }
        } catch { breaker.abandoned(connection); throw error }
        defer { slots.release(connection) }

        var request = request
        request.model = target.ref.model
        var usage: TokenUsage?, written = 0, firstToken: Double?, failure: (any Error)?, isFinished = false
        let clock = ContinuousClock(), start = clock.now, date = time.now()
        do {
            let events = RequestScope.$context.withValue(context) { target.provider.stream(request) }
            for try await event in events {
                switch event {
                case .usage(let latest): usage = latest
                case .quota(let snapshot): publish(snapshot, for: connection)
                case .activity: break
                case .finished: isFinished = true
                default:
                    if firstToken == nil { firstToken = (clock.now - start).milliseconds; progress.hasBegun = true }
                    if case .text(let text) = event { written += text.utf8.count } else if case .toolCallDelta(_, let json) = event { written += json.utf8.count }
                }
                emit(event)
            }
            // Cancelling ends the stream without an error.
            try Task.checkCancellation()
            if !isFinished { throw AsterError(.network, L("La respuesta se cortó antes de terminar. Vuelve a intentarlo.")) }
        } catch { failure = error }

        if var known = usage, known.output == 0, written > 0 { known.output = written / 4; usage = known }
        if usage == nil, written > 0 { usage = TokenUsage(input: TokenEstimate.input(request), output: written / 4) }
        let error = failure.map { $0 is CancellationError || Task.isCancelled ? nil : $0 as? AsterError ?? AsterError(.internalError, LF("%@ falló sin explicar por qué. Vuelve a intentarlo.", target.name)) }
        switch error {
        case nil: breaker.succeeded(connection)
        case .some(nil): breaker.abandoned(connection)
        case .some(let error?): breaker.failed(connection, error, now: time.now())
        }
        let outcome = switch error { case nil: "ok"; case .some(nil): "cancelled"; case .some(let error?): error.code.rawValue }
        let record = UsageRecord(date: date, ref: target.ref, context: context, usage: usage ?? TokenUsage(), cost: Self.cost(usage, target), firstTokenMS: firstToken, totalMS: (clock.now - start).milliseconds)
        // What was spent counts even when the person stopped the answer: this must not be cancelled with it.
        await Task { [ledger, storage, audit] in
            await ledger.settle(reserved: reserved, cost: record.cost ?? 0)
            if usage != nil || failure == nil { try? await storage.record(record) }
            await audit.append(AuditEvent(date: date, action: "model.request", actor: "aster", target: target.ref.description, outcome: outcome,
                                          detail: ["feature": context.feature, "input": String(record.usage.input), "output": String(record.usage.output)]))
        }.value
        if let error { throw error ?? CancellationError() }
    }

    private static func limit(_ kind: ConnectionKind) -> Int { switch kind { case .apiKey, .hub: 8; case .plan, .local: 2; case .onDevice: 1 } }
    private static func cost(_ usage: TokenUsage?, _ target: Target) -> Double? {
        guard target.kind == .apiKey || target.kind == .hub, let usage else { return nil }
        return target.record?.cost(usage)
    }

    /// Sets aside what the request may cost. Returns 0 when there is nothing to limit.
    private func reserve(_ request: ModelRequest, _ target: Target) async throws -> Double {
        guard target.kind == .apiKey || target.kind == .hub else { return 0 }
        let company = await gate.managed().monthlyBudgetUSD, own = await settings().monthlyBudgetUSD
        guard let limit = [company, own].compactMap({ $0 }).min() else { return 0 }
        let expected = TokenUsage(input: TokenEstimate.input(request), output: min(request.maxOutputTokens ?? 1500, 1500))
        guard let estimate = target.record?.cost(expected) else {
            // Without a price the company's limit could not be kept.
            guard company == nil else { throw AsterError(.budgetExceeded, LF("No se conoce el precio de %@ y tu organización limita el gasto. Elige otro modelo.", target.name)) }
            return 0
        }
        guard try await ledger.reserve(estimate, limit: limit, now: time.now()) else {
            throw AsterError(.budgetExceeded, company == limit ? L("Se alcanzó el presupuesto mensual que fijó tu organización. Usa un modelo local o consulta a quien la administra.")
                             : L("Se alcanzó tu presupuesto mensual. Súbelo en Ajustes › Modelos y planes o usa un modelo local."))
        }
        return estimate
    }
}
