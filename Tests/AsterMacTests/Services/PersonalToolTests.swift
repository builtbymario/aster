import AsterKit
import Foundation
import Testing
@testable import AsterMac

actor FakeCalendar: CalendarService {
    var stored: [CalendarEvent]
    init(_ events: [CalendarEvent] = []) { stored = events }
    func events(from: Date, to: Date) async throws -> [CalendarEvent] { stored.filter { $0.end > from && $0.start < to } }
    func calendars() async throws -> [String] { ["Casa"] }
    func event(_ id: String) async throws -> CalendarEvent {
        guard let event = stored.first(where: { $0.id == id }) else { throw AsterError(.notFound, "x") }
        return event
    }
    func create(_ change: EventChange) async throws -> CalendarEvent {
        let event = CalendarEvent(id: "nuevo", title: change.title ?? "", start: change.start ?? .distantPast, end: change.end ?? .distantPast, allDay: change.allDay ?? false, calendar: change.calendar ?? "Casa")
        stored.append(event); return event
    }
    func update(_ id: String, _ change: EventChange, scope: EventScope) async throws -> CalendarEvent {
        guard let index = stored.firstIndex(where: { $0.id == id }) else { throw AsterError(.notFound, "x") }
        if let title = change.title { stored[index].title = title }
        if let start = change.start { stored[index].start = start }
        if let end = change.end { stored[index].end = end }
        return stored[index]
    }
    func delete(_ id: String, scope: EventScope) async throws -> CalendarEvent { let event = try await event(id); stored.removeAll { $0.id == id }; return event }
    nonisolated func changes() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
}

actor FakeReminders: ReminderService {
    var stored: [Reminder]
    init(_ items: [Reminder] = []) { stored = items }
    func reminders(completedSince: Date?) async throws -> [Reminder] { stored.filter { !$0.done || completedSince != nil } }
    func create(title: String, notes: String, list: String?, due: Date?, dueHasTime: Bool) async throws -> Reminder {
        let item = Reminder(id: "r\(stored.count)", title: title, notes: notes, list: list ?? "Lista", due: due, dueHasTime: dueHasTime); stored.append(item); return item
    }
    func setDone(_ id: String, _ done: Bool) async throws -> Reminder {
        guard let index = stored.firstIndex(where: { $0.id == id }) else { throw AsterError(.notFound, "x") }
        stored[index].done = done; return stored[index]
    }
    nonisolated func changes() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
}

/// Runs a tool of a list by name.
func call(_ tools: [any AgentTool], _ name: String, _ arguments: JSONValue = [:]) async throws -> ToolOutput {
    let tool = try #require(tools.first { $0.spec.name == name })
    return try await tool.run(arguments, context: ToolContext(conversation: UUID()))
}
func day(_ text: String) -> Date { DateText.parse(text)?.date ?? .distantPast }

@Suite struct CalendarToolTests {
    private let now = day("2026-06-10T08:00")
    private func tools(_ calendar: FakeCalendar) -> [any AgentTool] { let now = now; return CalendarTools(service: calendar, now: { now }).tools }
    private let demo = CalendarEvent(id: "a@1", title: "Demo", start: day("2026-06-10T10:00"), end: day("2026-06-10T11:00"), calendar: "Trabajo", attendees: ["Ana"])

    @Test func listsWithIdentifiers() async throws {
        let tools = tools(FakeCalendar([demo]))
        let output = try await call(tools, "calendar_list")
        #expect(output.text.contains("Demo") && output.text.contains("id: a@1") && output.text.contains("con Ana") && output.summary == "1 evento")
        #expect(try await call(tools, "calendar_list", ["query": "ana"]).summary == "1 evento")
        #expect(try await call(tools, "calendar_list", ["query": "luis"]).summary == "Sin eventos")
        #expect(try await call(tools, "calendar_list", ["from": "2026-06-10", "to": "2026-06-10"]).summary == "1 evento", "A final day without a time is included")
        await #expect(throws: AsterError.self) { try await call(tools, "calendar_list", ["from": "2026-06-10", "to": "2020-01-01"]) }
    }
    @Test func createsWithDefaultLengthAndAllDay() async throws {
        let calendar = FakeCalendar(), tools = tools(calendar)
        _ = try await call(tools, "calendar_create", ["title": "Uno", "start": "2026-06-11T10:00"])
        _ = try await call(tools, "calendar_create", ["title": "Dos", "start": "2026-06-11"])
        let events = await calendar.stored
        #expect(events[0].end == day("2026-06-11T11:00") && !events[0].allDay)
        #expect(events[1].end == day("2026-06-11") && events[1].allDay)
        for bad: JSONValue in [["title": "x"], ["title": "x", "start": "mañana"], ["title": "x", "start": "2026-06-11T10:00", "end": "2026-06-11T09:00"], ["title": "x", "start": "2026-06-11T10:00", "end": "2026-06-12"]] {
            await #expect(throws: AsterError.self) { try await call(tools, "calendar_create", bad) }
        }
    }
    @Test func anEmptyChangeIsRefused() async {
        let tools = tools(FakeCalendar([demo]))
        await #expect(throws: AsterError.self) { try await call(tools, "calendar_update", ["id": "a@1"]) }
    }
    @Test func deletingChecksTheApprovedTitle() async throws {
        let calendar = FakeCalendar([demo]), tools = tools(calendar)
        await #expect(throws: AsterError.self) { try await call(tools, "calendar_delete", ["id": "a@1", "title": "Otra cosa"]) }
        #expect(await calendar.stored.count == 1)
        _ = try await call(tools, "calendar_delete", ["id": "a@1", "title": "demo"])
        #expect(await calendar.stored.isEmpty)
    }
    @Test func freeTimeNeverShowsWhatTheEventsAre() async throws {
        let output = try await call(tools(FakeCalendar([demo])), "calendar_free_time", ["minutes": 60, "to": "2026-06-10"])
        #expect(!output.text.contains("Demo") && output.summary == "2 huecos")
    }
    @Test func effectsMatchWhatTheToolsDo() {
        let effects = Dictionary(uniqueKeysWithValues: (tools(FakeCalendar()) + ReminderTools(service: FakeReminders()).tools).map { ($0.spec.name, $0.spec.effect) })
        #expect(effects == ["calendar_list": .readExternal, "calendar_free_time": .readLocal, "calendar_create": .writeExternal, "calendar_update": .writeExternal, "calendar_delete": .irreversible,
                            "reminders_list": .readExternal, "reminders_create": .writeExternal, "reminders_complete": .writeExternal])
    }
    @Test func titlesAreReadable() throws {
        let tool = try #require(tools(FakeCalendar()).first { $0.spec.name == "calendar_create" })
        let title = tool.describe(["title": "Demo\ncon salto", "start": "2026-06-11T10:00"])
        #expect(title.hasPrefix("Crear evento «Demo con salto», ") && title.contains("11"))
        #expect(!tool.describe([:]).isEmpty)
    }
}

@Suite struct ReminderToolTests {
    @Test func createsListsAndCompletes() async throws {
        let service = FakeReminders(), tools = ReminderTools(service: service).tools
        _ = try await call(tools, "reminders_create", ["title": "Pagar", "due": "2026-06-11T09:00", "list": "Casa"])
        #expect(try await call(tools, "reminders_list", ["list": "casa"]).text.contains("Pagar | Casa | 2026-06-11T09:00"))
        #expect(try await call(tools, "reminders_list", ["list": "Trabajo"]).summary == "Sin recordatorios")
        #expect(try await call(tools, "reminders_complete", ["id": "r0"]).summary == "«Pagar» completado")
        #expect(try await call(tools, "reminders_list").summary == "Sin recordatorios")
        #expect(try await call(tools, "reminders_list", ["completed_days": 7]).summary == "1 recordatorio")
        #expect(try await call(tools, "reminders_complete", ["id": "r0", "done": false]).summary == "«Pagar» reabierto")
    }
}
