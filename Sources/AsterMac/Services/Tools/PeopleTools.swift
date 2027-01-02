import AsterKit
import Foundation

/// Contacts and Apple Notes.
struct PeopleTools: Sendable {
    let contacts: any ContactService
    let notes: any NoteService

    var tools: [any AgentTool] { [lookup, searchNotes, readNote, createNote] }

    private var lookup: MacTool {
        MacTool("contacts_find", "Busca personas en Contactos por nombre, correo o teléfono: devuelve sus correos, teléfonos, empresa y cumpleaños.", .readExternal, [.text("query", "Nombre, correo o teléfono")],
                title: { LF("Buscar «%@» en Contactos", $0.text("query").brief(60)) }) { arguments, _ in
            let found = try await contacts.find(try arguments.required("query"))
            guard !found.isEmpty else { return ToolOutput(L("No hay ningún contacto así."), summary: L("Sin contactos")) }
            let lines = found.prefix(25).map { card in
                "- " + ([card.name, card.organization == card.name ? "" : card.organization] + card.emails + card.phones + [card.birthday.isEmpty ? "" : LF("cumpleaños: %@", card.birthday)]).filter { !$0.isEmpty }.map { $0.brief(200) }.joined(separator: " | ")
            }
            let more = found.count > 25 ? "\n" + LF("Hay %@ más: escribe el nombre completo.", "\(found.count - 25)") : ""
            return ToolOutput(lines.joined(separator: "\n") + more, summary: found.count == 1 ? found[0].name.brief() : LF("%@ contactos", "\(found.count)"))
        }
    }
    private var searchNotes: MacTool {
        MacTool("notes_search", "Busca notas de Apple Notas por título o texto. Sin query, lista algunas notas.", .readExternal, [.text("query", "Texto a buscar").optional],
                title: { a in a.optional("query").map { LF("Buscar «%@» en Notas", $0.brief(60)) } ?? L("Ver las notas") }) { arguments, _ in
            let found = try await notes.search(arguments.optional("query") ?? "")
            guard !found.isEmpty else { return ToolOutput(L("No hay notas así."), summary: L("Sin notas")) }
            return ToolOutput(found.map { "- \($0.title.brief(200)) | \($0.modified.map { DateText.text($0) } ?? "") | id: \($0.id)" }.joined(separator: "\n"), summary: found.count == 1 ? L("1 nota") : LF("%@ notas", "\(found.count)"))
        }
    }
    private var readNote: MacTool {
        MacTool("notes_read", "Lee una nota entera de Apple Notas.", .readExternal, [.text("id", "El id que devuelve notes_search")], title: { _ in L("Leer una nota") }) { arguments, _ in
            let note = try await notes.read(try arguments.required("id"))
            return ToolOutput(note.title + "\n\n" + note.text.capped(40_000), summary: note.title.brief())
        }
    }
    private var createNote: MacTool {
        MacTool("notes_create", "Crea una nota en Apple Notas, en la carpeta habitual.", .writeExternal, [.text("title", "Título"), .text("body", "Texto de la nota, sin Markdown")],
                title: { LF("Crear la nota «%@»", $0.text("title").brief()) }) { arguments, _ in
            let id = try await notes.create(title: try arguments.required("title"), body: arguments.text("body"))
            return ToolOutput(L("Nota creada") + "\nid: \(id)", summary: L("Nota creada"))
        }
    }
}
