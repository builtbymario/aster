import AsterAgent
import AsterAI
import AsterFlow
import AsterKit
import AsterMac
import AsterPolicy
import AsterPulse
import AsterStore
import Foundation

// Sample answers for `--demo`, the screenshots and the tests. Everything stays in memory.

actor DemoLumi: LumiControlling {
    private let hub = Broadcast<LumiEvent>()
    private let store: any WorkspaceStore
    private var chosen = LumiPreferences()
    private var paused = false
    init(store: any WorkspaceStore) {
        self.store = store
        chosen.tone = "Breve y directo"
        chosen.actions = [.mail: .ask, .calendar: .allowWhenRequested, .reminders: .allow, .purchases: .handOff]
    }
    func status() async -> LumiStatus {
        let wake = (try? await store.responsibilities())?.filter { $0.enabled && $0.hub != true }.compactMap(\.nextRun).min()
        return LumiStatus(phase: !chosen.enabled ? .off : paused ? .paused : .resting, nextWake: paused || !chosen.enabled ? nil : wake, spentToday: 0.12, dailyBudget: chosen.dailyBudget)
    }
    func events() -> AsyncStream<LumiEvent> { hub.stream() }
    func currentPreferences() -> LumiPreferences { chosen }
    func update(_ preferences: LumiPreferences) async { chosen = preferences; hub.send(.status(await status())) }
    func pause(until: Date?) async { paused = true; hub.send(.status(await status())) }
    func resume() async { paused = false; hub.send(.status(await status())) }
    func draft(from sentence: String) -> Responsibility {
        Responsibility(title: "Facturas sin pagar", brief: sentence, trigger: .schedule(hour: 9, minute: 0, weekdays: [2, 3, 4, 5, 6], timeZone: "Europe/Madrid"), autonomy: .prepare)
    }
    func suggestions() -> [Responsibility] {
        [Responsibility(title: "Respuestas pendientes", brief: "Avísame si alguien espera mi respuesta más de dos días y prepara un borrador.", trigger: .signal([.mail])),
         Responsibility(title: "Preparar reuniones", brief: "Una hora antes de cada reunión, dame lo último que hablamos con esas personas.", trigger: .signal([.calendar]), autonomy: .observe),
         Responsibility(title: "Resumen del viernes", brief: "Resume la semana de cada proyecto: qué avanzó, qué está parado y qué toca.", trigger: .schedule(hour: 16, minute: 0, weekdays: [6], timeZone: "Europe/Madrid"))]
    }
    func run(_ responsibility: UUID) async throws {
        guard let item = try await store.responsibilities().first(where: { $0.id == responsibility }) else { throw AsterError(.notFound, L("Ese encargo ya no existe.")) }
        let record = RunRecord(feature: "lumi", title: item.title, status: .completed, started: Date().addingTimeInterval(-6), ended: Date(), responsibility: item.id,
                               steps: [RunStep(title: "Mirar qué ha cambiado", milliseconds: 210)], summary: "Sin novedades.")
        try await store.save(record)
    }
}

nonisolated final class DemoEstela: EstelaRunning {
    private let hub = Broadcast<FlowEvent>()
    func run(_ command: String, caller: ActionState) -> AsyncStream<FlowEvent> {
        AsyncStream { feed in
            let work = Task { [hub] in
                func send(_ event: FlowEvent) { feed.yield(event); hub.send(event) }
                var record = RunRecord(feature: "flow", title: command)
                send(.started(run: record.id, command: command))
                send(.understood(.recipe, milliseconds: 2))
                for (index, title) in ["Abrir Notas", "Crear una nota", "Escribir el título"].enumerated() {
                    send(.stepStarted(number: index + 1, title: title))
                    try? await Task.sleep(for: .milliseconds(450))
                    if Task.isCancelled { return }
                    record.steps.append(RunStep(title: title, milliseconds: 60))
                }
                record.status = .completed; record.ended = Date()
                send(.finished(FlowResult(status: .completed, message: "Nota creada en «Reuniones».", record: record)))
                feed.finish()
            }
            feed.onTermination = { _ in work.cancel() }
        }
    }
    func hear(partial text: String) async {}
    func hear(final text: String) async -> AsyncStream<FlowEvent> { run(text, caller: ActionState(feature: "flow")) }
    func stopHearing() async {}
    func events() -> AsyncStream<FlowEvent> { hub.stream() }
    func answer(_ answer: FlowAnswer) {}
    func resume() {}
    func stop() {}
    func saveLastTask() async throws -> Recipe { Recipe(pattern: "crea una nota", title: "Crear una nota", steps: []) }
}
actor DemoEstelaSettings: EstelaConfiguring {
    private var chosen = EstelaPreferences()
    nonisolated let recipes: any RecipeStore = MemoryRecipeStore([
        Recipe(pattern: "exporta la hoja de ventas a pdf", title: "Exportar la hoja de ventas a PDF", steps: [], state: .active, successes: 14, created: Date().addingTimeInterval(-20 * 86400)),
        Recipe(pattern: "pon musica para trabajar", title: "Poner música para trabajar", steps: [], state: .active, successes: 31, created: Date().addingTimeInterval(-40 * 86400)),
        Recipe(pattern: "crea una nota de reunion con {1}", title: "Crear una nota de reunión", steps: [], state: .learning, successes: 1, created: Date().addingTimeInterval(-86400)),
    ])
    func preferences() -> EstelaPreferences { chosen }
    func save(_ preferences: EstelaPreferences) { chosen = preferences }
    func apps() -> [AppRef] {
        [("com.apple.Notes", "Notas"), ("com.apple.mail", "Mail"), ("com.apple.finder", "Finder"), ("com.apple.Safari", "Safari"), ("com.apple.iWork.Numbers", "Numbers"), ("com.apple.Music", "Música"), ("com.apple.keychainaccess", "Acceso a Llaveros")]
            .map { AppRef(bundleID: $0.0, name: $0.1) }
    }
}

actor DemoConnections: ConnectionManaging {
    private var fixed: [ModelTier: ModelRef] = [.deep: ModelRef(provider: "claude", model: "claude-opus-5-6")]
    private var chosen = ModelRouter.Settings(monthlyBudgetUSD: 40)
    func discover() -> [FoundProvider] {
        [FoundProvider(id: "ollama", name: "Ollama", detail: "En marcha, con 3 modelos", way: .ready(Connection(id: "ollama", preset: "ollama", name: "Ollama", kind: .local))),
         FoundProvider(id: "copilot", name: "GitHub Copilot", detail: "Instalado en este Mac", way: .plan(Self.sample))]
    }
    func check(_ connection: Connection, key: String?) throws -> Int {
        guard key?.contains("mala") != true else { throw AsterError(.unauthorized, L("La clave no es válida. Cópiala otra vez y vuelve a probar.")) }
        return 14
    }
    func add(_ connection: Connection, key: String?) {}
    func remove(_ id: String) {}
    private var background: Set<String> = []
    func signIn(plan: String) {}
    func setBackground(_ isAllowed: Bool, connection id: String) { if isAllowed { background.insert(id) } else { background.remove(id) } }
    nonisolated static let sample = PlanEntry(id: "copilot", name: "GitHub Copilot", plan: L("Plan de GitHub Copilot"), status: .installed, note: L("Usa tu plan de Copilot con su programa oficial. GitHub ofrece esta conexión en vista previa."), action: .connect,
                                              policy: URL(string: "https://docs.github.com/en/copilot/reference/copilot-cli-reference/acp-server"))
    nonisolated static let forbidden = PlanEntry(id: "claude-plan", name: "Claude", plan: L("Claude Pro, Max, Ultra, Team o Enterprise"), status: .notAllowed, note: L("Anthropic no permite que otras apps usen la sesión de Claude ni la cuota de sus planes. La alternativa es una clave de API: Max, Ultra y Team incluyen cada mes crédito para la API, que se activa en Ajustes › Facturación de claude.ai."), action: .useInstead(preset: "anthropic"),
                                                 policy: URL(string: "https://code.claude.com/docs/en/legal-and-compliance"))
    func plans() -> [PlanEntry] {
        [PlanEntry(id: "codex", name: "Codex", plan: L("Plan de ChatGPT"), status: .ready, note: L("Usa tu plan de ChatGPT con el Codex instalado en este Mac, y muestra lo que queda de cada límite."), account: "Plus", connection: "codex", allowsBackground: background.contains("codex")),
         Self.sample, PlanEntry(id: "chatgpt", name: "ChatGPT", plan: L("Plan de ChatGPT"), status: .needsSignIn, note: L("Usa tu plan de ChatGPT. Los límites son los de tu plan y se comparten con el resto de apps."), action: .connect),
         PlanEntry(id: "grok-build", name: "Grok", plan: L("SuperGrok o X Premium"), status: .needsSignIn, note: L("Usa tu plan de Grok con su programa oficial."), action: .terminal("grok login")),
         PlanEntry(id: "mistral-vibe", name: "Mistral Vibe", plan: L("Mistral Pro, Max o Team"), status: .needsInstall, note: L("Usa tu plan de Mistral con su programa oficial. Su equipo acepta este uso, aunque sus condiciones no lo mencionan. Una clave de API gastaría otro cupo."), action: URL(string: "https://mistral.ai/vibe").map(PlanEntry.Action.install)),
         PlanEntry(id: "kimi-code", name: "Kimi Code", plan: L("Plan de Kimi"), status: .needsKey, note: L("Gasta tu plan Kimi Code con una clave del plan."), action: .addKey(preset: "kimi-code")), Self.forbidden]
    }
    func tiers() -> [ModelTier: ModelRef] { fixed }
    func choose(_ ref: ModelRef?, for tier: ModelTier) { fixed[tier] = ref }
    func settings() -> ModelRouter.Settings { chosen }
    func save(_ settings: ModelRouter.Settings) { chosen = settings }
    func spentThisMonth() -> Double { 11.4 }
}

actor DemoAccess: SystemAccess {
    private var states: [AccessKind: AccessState] = [.accessibility: .granted, .microphone: .granted, .speech: .granted, .calendar: .granted, .notifications: .granted, .contacts: .denied]
    func state(_ kind: AccessKind) -> AccessState { states[kind] ?? .notAsked }
    func request(_ kind: AccessKind) -> AccessState { states[kind] = .granted; return .granted }
}

actor DemoSystem: SystemIntegration {
    private var login = true
    private var keys: [GlobalShortcut: HotKey] = [.estela: .standard]
    func opensAtLogin() -> Bool { login }
    func setOpensAtLogin(_ on: Bool) { login = on }
    func shortcut(_ use: GlobalShortcut) -> HotKey? { keys[use] }
    func setShortcut(_ key: HotKey?, for use: GlobalShortcut) throws {
        if let key, keys.contains(where: { $0.key != use && $0.value == key }) { throw AsterError(.invalidInput, L("Ya lo usas en Aster para otra cosa.")) }
        keys[use] = key
    }
}

actor DemoVoice: VoiceControlling {
    private var chosen = VoicePreferences()
    func preferences() -> VoicePreferences { chosen }
    func save(_ preferences: VoicePreferences) { chosen = preferences }
    func languages() -> [VoiceChoice] { [.init(id: "es-ES", name: "Español (España)", detail: "En este Mac"), .init(id: "en-US", name: "English (US)", detail: "En este Mac"), .init(id: "ca-ES", name: "Català", detail: "Servicio de Apple")] }
    func voices(language: String?) -> [VoiceChoice] { [.init(id: "monica", name: "Mónica", detail: "Mejorada"), .init(id: "jorge", name: "Jorge", detail: "Básica")] }
    func speakSample(voice: String?) {}
    nonisolated func listen(holding: Bool) -> AsyncThrowingStream<DictationUpdate, any Error> {
        AsyncThrowingStream { feed in for update in [DictationUpdate.listening, .level(0.6), .text("Crea una nota con lo que hablamos"), .finished("Crea una nota con lo que hablamos")] { feed.yield(update) }; feed.finish() }
    }
    nonisolated func finish() {}
    nonisolated func cancel() {}
}

actor DemoPrivacy: PrivacyManaging {
    private var chosen = PrivacyPreferences(hidePersonalData: true)
    private var shared = [FolderGrant(url: URL(filePath: "/Users/marta/Documents/Brisa"), writable: true), FolderGrant(url: URL(filePath: "/Users/marta/Downloads"))]
    private var saved = [
        SavedRule(tool: "create_event", rule: .allow, example: "Crear eventos en el calendario «Trabajo»", created: Date().addingTimeInterval(-6 * 86400)),
        SavedRule(tool: "write_file", rule: .allow, example: "Guardar archivos en «Brisa»", created: Date().addingTimeInterval(-21 * 86400)),
    ]
    func preferences() -> PrivacyPreferences { chosen }
    func save(_ preferences: PrivacyPreferences) { chosen = preferences }
    func folders() -> [FolderGrant] { shared }
    func addFolder(_ url: URL, writable: Bool) { if !shared.contains(where: { $0.url == url }) { shared.append(FolderGrant(url: url, writable: writable)) } }
    func removeFolder(_ id: UUID) { shared.removeAll { $0.id == id } }
    func rules() -> [SavedRule] { saved }
    func revoke(_ id: SavedRule.ID) { saved.removeAll { $0.id == id } }
    func export(to url: URL) throws { throw AsterError(.unsupported, L("El espacio de ejemplo no se puede exportar.")) }
    func deleteEverything() throws { throw AsterError(.unsupported, L("El espacio de ejemplo se borra solo al cerrar Aster.")) }
}

actor DemoConnectors: ConnectorManaging {
    private var list = [
        ConnectorInfo(server: MCPServer(name: "Notion", connection: .process(command: "", arguments: [], folder: nil), trusted: true, disabledTools: ["delete-pages"]), tools: [
            .init(name: "search", summary: "Buscar páginas y bases de datos", effect: .readExternal), .init(name: "fetch", summary: "Leer una página", effect: .readExternal),
            .init(name: "create-pages", summary: "Crear páginas", effect: .writeExternal), .init(name: "delete-pages", summary: "Eliminar páginas", effect: .irreversible)]),
        ConnectorInfo(server: MCPServer(name: "Contabilidad", connection: .process(command: "npx", arguments: ["-y", "contabilidad-mcp"], folder: nil)), status: .failed("No arranca: falta Node. Instálalo y vuelve a probar.")),
        ConnectorInfo(server: MCPServer(name: "Linear", connection: .process(command: "", arguments: [], folder: nil)), status: .needsSignIn),
    ]
    init() {
        for (index, address) in [(0, "https://mcp.notion.com/mcp"), (2, "https://mcp.linear.app/mcp")] { if let url = URL(string: address) { list[index].server.connection = .web(url) } }
    }
    nonisolated static let sample = ConnectorInfo(server: MCPServer(name: "Linear", connection: .process(command: "", arguments: [], folder: nil)), toReview: [
        .init(name: "list_issues", summary: "Lista las incidencias de un equipo.", effect: .readExternal), .init(name: "create_issue", summary: "Crea una incidencia.", effect: .writeExternal),
        .init(name: "update_issue", summary: "Cambia el estado, la persona o el texto de una incidencia y avisa a quien la sigue.", effect: .writeExternal, previous: "Cambia el estado de una incidencia.")])
    func connectors() -> [ConnectorInfo] { list }
    func connect(_ offer: ConnectorOffer, secret: String?, clientID: String?) {
        var new = Self.sample; new.server = MCPServer(name: offer.name, connection: .web(offer.address)); list.append(new)
    }
    func approve(_ id: UUID, tools: Set<String>) {
        guard let index = list.firstIndex(where: { $0.id == id }) else { return }
        list[index].tools += list[index].toReview.filter { tools.contains($0.name) }.map { var tool = $0; tool.previous = nil; return tool }
        list[index].toReview.removeAll { tools.contains($0.name) }
    }
    func catalogue() -> [ConnectorOffer] {
        [("github", "GitHub", "Repositorios, incidencias y cambios", "https://api.githubcopilot.com/mcp/"), ("notion", "Notion", "Páginas y bases de datos", "https://mcp.notion.com/mcp"), ("stripe", "Stripe", "Cobros, clientes y facturas", "https://mcp.stripe.com")]
            .compactMap { offer in URL(string: offer.3).map { ConnectorOffer(id: offer.0, name: offer.1, summary: offer.2, address: $0, needs: offer.0 == "github" ? .token : .browser, note: offer.0 == "github" ? "Crea un token personal en GitHub con los permisos justos." : nil) } }
    }
    func save(_ server: MCPServer) { if let index = list.firstIndex(where: { $0.id == server.id }) { list[index].server = server } else { list.append(ConnectorInfo(server: server)) } }
    func add(json: String) throws -> Int { throw AsterError(.invalidInput, L("El JSON no tiene ningún servidor en «mcpServers».")) }
    func signIn(_ id: UUID) { if let index = list.firstIndex(where: { $0.id == id }) { list[index].status = .ready; list[index].toReview = Self.sample.toReview } }
    func remove(_ id: UUID) { list.removeAll { $0.id == id } }
}

actor DemoSearch: WebSearching {
    private var chosen: WebSearchService? = .brave
    func service() -> WebSearchService? { chosen }
    func save(_ service: WebSearchService?, key: String?) { chosen = service }
}

actor DemoPhone: PhonePairing {
    private var address: String? = "wss://relay.brisacafes.example"
    func relay() -> String? { address }
    func setRelay(_ address: String) { self.address = address }
    private var known = [PairedPhone(id: "p1", name: "iPhone de Marta", lastSeen: Date().addingTimeInterval(-900))]
    func phones() -> [PairedPhone] { known }
    func invite() -> PairingInvitation { PairingInvitation(link: "aster://pair?demo=1&code=EJEMPLO-0000", expires: Date().addingTimeInterval(600)) }
    func waitForPhone() async throws -> PairedPhone { try await Task.sleep(for: .seconds(3600)); throw AsterError(.timeout, L("El código ha caducado. Crea otro.")) }
    func remove(_ id: String) { known.removeAll { $0.id == id } }
}

actor DemoCompany: CompanyManaging {
    private var current: CompanyState? = {
        var policy = ManagedPolicy()
        policy.organization = "Brisa Cafés"; policy.blockedApps = ["com.apple.keychainaccess"]; policy.monthlyBudgetUSD = 40; policy.redactPersonalData = true; policy.maximumAutonomy = .ask
        return CompanyState(policy: policy, hub: URL(string: "https://aster.brisacafes.example"), person: "Marta Olmo", team: "Ventas", checked: Date().addingTimeInterval(-1500))
    }()
    func state() -> CompanyState? { current }
    func enroll(hub: URL, code: String) throws { throw AsterError(.network, L("El espacio de ejemplo no se conecta a ningún Hub.")) }
    func signIn(hub: URL) throws { throw AsterError(.network, L("El espacio de ejemplo no se conecta a ningún Hub.")) }
    func refresh() { current?.checked = Date() }
    func leave() { current = nil }
}

/// The real audit log, in memory, with a month of the sample company.
actor DemoAudit: AuditReading {
    private var log: AuditDatabase?
    private func open() async throws -> AuditDatabase {
        if let log { return log }
        let new = try AuditDatabase.inMemory()
        log = new
        let rows = [
            ("approval.decision", "user", "Enviar un correo a compras@hotelmiramar.es", "asked"), ("model.request", "aster", "claude/claude-opus-5-6", "ok"), ("tool.run", "aster", "read_file", "ok"),
            ("flow.step", "flow", "Notas · Nota nueva", "ok"), ("tool.run", "lumi", "read_mail", "ok"), ("policy.block", "flow", "Acceso a Llaveros", "blocked"),
            ("settings.change", "user", "lumi.dailyBudget", "ok"), ("model.request", "lumi", "claude/claude-haiku-5-5", "ok"), ("tool.run", "aster", "create_event", "failed"),
        ]
        for index in (0..<240).reversed() {
            let row = rows[index % rows.count]
            await new.append(AuditEvent(date: Date().addingTimeInterval(Double(-index * 10_700)), action: row.0, actor: row.1, target: row.2, outcome: row.3))
        }
        return new
    }
    func entries(_ filter: AuditFilter, limit: Int, before: Int?) async throws -> [AuditEntry] { try await open().entries(filter, limit: limit, before: before) }
    func verify() async throws -> AuditVerification { try await open().verify() }
    func export(_ format: AuditExportFormat, to url: URL, filter: AuditFilter) async throws -> Int { try await open().export(format, to: url, filter: filter) }
}

/// Runs and usage the sample company needs for Lumi's history and the Activity screens.
nonisolated enum PreviewPanels {
    static func extend(_ sample: inout PreviewData.Workspace, now: Date = Date()) {
        func ago(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3600) }
        func run(_ feature: String, _ title: String, _ status: RunStatus, _ hours: Double, _ care: Responsibility?, _ steps: [(String, String, Double)], _ summary: String) -> RunRecord {
            let total = steps.reduce(0) { $0 + $1.2 }
            var date = ago(hours)
            return RunRecord(feature: feature, title: title, status: status, started: ago(hours), ended: ago(hours).addingTimeInterval(total / 1000), responsibility: care?.id, steps: steps.enumerated().map { index, step in
                defer { date += step.2 / 1000 }
                return RunStep(date: date, title: step.0, detail: step.1, status: status == .failed && index == steps.count - 1 ? .failed : .completed, milliseconds: step.2)
            }, summary: summary)
        }
        let cares = sample.responsibilities
        if cares.count >= 3 {
            for (index, hours) in [0.7, 5, 26, 49].enumerated() {
                sample.runs.append(run("lumi", cares[0].title, .completed, hours, cares[0], [("Mirar el correo nuevo", "\(4 + index) mensajes", 340), ("Separar lo que espera respuesta", "", 1800), ("Preparar borradores", index == 0 ? "3 borradores" : "1 borrador", 4200)], index == 0 ? "Tres clientes necesitan respuesta hoy." : "Un borrador preparado."))
            }
            sample.runs.append(run("lumi", cares[1].title, .completed, 4, cares[1], [("Leer las facturas pendientes", "12 archivos", 620), ("Comparar con los pagos", "", 2400)], "Vencen dos facturas esta semana."))
            sample.runs.append(run("lumi", cares[2].title, .failed, 35, cares[2], [("Consultar la web de la ICO", "La página no responde", 15000)], "No se pudo leer el precio. Lo intentará de nuevo."))
        }
        sample.runs.append(run("flow", "Exportar la hoja de ventas a PDF", .completed, 2.2, nil, [("Abrir Numbers", "", 410), ("Archivo → Exportar a → PDF", "", 96), ("Guardar en «Brisa»", "", 730)], "Guardado como «Ventas diciembre.pdf»."))
        sample.runs.append(run("flow", "Poner música para trabajar", .completed, 27, nil, [("Abrir Música", "", 180), ("Reproducir «Concentración»", "", 130)], ""))
        sample.runs.append(run("mission", "Plan de contenidos de enero", .stopped, 51, nil, [("Revisar lo publicado", "", 41000), ("Proponer temas", "", 63000)], "La paraste tú."))
        let models = [ModelRef(provider: "openai", model: "gpt-6.2-sol"), ModelRef(provider: "openai", model: "gpt-6-luna")]
        for day in 0..<30 {
            let output = 2600 + (day * 613) % 7400
            let ref = models[day % 3 == 0 ? 0 : 1]
            sample.usage.append(UsageRecord(date: ago(Double(day * 24) + 0.4), ref: ref, context: .init(feature: day.isMultiple(of: 2) ? "chat" : "flow", project: sample.projects.indices.contains(day % 4) ? sample.projects[day % 4].id : nil),
                                            usage: .init(input: output * 7, output: output, cachedInput: output * 2), cost: Double(output) * (day % 3 == 0 ? 0.00011 : 0.00003), firstTokenMS: 380, totalMS: 4100))
        }
    }
}
