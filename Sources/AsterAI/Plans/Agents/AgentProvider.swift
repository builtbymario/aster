import AsterKit
import Foundation

/// What a connection to an agent keeps while Aster is open, whatever happens to its settings.
final class AgentRuntime: Sendable {
    let plan: AgentPlan
    /// nil: look for it in the usual places.
    let executable: String?
    let host: AgentHost
    let threads = AgentThreads()

    init(plan: AgentPlan, connection: String, executable: String?, configuration: PlanConfiguration) {
        self.plan = plan; self.executable = executable
        host = AgentHost(clock: configuration.time.clock) { closed in
            let launch = try Self.launch(plan, executable: executable, configuration: configuration)
            switch plan.dialect {
            case .acp: return try await ACPLink.start(plan, connection: connection, launch: launch, configuration: configuration, closed: closed)
            case .codex: return try await CodexLink.start(plan, connection: connection, launch: launch, configuration: configuration, closed: closed)
            }
        }
    }
    static func launch(_ plan: AgentPlan, executable: String?, configuration: PlanConfiguration) throws -> ProcessLaunch {
        let programs = Programs(environment: configuration.environment)
        guard let path = executable.map({ Programs.canRun($0) ? $0 : nil }) ?? programs.find(plan.executables) else {
            throw AsterError(.notConfigured, LF("%@ no está instalado en este Mac. Instálalo desde %@ y vuelve a intentarlo.", plan.name, plan.installURL))
        }
        // An empty private folder: the agent starts with nothing of the person's in front of it.
        let folder = configuration.folder.appendingPathComponent(plan.id, isDirectory: true)
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
        catch { throw AsterError(.storage, LF("No se ha podido crear la carpeta de trabajo de %@. Revisa el espacio y los permisos del disco.", plan.name)) }
        return ProcessLaunch(executable: path, arguments: plan.arguments, environment: programs.environment(for: path, adding: plan.environment), directory: folder.path)
    }
}

/// Models of a plan, through the vendor's own program. The agent brings its own tools and asks before
/// using them; it does not see Aster's, so its models do not announce that capability.
struct AgentProvider: ModelProvider, ModelListing {
    let id: String
    let kind = ConnectionKind.plan
    let runtime: AgentRuntime
    let allowsBackground: Bool

    func refusal(for context: UsageContext) -> String? {
        if runtime.plan.isInteractiveOnly, let reason = PlanRules.interactive(context, name: runtime.plan.name) { return reason }
        return PlanRules.background(context, isAllowed: allowsBackground, name: runtime.plan.name)
    }
    func models() async throws -> [ModelInfo] { try await list(etag: nil).records?.map(\.info) ?? [] }
    func list(etag: String?) async throws -> ModelList { ModelList(records: try await use { try await $0.models() }) }
    func quota() async throws -> QuotaSnapshot? { try await use { try await $0.quota() } }

    func use<T: Sendable>(_ work: (any AgentLink) async throws -> T) async throws -> T {
        let link = try await runtime.host.acquire()
        defer { runtime.host.release() }
        return try await work(link)
    }

    func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, Error> {
        AsyncThrowingStream { continuation in
            let work = Task {
                do {
                    let reason = try await use { try await answer(request, $0) { continuation.yield($0) } }
                    continuation.yield(.finished(reason))
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }
    private func answer(_ request: ModelRequest, _ link: any AgentLink, emit: @escaping @Sendable (ModelEvent) -> Void) async throws -> FinishReason {
        let setup = AgentSetup(model: request.model, instructions: request.instructions, webSearch: request.webSearch)
        var thread: AgentThreads.Thread, input: [AgentInput]
        if let (known, new) = runtime.threads.take(request.cacheKey, request, setup: setup, link: link) {
            thread = known; input = AgentPrompt.inputs(new)
        } else {
            thread = .init(id: try await link.open(setup), link: link.id, setup: setup, sent: [])
            input = AgentPrompt.whole(request.messages)
        }
        let turn = AgentTurn(input: input, effort: request.effort, schema: request.responseSchema, conversation: request.cacheKey.flatMap(UUID.init(uuidString:)))
        do {
            let reason = try await link.run(turn, in: thread.id, emit: emit)
            thread.sent = request.messages.map(AgentThreads.Mark.init)
            // After a cut or a refusal the agent's memory and the stored conversation may differ.
            if let key = request.cacheKey, reason == .stop { runtime.threads.keep(thread, key: key, link: link) } else { link.close(thread.id) }
            return reason
        } catch {
            link.close(thread.id)
            throw error
        }
    }
}
