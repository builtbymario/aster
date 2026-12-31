import AsterKit
import Foundation

/// The person's own Codex through its documented app server (learn.chatgpt.com/docs/app-server, checked
/// 2026-12-31). Codex signs in, keeps its tokens and talks to OpenAI; Aster only sees text and events.
/// It runs read-only, and everything else needs a yes from the person.
final class CodexLink: AgentLink {
    let id = UUID()
    private let plan: AgentPlan
    private let connection: String
    private let folder: String
    private let rpc: JSONRPCProcess
    private let events: CodexEvents
    private let configuration: PlanConfiguration
    private var turns: AgentTurns { events.turns }

    static func start(_ plan: AgentPlan, connection: String, launch: ProcessLaunch, configuration: PlanConfiguration, closed: @escaping @Sendable () -> Void) async throws -> CodexLink {
        let events = CodexEvents(plan: plan, connection: connection, turns: AgentTurns(approve: configuration.approve), now: configuration.time.now)
        let rpc = try JSONRPCProcess(launch, options: .init(name: plan.name, writesVersion: false, clock: configuration.time.clock), handlers: .init(
            notification: { events.read($0, $1) }, request: { try await events.answer($0, $1) }, closed: { events.closed(); closed() }))
        do {
            _ = try await rpc.request("initialize", ["clientInfo": ["name": .string(configuration.appName.lowercased()), "title": .string(configuration.appName), "version": .string(configuration.appVersion)]])
            rpc.notify("initialized")
        } catch {
            rpc.stop()
            throw events.explain(error)
        }
        return CodexLink(plan, connection, launch.directory ?? "/", rpc, events, configuration)
    }
    private init(_ plan: AgentPlan, _ connection: String, _ folder: String, _ rpc: JSONRPCProcess, _ events: CodexEvents, _ configuration: PlanConfiguration) {
        self.plan = plan; self.connection = connection; self.folder = folder; self.rpc = rpc; self.events = events; self.configuration = configuration
    }
    func stop() { rpc.stop() }
    private func call(_ method: String, _ params: JSONValue = [:]) async throws -> JSONValue {
        do { return try await rpc.request(method, params) } catch { throw events.explain(error) }
    }

    // MARK: Account

    func account() async throws -> AgentAccount {
        let answer = try await call("account/read", ["refreshToken": false])
        guard let account = answer["account"], !account.isNull else {
            // Codex can also be set up with a model that needs no account.
            guard answer["requiresOpenaiAuth"] == false else { throw plan.signedOut }
            return AgentAccount(usesKey: true)
        }
        return AgentAccount(plan: account["planType"]?.string.map(CodexEvents.planName), usesKey: account["type"] != "chatgpt")
    }
    func signIn() async throws {
        let start = try await call("account/login/start", ["type": "chatgpt"])
        guard let login = start["loginId"]?.string, let url = start["authUrl"]?.string.flatMap(URL.init(string:)), url.scheme == "https" else {
            throw AsterError(.invalidResponse, LF("%@ ha respondido algo que Aster no entiende. Actualízalo y vuelve a intentarlo.", plan.name))
        }
        do {
            guard await configuration.openURL(url) else { throw AsterError(.internalError, L("No se ha podido abrir el navegador. Elige uno predeterminado en los Ajustes del Sistema y vuelve a intentarlo.")) }
            try await events.waitForLogin(login, clock: configuration.time.clock)
        } catch {
            Task { [rpc] in _ = try? await rpc.request("account/login/cancel", ["loginId": .string(login)], timeout: .seconds(10)) }
            throw error
        }
    }
    func quota() async throws -> QuotaSnapshot? {
        guard try await !account().usesKey else { return nil }
        return events.snapshot(try await call("account/rateLimits/read")["rateLimits"])
    }

    func models() async throws -> [ModelRecord] {
        // The list is there even without an account, but nothing on it would work.
        _ = try await account()
        var records: [ModelRecord] = [], cursor: JSONValue?
        // A cursor that never ends must not keep this going.
        for _ in 0..<20 {
            let page = try await call("model/list", cursor.map { ["cursor": $0] } ?? [:])
            records += (page["data"]?.array ?? []).compactMap(record)
            cursor = page["nextCursor"].flatMap { $0.isNull ? nil : $0 }
            if cursor == nil { break }
        }
        return records
    }
    private func record(_ model: JSONValue) -> ModelRecord? {
        guard let name = model["model"]?.string ?? model["id"]?.string, model["hidden"] != true else { return nil }
        var capabilities: ModelCapabilities = [.reasoning, .webSearch, .structuredOutput]
        // Older versions do not say: all their models read images.
        if model["inputModalities"]?.array.map({ $0.contains("image") }) ?? true { capabilities.insert(.vision) }
        return ModelRecord(ModelInfo(ref: ModelRef(provider: connection, model: name), name: model["displayName"]?.string ?? ModelNames.readable(name), capabilities: capabilities),
                           wireEfforts: (model["supportedReasoningEfforts"]?.array ?? []).compactMap { $0["reasoningEffort"]?.string })
    }

    // MARK: Turns

    func open(_ setup: AgentSetup) async throws -> String {
        var params: [String: JSONValue] = ["model": .string(setup.model), "cwd": .string(folder), "approvalPolicy": "on-request", "sandbox": "read-only", "ephemeral": true,
                                           "config": ["web_search": setup.webSearch ? "live" : "disabled"]]
        if !setup.instructions.isEmpty { params["developerInstructions"] = .string(setup.instructions) }
        guard let thread = try await call("thread/start", .object(params)).at("thread", "id")?.string else {
            throw AsterError(.invalidResponse, LF("%@ ha respondido algo que Aster no entiende. Actualízalo y vuelve a intentarlo.", plan.name))
        }
        return thread
    }
    func close(_ thread: String) {
        events.forget(thread)
        Task { [rpc] in _ = try? await rpc.request("thread/unsubscribe", ["threadId": .string(thread)], timeout: .seconds(10)) }
    }
    func run(_ turn: AgentTurn, in thread: String, emit: @escaping @Sendable (ModelEvent) -> Void) async throws -> FinishReason {
        let input = turn.input.map { input -> JSONValue in
            switch input {
            case .text(let text): ["type": "text", "text": .string(text)]
            case .image(let blob): ["type": "image", "url": .string(blob.dataURL)]
            case .file(let blob): ["type": "text", "text": .string(AgentPrompt.omitted(blob))]
            }
        }
        var params: [String: JSONValue] = ["threadId": .string(thread), "input": .array(input)]
        if let effort = turn.effort { params["effort"] = .string(EffortScale.wire(effort, supported: ["low", "medium", "high", "xhigh"])) }
        if let schema = turn.schema { params["outputSchema"] = schema }
        // Before the call: its events may come ahead of its answer.
        turns.begin(thread, conversation: turn.conversation, emit: emit)
        events.begin(thread)
        defer { turns.end(thread) }
        let started = try await call("turn/start", .object(params)).at("turn", "id")
        do { return try await turns.waitForEnd(thread) } catch is CancellationError {
            if let started { Task { [rpc] in _ = try? await rpc.request("turn/interrupt", ["threadId": .string(thread), "turnId": started], timeout: .seconds(10)) } }
            throw CancellationError()
        }
    }
}
