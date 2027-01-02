import AsterKit
@preconcurrency import EventKit
import Foundation

/// Calendar and Reminders through EventKit. An actor because an `EKEventStore` and its objects must
/// stay together; only plain values leave it.
public actor EventStore: CalendarService, ReminderService {
    private let store = EKEventStore()
    private nonisolated let changed: Broadcaster<Void>

    public init() {
        changed = Broadcaster { emit in
            let token = Protected<(any NSObjectProtocol)?>(NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: nil, queue: nil) { _ in emit(()) })
            return { token.withLock { token in token.map(NotificationCenter.default.removeObserver); token = nil } }
        }
    }
    /// macOS only reports changes to a process that already opened the store.
    public nonisolated func changes() -> AsyncStream<Void> { changed.stream() }

    // MARK: Permission

    private var opened: Set<Permission> = []
    private func requireEvents() throws { try open(.calendar) }
    private func requireReminders() throws { try open(.reminders) }
    /// A store made before the person gave the permission stays empty until it is reset.
    private func open(_ permission: Permission) throws {
        try permission.require()
        if opened.insert(permission).inserted { store.reset() }
    }
    func requestEvents() async -> Bool { (try? await store.requestFullAccessToEvents()) ?? false }
    func requestReminders() async -> Bool { (try? await store.requestFullAccessToReminders()) ?? false }

    // MARK: Calendar

    public func events(from: Date, to: Date) async throws -> [CalendarEvent] {
        try requireEvents()
        return store.events(matching: store.predicateForEvents(withStart: from, end: to, calendars: nil)).map(Self.value).sorted { ($0.start, $0.title) < ($1.start, $1.title) }
    }
    public func calendars() async throws -> [String] {
        try requireEvents()
        return store.calendars(for: .event).filter(\.allowsContentModifications).map(\.title).sorted()
    }
    public func event(_ id: String) async throws -> CalendarEvent { try requireEvents(); return Self.value(try find(id)) }

    public func create(_ change: EventChange) async throws -> CalendarEvent {
        try requireEvents()
        guard let title = change.title, let start = change.start, let end = change.end else { throw AsterError(.invalidInput, L("El evento necesita título, inicio y fin.")) }
        let calendar = try writable(change.calendar, .event, fallback: store.defaultCalendarForNewEvents)
        let same = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: [calendar])).first { $0.title == title && $0.startDate == start && $0.endDate == end }
        if let same { return Self.value(same) }
        let event = EKEvent(eventStore: store)
        event.calendar = calendar
        apply(change, to: event)
        try save { try store.save(event, span: .thisEvent, commit: true) }
        return Self.value(event)
    }
    public func update(_ id: String, _ change: EventChange, scope: EventScope) async throws -> CalendarEvent {
        try requireEvents()
        let event = try find(id)
        guard event.calendar.allowsContentModifications else { throw Self.readOnly(event.calendar.title) }
        var change = change
        // Moving the start keeps the length, as dragging an event does.
        if let start = change.start, change.end == nil { change.end = start.addingTimeInterval(event.endDate.timeIntervalSince(event.startDate)) }
        guard (change.end ?? event.endDate) >= (change.start ?? event.startDate) else { throw AsterError(.invalidInput, L("El evento debe terminar después de empezar.")) }
        if let name = change.calendar { event.calendar = try writable(name, .event, fallback: nil) }
        apply(change, to: event)
        try save { try store.save(event, span: Self.span(scope), commit: true) }
        return Self.value(event)
    }
    public func delete(_ id: String, scope: EventScope) async throws -> CalendarEvent {
        try requireEvents()
        let event = try find(id), deleted = Self.value(event)
        guard event.calendar.allowsContentModifications else { throw Self.readOnly(event.calendar.title) }
        try save { try store.remove(event, span: Self.span(scope), commit: true) }
        return deleted
    }

    private func apply(_ change: EventChange, to event: EKEvent) {
        if let title = change.title { event.title = title }
        if let allDay = change.allDay { event.isAllDay = allDay }
        if let start = change.start { event.startDate = start }
        if let end = change.end { event.endDate = end }
        if let location = change.location { event.location = location }
        if let notes = change.notes { event.notes = notes }
        if let minutes = change.alertMinutes { event.alarms = [EKAlarm(relativeOffset: -Double(minutes) * 60)] }
    }
    private func find(_ id: String) throws -> EKEvent {
        guard let key = OccurrenceID(id) else { throw Self.missingEvent }
        guard let start = key.start else {
            guard let event = store.event(withIdentifier: key.event) else { throw Self.missingEvent }
            return event
        }
        // `event(withIdentifier:)` returns the first occurrence; the right one is found by its date.
        let around = store.predicateForEvents(withStart: start.addingTimeInterval(-60), end: start.addingTimeInterval(86_400), calendars: nil)
        guard let event = store.events(matching: around).first(where: { $0.eventIdentifier == key.event && abs($0.startDate.timeIntervalSince(start)) < 1 }) else { throw Self.missingEvent }
        return event
    }
    private func writable(_ name: String?, _ kind: EKEntityType, fallback: EKCalendar?) throws -> EKCalendar {
        guard let name, !name.isEmpty else {
            guard let fallback else { throw AsterError(.notFound, L("No hay ningún calendario donde escribir. Crea uno en la app Calendario o Recordatorios.")) }
            return fallback
        }
        let all = store.calendars(for: kind)
        guard let found = all.first(where: { $0.title.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
            throw AsterError(.notFound, LF("No existe «%@». Los disponibles son: %@.", name, all.filter(\.allowsContentModifications).map(\.title).joined(separator: ", ")))
        }
        guard found.allowsContentModifications else { throw Self.readOnly(name) }
        return found
    }
    private func save(_ work: () throws -> Void) throws {
        do { try work() } catch {
            store.reset()
            throw AsterError(.storage, LF("macOS no ha guardado el cambio: %@", error.localizedDescription))
        }
    }
    private static func span(_ scope: EventScope) -> EKSpan { scope == .future ? .futureEvents : .thisEvent }
    private static func readOnly(_ name: String) -> AsterError { AsterError(.denied, LF("«%@» es de solo lectura.", name)) }
    private static var missingEvent: AsterError { AsterError(.notFound, L("No se encuentra ese evento. Vuelve a consultar el calendario: puede haber cambiado.")) }

    private static func value(_ event: EKEvent) -> CalendarEvent {
        let declined = event.attendees?.contains { $0.isCurrentUser && $0.participantStatus == .declined } ?? false
        let repeats = event.hasRecurrenceRules || event.isDetached
        return CalendarEvent(id: OccurrenceID(event: event.eventIdentifier ?? "", start: repeats ? event.startDate : nil).text, title: event.title ?? "", start: event.startDate, end: event.endDate,
                             allDay: event.isAllDay, calendar: event.calendar?.title ?? "", location: event.location ?? "", notes: event.notes ?? "", url: event.url?.absoluteString ?? "",
                             attendees: (event.attendees ?? []).map(name), organizer: event.organizer.map(name) ?? "", repeats: repeats,
                             busy: event.availability != .free && event.status != .canceled && !declined, editable: event.calendar?.allowsContentModifications ?? false)
    }
    private static func name(_ person: EKParticipant) -> String { person.name ?? person.url.absoluteString.replacingOccurrences(of: "mailto:", with: "") }

    // MARK: Reminders

    public func reminders(completedSince: Date?) async throws -> [Reminder] {
        try requireReminders()
        var found = await fetch(store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil))
        if let completedSince { found += await fetch(store.predicateForCompletedReminders(withCompletionDateStarting: completedSince, ending: nil, calendars: nil)) }
        return found.sorted { ($0.due ?? .distantFuture, $0.title) < ($1.due ?? .distantFuture, $1.title) }
    }
    public func create(title: String, notes: String, list: String?, due: Date?, dueHasTime: Bool) async throws -> Reminder {
        try requireReminders()
        let calendar = try writable(list, .reminder, fallback: store.defaultCalendarForNewReminders())
        let pending = await fetch(store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: [calendar]))
        if let same = pending.first(where: { $0.title == title && $0.due == due }) { return same }
        let reminder = EKReminder(eventStore: store)
        reminder.calendar = calendar; reminder.title = title; reminder.notes = notes.isEmpty ? nil : notes
        if let due {
            reminder.dueDateComponents = Calendar.current.dateComponents(dueHasTime ? [.year, .month, .day, .hour, .minute] : [.year, .month, .day], from: due)
            if dueHasTime { reminder.addAlarm(EKAlarm(absoluteDate: due)) }
        }
        try save { try store.save(reminder, commit: true) }
        return Self.value(reminder)
    }
    public func setDone(_ id: String, _ done: Bool) async throws -> Reminder {
        try requireReminders()
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else { throw AsterError(.notFound, L("No se encuentra ese recordatorio. Vuelve a consultar la lista.")) }
        reminder.isCompleted = done
        try save { try store.save(reminder, commit: true) }
        return Self.value(reminder)
    }
    private func fetch(_ predicate: NSPredicate) async -> [Reminder] {
        await withCheckedContinuation { reply in
            // Converted inside the callback: the EventKit objects never cross to another thread.
            _ = store.fetchReminders(matching: predicate) { @Sendable found in reply.resume(returning: (found ?? []).map(Self.value)) }
        }
    }
    private static func value(_ reminder: EKReminder) -> Reminder {
        let due = reminder.dueDateComponents
        return Reminder(id: reminder.calendarItemIdentifier, title: reminder.title ?? "", notes: reminder.notes ?? "", list: reminder.calendar?.title ?? "",
                        due: due.flatMap { Calendar.current.date(from: $0) }, dueHasTime: due?.hour != nil, priority: reminder.priority, done: reminder.isCompleted)
    }
}
