import AsterKit
import Foundation

/// Reads what the Codex app server sends and answers what it asks.
final class CodexEvents: Sendable {
    private struct State {
        /// Tokens of the thread so far, and those it had when the turn began.
        var spent: [String: (total: TokenUsage, before: TokenUsage)] = [:]
        var logins: [String: Latch<Result<Void, AsterError>>] = [:]
    }
    let plan: AgentPlan
    let turns: AgentTurns
    private let connection: String
    private let now: @Sendable () -> Date
    private let state = Locked(State())
    init(plan: AgentPlan, connection: String, turns: AgentTurns, now: @escaping @Sendable () -> Date) { self.plan = plan; self.connection = connection; self.turns = turns; self.now = now }

    func begin(_ thread: String) { state.withLock { let total = $0.spent[thread]?.total ?? TokenUsage(); $0.spent[thread] = (total, total) } }
    func forget(_ thread: String) { state.withLock { $0.spent[thread] = nil } }
    func closed() {
        let error = AsterError(.server, LF("«%@» se ha cerrado antes de responder. Vuelve a intentarlo.", plan.name))
        turns.failAll(error)
        for login in state.withLock({ $0.logins.values }) { login.resolve(.failure(error)) }
    }

    // MARK: Notifications

    func read(_ method: String, _ params: JSONValue) {
        let thread = params["threadId"]?.string ?? ""
        switch method {
        case "item/agentMessage/delta": turns.write(params["delta"]?.string ?? "", source: params["itemId"]?.string, to: thread)
        case "item/reasoning/summaryTextDelta": if let text = params["delta"]?.string, !text.isEmpty { turns.send(.reasoning(text), to: thread) }
        case "item/reasoning/summaryPartAdded": if params["summaryIndex"]?.int ?? 0 > 0 { turns.send(.reasoning("\n\n"), to: thread) }
        case "item/started": started(params["item"] ?? [:], thread)
        case "thread/tokenUsage/updated": usage(params.at("tokenUsage", "total"), thread)
        case "account/rateLimits/updated": if let quota = snapshot(params["rateLimits"]) { turns.broadcast(.quota(quota)) }
        case "error": if params["willRetry"] == true { turns.send(.activity(L("Se ha cortado la conexión. Reintentando…")), to: thread) }
        case "turn/completed": completed(params["turn"] ?? [:], thread)
        case "account/login/completed": login(params)
        default: break
        }
    }
    private func started(_ item: JSONValue, _ thread: String) {
        switch item["type"]?.string {
        case "commandExecution": turns.act(LF("Ejecutando %@", item["command"]?.string ?? ""), isExternal: true, in: thread)
        case "fileChange": turns.act(L("Preparando cambios en archivos"), isExternal: false, in: thread)
        case "webSearch": turns.act(L(WireText.searching), isExternal: true, in: thread)
        case "mcpToolCall", "dynamicToolCall": turns.act(LF("Usando %@", item["tool"]?.string ?? ""), isExternal: true, in: thread)
        default: break
        }
    }
    private func usage(_ total: JSONValue?, _ thread: String) {
        guard let total, let input = total["inputTokens"]?.int else { return }
        let now = TokenUsage(input: input, output: total["outputTokens"]?.int ?? 0, cachedInput: total["cachedInputTokens"]?.int ?? 0, cacheWrite: total["cacheWriteInputTokens"]?.int ?? 0)
        let before: TokenUsage? = state.withLock { $0.spent[thread]?.total = now; return $0.spent[thread]?.before }
        guard let before else { return }
        turns.send(.usage(TokenUsage(input: now.input - before.input, output: now.output - before.output, cachedInput: now.cachedInput - before.cachedInput, cacheWrite: now.cacheWrite - before.cacheWrite)), to: thread)
    }
    private func completed(_ turn: JSONValue, _ thread: String) {
        switch turn["status"]?.string {
        case "completed": turns.finish(thread, .success(.stop))
        case "interrupted": turns.finish(thread, .success(.cancelled))
        default: turns.finish(thread, .failure(explain(turn["error"] ?? [:])))
        }
    }

    // MARK: Signing in

    func waitForLogin(_ id: String, clock: any Clock<Duration>) async throws {
        let done = login(id)
        defer { state.withLock { $0.logins[id] = nil } }
        let timer = Task {
            guard (try? await clock.sleep(for: .seconds(600))) != nil else { return }
            done.resolve(.failure(AsterError(.timeout, L("El inicio de sesión ha caducado. Vuelve a empezarlo desde Aster."))))
        }
        defer { timer.cancel() }
        let cancelled = AsterError(.denied, L("Has cancelado el inicio de sesión."))
        try await withTaskCancellationHandler { await done.wait() } onCancel: { done.resolve(.failure(cancelled)) }.get()
    }
    /// Made by whoever comes first: the end may be announced before anyone waits for it.
    private func login(_ id: String) -> Latch<Result<Void, AsterError>> {
        state.withLock { if let known = $0.logins[id] { return known }; let new = Latch<Result<Void, AsterError>>(); $0.logins[id] = new; return new }
    }
    private func login(_ params: JSONValue) {
        guard let id = params["loginId"]?.string else { return }
        login(id).resolve(params["success"] == true ? .success(()) : .failure(AsterError(.unauthorized, LF("%@ no ha podido iniciar la sesión. Vuelve a intentarlo.", plan.name))))
    }

    // MARK: What Codex asks

    func answer(_ method: String, _ params: JSONValue) async throws -> JSONValue {
        let thread = params["threadId"]?.string ?? ""
        switch method {
        case "item/commandExecution/requestApproval":
            let host = params.at("networkApprovalContext", "host")?.string
            let command = params["command"]?.string ?? ""
            let lines = [command, params["cwd"]?.string.map { LF("Carpeta: %@", $0) }, host.map { LF("Conexión con: %@", $0) }, params["reason"]?.string].compactMap { $0 }.filter { !$0.isEmpty }
            let what = command.isEmpty ? LF("conectarse a %@", host ?? L("internet")) : L("ejecutar un comando")
            return await decide(plan.approval(what, detail: lines.joined(separator: "\n"), tool: "command", effect: .irreversible), thread)
        case "item/fileChange/requestApproval":
            let lines = [params["reason"]?.string, params["grantRoot"]?.string.map { LF("Carpeta: %@", $0) }].compactMap { $0 }
            return await decide(plan.approval(L("cambiar archivos"), detail: lines.isEmpty ? L("El agente no ha dado más detalles.") : lines.joined(separator: "\n"), tool: "files", effect: .writeExternal), thread)
        // Wider permissions for the rest of the turn would escape the one-by-one approval.
        case "item/permissions/requestApproval": return ["permissions": [:]]
        case "item/tool/requestUserInput": return ["answers": [:]]
        case "mcpServer/elicitation/request": return ["action": "decline", "content": nil]
        default: throw RPCError.methodNotFound(method)
        }
    }
    private func decide(_ request: ApprovalRequest, _ thread: String) async -> JSONValue {
        switch await turns.ask(request, in: thread) {
        case nil: ["decision": "cancel"]
        case .deny?: ["decision": "decline"]
        case .allowOnce?, .allowAlways?: ["decision": "accept"]
        }
    }

    // MARK: Limits and errors

    func snapshot(_ limits: JSONValue?) -> QuotaSnapshot? {
        let windows = ["primary", "secondary"].compactMap { key -> QuotaWindow? in
            guard let window = limits?[key], let used = window["usedPercent"]?.number else { return nil }
            return QuotaWindow(label: Self.label(minutes: window["windowDurationMins"]?.int), used: min(1, max(0, used / 100)), resets: window["resetsAt"]?.number.map(Date.init(timeIntervalSince1970:)))
        }
        guard !windows.isEmpty else { return nil }
        return QuotaSnapshot(provider: connection, plan: limits?["planType"]?.string.map(Self.planName), windows: windows, date: now())
    }
    private static func label(minutes: Int?) -> String {
        switch minutes {
        case nil: L("Límite")
        case 10_080?: L("Semana")
        case let minutes? where minutes % 1440 == 0: LF("%@ días", String(minutes / 1440))
        case let minutes? where minutes % 60 == 0: LF("%@ h", String(minutes / 60))
        case let minutes?: LF("%@ min", String(minutes))
        }
    }
    static func planName(_ type: String) -> String { type.split(separator: "_").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ") }

    func explain(_ error: any Error) -> any Error {
        guard let problem = error as? RPCError else { return error }
        if problem.message.lowercased().contains("authentication required") { return plan.signedOut }
        if problem.code == -32001 { return AsterError(.rateLimited, LF("%@ recibe demasiadas peticiones tuyas ahora. Espera un momento y vuelve a intentarlo.", plan.name)) }
        return AsterError(.server, LF("%@ no ha podido responder: %@", plan.name, String(problem.message.prefix(300))))
    }
    private func explain(_ error: JSONValue) -> AsterError {
        let info = error["codexErrorInfo"], code = info?.string ?? info?.object?.keys.first ?? "", message = String((error["message"]?.string ?? "").prefix(300))
        switch code {
        case "usageLimitExceeded", "sessionBudgetExceeded", "apiKeySpendLimitExceeded", "projectSpendLimitExceeded", "organizationSpendLimitExceeded", "gatewaySpendLimitExceeded":
            return AsterError(.quotaExceeded, LF("Has llegado al límite de tu plan en %@. Espera a que se renueve o elige otro modelo.", plan.name))
        case "rateLimitExceeded": return AsterError(.rateLimited, LF("%@ recibe demasiadas peticiones tuyas ahora. Espera un momento y vuelve a intentarlo.", plan.name))
        case "contextWindowExceeded": return AsterError(.contextTooLong, L("La conversación no cabe en este modelo. Empieza una nueva o quita archivos."))
        case "unauthorized": return plan.signedOut
        case "modelNotFound": return AsterError(.modelUnavailable, LF("%@ no ofrece este modelo a tu cuenta. Elige otro en el selector de modelos.", plan.name))
        case "cyberPolicy", "bioPolicy", "misalignmentPolicyViolation": return AsterError(.refused, L("El modelo se negó a responder por sus normas de uso. Reformula la petición o prueba otro modelo."))
        case "badRequest": return AsterError(.invalidInput, LF("%@ rechazó la petición: %@", plan.name, message))
        default:
            if info?[code]?["httpStatusCode"]?.int == 401 { return plan.signedOut }
            return AsterError(.server, LF("%@ no ha podido responder: %@", plan.name, message))
        }
    }
}
