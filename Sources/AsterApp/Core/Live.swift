import AppKit
import AsterAI
import AsterKit
import AsterMac
import AsterPolicy
import AsterPulse
import AsterStore
import Foundation

extension AppCore {
    /// Joins the real modules: with the files of `Live`, the only place that names their concrete types.
    static func live(preferences: Preferences, folders: AsterFolders, notifier: CardNotifier) async throws -> AppCore {
        let desk = ApprovalDesk(), shelf = FolderShelf(root: folders.files)
        // The voice needs the workspace, which is not open yet, and Lumi asks whether it is listening.
        let microphone = Locked(false)
        let openPage: @Sendable (URL) async -> Bool = { page in await MainActor.run { NSWorkspace.shared.open(page) } }
        let modules = try await Modules.open(folders: folders, notifier: notifier, desk: desk, browser: LoopbackSignIn(openPage: openPage), shelf: shelf, openPage: openPage, isListening: { microphone.current })
        Startup.mark("modules ready")
        let store = modules.store
        let voice = LiveVoice(store: store, preferences: (try? await store.value(VoicePreferences.self, for: SavedKey.voice)) ?? VoicePreferences(), isListening: microphone)
        let system = LiveSystem(store: store, shortcuts: (try? await store.value(LiveSystem.Shortcuts.self, for: SavedKey.shortcuts)) ?? .init())
        let privacy = LivePrivacy(store: store, limits: modules.limits, policy: modules.policy, grants: modules.grants, secrets: modules.secrets)
        let services = Services(
            store: store, router: modules.router, policy: modules.gate, agent: LiveAgent(agent: modules.turns, missions: modules.missions, store: store, voice: voice), audit: modules.audit,
            secrets: modules.secrets, models: LiveModels(catalog: modules.catalog, router: modules.router), missions: LiveMissions(missions: modules.missions, folder: folders.files),
            agenda: LiveAgenda(events: modules.events), files: shelf, skills: LiveSkills(library: modules.skills, connectors: modules.connectors), dictation: LiveDictation(voice: voice), describe: modules.describe)
        let panels = PanelServices(
            lumi: LiveLumi(lumi: modules.lumi, hub: modules.hubWork), estela: modules.flow,
            estelaSettings: LiveEstelaSettings(flow: modules.flow, limits: modules.limits, store: store, desktop: modules.desktop, recipes: modules.recipes),
            skills: modules.skills,
            connections: LiveConnections(store: modules.connections, catalog: modules.catalog, router: modules.router, directory: modules.planDirectory), access: LiveAccess(host: modules.host), system: system, voice: voice,
            privacy: privacy, connectors: LiveConnectors(manager: modules.connectors), search: LiveSearch(store: store, secrets: modules.secrets), phone: LivePhone(host: modules.remote, store: store),
            company: LiveCompany(hub: modules.hub, managed: modules.managed, policy: modules.policy, connections: modules.connections, catalog: modules.catalog, audit: modules.audit, follower: modules.follower, work: modules.hubWork, version: Modules.version, openPage: openPage),
            audit: modules.audit)
        let core = AppCore(services: services, panels: panels, preferences: preferences, approvals: desk)
        core.connect(modules, system: system)
        Startup.mark("app ready")
        core.live = Task { [weak core] in
            await core?.welcomeBack(modules, folders: folders)
            await modules.warmUp()
            try? await privacy.tidy()
            await modules.follow()
        }
        return core
    }

    private func connect(_ modules: Modules, system: LiveSystem) {
        answerCard = { [weak self] action, card in
            let outcome = try await modules.lumi.perform(action, on: card.id)
            // Acting on a card is the clearest sign that it was worth it.
            try await modules.lumi.feedback(card.id, .useful)
            if case .review(let draft) = outcome { self?.review(draft) }
        }
        judgeCard = { card, opinion in try await modules.lumi.feedback(card.id, opinion) }
        findLumi = { try await modules.lumi.homeConversation().id }
        forget = { id in
            try? await modules.agent.forget(id)
            try? await modules.missions.forget(id)
        }
        activateShortcuts = { [weak self] in
            let taken = system.activate([
                .estela: { press in self?.pressEstela(press) },
                .newChat: { press in
                    guard press == .pressed else { return }
                    self?.newChat()
                    self?.showMain()
                }])
            if !taken.isEmpty { self?.show(Notice(text: L("Otra app usa el atajo de Aster. Elige otro en Ajustes › General."))) }
        }
        shutDown = { [weak self] in self?.live?.cancel(); await modules.shutDown() }
    }

    /// Says what happened to the person's data since the last time: a repaired database or the move from 0.6.
    private func welcomeBack(_ modules: Modules, folders: AsterFolders) async {
        if let recovery = modules.store.recovery { show(Notice(text: recovery.message), for: .seconds(12)) }
        let old = folders.root.appending(path: "state.json"), key = "legacy.imported"
        guard FileManager.default.fileExists(atPath: old.path), (try? await modules.store.value(Bool.self, for: key)) != true else { return }
        do {
            let summary = try await modules.store.importLegacy(from: old)
            try await modules.store.set(true, for: key)
            let profile = summary.profile
            for text in [profile.userName.isEmpty ? "" : LF("La persona se llama %@.", profile.userName), profile.instructions] where !text.isEmpty { try await modules.store.save(Memory(text: text)) }
            if !summary.isEmpty { show(Notice(text: LF("He traído %@ conversaciones de Aster 0.6. Tu archivo anterior sigue en su sitio.", "\(summary.conversations)")), for: .seconds(8)) }
        } catch { library.report(error) }
    }
}

/// Lumi, and the ready-made responsibilities offered to whoever has none.
nonisolated struct LiveLumi: LumiControlling {
    let lumi: Lumi, hub: HubWork
    func status() async -> LumiStatus { await lumi.status() }
    func events() async -> AsyncStream<LumiEvent> { await lumi.events() }
    func currentPreferences() async throws -> LumiPreferences { try await lumi.currentPreferences() }
    func update(_ preferences: LumiPreferences) async throws { try await lumi.update(preferences) }
    func pause(until: Date?) async throws { try await lumi.pause(until: until) }
    func resume() async throws { try await lumi.resume() }
    func run(_ responsibility: UUID) async throws { if try await hub.looksAfter(responsibility) { try await hub.run(responsibility) } else { try await lumi.run(responsibility) } }
    func draft(from sentence: String) async throws -> Responsibility { try await lumi.draft(from: sentence) }
    func suggestions() async -> [Responsibility] {
        [Responsibility(title: L("Respuestas pendientes"), brief: L("Avísame si alguien espera mi respuesta desde hace más de dos días y prepara un borrador."), trigger: .signal([.mail])),
         Responsibility(title: L("Preparar reuniones"), brief: L("Una hora antes de cada reunión, dame lo último que hablé con esas personas y los documentos relacionados."), trigger: .signal([.calendar]), autonomy: .observe),
         Responsibility(title: L("Resumen del viernes"), brief: L("Resume la semana de cada proyecto: qué avanzó, qué está parado y qué toca."), trigger: .schedule(hour: 16, minute: 0, weekdays: [6], timeZone: TimeZone.current.identifier))]
    }
}
