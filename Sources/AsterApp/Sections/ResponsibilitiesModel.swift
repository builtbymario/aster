import AsterKit
import AsterPulse
import Foundation
import Observation

/// Lumi's responsibilities: the list, what is being edited and Lumi's state.
@Observable final class ResponsibilitiesModel {
    private(set) var items: [Responsibility] = []
    private(set) var loaded = false
    private(set) var status: LumiStatus?
    private(set) var suggestions: [Responsibility] = []
    /// Runs of the selected responsibility, newest first.
    private(set) var history: [RunRecord] = []
    /// Asked to run now and not finished yet.
    private(set) var starting: Set<UUID> = []
    var selection: UUID? { didSet { if selection != oldValue { history = []; Task { await loadHistory() } } } }
    var problem: String?

    @ObservationIgnored let store: any WorkspaceStore
    @ObservationIgnored private let lumi: any LumiControlling
    @ObservationIgnored private let delay: Duration
    /// Edited here and not saved yet.
    @ObservationIgnored private var pending: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var hidden: Set<UUID> = []
    /// Just deleted: the person can still bring it back.
    private(set) var deleted: Responsibility?
    @ObservationIgnored private var confirming: Task<Void, Never>?

    init(store: any WorkspaceStore, lumi: any LumiControlling, delay: Duration = .milliseconds(400)) { self.store = store; self.lumi = lumi; self.delay = delay }

    var selected: Responsibility? { selection.flatMap { id in items.first { $0.id == id } } }

    /// Loads and follows changes until the view goes away.
    func follow() async {
        let changes = store.changes(), wakes = await lumi.events()
        await reload(); await loadStatus()
        suggestions = await lumi.suggestions()
        await withTaskGroup(of: Void.self) { group in
            group.addTask { for await change in changes { await self.storeChanged(change) } }
            group.addTask { for await event in wakes { await self.lumiSaid(event) } }
        }
    }
    private func storeChanged(_ change: StoreChange) async {
        switch change {
        case .responsibilities: await reload()
        case .run: await loadHistory()
        default: break
        }
    }
    func reload() async {
        do {
            let fresh = try await store.responsibilities().filter { !hidden.contains($0.id) }
            // What the person is typing wins over the stored copy until it is saved.
            let edited = Dictionary(items.filter { pending[$0.id] != nil }.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
            let merged = fresh.map { stored in edited[stored.id].map { Self.merge(edited: $0, into: stored) } ?? stored }.sorted { $0.created > $1.created }
            if merged != items { items = merged }
            loaded = true
            if selection == nil || !items.contains(where: { $0.id == selection }) { selection = items.first?.id }
        } catch { problem = error.localizedDescription }
    }
    private func lumiSaid(_ event: LumiEvent) { if case .status(let now) = event, now != status { status = now } }
    private func loadStatus() async { status = await lumi.status() }
    func loadHistory() async {
        guard let id = selection else { return }
        let runs = (try? await store.runs(feature: "lumi", limit: 200, before: nil)) ?? []
        let mine = Array(runs.lazy.filter { $0.responsibility == id }.prefix(20))
        if id == selection, mine != history { history = mine }
    }

    // MARK: Changes the person makes

    /// Shows the change at once and saves it when the person stops typing.
    func edit(_ id: UUID, _ change: (inout Responsibility) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        var copy = items[index]; change(&copy)
        guard copy != items[index] else { return }
        items[index] = copy
        pending[id]?.cancel()
        pending[id] = Task { [self] in
            try? await Task.sleep(for: delay)
            if !Task.isCancelled { await flush(id) }
        }
    }
    private func flush(_ id: UUID) async {
        guard let edited = items.first(where: { $0.id == id }) else { pending[id] = nil; return }
        do {
            let stored = try await store.responsibilities().first { $0.id == id }
            pending[id] = nil
            if let stored { try await store.save(Self.merge(edited: edited, into: stored)) }
        } catch { pending[id] = nil; problem = error.localizedDescription }
    }
    func settle() async { for task in pending.values { await task.value } }

    /// Lumi and the Hub write how each run went while the person edits: each side keeps its own fields.
    static func merge(edited: Responsibility, into stored: Responsibility) -> Responsibility {
        var result = edited
        result.lastRun = stored.lastRun
        // Going on with it on this Mac is the answer to what went wrong in the Hub.
        result.problem = edited.hub != true && edited.enabled ? nil : stored.problem
        // A new rule makes the planned time stale; Lumi writes the right one when it sees the change.
        result.nextRun = edited.trigger == stored.trigger && edited.enabled == stored.enabled && edited.ends == stored.ends ? stored.nextRun : nil
        return result
    }

    func create(_ draft: Responsibility) async -> Bool {
        do {
            try await store.save(draft)
            await reload(); selection = draft.id
            return true
        } catch { problem = error.localizedDescription; return false }
    }
    func draft(from sentence: String) async throws -> Responsibility { try await lumi.draft(from: sentence) }

    func run(_ id: UUID) async {
        guard starting.insert(id).inserted else { return }
        defer { starting.remove(id) }
        do { try await lumi.run(id); await loadHistory() } catch { problem = error.localizedDescription }
    }
    func setPaused(_ paused: Bool) async {
        do { if paused { try await lumi.pause(until: nil) } else { try await lumi.resume() } } catch { problem = error.localizedDescription }
        await loadStatus()
    }

    /// Hides it at once and deletes it when the time to regret is over.
    func delete(_ id: UUID, regret: Duration = .seconds(8)) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        finishDeletion()
        hidden.insert(id); pending[id]?.cancel(); pending[id] = nil
        deleted = items.remove(at: index)
        if selection == id { selection = items.indices.contains(index) ? items[index].id : items.last?.id }
        // Holds itself on purpose: leaving the section must not cancel the deletion.
        confirming = Task { [self] in
            try? await Task.sleep(for: regret)
            if !Task.isCancelled { await confirmDeletion(id) }
        }
    }
    func undoDeletion(_ id: UUID) async {
        guard hidden.remove(id) != nil else { return }
        if deleted?.id == id { confirming?.cancel(); deleted = nil }
        await reload(); selection = id
    }
    /// A second deletion makes the first one final.
    private func finishDeletion() {
        guard let old = deleted else { return }
        confirming?.cancel(); deleted = nil
        Task { await confirmDeletion(old.id) }
    }
    private func confirmDeletion(_ id: UUID) async {
        guard hidden.contains(id) else { return }
        do { try await store.deleteResponsibility(id) } catch { problem = error.localizedDescription }
        hidden.remove(id)
        if deleted?.id == id { deleted = nil }
        await reload()
    }
}

nonisolated extension Autonomy {
    var title: String {
        switch self { case .observe: L("Solo mirar"); case .prepare: L("Preparar"); case .ask: L("Proponer"); case .act: L("Actuar") }
    }
    /// One honest sentence: what it does and where it stops.
    var promise: String {
        switch self {
        case .observe: L("Lee y te avisa. No toca nada.")
        case .prepare: L("Además deja borradores y tareas dentro de Aster. Nada sale de aquí.")
        case .ask: L("Propone acciones fuera de Aster y espera tu sí en cada una.")
        case .act: L("Hace sola lo que se puede deshacer. Enviar, pagar, publicar o borrar siempre te lo pregunta.")
        }
    }
}

/// The kinds of trigger as choices, keeping what each one needs.
nonisolated enum TriggerKind: String, CaseIterable, Identifiable {
    case adaptive, schedule, interval, signal
    var id: String { rawValue }
    init(_ trigger: Trigger) { self = switch trigger { case .adaptive: .adaptive; case .schedule: .schedule; case .interval: .interval; case .signal: .signal } }
    var title: String {
        switch self { case .adaptive: L("Cuando Lumi crea"); case .schedule: L("A una hora"); case .interval: L("Cada cierto tiempo"); case .signal: L("Cuando cambie algo") }
    }
    /// A sensible start when the person changes the kind.
    func trigger(zone: TimeZone = .current) -> Trigger {
        switch self {
        case .adaptive: .adaptive(minimum: 3600, maximum: 86_400)
        case .schedule: .schedule(hour: 9, minute: 0, weekdays: [2, 3, 4, 5, 6], timeZone: zone.identifier)
        case .interval: .interval(4 * 3600)
        case .signal: .signal([.mail])
        }
    }
}
