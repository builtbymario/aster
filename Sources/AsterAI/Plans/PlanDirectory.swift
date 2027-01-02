import AsterKit
import Foundation

/// One plan as the settings screen shows it. Texts are already in the person's language.
public struct PlanEntry: Sendable, Hashable, Identifiable {
    public enum Status: Sendable, Hashable {
        /// Connected, or signed in and one step away from it.
        case ready
        /// The program is on this Mac; whether it is signed in is not known until `check`.
        case installed
        case needsSignIn
        case needsInstall
        case needsKey
        /// The vendor does not let other apps use this plan: `note` says why and what to do instead.
        case notAllowed
    }
    public enum Action: Sendable, Hashable {
        /// Call `PlanDirectory.connect`, which opens the browser if it must.
        case connect
        /// Run this in Terminal to sign in, then call `connect`.
        case terminal(String)
        case install(URL)
        /// Show the form for a key of this preset.
        case addKey(preset: String)
        /// Offer this other plan or preset.
        case useInstead(preset: String)
    }
    /// The preset's id.
    public var id: String
    public var name: String
    /// What the person pays for: "Plan de ChatGPT".
    public var plan: String
    public var status: Status
    public var note: String
    /// Whose it is, when known: an address, or "Plus".
    public var account: String?
    /// nil when there is nothing left to do.
    public var action: Action?
    /// The vendor's page that allows or forbids this use.
    public var policy: URL?
    /// Where the person sees and changes their limits.
    public var manage: URL?
    public var quota: QuotaSnapshot?
    /// The connection that uses this plan, once there is one.
    public var connection: String?
    /// Whether Lumi may use it while the person is away.
    public var allowsBackground = false
    /// The vendor only allows it with the person in front, so Lumi can never use it.
    public var isInteractiveOnly = false
    public init(id: String, name: String, plan: String, status: Status, note: String, account: String? = nil, action: Action? = nil, policy: URL? = nil, manage: URL? = nil,
                quota: QuotaSnapshot? = nil, connection: String? = nil, allowsBackground: Bool = false, isInteractiveOnly: Bool = false) {
        self.id = id; self.name = name; self.plan = plan; self.status = status; self.note = note; self.account = account; self.action = action
        self.policy = policy; self.manage = manage; self.quota = quota; self.connection = connection; self.allowsBackground = allowsBackground; self.isInteractiveOnly = isInteractiveOnly
    }
}

/// The plans Aster can use, those it may not, and what is missing for each.
public actor PlanDirectory {
    private struct Known { var status: PlanEntry.Status; var account: String?; var quota: QuotaSnapshot? }
    private let connections: ConnectionStore
    private let plans: Plans
    /// What the last check of each plan found.
    private var known: [String: Known] = [:]
    /// `plans` must be registered in the factory of `connections`.
    public init(connections: ConnectionStore, plans: Plans) { self.connections = connections; self.plans = plans }

    // MARK: Showing

    /// Quick: looks at the disk and the Keychain, and starts nothing.
    public func entries() async -> [PlanEntry] {
        let saved = (try? await connections.all()) ?? []
        func connection(_ preset: String) -> Connection? { saved.first { $0.preset == preset } }
        var entries = [await chatGPT(connection(ChatGPTProvider.preset.id))]
        entries += AgentPlan.all.map { entry($0, connection($0.id)) }
        entries += KeyPlan.all.map { entry($0, connection($0.preset)) }
        entries += ForbiddenPlan.all.map(Self.entry)
        return entries
    }
    private func chatGPT(_ connection: Connection?) async -> PlanEntry {
        let preset = ChatGPTProvider.preset
        var entry = PlanEntry(id: preset.id, name: preset.name, plan: L("Plan de ChatGPT"), status: .needsSignIn, note: L(preset.note), action: .connect,
                              policy: preset.docsURL.flatMap(URL.init(string:)), manage: URL(string: ChatGPT.usagePage))
        guard let connection else { return entry }
        entry.connection = connection.id; entry.allowsBackground = connection.allowsBackground
        guard let credential = try? await session(connection).current() else { return entry }
        entry.account = credential.email
        if credential.isSignedIn, credential.allowsPlan { entry.status = .ready; entry.action = nil }
        else if credential.isSignedIn { entry.note = L("Entraste en ChatGPT sin dar permiso para usar tu plan. Vuelve a entrar y acéptalo.") }
        return entry
    }
    private func entry(_ plan: AgentPlan, _ connection: Connection?) -> PlanEntry {
        var entry = PlanEntry(id: plan.id, name: plan.name, plan: L(plan.plan), status: .installed, note: L(plan.note), action: .connect, policy: URL(string: plan.policyURL),
                              manage: plan.dialect == .codex ? URL(string: ChatGPT.usagePage) : nil, connection: connection?.id, allowsBackground: connection?.allowsBackground ?? false, isInteractiveOnly: plan.isInteractiveOnly)
        guard executable(plan, connection) != nil else {
            entry.status = .needsInstall
            entry.action = URL(string: plan.installURL).map(PlanEntry.Action.install)
            return entry
        }
        if let known = known[plan.id] { entry.status = known.status; entry.account = known.account; entry.quota = known.quota } else if connection != nil { entry.status = .ready }
        if entry.status == .needsSignIn, let command = command(plan, connection) { entry.action = .terminal(command) }
        if entry.status == .ready, connection != nil { entry.action = nil }
        return entry
    }
    private func entry(_ plan: KeyPlan, _ connection: Connection?) -> PlanEntry {
        let preset = connections.factory.preset(plan.preset)
        return PlanEntry(id: plan.preset, name: preset?.name ?? plan.preset, plan: L(plan.plan), status: connection == nil ? .needsKey : .ready, note: L(preset?.note ?? ""),
                         action: connection == nil ? .addKey(preset: plan.preset) : nil, policy: URL(string: plan.policyURL), manage: preset?.keyURL.flatMap(URL.init(string:)),
                         quota: known[plan.preset]?.quota, connection: connection?.id, allowsBackground: connection?.allowsBackground ?? false, isInteractiveOnly: plan.isInteractiveOnly)
    }
    private static func entry(_ plan: ForbiddenPlan) -> PlanEntry {
        PlanEntry(id: plan.id, name: plan.name, plan: L(plan.plan), status: .notAllowed, note: L(plan.reason), action: plan.alternative.map { .useInstead(preset: $0) },
                  policy: URL(string: plan.policyURL), manage: plan.alternativeURL.flatMap(URL.init(string:)))
    }

    private func executable(_ plan: AgentPlan, _ connection: Connection?) -> String? {
        if let path = connection?.fields[AgentPlan.executableField], !path.isEmpty { return Programs.canRun(path) ? path : nil }
        return Programs(environment: plans.configuration.environment).find(plan.executables)
    }
    /// The full path, quoted if needed: the terminal may not find the program by its name.
    private func command(_ plan: AgentPlan, _ connection: Connection?) -> String? {
        guard case .terminal(let arguments) = plan.signIn else { return nil }
        let programs = Programs(environment: plans.configuration.environment)
        let path = plan.signInExecutables == plan.executables ? executable(plan, connection) : programs.find(plan.signInExecutables)
        guard let path else { return nil }
        let isPlain = path.allSatisfy { $0.isLetter || $0.isNumber || "/._-@+".contains($0) }
        return ([isPlain ? path : "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"] + arguments).joined(separator: " ")
    }

    // MARK: Checking and connecting

    /// Asks the program or the vendor for the account and what is left of the plan.
    @discardableResult public func check(_ id: String) async throws -> PlanEntry? {
        let connection = try await connections.all().first { $0.preset == id }
        if let plan = AgentPlan.all.first(where: { $0.id == id }) {
            try await inspect(plan, connection ?? Connection(preset: plan.preset))
        } else if KeyPlan.all.contains(where: { $0.preset == id }), let connection {
            let quota = try await connections.provider(connection.id).quota()
            known[id] = Known(status: .ready, quota: quota)
        } else if id == ChatGPTProvider.preset.id, let connection { _ = try await session(connection).token() }
        return await entries().first { $0.id == id }
    }
    private func inspect(_ plan: AgentPlan, _ connection: Connection) async throws {
        let provider = provider(plan, connection)
        do {
            let account = try await provider.use { try await $0.account() }
            // The account works even when its limits cannot be read now.
            let quota = try? await provider.quota()
            known[plan.id] = Known(status: .ready, account: account.usesKey ? L("Clave de API, no tu plan") : account.plan, quota: quota)
        } catch let error as AsterError where error.code == .unauthorized { known[plan.id] = Known(status: .needsSignIn) }
    }
    private func provider(_ plan: AgentPlan, _ connection: Connection) -> AgentProvider {
        AgentProvider(id: connection.id, runtime: plans.runtime(plan, connection), allowsBackground: connection.allowsBackground)
    }
    private func session(_ connection: Connection) -> ChatGPTSession {
        let factory = connections.factory
        return plans.session(connection, transport: factory.transport, secrets: factory.secrets, userAgent: factory.userAgent)
    }

    /// Signs in if needed and leaves the plan connected. `another` adds a second ChatGPT account.
    @discardableResult public func connect(_ id: String, another: Bool = false) async throws -> Connection {
        if let plan = AgentPlan.all.first(where: { $0.id == id }) { return try await connect(plan) }
        guard id == ChatGPTProvider.preset.id else { throw AsterError(.unsupported, L("Este plan no se conecta con un inicio de sesión. Mira sus instrucciones en Ajustes › Modelos y planes.")) }
        let host = try await hostID()
        if !another, let connection = try await connections.all().first(where: { $0.preset == id }) {
            try await session(connection).signIn(host: host)
            return connection
        }
        let factory = connections.factory
        let credential = try await ChatGPTSignIn(transport: factory.transport, configuration: plans.configuration, userAgent: factory.userAgent, host: host).run()
        return try await connections.add(Connection(preset: ChatGPTProvider.preset), key: try credential.text())
    }
    /// Names this Mac to OpenAI. Random, and the same for every account on it.
    private func hostID() async throws -> String {
        let secrets = connections.factory.secrets
        if let saved = try await secrets.secret(ChatGPT.hostAccount) { return saved }
        let new = "urn:uuid:" + UUID().uuidString.lowercased()
        try await secrets.setSecret(new, for: ChatGPT.hostAccount)
        return new
    }
    private func connect(_ plan: AgentPlan) async throws -> Connection {
        let saved = try await connections.all().first { $0.preset == plan.id }
        let connection = saved ?? Connection(preset: plan.preset)
        try await inspect(plan, connection)
        if known[plan.id]?.status == .needsSignIn {
            if case .terminal = plan.signIn {
                throw AsterError(.unauthorized, LF("%@ no tiene la sesión iniciada. Ejecuta esto en Terminal y vuelve a intentarlo: %@", plan.name, command(plan, saved) ?? plan.name))
            }
            try await provider(plan, connection).use { try await $0.signIn() }
            try await inspect(plan, connection)
            guard known[plan.id]?.status == .ready else { throw plan.signedOut }
        }
        if let saved { return saved }
        return try await connections.add(connection)
    }

    /// Ends the session where Aster holds it and removes the connection. False when OpenAI did not confirm
    /// the end: the person can finish it in ChatGPT's settings. The programs keep their own session.
    @discardableResult public func disconnect(connection id: String) async throws -> Bool {
        guard let connection = try await connections.connection(id) else { return true }
        let isConfirmed = connection.preset == ChatGPTProvider.preset.id ? try await session(connection).signOut() : true
        plans.forget(id)
        known[connection.preset] = nil
        try await connections.remove(id)
        return isConfirmed
    }
    public func setBackground(_ isAllowed: Bool, connection id: String) async throws {
        guard var connection = try await connections.connection(id) else { return }
        connection.allowsBackground = isAllowed
        try await connections.update(connection)
    }
}
