import AsterKit
import Foundation

/// A client of the Agent Client Protocol, version 1 (agentclientprotocol.com, checked 2026-12-31).
/// It offers the agent no files and no terminal of its own: what the agent does, it does with its
/// tools and after asking.
final class ACPLink: AgentLink {
    static let defaultModel = "default"
    private static let version = 1
    private static let signedOut = -32000

    let id = UUID()
    private let plan: AgentPlan
    private let connection: String
    private let folder: String
    private let rpc: JSONRPCProcess
    private let turns: AgentTurns
    private let agent: JSONValue
    private let clock: any Clock<Duration>
    private let sessions = Locked<[String: ACPSession]>([:])
    /// For agents that cannot take instructions apart: they go before the first message.
    private let preambles = Locked<[String: String]>([:])

    static func start(_ plan: AgentPlan, connection: String, launch: ProcessLaunch, configuration: PlanConfiguration, closed: @escaping @Sendable () -> Void) async throws -> ACPLink {
        let turns = AgentTurns(approve: configuration.approve)
        let rpc = try JSONRPCProcess(launch, options: .init(name: plan.name, clock: configuration.time.clock), handlers: .init(
            notification: { method, params in if method == "session/update" { read(params, turns) } },
            request: { method, params in
                guard method == "session/request_permission" else { throw RPCError.methodNotFound(method) }
                return await permission(params, plan, turns)
            }, closed: closed))
        do {
            let agent = try await rpc.request("initialize", [
                "protocolVersion": .int(version), "clientInfo": ["name": .string(configuration.appName.lowercased()), "title": .string(configuration.appName), "version": .string(configuration.appVersion)],
                "clientCapabilities": ["fs": ["readTextFile": false, "writeTextFile": false], "terminal": false, "auth": ["terminal": true]],
            ])
            guard agent["protocolVersion"]?.int == version else { throw AsterError(.unsupported, LF("Esta versión de %@ no se entiende con Aster. Actualiza las dos apps.", plan.name)) }
            let link = ACPLink(plan, connection, launch.directory ?? "/", rpc, turns, agent, configuration.time.clock)
            if let method = plan.savedSignIn, link.methods.contains(method) { _ = try await rpc.request("authenticate", ["methodId": .string(method), "_meta": ["headless": true]]) }
            return link
        } catch {
            rpc.stop()
            throw explain(error, plan)
        }
    }
    private init(_ plan: AgentPlan, _ connection: String, _ folder: String, _ rpc: JSONRPCProcess, _ turns: AgentTurns, _ agent: JSONValue, _ clock: any Clock<Duration>) {
        self.plan = plan; self.connection = connection; self.folder = folder; self.rpc = rpc; self.turns = turns; self.agent = agent; self.clock = clock
    }
    func stop() { rpc.stop() }

    private var methods: [String] { (agent["authMethods"]?.array ?? []).compactMap { $0["id"]?.string } }
    private func can(_ session: String) -> Bool { agent.at("agentCapabilities", "sessionCapabilities", session)?.object != nil }
    private func reads(_ kind: String) -> Bool { agent.at("agentCapabilities", "promptCapabilities", kind) == true }
    private func call(_ method: String, _ params: JSONValue, timeout: Duration? = .seconds(120)) async throws -> JSONValue {
        do { return try await rpc.request(method, params, timeout: timeout) } catch { throw Self.explain(error, plan) }
    }

    // MARK: Account and models

    func account() async throws -> AgentAccount {
        // The protocol has no other way to know: a session cannot start without an account.
        close(try await session(instructions: "").id)
        return AgentAccount()
    }
    func signIn() async throws {
        guard case .method(let method) = plan.signIn, methods.contains(method) else { throw AsterError(.unsupported, LF("%@ no permite iniciar sesión desde otra app. Ábrelo una vez y entra en tu cuenta.", plan.name)) }
        // The person may take minutes in the browser.
        _ = try await call("authenticate", ["methodId": .string(method)], timeout: .seconds(600))
    }
    func quota() async throws -> QuotaSnapshot? { nil }

    func models() async throws -> [ModelRecord] {
        let session = try await session(instructions: "")
        defer { close(session.id) }
        var capabilities: ModelCapabilities = [.webSearch]
        if reads("image") { capabilities.insert(.vision) }
        if reads("embeddedContext") { capabilities.insert(.files) }
        if session.effort != nil { capabilities.insert(.reasoning) }
        let choices = session.model?.choices ?? [.init(value: Self.defaultModel, name: plan.name)]
        return choices.map { choice in
            ModelRecord(ModelInfo(ref: ModelRef(provider: connection, model: choice.value), name: choice.name, capabilities: capabilities), wireEfforts: session.effort?.choices.map(\.value) ?? [])
        }
    }

    // MARK: Sessions

    func open(_ setup: AgentSetup) async throws -> String {
        var session = try await session(instructions: setup.instructions)
        do {
            if let model = session.model, setup.model != model.current, setup.model != Self.defaultModel {
                guard model.choices.contains(where: { $0.value == setup.model }) else {
                    throw AsterError(.modelUnavailable, LF("%@ ya no ofrece el modelo %@. Elige otro en el selector de modelos.", plan.name, setup.model))
                }
                try await choose(setup.model, model.setter, &session)
            }
            sessions.withLock { $0[session.id] = session }
            return session.id
        } catch { close(session.id); throw error }
    }
    private func session(instructions: String) async throws -> ACPSession {
        var params: JSONValue = ["cwd": .string(folder), "mcpServers": []]
        let takesInstructions = can("systemPrompt")
        if takesInstructions, !instructions.isEmpty { params = params.setting("systemPrompt", ["mode": "append", "content": [["type": "text", "text": .string(instructions)]]]) }
        guard var session = ACPSession(try await call("session/new", params)) else { throw AsterError(.invalidResponse, LF("%@ ha respondido algo que Aster no entiende. Actualízalo y vuelve a intentarlo.", plan.name)) }
        if !takesInstructions, !instructions.isEmpty { preambles.withLock { $0[session.id] = instructions } }
        do {
            switch session.caution {
            case .fine: break
            case .change(let mode): if let setter = session.mode?.setter { try await choose(mode, setter, &session) }
            case .impossible: throw AsterError(.blockedByPolicy, LF("%@ está configurado para actuar sin preguntar. Cambia su modo en su propia configuración para usarlo aquí.", plan.name))
            }
            return session
        } catch { close(session.id); throw error }
    }
    private func choose(_ value: String, _ setter: ACPSession.Setter, _ session: inout ACPSession) async throws {
        let answer = switch setter {
        case .option(let option): try await call("session/set_config_option", ["sessionId": .string(session.id), "configId": .string(option), "value": .string(value)])
        case .mode: try await call("session/set_mode", ["sessionId": .string(session.id), "modeId": .string(value)])
        case .model: try await call("session/set_model", ["sessionId": .string(session.id), "modelId": .string(value)])
        }
        session.read(options: answer["configOptions"])
    }
    func close(_ thread: String) {
        sessions.withLock { $0[thread] = nil }
        preambles.withLock { $0[thread] = nil }
        // Deleting also takes it out of the agent's own history, where it would only be noise.
        let steps = ["close", "delete"].filter(can)
        if !steps.isEmpty { Task { [rpc] in for step in steps { _ = try? await rpc.request("session/" + step, ["sessionId": .string(thread)], timeout: .seconds(10)) } } }
    }

    // MARK: Turns

    func run(_ turn: AgentTurn, in thread: String, emit: @escaping @Sendable (ModelEvent) -> Void) async throws -> FinishReason {
        if let effort = turn.effort, var session = sessions.withLock({ $0[thread] }), let selector = session.effort {
            let value = EffortScale.wire(effort, supported: selector.choices.map(\.value))
            if value != selector.current, selector.choices.contains(where: { $0.value == value }) {
                try await choose(value, selector.setter, &session)
                sessions.withLock { [session] in if $0[thread] != nil { $0[thread] = session } }
            }
        }
        turns.begin(thread, conversation: turn.conversation, emit: emit)
        defer { turns.end(thread) }
        do {
            let answer = try await rpc.request("session/prompt", ["sessionId": .string(thread), "prompt": .array(blocks(turn, thread))], timeout: nil)
            if plan.hasLateUpdates { await settle(thread) }
            if let usage = answer["usage"], let input = usage["inputTokens"]?.int {
                emit(.usage(TokenUsage(input: input, output: usage["outputTokens"]?.int ?? 0, cachedInput: usage["cachedReadTokens"]?.int ?? 0, cacheWrite: usage["cachedWriteTokens"]?.int ?? 0)))
            }
            return switch answer["stopReason"]?.string { case "end_turn": .stop; case "max_tokens": .length; case "refusal": .refusal; case "cancelled": .cancelled; default: .other }
        } catch is CancellationError {
            rpc.notify("session/cancel", ["sessionId": .string(thread)])
            throw CancellationError()
        } catch { throw Self.explain(error, plan) }
    }
    /// Waits for a moment of silence, two seconds at most.
    private func settle(_ thread: String) async {
        var seen = -1, rounds = 0
        while turns.count(thread) != seen, rounds < 14 {
            seen = turns.count(thread); rounds += 1
            guard (try? await clock.sleep(for: .milliseconds(150))) != nil else { return }
        }
    }
    private func blocks(_ turn: AgentTurn, _ thread: String) -> [JSONValue] {
        func text(_ text: String) -> JSONValue { ["type": "text", "text": .string(text)] }
        var blocks = turn.input.map { input -> JSONValue in
            switch input {
            case .text(let value): text(value)
            case .image(let blob): reads("image") ? ["type": "image", "mimeType": .string(blob.mimeType), "data": .string(blob.base64)] : text(AgentPrompt.omitted(blob))
            case .file(let blob):
                reads("embeddedContext") ? ["type": "resource", "resource": ["uri": .string("attachment:///" + (blob.name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "file")), "mimeType": .string(blob.mimeType), "blob": .string(blob.base64)]]
                    : text(AgentPrompt.omitted(blob))
            }
        }
        if let schema = turn.schema { blocks.append(text(WireSchema.instruction(schema))) }
        if let preamble = preambles.withLock({ $0.removeValue(forKey: thread) }) { blocks.insert(text("Instructions for this conversation:\n\(preamble)\n\nThe conversation starts here."), at: 0) }
        return blocks
    }

    // MARK: What the agent sends

    static func read(_ params: JSONValue, _ turns: AgentTurns) {
        guard let thread = params["sessionId"]?.string, let update = params["update"] else { return }
        switch update["sessionUpdate"]?.string {
        case "agent_message_chunk": if let text = update.at("content", "text")?.string { turns.write(text, source: update["messageId"]?.string, to: thread) }
        case "agent_thought_chunk": if let text = update.at("content", "text")?.string, !text.isEmpty { turns.send(.reasoning(text), to: thread) }
        case "tool_call":
            let kind = update["kind"]?.string ?? "other"
            turns.act(update["title"]?.string ?? L("Usando una herramienta"), isExternal: !["think", "switch_mode"].contains(kind), in: thread)
        default: break
        }
    }

    /// Only the person says yes, and only to this one action.
    static func permission(_ params: JSONValue, _ plan: AgentPlan, _ turns: AgentTurns) async -> JSONValue {
        let call = params["toolCall"] ?? [:], kind = call["kind"]?.string ?? "other", options = params["options"]?.array ?? []
        func answer(_ kind: String) -> JSONValue? {
            options.first { $0["kind"]?.string == kind }?["optionId"].map { ["outcome": ["outcome": "selected", "optionId": $0]] }
        }
        let cancelled: JSONValue = ["outcome": ["outcome": "cancelled"]]
        let effect: ToolEffect = switch kind { case "read", "search", "fetch", "think": .readExternal; case "edit", "move": .writeExternal; default: .irreversible }
        let request = plan.approval(call["title"]?.string ?? L("usar una herramienta"), detail: detail(call), tool: kind, effect: effect)
        switch await turns.ask(request, in: params["sessionId"]?.string ?? "") {
        case nil: return cancelled
        case .deny?: return answer("reject_once") ?? cancelled
        // An agent that only offers "always" gets a no: the person said yes to one action.
        case .allowOnce?, .allowAlways?: return answer("allow_once") ?? answer("reject_once") ?? cancelled
        }
    }
    /// The command, the files and the changes, in full.
    private static func detail(_ call: JSONValue) -> String {
        var lines: [String] = []
        let input = call["rawInput"]
        if let command = input?["command"]?.string { lines.append(command) }
        else if let words = input?["command"]?.array?.compactMap(\.string), !words.isEmpty { lines.append(words.joined(separator: " ")) }
        for location in call["locations"]?.array ?? [] { if let path = location["path"]?.string { lines.append(path) } }
        for item in call["content"]?.array ?? [] {
            if item["type"] == "diff" { lines.append("\(item["path"]?.string ?? "")\n--- \(item["oldText"]?.string ?? "")\n+++ \(item["newText"]?.string ?? "")") }
            else if let text = item.at("content", "text")?.string { lines.append(text) }
        }
        if lines.isEmpty, let input, !input.isNull { lines.append(input.text()) }
        return lines.isEmpty ? L("El agente no ha dado más detalles.") : lines.joined(separator: "\n")
    }

    // MARK: Errors

    static func explain(_ error: any Error, _ plan: AgentPlan) -> any Error {
        guard let problem = error as? RPCError else { return error }
        if problem.code == signedOut { return plan.signedOut }
        // Agents have no codes for this, only words.
        let words = (problem.message + " " + (problem.data?.text() ?? "")).lowercased()
        if ["usage limit", "quota", "out of credits", "insufficient balance"].contains(where: words.contains) {
            return AsterError(.quotaExceeded, LF("Has llegado al límite de tu plan en %@. Espera a que se renueve o elige otro modelo.", plan.name))
        }
        if words.contains("rate limit") || words.contains("429") { return AsterError(.rateLimited, LF("%@ recibe demasiadas peticiones tuyas ahora. Espera un momento y vuelve a intentarlo.", plan.name)) }
        return AsterError(.server, LF("%@ no ha podido responder: %@", plan.name, String(problem.message.prefix(300))))
    }
}
