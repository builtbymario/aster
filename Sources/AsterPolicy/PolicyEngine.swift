import AsterKit
import Foundation

/// What the person chose for themselves. It can make the company's policy stricter, never looser.
public struct PersonalSettings: Sendable, Codable, Hashable {
    /// Extra limits. Its `organization` and `hubURL` are ignored.
    public var limits: ManagedPolicy
    /// Bundle ids of terminals and automation apps Estela may operate.
    public var allowedTools: Set<String>
    public var hideSecrets: Bool
    public var hidePersonalData: Bool
    public init(limits: ManagedPolicy = .init(), allowedTools: Set<String> = [], hideSecrets: Bool = false, hidePersonalData: Bool = false) {
        self.limits = limits; self.allowedTools = allowedTools; self.hideSecrets = hideSecrets; self.hidePersonalData = hidePersonalData
    }
}

/// The one gate every action goes through. It decides from the merged policy, the person's rules
/// and what the action really is; nothing a model or a page says can change the answer.
public final class PolicyEngine: PolicyGate {
    private struct State: Sendable {
        var mdm: ManagedPolicy?, hub: ManagedPolicy?, settings: PersonalSettings
        var rules: [String: SavedRule] = [:]
        /// Arguments of the tools that asked, to fix the shape of what gets remembered.
        var shapes: [String: String] = [:]
        var reviewer = StepReviewer()
        var policy: CompiledPolicy { reviewer.policy }

        mutating func compile() {
            var own = settings.limits
            own.organization = nil; own.hubURL = nil
            let company = ManagedPolicy.merge([mdm, hub].compactMap { $0 })
            var merged = ManagedPolicy.merge(company, own)
            // Where the company's Hub is comes from MDM when both say it.
            merged.hubURL = mdm?.hubURL ?? hub?.hubURL
            merged.organization = mdm?.organization ?? hub?.organization
            reviewer = StepReviewer(policy: CompiledPolicy(merged), allowedTools: settings.allowedTools)
        }
    }
    private let state: Locked<State>
    private let redactor = Redactor()
    private let files: FileRedactor?
    private let saver: RuleSaver

    /// `inspector` looks inside pictures and PDFs. Without one they are not sent while personal data has to be hidden.
    public init(mdm: ManagedPolicy? = nil, hub: ManagedPolicy? = nil, settings: PersonalSettings = .init(), rules: PolicyStorage<[SavedRule]> = .memory,
                inspector: (any FileInspecting)? = nil) {
        var state = State(mdm: mdm, hub: hub, settings: settings)
        state.compile()
        self.state = Locked(state)
        saver = RuleSaver(storage: rules)
        files = inspector.map(FileRedactor.init)
    }

    /// Reads the saved rules and builds the tables. Call it once at launch, off the main thread.
    public func load() async throws {
        StepReviewer.warmUp()
        let saved = try await saver.storage.load() ?? []
        state.withLock { state in for rule in saved where state.rules[rule.id] == nil { state.rules[rule.id] = rule } }
    }

    // MARK: Sources

    public func update(mdm: ManagedPolicy?) { state.withLock { $0.mdm = mdm; $0.compile() } }
    public func update(hub: ManagedPolicy?) { state.withLock { $0.hub = hub; $0.compile() } }
    public func update(settings: PersonalSettings) { state.withLock { $0.settings = settings; $0.compile() } }
    /// The merged policy, ready to ask it things.
    public var policy: CompiledPolicy { state.current.policy }
    public func managed() async -> ManagedPolicy { policy.policy }
    /// For the tools that open web pages.
    public func webGuard(localHosts: Set<String> = []) -> WebAddressGuard { WebAddressGuard(policy: policy, localHosts: localHosts) }

    // MARK: Rules

    /// The person's decisions, newest first, to show and revoke in Settings.
    public func rules() -> [SavedRule] { state.current.rules.values.sorted { ($0.created, $0.id) > ($1.created, $1.id) } }
    public func set(_ rule: SavedRule) async throws { try await change { $0.rules[rule.id] = rule } }
    public func revoke(_ id: SavedRule.ID) async throws { try await change { $0.rules[id] = nil } }
    public func revokeAll() async throws { try await change { $0.rules = [:] } }
    private func change(_ body: (inout State) -> Void) async throws {
        state.withLock(body)
        try await saver.save { self.rules() }
    }

    public func remember(_ request: ApprovalRequest) async { await remember(request, scope: .everywhere) }
    public func remember(_ request: ApprovalRequest, scope: SavedRule.Scope) async {
        guard request.canRemember, request.effect == .writeExternal else { return }
        var rule = SavedRule(tool: request.tool, rule: .allow, scope: scope, example: request.title, created: request.date)
        // If saving fails the rule lasts until Aster closes and then it asks again: the safe side.
        try? await change { state in rule.shape = state.shapes[request.tool]; state.rules[rule.id] = rule }
    }

    // MARK: Tools

    public func review(_ tool: ToolSpec, arguments: JSONValue, state action: ActionState) async -> Verdict {
        let now = state.current, policy = now.policy, limits = policy.policy
        if action.feature == "lumi" || action.autonomy != nil, limits.allowLumi == false { return .block(reason: L("Tu organización no permite usar Lumi.")) }
        if let host = Self.blockedHost(tool.effect, arguments, policy) { return .block(reason: LF("Tu organización no permite usar %@.", host)) }

        let autonomy = policy.autonomy(action)
        switch tool.effect {
        case .readLocal: return .allow
        case .readExternal: return action.exposed ? Self.leak(arguments, action) ?? .allow : .allow
        case .writeLocal: return autonomy == .observe ? .block(reason: L("Este encargo solo puede leer y avisarte.")) : .allow
        case .writeExternal, .irreversible, .control:
            if tool.effect == .control, limits.allowMacControl == false { return .block(reason: L("Tu organización no permite que Aster controle el Mac.")) }
            if let autonomy, autonomy < .ask { return .block(reason: L("Este encargo solo puede leer y preparar borradores. Cámbialo si quieres que actúe.")) }
        }

        let rule = Self.rule(for: tool, action, now)
        if rule?.rule == .handOff { return .handOff(reason: L("Elegiste hacer tú este tipo de acción.")) }
        if tool.effect == .irreversible { return .ask(reason: L("No se puede deshacer."), canRemember: false) }
        if action.exposed { return .ask(reason: L("La conversación ha leído contenido de otras personas."), canRemember: false) }
        if autonomy == .ask { return .ask(reason: L("Este encargo pide permiso antes de actuar fuera de Aster."), canRemember: false) }
        // Estela reviews every step on its own.
        if tool.effect == .control { return rule?.rule == .ask ? .ask(reason: L("Va a manejar el Mac."), canRemember: false) : .allow }
        if limits.alwaysAskForWrites == true { return .ask(reason: L("Tu organización pide confirmar cada cambio fuera de Aster."), canRemember: false) }

        // Lumi acting on its own runs only what its brief asks for or the person already allowed.
        let choice = rule?.rule ?? (autonomy == .act ? .allowWhenRequested : .ask)
        if choice == .allow || (choice == .allowWhenRequested && RequestedAction.matches(action.request, tool: tool.name, arguments: arguments)) { return .allow }
        state.withLock { $0.shapes[tool.name] = SavedRule.shape(tool) }
        return .ask(reason: L("Cambia algo fuera de Aster."), canRemember: autonomy == nil)
    }

    /// The rule of this conversation wins over the general one, except «hazlo tú», which always holds.
    private static func rule(for tool: ToolSpec, _ action: ActionState, _ state: State) -> SavedRule? {
        let general = state.rules[tool.name], own = action.conversation.flatMap { state.rules[SavedRule(tool: tool.name, rule: .ask, scope: .conversation($0)).id] }
        guard let rule = general?.rule == .handOff ? general : own ?? general else { return nil }
        let loosens = rule.rule == .allow || rule.rule == .allowWhenRequested
        return loosens && rule.shape != nil && rule.shape != SavedRule.shape(tool) ? nil : rule
    }
    private static func addresses(_ arguments: JSONValue) -> [WebAddress] {
        arguments.strings.lazy.filter { $0.prefix(12).contains("://") }.compactMap { WebAddress($0) }
    }
    private static func blockedHost(_ effect: ToolEffect, _ arguments: JSONValue, _ policy: CompiledPolicy) -> String? {
        guard policy.allowedHosts != nil || !policy.blockedHosts.isEmpty, effect != .readLocal, effect != .writeLocal else { return nil }
        return addresses(arguments).first { !$0.host.isEmpty && !policy.allowsHost($0.host) }?.host
    }
    /// Reading a page also sends its address. One with personal data or a key in it, proposed after
    /// reading somebody else's text, is how a page would take data out.
    private static func leak(_ arguments: JSONValue, _ action: ActionState) -> Verdict? {
        for address in addresses(arguments) {
            let sent = address.host + (address.rest.removingPercentEncoding ?? address.rest), bytes = Array(sent.utf8)
            let carriesData = SensitiveData.find(sent).contains { $0.kind != .literal && action.request.range(of: String(decoding: bytes[$0.range], as: UTF8.self)) == nil }
            if carriesData || sent.utf8.count > 1500 { return .ask(reason: LF("La dirección de %@ lleva datos que podrían ser tuyos.", address.host), canRemember: false) }
        }
        return nil
    }

    // MARK: The rest of the gate

    public func review(_ step: ControlStep, state action: ActionState) -> Verdict { state.current.reviewer.review(step, state: action) }

    public func refusal(model: ModelRef, vendor: String, kind: ConnectionKind) async -> String? { policy.refusal(model: model, vendor: vendor, kind: kind) }

    /// Why a connected (MCP) server cannot be used, or nil. `address` is its web address, if it has one.
    public func refusal(mcpServer name: String, address: String? = nil) -> String? {
        let policy = policy
        if policy.policy.allowMCPServers == false { return L("Tu organización no permite conectar servidores MCP.") }
        if !policy.allowsMCPServer(name) { return LF("Tu organización no permite el servidor %@.", name) }
        if let host = address.flatMap({ WebAddress($0) })?.host, !host.isEmpty, !policy.allowsHost(host) { return LF("Tu organización no permite usar %@.", host) }
        return nil
    }

    // MARK: Hiding data

    /// What to hide now.
    private var scope: SensitiveScope {
        let now = state.current
        var scope: SensitiveScope = now.policy.policy.redactPersonalData == true ? .all : []
        if now.settings.hideSecrets { scope.insert(.secrets) }
        if now.settings.hidePersonalData { scope.insert(.personal) }
        return scope
    }
    public func redact(_ text: String) async -> Redaction { redactor.redact(text, scope) }
    public func redact(_ file: Blob) async -> FileRedaction {
        let scope = scope, type = file.mimeType.lowercased()
        guard !scope.isEmpty else { return FileRedaction(file: file) }
        if let text = file.text { return FileRedaction(file, hidden: redactor.redact(text, scope)) }
        do {
            if let files, type.hasPrefix("image/") { return FileRedaction(file: try await files.redact(picture: file, scope)) }
            if let files, type == "application/pdf" { return try await files.redact(pdf: file, scope, with: redactor) }
            guard scope.contains(.personal) else { return FileRedaction(file: file) }
        } catch { /* What cannot be read cannot be checked. */ }
        let note = "[\"\(file.name)\" was not sent: personal data has to be hidden and Aster cannot look for it in this file. Tell the person.]"
        return FileRedaction(file: Blob(name: file.name, mimeType: "text/plain", data: Data(note.utf8)))
    }
}

/// Saves one after another, each time with the latest rules, so a late write cannot bring back a revoked one.
private actor RuleSaver {
    let storage: PolicyStorage<[SavedRule]>
    private var last: Task<Void, any Error>?
    init(storage: PolicyStorage<[SavedRule]>) { self.storage = storage }
    func save(_ rules: @escaping @Sendable () -> [SavedRule]) async throws {
        let previous = last, storage = storage
        let task = Task { _ = await previous?.result; try await storage.save(rules()) }
        last = task
        try await task.value
    }
}
