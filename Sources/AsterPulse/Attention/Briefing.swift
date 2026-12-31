import AsterKit
import Foundation

/// The morning and evening brief. Written here from what is already on the Mac: it costs no model call.
enum Briefing {
    struct Material: Sendable {
        var events: [SignalItem] = []
        var tasks: [TaskItem] = []
        var decisions: [FeedCard] = []
        /// Cards that waited for this brief.
        var waiting: [FeedCard] = []
        var runs: [RunRecord] = []
        var quietChecks = 0
    }

    /// nil when there is nothing worth saying.
    static func card(_ kind: BriefKind, _ m: Material, name: String, now: Date, zone: TimeZone) -> FeedCard? {
        let civil = CivilTime(zone), today = civil.moment(now).day, day = kind == .morning ? today : today + 1
        let from = kind == .morning ? now.addingTimeInterval(-900) : civil.date(day: day, minute: 0), to = civil.date(day: day + 1, minute: 0)
        let events = m.events.filter { $0.kind == .calendar && $0.date.map { $0 >= from && $0 < to } ?? false }.sorted { ($0.date ?? now) < ($1.date ?? now) }
        let tasks = m.tasks.filter { !$0.done && $0.due.map { $0 < to } ?? false }.sorted { ($0.due ?? now) < ($1.due ?? now) }
        guard !events.isEmpty || !tasks.isEmpty || !m.decisions.isEmpty || !m.waiting.isEmpty else { return nil }

        var sections: [String] = []
        func section(_ title: String, _ lines: [String]) {
            guard !lines.isEmpty else { return }
            let more = lines.count > 6 ? ["- " + LF("y %@ más", String(lines.count - 6))] : []
            sections.append((["**" + title + "**"] + lines.prefix(6).map { "- " + $0 } + more).joined(separator: "\n"))
        }
        func text(_ s: String) -> String { s.line(110) }
        section(kind == .morning ? L("Agenda de hoy") : L("Agenda de mañana"), events.map { CivilTime.clock(civil.moment($0.date ?? now).minute) + " " + text($0.title) })
        section(L("Tareas"), tasks.map { text($0.title) + (($0.due ?? now) < civil.startOfDay(now) ? " (" + L("atrasada") + ")" : "") })
        section(L("Esperan tu respuesta"), m.decisions.map { text($0.title) })
        section(L("Novedades"), m.waiting.filter { $0.kind != .decision }.map { text($0.title) })
        var done = m.runs.filter { $0.status == .completed && !$0.summary.isEmpty }.map { text($0.title) + ": " + text($0.summary) }
        if m.quietChecks > 0 { done.append(m.quietChecks == 1 ? L("Una revisión sin novedades") : LF("%@ revisiones sin novedades", String(m.quietChecks))) }
        section(LF("Lo que ha hecho %@", name.line(40)), done)

        var counts: [String] = []
        if !events.isEmpty { counts.append(events.count == 1 ? L("1 evento") : LF("%@ eventos", String(events.count))) }
        if !tasks.isEmpty { counts.append(tasks.count == 1 ? L("1 tarea") : LF("%@ tareas", String(tasks.count))) }
        if !m.decisions.isEmpty { counts.append(m.decisions.count == 1 ? L("1 decisión tuya") : LF("%@ decisiones tuyas", String(m.decisions.count))) }
        if counts.isEmpty { counts.append(m.waiting.count == 1 ? L("1 novedad") : LF("%@ novedades", String(m.waiting.count))) }
        let title = (kind == .morning ? L("Tu día") : L("Para mañana")) + ": " + counts.joined(separator: ", ")
        return FeedCard(kind: .brief, title: title, body: sections.joined(separator: "\n\n"), importance: 0.6, fingerprint: "lumi|brief|" + kind.rawValue + "|" + civil.key(now), created: now,
                        why: kind == .morning ? L("Es tu resumen de la mañana.") : L("Es tu resumen de la tarde."))
    }
}
