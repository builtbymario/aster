import AsterAgent
import AsterAI
import AsterFlow
import AsterKit
import AsterMac
import AsterPolicy
import AsterPulse
import AsterStore
import Foundation
import os

/// The real modules, made once in the order they need each other. Only `Live` names these types.
nonisolated struct Modules: Sendable {
    let folders: AsterFolders
    let store: WorkspaceDatabase
    let audit: AuditDatabase
    let secrets: KeychainSecrets
    let transport: URLSessionTransport

    let managed: ManagedPreferences
    let policy: PolicyEngine
    /// The same gate for the agent and for Lumi, so the person's rules for her actions reach both.
    let gate: LumiGate
    let hub: HubClient
    let follower: HubFollower
    let hubWork: HubWork
    let limits: PersonalLimits

    let connections: ConnectionStore
    let catalog: ModelCatalog
    let router: ModelRouter
    let plans: Plans
    let planDirectory: PlanDirectory

    let approvals: RemoteApprovals
    let grants: FileGrants
    let events: EventStore
    let connectors: MCPManager
    let skills: SkillLibrary
    let agent: AgentEngine
    let missions: MissionEngine
    /// The sentence shown for a tool call of the history.
    let describe: @Sendable (ToolCall) -> String

    let desktop: MacDesktop
    let recipes: FileRecipeStore
    let flow: FlowEngine

    let host: MacPulseHost
    let lumi: Lumi
    /// The agent for whoever writes, also from the iPhone: in her own conversation it answers as Lumi.
    let turns: LumiTurns
    let remote: RemoteHost

    /// Holds the workspace: a second copy of Aster would write over the first one's work.
    private let instance: SingleInstance

    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0" }

    /// - Parameters:
    ///   - notifier: shows Lumi's cards outside the windows; it exists before the workspace does.
    ///   - desk: shows approvals in this Mac's windows.
    ///   - shelf: the files of each project, which its agents hear about.
    ///   - openPage: opens a page in the browser.
    ///   - isListening: whether the microphone is on, so Lumi does not interrupt.
    static func open(folders: AsterFolders, notifier: CardNotifier, desk: any ApprovalCenter, browser: any SignInBrowser, shelf: FolderShelf, openPage: @escaping @Sendable (URL) async -> Bool,
                     isListening: @escaping @Sendable () -> Bool) async throws -> Modules {
        try folders.prepare()
        guard let instance = try SingleInstance.claim(folders.root) else { throw AsterError(.storage, L("Aster ya está abierto. Ciérralo antes de abrir otra copia.")) }
        try? FileManager.default.removeItem(at: folders.attachments)
        Startup.mark("folder ready")
        let secrets = KeychainSecrets()
        async let openedStore = WorkspaceDatabase.open(at: folders.workspace)
        async let openedAudit = AuditDatabase.open(at: folders.audit, key: try AuditKey.current(in: secrets))
        let store = try await openedStore
        Startup.mark("workspace open")
        let audit = try await openedAudit
        Startup.mark("audit open")
        let transport = URLSessionTransport()

        let managed = ManagedPreferences(), personal = try await PersonalSettings.saved(in: store)
        let policy = PolicyEngine(mdm: managed.read().policy, settings: personal, rules: PolicyStorage(store: store, key: SavedKey.rules), inspector: MacDocuments.inspector)
        try await policy.load()
        let hub = HubClient(transport: transport, secrets: secrets, storage: PolicyStorage(store: store, key: SavedKey.hub))
        // The last signed policy applies from the first moment, also without a connection.
        policy.update(hub: await hub.policy()?.policy)
        Startup.mark("rules loaded")
        let limits = PersonalLimits(store: store, policy: policy, current: personal), gate = LumiGate(policy)

        let approvals = RemoteApprovals(desk)
        let factory = ProviderFactory(transport: transport, secrets: secrets, userAgent: "aster/" + version)
        _ = OnDevice.register(in: factory)
        let plans = Plans(PlanConfiguration(appVersion: version, folder: folders.root.appending(path: "plans", directoryHint: .isDirectory), openURL: openPage, approve: { await approvals.ask($0) }))
        plans.register(in: factory)
        let connections = ConnectionStore(store: store, factory: factory)
        let catalog = ModelCatalog(connections: connections)
        let router = ModelRouter(catalog: catalog, connections: connections, gate: policy, audit: audit)

        let desktop = MacDesktop(), recipes = FileRecipeStore(folder: folders.recipes)
        let flow = FlowEngine(driver: desktop, gate: policy, approvals: approvals, router: router, audit: audit, recipes: recipes,
                              configuration: LiveEstelaSettings.configuration(await LiveEstelaSettings.saved(in: store)))

        let grants = FileGrants(store: store), events = EventStore()
        // Granting the home folder must not open Aster's own data; its Files folder stays open.
        let files = FileAccess(ownFolder: folders.files, protected: [folders.root], grants: { await grants.grants() + [FileGrant(folder: folders.attachments, writable: false)] })
        let builtIn = BuiltInTools(store: store, files: files, web: WebAccess(transport: transport, guarding: { policy.webGuard() }), search: { await WebSearchChoice.client(store: store, secrets: secrets, transport: transport, policy: policy) },
                                   readers: MacDocuments.readers, exporters: MacDocuments.exporters, managed: { await policy.managed() })
        let connectors = MCPManager(.init(store: store, secrets: secrets, transport: transport, rules: { policy.webGuard(localHosts: $0) }, refusal: { policy.refusal(mcpServer: $0, address: $1) }, browser: browser,
                                          toolsChanged: { names in for rule in policy.rules() where names.contains(rule.tool) { try? await policy.revoke(rule.id) } }))
        let skills = SkillLibrary(folder: folders.skills, store: store)
        let onMac = MacTools(files: files, events: events, protected: [folders.root], flow: flow)
        let tools = ToolRegistry(core: [builtIn, onMac, skills], extra: [connectors])
        let known = Dictionary((await builtIn.tools() + onMac.tools() + skills.tools()).map { ($0.spec.name, $0) }, uniquingKeysWith: { first, _ in first })

        let host = MacPulseHost(notifier: notifier, isListening: isListening)
        let agent = AgentEngine(models: router, store: store, gate: gate, approvals: approvals, audit: audit, tools: [tools], hooks: [skills, ProjectFilesHook(shelf: shelf, root: folders.files)],
                                attachments: Attachments(readers: MacDocuments.readers, folder: folders.attachments))
        var options = MissionOptions()
        options.power = { let now = await host.power(); return now.lowPower || now.constrained ? .saving : now.onBattery ? .battery : .full }
        let missions = MissionEngine(agent: agent, models: router, store: store, gate: gate, tools: [tools], audit: audit, options: options)

        let lumi = Lumi(store: store, agent: agent, router: router, gate: gate, audit: audit, host: host,
                        sources: [MacSignals.calendar(events), MacSignals.reminders(events), MacSignals.mail(), MacSignals.files { [folders.files] }])
        let hubWork = HubWork(hub: hub, store: store, storage: .init(store: store, key: SavedKey.hubWork)) { await lumi.receive($0) }
        let turns = LumiTurns(agent: agent, lumi: lumi, store: store)
        let remote = RemoteHost(store: store, agent: turns, approvals: approvals, secrets: secrets, folder: folders.remote, audit: audit,
                                isAllowed: { await policy.managed().allowRemote != false }, isReady: { (try? await router.resolve(.automatic(.balanced))) != nil })
        return Modules(folders: folders, store: store, audit: audit, secrets: secrets, transport: transport, managed: managed, policy: policy, gate: gate, hub: hub, follower: HubFollower(hub: hub, policy: policy, audit: audit, responsibilities: hubWork), hubWork: hubWork, limits: limits, connections: connections, catalog: catalog, router: router,
                       plans: plans, planDirectory: PlanDirectory(connections: connections, plans: plans), approvals: approvals, grants: grants, events: events, connectors: connectors, skills: skills, agent: agent,
                       missions: missions, describe: { known[$0.name]?.describe($0.arguments) ?? $0.name.replacingOccurrences(of: "_", with: " ") }, desktop: desktop, recipes: recipes, flow: flow, host: host, lumi: lumi, turns: turns, remote: remote, instance: instance)
    }

    // MARK: Life

    /// Work that can wait until the window is on screen. Nothing here may stop the app from opening.
    func warmUp() async {
        await Task.detached(priority: .utility) { StepReviewer.warmUp() }.value
        await catalog.refresh()
        _ = try? await agent.recover()
        _ = try? await missions.recover(resume: true)
        try? await lumi.start()
        try? await remote.resume()
    }
    /// Follows what changes outside: the company's settings, its Hub and the Mac's power.
    func follow() async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { for await _ in managed.changes() { policy.update(mdm: managed.read().policy) } }
            group.addTask { for await _ in host.environmentChanges() { await missions.powerChanged() } }
            group.addTask { await follower.start() }
            group.addTask {
                // A card answered anywhere, also on the iPhone, needs no notification any more.
                for await change in store.changes() where change == .feed {
                    if let open = try? await store.feed(state: .open, limit: 1000) { await host.keepNotifications(of: Set(open.map(\.id))) }
                }
            }
            group.addTask { for await change in store.changes() where change == .responsibilities { await hubWork.changed() } }
        }
    }
    /// Quits in order: whoever works first, then the databases.
    func shutDown() async {
        await lumi.stop()
        await follower.stop()
        flow.stop()
        await remote.halt()
        await agent.settle()
        plans.stop()
        await connectors.stop()
        await desktop.shutdown()
        await audit.close()
        await store.close()
    }
}

/// How far the launch got and when, in the system log: the only trace when it never ends.
nonisolated enum Startup {
    private static let log = Logger(subsystem: "com.aster.desktop", category: "startup")
    static func mark(_ step: StaticString) { log.notice("\(step.description, privacy: .public) \(Int((ProcessClock.sinceStart() ?? 0) * 1000)) ms") }
}
