import AsterAgent
import AsterKit
import Foundation

struct MailTools: Sendable {
    let service: any MailService
    let files: FileAccess
    static let longestRead = 40_000

    var tools: [any AgentTool] { [search, read, draft, send] }

    private var search: MacTool {
        MacTool("mail_search", "Busca en Apple Mail por asunto o remitente, de más nuevo a más antiguo. Sin query, lista los recientes. No busca dentro del texto de los mensajes.", .readExternal,
                [.text("query", "Texto del asunto o del remitente").optional, .text("mailbox", "inbox (por defecto), sent, o el nombre de otro buzón").optional,
                 .integer("days", "Cuántos días atrás; 30 por defecto", 1...3_650).optional, .flag("unread", "Solo no leídos").optional],
                title: { a in a.optional("query").map { LF("Buscar «%@» en el correo", $0.brief(60)) } ?? L("Ver el correo reciente") }) { arguments, _ in
            guard let box = MailBox(arguments.optional("mailbox") ?? "inbox") else { throw AsterError(.invalidInput, L("Ese buzón no es válido.")) }
            let found = try await service.search(arguments.optional("query") ?? "", in: box, days: arguments.int("days", 30, 1...3_650), unread: arguments.flag("unread"))
            guard !found.isEmpty else { return ToolOutput(L("No hay mensajes así."), summary: L("Sin mensajes")) }
            var text = found.map(Self.line).joined(separator: "\n")
            if found.count >= AppleMail.mostResults { text += "\n" + L("Puede haber más: usa menos días o un texto más concreto.") }
            return ToolOutput(text, summary: found.count == 1 ? L("1 mensaje") : LF("%@ mensajes", "\(found.count)"))
        }
    }
    private var read: MacTool {
        MacTool("mail_read", "Lee un mensaje entero de Apple Mail.", .readExternal, [.text("id", "El id que devuelve mail_search")], title: { _ in L("Leer un correo") }) { arguments, _ in
            let mail = try await service.read(try Self.id(arguments.required("id"))), header = mail.header
            var lines = [LF("De: %@", header.sender), LF("Para: %@", mail.to.brief(1_000)), LF("Asunto: %@", header.subject)]
            if !mail.cc.isEmpty { lines.insert(LF("Copia: %@", mail.cc.brief(1_000)), at: 2) }
            if !mail.replyTo.isEmpty, !header.sender.contains(mail.replyTo) { lines.append(LF("Responder a: %@", mail.replyTo)) }
            if let date = header.date { lines.append(LF("Fecha: %@", DateText.text(date))) }
            if !mail.attachments.isEmpty { lines.append(LF("Adjuntos: %@", mail.attachments.joined(separator: ", ").brief(1_000))) }
            return ToolOutput(lines.joined(separator: "\n") + "\n\n" + mail.body.capped(Self.longestRead), summary: header.subject.brief())
        }
    }
    private static let message: [ToolInput] = [.texts("cc", "Copia").optional, .texts("bcc", "Copia oculta").optional]
    private static let attachments = ToolInput.texts("attachments", "Rutas de archivos en carpetas permitidas").optional

    private var draft: MacTool {
        MacTool("mail_draft", "Prepara un correo en Apple Mail y lo deja abierto para que la persona lo revise y lo envíe. Con reply_to, responde a ese mensaje con el original citado.", .writeExternal,
                [.text("body", "Texto del correo"), .texts("to", "Direcciones; no hace falta con reply_to").optional, .text("subject", "Asunto; no hace falta con reply_to").optional] + Self.message
                    + [.text("reply_to", "El id del mensaje al que responde").optional, .flag("reply_all", "Responder a todos").optional, Self.attachments],
                title: { a in
                    if a.optional("reply_to") != nil { return L("Preparar una respuesta en Mail") }
                    let people = a.texts("to").joined(separator: ", ")
                    return people.isEmpty ? LF("Preparar un correo: «%@»", a.text("subject").brief()) : LF("Preparar un correo para %@: «%@»", people.brief(), a.text("subject").brief())
                }) { arguments, context in
            let paths = try await paths(arguments)
            if let original = arguments.optional("reply_to") {
                guard context.feature == "chat" else { throw AsterError(.unsupported, L("Las respuestas solo se preparan cuando la persona está delante. Crea un borrador nuevo sin reply_to.")) }
                try await service.draftReply(to: try Self.id(original), body: try arguments.required("body"), all: arguments.flag("reply_all"), attachments: paths)
                return ToolOutput(L("La respuesta está abierta en Mail, sin enviar."), summary: L("Respuesta preparada"))
            }
            // Nobody asked for a window while Lumi works on its own.
            let shown = context.feature == "chat"
            try await service.draft(try mail(arguments, attachments: paths), shown: shown)
            return ToolOutput(shown ? L("El borrador está abierto en Mail, sin enviar.") : L("El borrador está guardado en Mail, sin enviar."), summary: L("Borrador preparado"))
        }
    }
    private var send: MacTool {
        MacTool("mail_send", "Envía un correo nuevo con Apple Mail. No se puede deshacer. Para responder dentro de una conversación usa mail_draft con reply_to.", .irreversible,
                [.texts("to", "Direcciones"), .text("subject", "Asunto"), .text("body", "Texto del correo")] + Self.message + [Self.attachments],
                title: { a in LF("Enviar un correo a %@: «%@»", (a.texts("to") + a.texts("cc") + a.texts("bcc")).joined(separator: ", ").brief(200), a.text("subject").brief()) }) { arguments, _ in
            let mail = try mail(arguments, attachments: try await paths(arguments))
            try await service.send(mail)
            return ToolOutput(LF("Enviado a %@.", (mail.to + mail.cc + mail.bcc).joined(separator: ", ")), summary: L("Correo enviado"))
        }
    }

    private func mail(_ arguments: ToolArguments, attachments: [String]) throws -> OutgoingMail {
        try OutgoingMail(to: arguments.texts("to"), cc: arguments.texts("cc"), bcc: arguments.texts("bcc"), subject: arguments.text("subject"), body: try arguments.required("body"), attachments: attachments).checked()
    }
    private func paths(_ arguments: ToolArguments) async throws -> [String] {
        var paths: [String] = []
        for path in arguments.texts("attachments").prefix(20) {
            let url = try await files.resolve(path, for: .read)
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), !isFolder.boolValue else { throw AsterError(.notFound, LF("No existe el archivo «%@».", path)) }
            paths.append(url.path)
        }
        return paths
    }
    private static func id(_ text: String) throws -> MailID {
        guard let id = MailID(text) else { throw AsterError(.invalidInput, L("Ese id de correo no es válido. Usa el que devuelve mail_search.")) }
        return id
    }
    static func line(_ mail: MailHeader) -> String {
        "- \(mail.date.map { DateText.text($0) } ?? "") | \(mail.sender.brief(150)) | \(mail.subject.brief(250))\(mail.read ? "" : " | " + L("sin leer")) | id: \(mail.id.text)"
    }
}
