import AsterKit
import AsterPulse
import Foundation

/// The events of the next days. Those already over and those the person declined are left out.
struct CalendarSignal: SignalSource {
    let service: any CalendarService
    var now: @Sendable () -> Date = { Date() }
    static let days = 3
    let kind = SignalKind.calendar
    func changes() -> AsyncStream<Void> { service.changes() }
    func items(since: Date?) async throws -> [SignalItem] {
        let start = now(), end = Calendar.current.date(byAdding: .day, value: Self.days, to: start) ?? start.addingTimeInterval(Double(Self.days) * 86_400)
        return try await service.events(from: start, to: end).filter(\.busy).prefix(60).map(Self.item)
    }
    static func item(_ event: CalendarEvent) -> SignalItem {
        let hours = event.allDay ? L("todo el día") : LF("%@ a %@", DateText.text(event.start), DateText.text(event.end))
        let people = event.attendees.isEmpty ? "" : LF("con %@", event.attendees.prefix(8).joined(separator: ", "))
        return SignalItem(id: event.id, kind: .calendar, title: event.title.brief(200), detail: [hours, event.location.brief(150), people.brief(300), event.notes.brief(300)].filter { !$0.isEmpty }.joined(separator: " | "),
                          date: event.start, from: event.organizer.isEmpty ? nil : event.organizer)
    }
}

/// Reminders that are late or due in the next days. One without a date is not news.
struct ReminderSignal: SignalSource {
    let service: any ReminderService
    var now: @Sendable () -> Date = { Date() }
    static let days = 2
    let kind = SignalKind.reminders
    func changes() -> AsyncStream<Void> { service.changes() }
    func items(since: Date?) async throws -> [SignalItem] {
        let limit = now().addingTimeInterval(Double(Self.days) * 86_400)
        return try await service.reminders(completedSince: nil).filter { $0.due.map { $0 <= limit } ?? false }.prefix(60).map { item in
            SignalItem(id: item.id, kind: .reminders, title: item.title.brief(200), detail: [item.list, item.notes.brief(300)].filter { !$0.isEmpty }.joined(separator: " | "), date: item.due)
        }
    }
}
