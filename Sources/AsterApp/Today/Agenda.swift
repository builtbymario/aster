import AsterKit
import Foundation
import Observation

/// A line of the day: an event of the calendar or a task that is due.
nonisolated struct AgendaEntry: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable { case event(AgendaItem), task(TaskItem) }
    var kind: Kind
    var id: String { switch kind { case .event(let event): "e" + event.id; case .task(let task): "t" + task.id.uuidString } }
    var title: String { switch kind { case .event(let event): event.title; case .task(let task): task.title } }
    /// nil for what lasts all day.
    var time: Date? { switch kind { case .event(let event): event.allDay ? nil : event.start; case .task(let task): task.due } }

    /// What is left of today, in order; overdue tasks first because they no longer have an hour.
    static func today(events: [AgendaItem], tasks: [TaskItem], now: Date, calendar: Calendar = .current) -> [AgendaEntry] {
        guard let end = calendar.dateInterval(of: .day, for: now)?.end else { return [] }
        let upcoming = events.filter { $0.start < end && ($0.allDay || ($0.end ?? $0.start.addingTimeInterval(1800)) > now) }.map { AgendaEntry(kind: .event($0)) }
        let due = tasks.filter { !$0.done && ($0.due.map { $0 < end } ?? false) }.map { AgendaEntry(kind: .task($0)) }
        return (upcoming + due).sorted { ($0.time ?? .distantPast, $0.title) < ($1.time ?? .distantPast, $1.title) }
    }
}

/// The events of the day, read once and then only when the calendar changes.
@Observable final class TodayModel {
    private(set) var events: [AgendaItem] = []
    /// false when the person has not given access to the calendar.
    private(set) var allowed = true
    @ObservationIgnored private let agenda: any AgendaProviding
    init(agenda: any AgendaProviding) { self.agenda = agenda }

    func follow() async {
        await load()
        for await _ in agenda.changes() { await load() }
    }
    private func load() async {
        let now = Date()
        guard let end = Calendar.current.dateInterval(of: .day, for: now)?.end else { return }
        let found = await agenda.events(from: now, to: end)
        allowed = found != nil
        events = found ?? []
    }
}
