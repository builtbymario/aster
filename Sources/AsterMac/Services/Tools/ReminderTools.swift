import AsterKit
import Foundation

struct ReminderTools: Sendable {
    let service: any ReminderService
    var now: @Sendable () -> Date = { Date() }

    var tools: [any AgentTool] { [list, create, complete] }

    private var list: MacTool {
        MacTool("reminders_list", "Lista los recordatorios pendientes de la app Recordatorios, por fecha, con su id.", .readExternal,
                [.text("list", "Solo los de esta lista").optional, .text("query", "Solo los que contienen este texto").optional, .integer("completed_days", "Incluir los completados en los últimos días", 1...90).optional],
                title: { _ in L("Ver los recordatorios") }) { arguments, _ in
            let since = arguments.value["completed_days"]?.int.map { now().addingTimeInterval(-Double(min(max($0, 1), 90)) * 86_400) }
            let name = arguments.optional("list"), query = arguments.optional("query")
            let found = try await service.reminders(completedSince: since).filter { item in
                (name.map { item.list.localizedCaseInsensitiveCompare($0) == .orderedSame } ?? true) && (query.map { (item.title + "\n" + item.notes).localizedStandardContains($0) } ?? true)
            }
            guard !found.isEmpty else { return ToolOutput(L("No hay recordatorios así."), summary: L("Sin recordatorios")) }
            var text = found.prefix(150).map(Self.line).joined(separator: "\n")
            if found.count > 150 { text += "\n" + LF("Hay %@ más: filtra por lista o por texto.", "\(found.count - 150)") }
            return ToolOutput(text, summary: found.count == 1 ? L("1 recordatorio") : LF("%@ recordatorios", "\(found.count)"))
        }
    }
    private var create: MacTool {
        MacTool("reminders_create", "Crea un recordatorio en la app Recordatorios. Con hora, avisa a esa hora.", .writeExternal,
                [.text("title", "Qué recordar"), .date("due", "Cuándo").optional, .text("list", "Nombre de la lista; por defecto, la habitual").optional, .text("notes", "Notas").optional],
                title: { a in a.optional("due") == nil ? LF("Crear recordatorio «%@»", a.text("title").brief()) : LF("Crear recordatorio «%@», %@", a.text("title").brief(), a.readableDate("due")) }) { arguments, _ in
            let due = try arguments.date("due")
            let item = try await service.create(title: try arguments.required("title"), notes: arguments.text("notes"), list: arguments.optional("list"), due: due?.date, dueHasTime: due?.hasTime ?? false)
            return ToolOutput(L("Recordatorio creado") + "\n" + Self.line(item), summary: L("Recordatorio creado"))
        }
    }
    private var complete: MacTool {
        MacTool("reminders_complete", "Marca un recordatorio como hecho, o lo vuelve a abrir.", .writeExternal, [.text("id", "El id que devuelve reminders_list"), .flag("done", "false para reabrirlo").optional],
                title: { $0.value["done"]?.bool == false ? L("Reabrir un recordatorio") : L("Completar un recordatorio") }) { arguments, _ in
            let item = try await service.setDone(try arguments.required("id"), arguments.value["done"]?.bool ?? true)
            let summary = item.done ? LF("«%@» completado", item.title.brief()) : LF("«%@» reabierto", item.title.brief())
            return ToolOutput(summary, summary: summary)
        }
    }
    static func line(_ item: Reminder) -> String {
        var line = "- [\(item.done ? "x" : " ")] \(item.title.brief(300)) | \(item.list)"
        if let due = item.due { line += " | " + DateText.text(due, allDay: !item.dueHasTime) }
        if (1...4).contains(item.priority) { line += " | " + L("prioridad alta") }
        if !item.notes.isEmpty { line += " | " + LF("notas: %@", item.notes.brief(500)) }
        return line + " | id: \(item.id)"
    }
}
