import AsterKit
import Foundation

nonisolated struct PreviewRouter: ModelRouting {
    func stream(_ request: ModelRequest, using route: ModelRoute, context: UsageContext) -> AsyncThrowingStream<ModelEvent, Error> {
        AsyncThrowingStream { $0.yield(.text(PreviewData.reply)); $0.yield(.finished(.stop)); $0.finish() }
    }
    func info(for ref: ModelRef) async -> ModelInfo? { PreviewData.connections.lazy.flatMap(\.models).first { $0.ref == ref } }
    func resolve(_ route: ModelRoute) async throws -> ModelRef {
        switch route {
        case .exact(let ref): ref
        case .automatic(.fast): ModelRef(provider: "claude", model: "claude-haiku-5-5")
        case .automatic(.balanced): ModelRef(provider: "claude", model: "claude-sonnet-5-6")
        case .automatic(.deep): ModelRef(provider: "claude", model: "claude-opus-5-6")
        case .automatic(.onDevice): ModelRef(provider: "ollama", model: "qwen3:8b")
        }
    }
}
nonisolated struct PreviewGate: PolicyGate {
    func managed() async -> ManagedPolicy { ManagedPolicy() }
    func review(_ tool: ToolSpec, arguments: JSONValue, state: ActionState) async -> Verdict { tool.effect == .irreversible ? .ask(reason: L("No se puede deshacer."), canRemember: false) : .allow }
    func review(_ step: ControlStep, state: ActionState) -> Verdict { .allow }
    func remember(_ request: ApprovalRequest) async {}
    func refusal(model: ModelRef, vendor: String, kind: ConnectionKind) async -> String? { nil }
    func redact(_ text: String) async -> Redaction { Redaction(text: text) }
}
actor PreviewSecrets: SecretStore {
    private var values: [String: String] = [:]
    func secret(_ account: String) -> String? { values[account] }
    func setSecret(_ value: String?, for account: String) { values[account] = value }
}
nonisolated struct PreviewModels: ModelDirectory {
    func connections() async -> [ModelConnection] { PreviewData.connections }
    func refresh() async {}
    func reason(for ref: ModelRef, tier: ModelTier) async -> String? { tier.detail }
    func changes() -> AsyncStream<Void> { AsyncStream { _ in } }
}
nonisolated struct PreviewAgenda: AgendaProviding {
    func events(from: Date, to: Date) async -> [AgendaItem]? { PreviewData.events.filter { $0.start >= from && $0.start < to } }
    func changes() -> AsyncStream<Void> { AsyncStream { _ in } }
}
nonisolated struct PreviewSkills: SkillListing {
    private static let connector = UUID()
    func skills() async -> [SkillInfo] { PreviewData.skills }
    func instructions(for skill: String) async -> String? { PreviewData.skills.first { $0.id == skill }?.summary }
    func requests() async -> [ReadyRequest] { [ReadyRequest(connector: Self.connector, name: "weekly", title: "Resumen de la semana", summary: "Linear")] }
    func text(of request: ReadyRequest) async throws -> String { "Resume lo que el equipo ha cerrado esta semana y lo que sigue abierto." }
}
actor PreviewMissions: MissionControlling {
    private nonisolated let hub = Broadcast<UUID>()
    private var plans: [UUID: MissionPlan]
    init(_ plans: [UUID: MissionPlan]) { self.plans = plans }
    func plan(of conversation: UUID) -> MissionPlan? { plans[conversation] }
    nonisolated func changes(of conversation: UUID) -> AsyncStream<Void> {
        let all = hub.stream()
        return AsyncStream { continuation in
            let task = Task { for await id in all where id == conversation { continuation.yield() } }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
    func pause(_ conversation: UUID) { plans[conversation]?.paused = true; hub.send(conversation) }
    func resume(_ conversation: UUID) { plans[conversation]?.paused = false; hub.send(conversation) }
    func limit(_ conversation: UUID, to budget: Double?) { plans[conversation]?.budget = budget; hub.send(conversation) }
}

extension AppCore {
    /// A believable company, all in memory. `pace` is the pause between the pieces of an answer.
    static func preview(pace: Duration = .milliseconds(18), sample: PreviewData.Workspace? = nil, defaults: UserDefaults? = nil) async -> AppCore {
        let own = sample
        var sample = own ?? PreviewData.company()
        if own == nil { PreviewPanels.extend(&sample) }
        let store = PreviewStore()
        await store.seed(sample)
        let approvals = ApprovalDesk()
        let folder = FileManager.default.temporaryDirectory.appending(path: "aster-demo-\(ProcessInfo.processInfo.processIdentifier)", directoryHint: .isDirectory)
        let shelf = FolderShelf(root: folder)
        await PreviewData.write(sample, to: folder)
        let services = Services(store: store, router: PreviewRouter(), policy: PreviewGate(), agent: PreviewAgent(store: store, approvals: approvals, pace: pace), audit: NoAuditLog(), secrets: PreviewSecrets(),
                                models: PreviewModels(), missions: PreviewMissions(sample.plans), agenda: PreviewAgenda(), files: shelf, skills: PreviewSkills(), dictation: nil, describe: PreviewData.describe)
        // A throwaway domain: the demo never reads or changes the person's own choices.
        let preferences = Preferences(defaults ?? UserDefaults(suiteName: "com.aster.demo.\(UUID().uuidString)") ?? .standard)
        preferences.welcomed = true
        let core = AppCore(services: services, panels: .preview(store: store), preferences: preferences, approvals: approvals)
        for request in sample.approvals { Task { _ = await approvals.ask(request) } }
        return core
    }
}
