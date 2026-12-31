import AppKit
import AsterFlow
import AsterKit
import AsterMac
import AsterPolicy
import AsterStore
import Foundation

/// The person's limits. Estela's settings and Privacy change different parts of the same value.
actor PersonalLimits {
    private let store: any WorkspaceStore, policy: PolicyEngine
    private(set) var current: PersonalSettings
    init(store: any WorkspaceStore, policy: PolicyEngine, current: PersonalSettings) { self.store = store; self.policy = policy; self.current = current }

    func change(_ body: @Sendable (inout PersonalSettings) -> Void) async throws {
        var changed = current
        body(&changed)
        try await store.set(changed, for: SavedKey.policy)
        current = changed
        policy.update(settings: changed)
    }
}

/// Estela's settings: the policy keeps what it may touch, and the engine how it works.
nonisolated struct LiveEstelaSettings: EstelaConfiguring {
    let flow: FlowEngine, limits: PersonalLimits, store: any WorkspaceStore, desktop: MacDesktop, recipes: any RecipeStore

    func preferences() async -> EstelaPreferences { await Self.saved(in: store) }
    func save(_ preferences: EstelaPreferences) async throws {
        try await limits.change { settings in
            settings.limits.allowMacControl = preferences.enabled ? nil : false
            settings.limits.allowedApps = preferences.onlyApps.map { $0.map(\.bundleID) }
            settings.limits.blockedApps = preferences.blockedApps.isEmpty ? nil : preferences.blockedApps.map(\.bundleID)
            // Naming a terminal in the list is the yes that these apps need.
            settings.allowedTools = Set(preferences.onlyApps?.map(\.bundleID) ?? [])
        }
        try await store.set(preferences, for: SavedKey.estela)
        flow.update(Self.configuration(preferences))
    }
    func apps() async -> [AppRef] { await desktop.apps() }

    static func saved(in store: any WorkspaceStore) async -> EstelaPreferences { (try? await store.value(EstelaPreferences.self, for: SavedKey.estela)) ?? EstelaPreferences() }
    static func configuration(_ preferences: EstelaPreferences) -> FlowConfiguration { FlowConfiguration(learns: preferences.learns, asksFirst: preferences.asksFirst) }
}

/// The permissions macOS keeps for Aster.
nonisolated struct LiveAccess: SystemAccess {
    let host: MacPulseHost

    func state(_ kind: AccessKind) async -> AccessState {
        if let control = Self.control(kind) { return control.isGranted ? .granted : .denied }
        if let permission = Self.permission(kind) { return permission.status }
        return await host.notificationsAllowed() ? .granted : .notAsked
    }
    func request(_ kind: AccessKind) async -> AccessState {
        if let control = Self.control(kind) {
            // macOS asks once: from then on only its settings can change the answer.
            if !control.request() { await MainActor.run { _ = NSWorkspace.shared.open(control.settingsURL) } }
            return await state(kind)
        }
        if let permission = Self.permission(kind) {
            if permission.status == .denied { await permission.openSettings() } else { _ = await permission.request() }
            return permission.status
        }
        guard await !host.requestNotifications() else { return .granted }
        if let settings = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") { await MainActor.run { _ = NSWorkspace.shared.open(settings) } }
        return .denied
    }
    private static func control(_ kind: AccessKind) -> ControlPermission? {
        switch kind { case .accessibility: .accessibility; case .screenRecording: .screenRecording; default: nil }
    }
    private static func permission(_ kind: AccessKind) -> Permission? {
        switch kind { case .microphone: .microphone; case .speech: .speech; case .calendar: .calendar; case .reminders: .reminders; case .contacts: .contacts; case .mail: .mail; default: nil }
    }
}

/// Opening at login and the global shortcuts.
@MainActor final class LiveSystem: SystemIntegration {
    nonisolated struct Shortcuts: Codable, Sendable { var estela: HotKey? = .standard, newChat: HotKey? }
    private let keys = HotKeys(), store: any WorkspaceStore
    private var shortcuts: Shortcuts
    /// What each shortcut does; the app fills it in once its windows exist.
    private var actions: [GlobalShortcut: (HotKeyPress) -> Void] = [:]

    init(store: any WorkspaceStore, shortcuts: Shortcuts) { self.store = store; self.shortcuts = shortcuts }

    /// Returns the shortcuts that macOS or another app already has.
    func activate(_ actions: [GlobalShortcut: (HotKeyPress) -> Void]) -> [GlobalShortcut] {
        self.actions = actions
        return GlobalShortcut.allCases.filter { use in
            guard let key = key(use) else { return false }
            do { try register(key, use); return false } catch { return true }
        }
    }
    func opensAtLogin() async -> Bool { LoginItem.state != .off }
    func setOpensAtLogin(_ on: Bool) async throws { if try LoginItem.set(on) == .needsApproval { LoginItem.openSettings() } }
    func shortcut(_ use: GlobalShortcut) async -> HotKey? { key(use) }
    func setShortcut(_ key: HotKey?, for use: GlobalShortcut) async throws {
        let previous = self.key(use)
        keys.unregister(use.rawValue)
        if let key {
            do { try register(key, use) } catch {
                if let previous { try? register(previous, use) }
                throw error
            }
        }
        switch use { case .estela: shortcuts.estela = key; case .newChat: shortcuts.newChat = key }
        try await store.set(shortcuts, for: SavedKey.shortcuts)
    }
    private func key(_ use: GlobalShortcut) -> HotKey? { switch use { case .estela: shortcuts.estela; case .newChat: shortcuts.newChat } }
    private func register(_ key: HotKey, _ use: GlobalShortcut) throws {
        guard let action = actions[use] else { return }
        try keys.register(use.rawValue, key, action: action)
    }
}

/// The microphone and Aster's voice.
@MainActor final class LiveVoice: VoiceControlling {
    private let store: any WorkspaceStore
    private let dictation = Dictation(), speaker = Speaker()
    /// Lumi does not interrupt while the microphone is on.
    private nonisolated let isListening: Locked<Bool>
    private nonisolated let saved: Locked<VoicePreferences>

    init(store: any WorkspaceStore, preferences: VoicePreferences, isListening: Locked<Bool>) {
        self.store = store; self.isListening = isListening
        saved = Locked(preferences)
        speaker.voice = preferences.voice
    }

    nonisolated func preferences() async -> VoicePreferences { saved.current }
    func save(_ preferences: VoicePreferences) async throws {
        try await store.set(preferences, for: SavedKey.voice)
        saved.withLock { $0 = preferences }
        speaker.voice = preferences.voice
        if !preferences.speakReplies { speaker.stop() }
    }
    nonisolated func languages() async -> [VoiceChoice] {
        await Dictation.languages().map { VoiceChoice(id: $0.id, name: $0.name, detail: $0.worksHere ? "" : L("No disponible en este Mac")) }
    }
    nonisolated func voices(language: String?) async -> [VoiceChoice] {
        Speaker.voices(for: language ?? Self.language).map { VoiceChoice(id: $0.id, name: $0.name, detail: $0.quality == .basic ? "" : L("Natural")) }
    }
    func speakSample(voice: String?) async {
        let chosen = speaker.voice
        speaker.voice = voice
        speaker.say(L("Hola, soy Aster. Así sueno cuando te leo una respuesta."), language: saved.current.language ?? Self.language)
        speaker.voice = chosen
    }
    nonisolated func listen(holding: Bool) -> AsyncThrowingStream<DictationUpdate, any Error> {
        let updates = dictation.start(language: saved.current.language ?? Self.language, mode: holding ? .holding : .handsFree)
        isListening.withLock { $0 = true }
        return AsyncThrowingStream { feed in
            let work = Task { [isListening] in
                defer { isListening.withLock { $0 = false } }
                do {
                    await speaker.stop()
                    for try await update in updates { feed.yield(update) }
                    feed.finish()
                } catch { feed.finish(throwing: error) }
            }
            feed.onTermination = { _ in work.cancel() }
        }
    }
    nonisolated func finish() { dictation.finish() }
    nonisolated func cancel() { dictation.cancel() }

    nonisolated var readsReplies: Bool { saved.current.speakReplies }
    /// Reads an answer aloud as it arrives.
    nonisolated func reading(_ events: AsyncThrowingStream<AgentEvent, Error>) -> AsyncThrowingStream<AgentEvent, Error> {
        AsyncThrowingStream { feed in
            let work = Task {
                await begin()
                do {
                    for try await event in events {
                        if case .text(_, let text) = event { await speaker.add(text) }
                        feed.yield(event)
                    }
                    await speaker.finish()
                    feed.finish()
                } catch { await speaker.stop(); feed.finish(throwing: error) }
            }
            feed.onTermination = { reason in
                guard case .cancelled = reason else { return }
                work.cancel()
                Task { await self.speaker.stop() }
            }
        }
    }
    private func begin() { speaker.begin(language: saved.current.language ?? Self.language) }
    private nonisolated static var language: String { Bundle.main.preferredLocalizations.first ?? "es" }
}
