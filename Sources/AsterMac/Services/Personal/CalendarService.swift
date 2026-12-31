import Foundation

public struct CalendarEvent: Sendable, Codable, Hashable, Identifiable {
    /// One occurrence of a repeating event has its own id.
    public var id: String
    public var title: String
    public var start: Date
    public var end: Date
    public var allDay: Bool
    public var calendar: String
    public var location: String
    public var notes: String
    public var url: String
    public var attendees: [String]
    public var organizer: String
    public var repeats: Bool
    /// False for free time, for events the person declined and for cancelled ones.
    public var busy: Bool
    public var editable: Bool
    public init(id: String, title: String, start: Date, end: Date, allDay: Bool = false, calendar: String = "", location: String = "", notes: String = "", url: String = "",
                attendees: [String] = [], organizer: String = "", repeats: Bool = false, busy: Bool = true, editable: Bool = true) {
        self.id = id; self.title = title; self.start = start; self.end = end; self.allDay = allDay; self.calendar = calendar; self.location = location
        self.notes = notes; self.url = url; self.attendees = attendees; self.organizer = organizer; self.repeats = repeats; self.busy = busy; self.editable = editable
    }
}

/// What to write in an event. nil leaves a field as it is.
public struct EventChange: Sendable, Hashable {
    public var title: String?
    public var start: Date?
    public var end: Date?
    public var allDay: Bool?
    public var calendar: String?
    public var location: String?
    public var notes: String?
    public var alertMinutes: Int?
    public init(title: String? = nil, start: Date? = nil, end: Date? = nil, allDay: Bool? = nil, calendar: String? = nil, location: String? = nil, notes: String? = nil, alertMinutes: Int? = nil) {
        self.title = title; self.start = start; self.end = end; self.allDay = allDay; self.calendar = calendar
        self.location = location; self.notes = notes; self.alertMinutes = alertMinutes
    }
}

/// How much of a repeating event a change reaches.
public enum EventScope: String, Sendable, Hashable, CaseIterable { case this, future }

public protocol CalendarService: Sendable {
    func events(from: Date, to: Date) async throws -> [CalendarEvent]
    func calendars() async throws -> [String]
    func event(_ id: String) async throws -> CalendarEvent
    /// Returns the existing event when an identical one is already there, so a repeated call does not duplicate it.
    func create(_ event: EventChange) async throws -> CalendarEvent
    func update(_ id: String, _ change: EventChange, scope: EventScope) async throws -> CalendarEvent
    func delete(_ id: String, scope: EventScope) async throws -> CalendarEvent
    func changes() -> AsyncStream<Void>
}

public struct Reminder: Sendable, Codable, Hashable, Identifiable {
    public var id: String
    public var title: String
    public var notes: String
    public var list: String
    public var due: Date?
    /// The due date has an hour, not only a day.
    public var dueHasTime: Bool
    public var priority: Int
    public var done: Bool
    public init(id: String, title: String, notes: String = "", list: String = "", due: Date? = nil, dueHasTime: Bool = false, priority: Int = 0, done: Bool = false) {
        self.id = id; self.title = title; self.notes = notes; self.list = list; self.due = due; self.dueHasTime = dueHasTime; self.priority = priority; self.done = done
    }
}

public protocol ReminderService: Sendable {
    /// Pending ones; with `completedSince`, also those completed after that date.
    func reminders(completedSince: Date?) async throws -> [Reminder]
    func create(title: String, notes: String, list: String?, due: Date?, dueHasTime: Bool) async throws -> Reminder
    func setDone(_ id: String, _ done: Bool) async throws -> Reminder
    func changes() -> AsyncStream<Void>
}
