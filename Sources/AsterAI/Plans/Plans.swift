import AsterKit
import Foundation

/// The plans the person already pays for, as connections: Sign in with ChatGPT and the vendors' own
/// programs. Make one while the app starts, register it, and `stop` it when the app quits.
public final class Plans: Sendable {
    let configuration: PlanConfiguration
    // Shared by every provider made for a connection: a renewed token and a running program belong to
    // the account, not to one copy of its settings.
    private let sessions = Locked<[String: ChatGPTSession]>([:])
    private let runtimes = Locked<[String: AgentRuntime]>([:])
    public init(_ configuration: PlanConfiguration) { self.configuration = configuration }
    deinit { stop() }

    public func register(in factory: ProviderFactory) {
        factory.register(ChatGPTProvider.preset) { [self] context in
            ChatGPTProvider(context, session: session(context.connection, transport: context.transport, secrets: context.secrets, userAgent: context.userAgent))
        }
        for plan in AgentPlan.all {
            factory.register(plan.preset) { [self] context in
                AgentProvider(id: context.connection.id, runtime: runtime(plan, context.connection), allowsBackground: context.connection.allowsBackground)
            }
        }
        for plan in KeyPlan.all {
            guard let preset = factory.preset(plan.preset) else { continue }
            factory.register(preset) { KeyPlanProvider(base: try WireProvider($0), plan: plan, name: preset.name, allowsBackground: $0.connection.allowsBackground) }
        }
    }
    /// Closes every program at once. They also end with Aster if this is never called.
    public func stop() {
        for runtime in runtimes.withLock({ all in defer { all = [:] }; return all.values }) { runtime.host.stop() }
    }

    func session(_ connection: Connection, transport: any HTTPTransport, secrets: any SecretStore, userAgent: String) -> ChatGPTSession {
        sessions.withLock { all in
            if let known = all[connection.id] { return known }
            let new = ChatGPTSession(account: connection.keyAccount, secrets: secrets, transport: transport, configuration: configuration, userAgent: userAgent)
            all[connection.id] = new
            return new
        }
    }
    func runtime(_ plan: AgentPlan, _ connection: Connection) -> AgentRuntime {
        let path = connection.fields[AgentPlan.executableField].flatMap { $0.isEmpty ? nil : $0 }
        let (runtime, old) = runtimes.withLock { all -> (AgentRuntime, AgentRuntime?) in
            if let known = all[connection.id], known.plan == plan, known.executable == path { return (known, nil) }
            let new = AgentRuntime(plan: plan, connection: connection.id, executable: path, configuration: configuration)
            return (new, all.updateValue(new, forKey: connection.id))
        }
        old?.host.stop()
        return runtime
    }
    /// Drops what is remembered of a connection that goes, or whose account changes.
    func forget(_ connection: String) {
        sessions.withLock { $0[connection] = nil }
        runtimes.withLock { $0.removeValue(forKey: connection) }?.host.stop()
    }
}

/// A plan with a key of its own: the usual protocol, within the vendor's rules.
struct KeyPlanProvider: ModelProvider, ModelListing {
    let base: WireProvider
    let plan: KeyPlan
    let name: String
    let allowsBackground: Bool
    var id: String { base.id }
    var kind: ConnectionKind { base.kind }
    func models() async throws -> [ModelInfo] { try await base.models() }
    func list(etag: String?) async throws -> ModelList { try await base.list(etag: etag) }
    func quota() async throws -> QuotaSnapshot? { try await base.quota() }
    func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, Error> { base.stream(request) }
    func refusal(for context: UsageContext) -> String? {
        if plan.isInteractiveOnly, let reason = PlanRules.interactive(context, name: name) { return reason }
        return PlanRules.background(context, isAllowed: allowsBackground, name: name)
    }
}
