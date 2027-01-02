import AsterKit
import Foundation

/// What the import of an Aster 0.6 workspace did. Counts are of new items only.
public struct ImportSummary: Sendable, Hashable, Codable {
    public struct Skipped: Sendable, Hashable, Codable {
        public var kind: String
        public var count: Int
        /// For the person.
        public var reason: String
    }
    public var projects = 0
    public var conversations = 0
    public var messages = 0
    public var memories = 0
    public var tasks = 0
    public var responsibilities = 0
    public var cards = 0
    /// Items that were already here from an earlier import. They are left as they are now.
    public var alreadyImported = 0
    public var skipped: [Skipped] = []
    /// Not stored: the app decides what to do with them.
    public var profile = LegacyProfile()
    public var isEmpty: Bool { projects + conversations + messages + memories + tasks + responsibilities + cards == 0 }
}

/// How the person had set up Aster 0.6.
public struct LegacyProfile: Sendable, Hashable, Codable {
    public var userName = ""
    public var instructions = ""
    /// "warm", "direct"… and "balanced", "brief"…, as 0.6 named them.
    public var tone: String?
    public var detail: String?
    public var language: String?
    /// Personalities the person wrote, by the name of the companion's mode.
    public var personalities: [String: String] = [:]
}

extension WorkspaceDatabase {
    /// Imports the `state.json` of Aster 0.6, or a copy exported from it. The file is only read. Ids are
    /// kept, so importing twice adds nothing and never overwrites later changes. All or nothing.
    ///
    /// 0.6 did not record which conversations had read outside content, so every one arrives `exposed`.
    public func importLegacy(from url: URL) async throws -> ImportSummary {
        let state = try await offPool { () -> LegacyState in
            let data: Data
            do { data = try Data(contentsOf: url) } catch { throw AsterError(.notFound, LF("No se puede leer %@.", url.lastPathComponent)) }
            guard let state = try? JSONDecoder().decode(LegacyState.self, from: data), !state.isEmpty else {
                throw AsterError(.invalidInput, LF("%@ no es un archivo de datos de Aster 0.6.", url.lastPathComponent))
            }
            return state
        }
        return try await transaction { t in
            var importer = LegacyImporter(t, state)
            return try importer.run()
        }
    }
}

private struct LegacyImporter {
    private let t: WorkspaceTransaction
    private let state: LegacyState
    private var summary = ImportSummary()
    private var skips: [String: ImportSummary.Skipped] = [:]

    init(_ transaction: WorkspaceTransaction, _ state: LegacyState) { t = transaction; self.state = state }

    mutating func run() throws -> ImportSummary {
        try importProjects(); try importConversations(); try importMemories(); try importTasks(); try importRoutines(); try importAlerts(); try importProactiveWork(); try importCards()
        importProfile()
        unreadable(L("proyectos"), state.companies?.unreadable); unreadable(L("conversaciones"), state.missions?.unreadable); unreadable(L("recuerdos"), state.memories?.unreadable)
        unreadable(L("tareas"), state.tasks?.unreadable); unreadable(L("rutinas"), state.routines?.unreadable); unreadable(L("avisos"), state.alerts?.unreadable); unreadable(L("novedades"), state.inbox?.unreadable)
        let unused = L("Aster 1.0 no usa estos datos.")
        skip(L("tareas del Mac"), unused, count: state.computerRuns?.items.count ?? 0)
        skip(L("datos de salud"), unused, count: state.health == nil ? 0 : 1)
        summary.skipped = skips.values.sorted { ($0.kind, $0.reason) < ($1.kind, $1.reason) }
        return summary
    }

    // MARK: Helpers

    private mutating func skip(_ kind: String, _ reason: String, count: Int = 1) {
        guard count > 0 else { return }
        skips[kind + reason, default: .init(kind: kind, count: 0, reason: reason)].count += count
    }
    private mutating func unreadable(_ kind: String, _ count: Int?) { skip(kind, Self.damaged, count: count ?? 0) }
    private static var damaged: String { L("Están incompletos o dañados en el archivo.") }

    private func clean(_ text: String?) -> String { text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
    /// The same content always gets the same id, for items that lost theirs.
    private func stableID(_ parts: String...) -> UUID {
        var bytes = Array(SHA256.hash(parts.joined(separator: "\u{1F}").utf8).prefix(16))
        bytes[6] = bytes[6] & 0x0F | 0x80; bytes[8] = bytes[8] & 0x3F | 0x80
        return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }
    /// True, counting it, when an earlier import already brought this item.
    private mutating func exists(_ table: String, _ id: UUID) throws -> Bool {
        guard try has(table, id) else { return false }
        summary.alreadyImported += 1
        return true
    }
    private func has(_ table: String, _ id: UUID) throws -> Bool { try t.db.first("SELECT 1 FROM \(table) WHERE id = ?", id) { $0.int(0) } != nil }

    // MARK: Projects and conversations

    private static let symbols = ["startup": "building.2", "study": "graduationcap", "content": "megaphone", "research": "magnifyingglass", "personal": "person.crop.circle"]

    private mutating func importProjects() throws {
        for company in state.companies?.items ?? [] {
            let name = clean(company.name)
            guard company.id != nil || !name.isEmpty else { skip(L("proyectos"), Self.damaged); continue }
            let id = company.id ?? stableID("project", name)
            guard try !exists("projects", id) else { continue }
            // 0.6 did not date its projects: the first conversation is the closest thing.
            let begun = (state.missions?.items ?? []).filter { $0.companyID == id }.compactMap { $0.started ?? $0.messages?.items.first?.date ?? $0.updated }.min()
            // Projects made before templates existed were all companies.
            try t.save(Project(id: id, name: name.isEmpty ? L("Proyecto sin nombre") : name, goal: clean(company.goal), instructions: clean(company.notes),
                               symbol: Self.symbols[company.kind ?? "startup"] ?? "folder", created: begun ?? t.now, archived: company.archived ?? false))
            summary.projects += 1
        }
    }

    private mutating func importConversations() throws {
        // Oldest first: the search index prefers what was added last.
        for mission in (state.missions?.items ?? []).sorted(by: { $0.updated ?? .distantPast < $1.updated ?? .distantPast }) {
            let title = clean(mission.title), messages = mission.messages?.items ?? []
            guard mission.id != nil || !messages.isEmpty else { skip(L("conversaciones"), Self.damaged); continue }
            let id = mission.id ?? stableID("conversation", title, messages.first?.text ?? "")
            unreadable(L("mensajes"), mission.messages?.unreadable)
            let first = messages.first?.date, last = messages.last?.date, updated = mission.updated ?? last ?? t.now
            if try !exists("conversations", id) {
                let direct = mission.engine == "direct"
                try t.save(Conversation(id: id, kind: direct ? .chat : .mission, title: title, project: mission.companyID, status: status(mission.status, direct: direct),
                                        created: mission.started ?? first ?? updated, updated: updated, pinned: mission.pinned ?? false, archived: mission.archived ?? false, exposed: true))
                summary.conversations += 1
            }
            guard let owner = try t.db.first("SELECT n FROM conversations WHERE id = ?", id, read: { $0.int(0) }) else { continue }
            // Messages without a date go just before the first one that has it.
            var previous = (messages.lazy.compactMap(\.date).first ?? updated) - Double(messages.count + 1) * 0.001
            for (index, message) in messages.enumerated() {
                // 0.6 saved an empty answer while it waited for the model.
                guard let text = message.text, !text.isEmpty else { continue }
                guard let role = message.role.flatMap(Role.init), role != .tool else { skip(L("mensajes"), Self.damaged); continue }
                // Question and answer could share the same instant; the order must survive.
                let date = max(message.date ?? previous + 0.001, previous + 0.001)
                previous = date
                let messageID = message.id ?? stableID("message", id.uuidString, String(index), text)
                guard try !has("messages", messageID) else { continue }
                try t.insert(ChatMessage(id: messageID, role: role, text: text, date: date), owner: owner)
                t.note(.messages(id))
                summary.messages += 1
            }
        }
    }
    private func status(_ text: String?, direct: Bool) -> RunStatus {
        switch text {
        case "Completada": direct ? .idle : .completed
        case "Fallida": .failed
        // Work that was running cannot be resumed from here.
        case "Trabajando", "Preparada", "Por recuperar", "Cancelación pendiente", "Cancelada", "Detenida": .stopped
        default: .idle
        }
    }

    // MARK: Memories, tasks and cards

    private mutating func importMemories() throws {
        for entry in state.memories?.items ?? [] {
            let text = clean(entry.text)
            guard !text.isEmpty else { skip(L("recuerdos"), Self.damaged); continue }
            let id = entry.id ?? stableID("memory", text, entry.companyID?.uuidString ?? "")
            guard try !exists("memories", id) else { continue }
            if let project = entry.companyID, try !has("projects", project) { skip(L("recuerdos"), L("Su proyecto ya no existe.")); continue }
            let date = entry.date ?? t.now
            try t.save(Memory(id: id, text: text, project: entry.companyID, source: entry.learned == true ? .learned : .user, created: date, updated: date))
            summary.memories += 1
        }
    }
    private mutating func importTasks() throws {
        for task in state.tasks?.items ?? [] {
            let title = clean(task.title)
            guard !title.isEmpty else { skip(L("tareas"), Self.damaged); continue }
            let id = task.id ?? stableID("task", title, task.companyID?.uuidString ?? "")
            guard try !exists("tasks", id) else { continue }
            try t.save(TaskItem(id: id, title: title, due: task.due, done: task.done ?? false, project: task.companyID, conversation: task.missionID, created: task.created ?? t.now))
            summary.tasks += 1
        }
    }
    private mutating func importCards() throws {
        for note in (state.inbox?.items ?? []).reversed() {
            let title = clean(note.title), body = clean(note.text)
            guard !title.isEmpty || !body.isEmpty else { skip(L("novedades"), Self.damaged); continue }
            let id = note.id ?? stableID("card", title, body)
            guard try !exists("feed", id) else { continue }
            let linked = try note.missionID.map { try has("conversations", $0) } ?? false
            let card = FeedCard(id: id, kind: .update, title: title, body: body, importance: 0.3, state: note.read == false ? .open : .done, conversation: linked ? note.missionID : nil,
                                fingerprint: note.fingerprint ?? stableID("card", title, body).uuidString, created: note.date ?? t.now)
            if try t.save(card) { summary.cards += 1 } else { skip(L("novedades"), L("Estaban repetidas.")) }
        }
    }

    // MARK: Work Lumi takes over

    private mutating func add(_ responsibility: Responsibility) throws {
        guard try !exists("responsibilities", responsibility.id) else { return }
        try t.save(responsibility)
        summary.responsibilities += 1
    }
    private mutating func importRoutines() throws {
        for routine in state.routines?.items ?? [] {
            let instruction = clean(routine.instruction), title = clean(routine.title)
            guard !instruction.isEmpty else { skip(L("rutinas"), Self.damaged); continue }
            let zone = routine.timeZone.flatMap(TimeZone.init(identifier:)) ?? .current
            let trigger = Trigger.schedule(hour: min(23, max(0, routine.hour ?? 9)), minute: min(59, max(0, routine.minute ?? 0)), weekdays: routine.cadence == "weekdays" ? [2, 3, 4, 5, 6] : [], timeZone: zone.identifier)
            let last = routine.lastMissionID.flatMap { id in state.missions?.items.first { $0.id == id } }
            try add(Responsibility(id: routine.id ?? stableID("routine", title, instruction), title: title.isEmpty ? String(instruction.prefix(60)) : title, brief: instruction, trigger: trigger,
                                   project: routine.companyID, enabled: routine.enabled ?? false, created: last?.started ?? t.now, lastRun: last?.started ?? last?.updated,
                                   nextRun: routine.nextRun.flatMap { $0 > t.now ? $0 : nil }))
        }
    }
    /// One-time notices still to come become tasks with a date. Repeated ones arrive switched off:
    /// they were plain notifications, and now a model would run each time.
    private mutating func importAlerts() throws {
        for alert in state.alerts?.items ?? [] {
            let text = clean(alert.text)
            guard !text.isEmpty, let date = alert.date else { skip(L("avisos"), Self.damaged); continue }
            let id = alert.id ?? stableID("alert", text, String(date.timeIntervalSinceReferenceDate))
            if alert.recurrence == "daily" || alert.recurrence == "weekly" {
                let parts = Calendar(identifier: .gregorian).dateComponents([.hour, .minute, .weekday], from: date)
                let days: Set<Int> = alert.recurrence == "weekly" ? Set([parts.weekday].compactMap { $0 }) : []
                try add(Responsibility(id: id, title: String(text.prefix(120)), brief: LF("Recuérdame esto: %@", text),
                                       trigger: .schedule(hour: parts.hour ?? 9, minute: parts.minute ?? 0, weekdays: days, timeZone: TimeZone.current.identifier), autonomy: .observe, enabled: false, created: t.now))
            } else if date > t.now {
                guard try !exists("tasks", id) else { continue }
                try t.save(TaskItem(id: id, title: text, due: date, created: t.now))
                summary.tasks += 1
            } else { skip(L("avisos"), L("Su fecha ya había pasado.")) }
        }
    }
    /// "Prepare work without waiting for my message" is now a responsibility like any other.
    private mutating func importProactiveWork() throws {
        guard let preferences = state.preferences else { return }
        let brief = clean(preferences.autonomousBrief)
        guard preferences.autonomous == true || !brief.isEmpty else { return }
        try add(Responsibility(id: stableID("proactive"), title: L("Avanzar en mis proyectos"),
                               brief: brief.isEmpty ? L("Revisa mis proyectos y tareas pendientes y prepara el siguiente paso más útil. No repitas lo que ya está hecho.") : brief,
                               trigger: .interval(Double(max(1, preferences.intervalHours ?? 6)) * 3600), project: preferences.autonomousCompanyID, enabled: preferences.autonomous ?? false,
                               created: t.now, lastRun: preferences.lastAutonomous))
    }
    private mutating func importProfile() {
        let settings = state.preferences?.intelligence
        summary.profile = LegacyProfile(userName: clean(settings?.userName), instructions: clean(settings?.instructions), tone: settings?.tone, detail: settings?.detail,
                                        language: settings?.responseLanguage == "auto" ? nil : settings?.responseLanguage)
        for specialist in state.specialists?.items ?? [] {
            let personality = clean(specialist.personality)
            if !personality.isEmpty { summary.profile.personalities[specialist.role ?? specialist.name ?? specialist.id ?? ""] = personality }
        }
    }
}
