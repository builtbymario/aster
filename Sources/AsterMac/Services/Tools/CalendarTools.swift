import AsterKit
import Foundation

struct CalendarTools: Sendable {
    let service: any CalendarService
    var now: @Sendable () -> Date = { Date() }
    static let longestRange: TimeInterval = 366 * 86_400

    var tools: [any AgentTool] { [list, free, create, update, delete] }

    private var list: MacTool {
        MacTool("calendar_list", "Lista los eventos del calendario del Mac entre dos fechas, con su id, invitados y notas. Sin fechas, los próximos 7 días.", .readExternal,
                [.date("from", "Desde").optional, .date("to", "Hasta; una fecha sin hora incluye ese día").optional, .text("query", "Solo los que contienen este texto en título, lugar, notas o invitados").optional],
                title: { a in a.optional("query").map { LF("Buscar «%@» en el calendario", $0.brief(60)) } ?? L("Ver el calendario") }) { arguments, _ in
            let range = try range(arguments, days: 7), query = arguments.optional("query")
            let events = try await service.events(from: range.start, to: range.end).filter { event in query.map { Self.matches(event, $0) } ?? true }
            guard !events.isEmpty else { return ToolOutput(L("No hay eventos en esas fechas."), summary: L("Sin eventos")) }
            var text = events.prefix(100).map(Self.line).joined(separator: "\n")
            if events.count > 100 { text += "\n" + LF("Hay %@ más: acota las fechas.", "\(events.count - 100)") }
            return ToolOutput(text, summary: events.count == 1 ? L("1 evento") : LF("%@ eventos", "\(events.count)"))
        }
    }
    private var free: MacTool {
        MacTool("calendar_free_time", "Busca huecos libres en el calendario. Solo devuelve horas, no eventos. Los eventos marcados como libres o rechazados no ocupan tiempo.", .readLocal,
                [.integer("minutes", "Duración mínima del hueco", 5...720), .date("from", "Desde; por defecto, ahora").optional, .date("to", "Hasta; por defecto, 7 días").optional,
                 .integer("day_start", "Hora a la que empieza el día (9)", 0...23).optional, .integer("day_end", "Hora a la que acaba (18)", 1...24).optional, .flag("weekends", "Incluir sábado y domingo").optional],
                title: { LF("Buscar huecos de %@ minutos", "\($0.int("minutes", 30, 5...720))") }) { arguments, _ in
            let range = try range(arguments, days: 7), start = max(range.start, now())
            var finder = FreeTime()
            finder.dayStart = arguments.int("day_start", 9, 0...23) * 60; finder.dayEnd = arguments.int("day_end", 18, 1...24) * 60
            guard finder.dayStart < finder.dayEnd else { throw AsterError(.invalidInput, L("El día debe acabar después de empezar.")) }
            if arguments.flag("weekends") { finder.weekdays = Set(1...7) }
            let slots = finder.slots(busy: try await service.events(from: start, to: range.end), from: start, to: range.end, minutes: arguments.int("minutes", 30, 5...720))
            guard !slots.isEmpty else { return ToolOutput(L("No hay huecos de esa duración en esas fechas."), summary: L("Sin huecos")) }
            return ToolOutput(slots.prefix(40).map { "\(DateText.text($0.start)) → \(DateText.text($0.end))" }.joined(separator: "\n"), summary: slots.count == 1 ? L("1 hueco") : LF("%@ huecos", "\(slots.count)"))
        }
    }
    private static let details: [ToolInput] = [
        .text("calendar", "Nombre del calendario; por defecto, el habitual").optional, .text("location", "Lugar").optional, .text("notes", "Notas").optional,
        .integer("alert_minutes", "Aviso, minutos antes", 0...40_320).optional]

    private var create: MacTool {
        MacTool("calendar_create", "Crea un evento en el calendario del Mac. No invita a nadie. Con fechas sin hora, dura el día entero.", .writeExternal,
                [.text("title", "Título"), .date("start", "Inicio"), .date("end", "Fin; por defecto, una hora después. En un evento de varios días, el último día").optional] + Self.details,
                title: { LF("Crear evento «%@», %@", $0.text("title").brief(), $0.readableDate("start")) }) { arguments, _ in
            let (start, hasTime) = try arguments.requiredDate("start")
            let event = try await service.create(change(arguments, start: start, end: try end(arguments, start: start, hasTime: hasTime), allDay: !hasTime))
            return Self.done(event, L("Evento creado"))
        }
    }
    private var update: MacTool {
        MacTool("calendar_update", "Cambia un evento. Solo cambia los campos que indiques. Al mover el inicio se conserva la duración.", .writeExternal,
                [.text("id", "El id que devuelve calendar_list"), .text("title", "Título nuevo").optional, .date("start", "Inicio nuevo").optional, .date("end", "Fin nuevo").optional] + Self.details + [Self.scope],
                title: { a in a.optional("title").map { LF("Cambiar el evento «%@»", $0.brief()) } ?? (a.optional("start") == nil ? L("Cambiar un evento") : LF("Mover un evento a %@", a.readableDate("start"))) }) { arguments, _ in
            let id = try arguments.required("id"), start = try arguments.date("start")
            var finish: Date?
            if arguments.optional("end") != nil {
                let base = if let start { start.date } else { try await service.event(id).start }
                finish = try end(arguments, start: base, hasTime: start?.hasTime ?? true)
            }
            let change = try change(arguments, start: start?.date, end: finish, allDay: start.map { !$0.hasTime })
            guard change != EventChange() else { throw AsterError(.invalidInput, L("Indica qué quieres cambiar del evento.")) }
            return Self.done(try await service.update(id, change, scope: Self.scope(arguments)), L("Evento cambiado"))
        }
    }
    private var delete: MacTool {
        MacTool("calendar_delete", "Borra un evento del calendario. No se puede deshacer.", .irreversible, [.text("id", "El id que devuelve calendar_list"), .text("title", "Título del evento, para que la persona sepa cuál es"), Self.scope],
                title: { LF("Borrar el evento «%@»", $0.text("title").brief()) }) { arguments, _ in
            let id = try arguments.required("id"), event = try await service.event(id)
            // The person approved a name: a wrong id must not delete another event.
            guard event.title.localizedCaseInsensitiveCompare(try arguments.required("title")) == .orderedSame else { throw AsterError(.invalidInput, LF("Ese id es de «%@», no del evento que indicas.", event.title)) }
            return Self.done(try await service.delete(id, scope: Self.scope(arguments)), L("Evento borrado"))
        }
    }

    private static let scope = ToolInput.choice("scope", "En un evento que se repite: solo este o también los siguientes. Por defecto, solo este", EventScope.allCases.map(\.rawValue)).optional
    private static func scope(_ arguments: ToolArguments) -> EventScope { EventScope(rawValue: arguments.text("scope")) ?? .this }

    private func range(_ arguments: ToolArguments, days: Int) throws -> DateInterval {
        let calendar = Calendar.current, start = try arguments.date("from")?.date ?? now()
        var end = calendar.date(byAdding: .day, value: days, to: start) ?? start.addingTimeInterval(Double(days) * 86_400)
        if let to = try arguments.date("to") { end = to.hasTime ? to.date : calendar.date(byAdding: .day, value: 1, to: to.date) ?? to.date }
        guard end > start, end.timeIntervalSince(start) <= Self.longestRange else { throw AsterError(.invalidInput, L("Usa un intervalo de como mucho un año, con el final después del inicio.")) }
        return DateInterval(start: start, end: end)
    }
    private func end(_ arguments: ToolArguments, start: Date, hasTime: Bool) throws -> Date {
        guard let end = try arguments.date("end") else { return hasTime ? start.addingTimeInterval(3600) : start }
        guard end.hasTime == hasTime else { throw AsterError(.invalidInput, L("Escribe las dos fechas con hora, o las dos sin ella.")) }
        guard hasTime ? end.date > start : end.date >= start else { throw AsterError(.invalidInput, L("El evento debe terminar después de empezar.")) }
        return end.date
    }
    private func change(_ arguments: ToolArguments, start: Date?, end: Date?, allDay: Bool?) throws -> EventChange {
        EventChange(title: arguments.optional("title"), start: start, end: end, allDay: allDay, calendar: arguments.optional("calendar"), location: arguments.optional("location"),
                    notes: arguments.optional("notes"), alertMinutes: arguments.value["alert_minutes"]?.int.map { min(max($0, 0), 40_320) })
    }

    private static func matches(_ event: CalendarEvent, _ query: String) -> Bool {
        ([event.title, event.location, event.notes, event.organizer] + event.attendees).contains { $0.localizedStandardContains(query) }
    }
    static func line(_ event: CalendarEvent) -> String {
        var line = "- \(DateText.text(event.start, allDay: event.allDay))"
        // An event of one whole day ends that same day.
        if !event.allDay || !Calendar.current.isDate(event.start, inSameDayAs: event.end) { line += " → \(DateText.text(event.end, allDay: event.allDay))" }
        line += " | \(event.title.brief(200)) | \(event.calendar)"
        if !event.location.isEmpty { line += " | " + LF("lugar: %@", event.location.brief(200)) }
        if !event.attendees.isEmpty { line += " | " + LF("con %@", event.attendees.prefix(20).joined(separator: ", ").brief(400)) }
        if event.repeats { line += " | " + L("se repite") }
        if !event.busy { line += " | " + L("no ocupa") }
        if !event.url.isEmpty { line += " | \(event.url.brief(300))" }
        if !event.notes.isEmpty { line += " | " + LF("notas: %@", event.notes.brief(500)) }
        return line + " | id: \(event.id)"
    }
    private static func done(_ event: CalendarEvent, _ summary: String) -> ToolOutput { ToolOutput(summary + "\n" + line(event), summary: summary) }
}
