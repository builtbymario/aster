import AsterKit
import Foundation

/// Aster's own things: conversations, memories, tasks, projects and what Lumi looks after.
struct WorkspaceTools: Sendable {
    let store: any WorkspaceStore
    let managed: @Sendable () async -> ManagedPolicy
    let zone: TimeZone

    var tools: [any AgentTool] { [search, conversations, conversation, remember, forget, tasks, createTask, updateTask, projects, updateProject, responsibilities, createResponsibility, setResponsibility] }

    private static let projectField = Field.text("project_id", "Proyecto; por defecto, el de esta conversación", max: 40).optional
    private func project(_ arguments: Arguments, _ context: ToolContext) throws -> UUID? { arguments.optional("project_id") == nil ? context.project : try arguments.id("project_id") }

    private var search: LocalTool {
        LocalTool("search_workspace", "Busca en todo Aster: mensajes, conversaciones, memorias, tareas y proyectos. Devuelve el identificador de cada cosa.", effect: .readLocal,
                  [.text("text", "Palabras a buscar", max: 300), Field.integer("limit", "Resultados (15 por defecto)", 1...50).optional], title: { LF("Buscar «%@» en Aster", $0.text("text")) }) { arguments, _ in
            let hits = try await store.search(try arguments.required("text"), limit: arguments.int("limit", 15))
            let names: [SearchHit.Kind: String] = [.message: "mensaje", .conversation: "conversación", .memory: "memoria", .task: "tarea", .project: "proyecto"]
            let lines = hits.map { hit in
                "- [\(names[hit.kind] ?? hit.kind.rawValue)] \(hit.title.oneLine.clipped(120)): \(hit.snippet.oneLine.clipped(300)) · \(DateText.day(hit.date, in: zone)) · id \(hit.id.uuidString)" + (hit.kind == .message ? hit.conversation.map { " · conversación \($0.uuidString)" } ?? "" : "")
            }
            return ToolOutput(lines.isEmpty ? L("No hay nada con esas palabras.") : lines.joined(separator: "\n"), summary: LF("%@ resultados", "\(hits.count)"))
        }
    }

    // MARK: Conversations

    private var conversations: LocalTool {
        LocalTool("list_conversations", "Lista las conversaciones recientes con su identificador.", effect: .readLocal, [Self.projectField, Field.integer("limit", "Cuántas (20 por defecto)", 1...100).optional], title: { _ in L("Ver las conversaciones") }) { arguments, _ in
            let project = arguments.optional("project_id") == nil ? nil : try arguments.id("project_id")
            let found = try await store.conversations(kind: nil, project: project, archived: false, limit: arguments.int("limit", 20), before: nil)
            let lines = found.map { "- \($0.title.isEmpty ? L("Sin título") : $0.title.oneLine.clipped(120)) · \(DateText.minute($0.updated, in: zone)) · id \($0.id.uuidString)" }
            return ToolOutput(lines.isEmpty ? L("No hay conversaciones.") : lines.joined(separator: "\n"), summary: LF("%@ conversaciones", "\(found.count)"))
        }
    }
    private var conversation: LocalTool {
        // It may quote mail and pages that reached that conversation, so it counts as text from outside.
        LocalTool("read_conversation", "Lee los últimos mensajes de otra conversación.", effect: .readLocal, [.text("id", "Identificador de la conversación", max: 40), Field.integer("limit", "Mensajes (30 por defecto)", 1...200).optional],
                  external: true, title: { _ in L("Leer otra conversación") }) { arguments, _ in
            let id = try arguments.id("id")
            guard let conversation = try await store.conversation(id) else { throw AsterError(.notFound, L("No encuentro esa conversación.")) }
            let messages = try await store.messages(in: id, limit: arguments.int("limit", 30), before: nil)
            let lines = messages.compactMap { message -> String? in
                let text = message.parts.compactMap { part -> String? in if case .text(let text) = part { return text }; return nil }.joined(separator: "\n")
                return text.isEmpty ? nil : "[\(message.role == .user ? "persona" : "Aster") · \(DateText.minute(message.date, in: zone))]\n\(text.clipped(4_000))"
            }
            return ToolOutput("# \(conversation.title)\n\n" + lines.joined(separator: "\n\n"), summary: conversation.title.clipped(80))
        }
    }

    // MARK: Memories

    private var remember: LocalTool {
        LocalTool("remember", "Guarda algo duradero sobre la persona o su trabajo, en una frase que se entienda sola. No guardes contraseñas, claves ni lo que solo sirve hoy. Con id, corrige una memoria.", effect: .writeLocal,
                  [.text("text", "Lo que hay que recordar", max: 600), Field.flag("everywhere", "Recordarlo en todos los proyectos, no solo en este").optional, Field.text("id", "Memoria que corriges", max: 40).optional],
                  title: { LF("Recordar: %@", $0.text("text").oneLine.clipped(160)) }) { arguments, context in
            let text = try arguments.required("text").oneLine, project = arguments.flag("everywhere") ? nil : context.project
            if arguments.optional("id") != nil {
                let id = try arguments.id("id")
                guard var memory = try await memory(id, project: context.project) else { throw AsterError(.notFound, L("No encuentro esa memoria.")) }
                memory.text = text; memory.updated = Date()
                try await store.save(memory)
                return ToolOutput(L("Memoria corregida."), summary: text.clipped(80))
            }
            if let same = try await store.memories(project: project).first(where: { $0.text.caseInsensitiveCompare(text) == .orderedSame }) { return ToolOutput(LF("Ya lo recordaba (id %@).", same.id.uuidString), summary: text.clipped(80)) }
            let memory = Memory(text: text, project: project, source: context.feature == "lumi" ? .lumi : .learned)
            try await store.save(memory)
            return ToolOutput(LF("Guardado (id %@).", memory.id.uuidString), summary: text.clipped(80))
        }
    }
    private func memory(_ id: UUID, project: UUID?) async throws -> Memory? {
        if let found = try await store.memories(project: project).first(where: { $0.id == id }) { return found }
        return project == nil ? nil : try await store.memories(project: nil).first { $0.id == id }
    }
    private var forget: LocalTool {
        LocalTool("forget", "Olvida una memoria. Busca antes su identificador con search_workspace.", effect: .writeLocal, [.text("id", "Identificador de la memoria", max: 40)], title: { _ in L("Olvidar una memoria") }) { arguments, context in
            let id = try arguments.id("id")
            guard let memory = try await memory(id, project: context.project) else { throw AsterError(.notFound, L("No encuentro esa memoria.")) }
            try await store.deleteMemory(id)
            return ToolOutput(LF("Olvidado: %@", memory.text), summary: memory.text.clipped(80))
        }
    }

    // MARK: Tasks

    private static let taskFields = [Field.text("notes", "Detalles", max: 4_000).optional, Field.text("due", "Vence: AAAA-MM-DD o AAAA-MM-DDTHH:MM; vacío para quitarlo", max: 40).optional]
    private func line(_ task: TaskItem) -> String {
        "- [\(task.done ? "x" : " ")] \(task.title.oneLine)" + (task.due.map { " · vence \(DateText.minute($0, in: zone))" } ?? "") + (task.notes.isEmpty ? "" : " · \(task.notes.oneLine.clipped(200))") + " · id \(task.id.uuidString)"
    }
    private var tasks: LocalTool {
        LocalTool("list_tasks", "Lista las tareas de Aster.", effect: .readLocal, [Self.projectField, Field.flag("include_done", "Incluir las terminadas").optional], title: { _ in L("Ver las tareas") }) { arguments, context in
            let found = try await store.tasks(project: try project(arguments, context), includeDone: arguments.flag("include_done"))
            return ToolOutput(found.isEmpty ? L("No hay tareas.") : found.prefix(200).map(line).joined(separator: "\n"), summary: LF("%@ tareas", "\(found.count)"))
        }
    }
    private var createTask: LocalTool {
        LocalTool("create_task", "Crea una tarea en Aster.", effect: .writeLocal, [.text("title", "Qué hay que hacer, empezando por un verbo", max: 300)] + Self.taskFields + [Self.projectField], title: { LF("Crear la tarea «%@»", $0.text("title")) }) { arguments, context in
            let task = TaskItem(title: try arguments.required("title"), notes: arguments.text("notes"), due: try arguments.optional("due").map { try DateText.parse($0, in: zone) }, project: try project(arguments, context), conversation: context.conversation)
            try await store.save(task)
            return ToolOutput(L("Tarea creada.") + "\n" + line(task), summary: task.title.clipped(80))
        }
    }
    private var updateTask: LocalTool {
        LocalTool("update_task", "Cambia o completa una tarea.", effect: .writeLocal, [.text("id", "Identificador de la tarea", max: 40), Field.flag("done", "true para completarla, false para reabrirla").optional, Field.text("title", "Título nuevo", max: 300).optional] + Self.taskFields,
                  title: { $0.flag("done") ? L("Completar una tarea") : L("Cambiar una tarea") }) { arguments, _ in
            let id = try arguments.id("id")
            guard var task = try await store.tasks(project: nil, includeDone: true).first(where: { $0.id == id }) else { throw AsterError(.notFound, L("No encuentro esa tarea.")) }
            if let done = arguments["done"]?.bool { task.done = done }
            if let title = arguments.optional("title") { task.title = title }
            if let notes = arguments["notes"]?.string { task.notes = notes }
            if arguments["due"] != nil { task.due = try arguments.optional("due").map { try DateText.parse($0, in: zone) } }
            try await store.save(task)
            return ToolOutput(L("Tarea actualizada.") + "\n" + line(task), summary: task.title.clipped(80))
        }
    }

    // MARK: Projects

    private var projects: LocalTool {
        LocalTool("read_projects", "Lista los proyectos o, con project_id, lee el objetivo y las notas de uno.", effect: .readLocal, [Self.projectField], title: { _ in L("Ver los proyectos") }) { arguments, _ in
            let all = try await store.projects(archived: false)
            guard arguments.optional("project_id") != nil else { return ToolOutput(all.isEmpty ? L("No hay proyectos.") : all.map { "- \($0.name) · \($0.goal.oneLine.clipped(200)) · id \($0.id.uuidString)" }.joined(separator: "\n"), summary: LF("%@ proyectos", "\(all.count)")) }
            let id = try arguments.id("project_id")
            guard let project = all.first(where: { $0.id == id }) else { throw AsterError(.notFound, L("No encuentro ese proyecto.")) }
            return ToolOutput("# \(project.name)\nObjetivo: \(project.goal)\n\nNotas:\n\(project.instructions)", summary: project.name)
        }
    }
    private var updateProject: LocalTool {
        LocalTool("update_project_notes", "Añade algo a las notas de un proyecto o cambia un fragmento. Las notas acompañan a todas sus conversaciones: solo lo que valga para todas.", effect: .writeLocal,
                  [Self.projectField, .text("text", "Texto que se añade, o que sustituye a old_text", max: 8_000), Field.text("old_text", "Fragmento exacto que se cambia", max: 8_000).optional], title: { LF("Anotar en el proyecto: %@", $0.text("text").oneLine.clipped(160)) }) { arguments, context in
            guard let id = try project(arguments, context) else { throw AsterError(.invalidInput, L("Esta conversación no está en un proyecto. Indica project_id.")) }
            guard var project = try await store.projects(archived: false).first(where: { $0.id == id }) else { throw AsterError(.notFound, L("No encuentro ese proyecto.")) }
            let text = arguments.text("text")
            if let old = arguments.optional("old_text") {
                guard project.instructions.components(separatedBy: old).count == 2 else { throw AsterError(.invalidInput, L("old_text debe aparecer una sola vez en las notas. Léelas y copia el fragmento exacto.")) }
                project.instructions = project.instructions.replacingOccurrences(of: old, with: text)
            } else { project.instructions += (project.instructions.isEmpty ? "" : "\n") + (try arguments.required("text")) }
            guard project.instructions.count <= 40_000 else { throw AsterError(.invalidInput, L("Las notas son demasiado largas. Guarda el detalle en un archivo.")) }
            try await store.save(project)
            return ToolOutput(L("Notas actualizadas."), summary: project.name)
        }
    }

    // MARK: Lumi

    private var responsibilities: LocalTool {
        LocalTool("list_responsibilities", "Lista lo que Lumi vigila entre conversaciones.", effect: .readLocal, title: { _ in L("Ver lo que lleva Lumi") }) { _, _ in
            let found = try await store.responsibilities()
            let lines = found.map { "- \($0.title) · \($0.enabled ? "activa" : "en pausa") · \(describe($0.trigger)) · \($0.brief.oneLine.clipped(300))" + ($0.nextRun.map { " · próxima \(DateText.minute($0, in: zone))" } ?? "") + " · id \($0.id.uuidString)" }
            return ToolOutput(lines.isEmpty ? L("Lumi no tiene nada a su cargo.") : lines.joined(separator: "\n"), summary: LF("%@ responsabilidades", "\(found.count)"))
        }
    }
    private static let days = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
    private var createResponsibility: LocalTool {
        let signals = SignalKind.allCases.map { JSONValue.string($0.rawValue) }
        return LocalTool("create_responsibility", "Encarga a Lumi que vigile o prepare algo entre conversaciones, cuando la persona lo pida.", effect: .writeLocal,
                  [.text("title", "Nombre corto", max: 120), .text("brief", "Qué vigilar, qué importa y cómo es un buen resultado", max: 4_000),
                   .choice("when", "adaptive: Lumi decide cuándo. schedule: a una hora fija. interval: cada cierto tiempo. signals: cuando cambie algo", ["adaptive", "schedule", "interval", "signals"]),
                   Field.text("time", "Para schedule: HH:MM", max: 5).optional, Field.list("weekdays", "Para schedule; vacío es cada día", of: ["type": "string", "enum": .array(Self.days.map(JSONValue.string))], max: 7).optional,
                   Field.integer("every_minutes", "Para interval", 15...43_200).optional, Field.list("signals", "Para signals", of: ["type": "string", "enum": .array(signals)], max: signals.count).optional,
                   Field.choice("autonomy", "observe: solo avisa. prepare: también prepara borradores y tareas (por defecto). ask: propone acciones y espera el sí", ["observe", "prepare", "ask"]).optional,
                   Field.text("ends", "Último día, AAAA-MM-DD", max: 40).optional, Self.projectField],
                  title: { LF("Encargar a Lumi «%@»", $0.text("title")) }) { arguments, context in
            let policy = await managed()
            guard policy.allowLumi != false else { throw AsterError(.blockedByPolicy, L("Tu organización no permite usar Lumi.")) }
            let wanted = Autonomy(rawValue: arguments.optional("autonomy") ?? "") ?? .prepare
            let item = Responsibility(title: try arguments.required("title"), brief: try arguments.required("brief"), trigger: try trigger(arguments), autonomy: min(wanted, policy.maximumAutonomy ?? wanted),
                                      project: try project(arguments, context), ends: try arguments.optional("ends").map { try DateText.parse($0, in: zone) })
            try await store.save(item)
            return ToolOutput(LF("Lumi se encarga: %@ (%@). id %@", item.title, describe(item.trigger), item.id.uuidString), summary: item.title)
        }
    }
    private func trigger(_ arguments: Arguments) throws -> Trigger {
        switch arguments.text("when") {
        case "schedule":
            let parts = arguments.text("time").split(separator: ":").compactMap { Int($0) }
            guard parts.count == 2, (0..<24).contains(parts[0]), (0..<60).contains(parts[1]) else { throw AsterError(.invalidInput, L("schedule necesita time con el formato HH:MM.")) }
            return .schedule(hour: parts[0], minute: parts[1], weekdays: Set(arguments.strings("weekdays").compactMap { Self.days.firstIndex(of: $0) }.map { $0 + 1 }), timeZone: zone.identifier)
        case "interval":
            guard let minutes = arguments["every_minutes"]?.int else { throw AsterError(.invalidInput, L("interval necesita every_minutes.")) }
            return .interval(Double(minutes) * 60)
        case "signals":
            let signals = arguments.strings("signals").compactMap(SignalKind.init)
            guard !signals.isEmpty else { throw AsterError(.invalidInput, L("signals necesita al menos una señal.")) }
            return .signal(signals)
        default: return .adaptive(minimum: 1_800, maximum: 86_400)
        }
    }
    private func describe(_ trigger: Trigger) -> String {
        switch trigger {
        case .adaptive: "cuando haga falta"
        case .schedule(let hour, let minute, let weekdays, _): "a las \(DateText.pad(hour)):\(DateText.pad(minute))" + (weekdays.isEmpty || weekdays.count == 7 ? " cada día" : " " + weekdays.sorted().compactMap { (1...7).contains($0) ? ["dom", "lun", "mar", "mié", "jue", "vie", "sáb"][$0 - 1] : nil }.joined(separator: ", "))
        case .interval(let seconds): "cada \(Int(seconds / 60)) min"
        case .signal(let kinds): "al cambiar: " + kinds.map(\.rawValue).joined(separator: ", ")
        }
    }
    private var setResponsibility: LocalTool {
        LocalTool("set_responsibility_enabled", "Pausa o reanuda algo que lleva Lumi.", effect: .writeLocal, [.text("id", "Identificador", max: 40), .flag("enabled", "false para pausar, true para reanudar")], title: { $0.flag("enabled") ? L("Reanudar un encargo de Lumi") : L("Pausar un encargo de Lumi") }) { arguments, _ in
            let id = try arguments.id("id")
            guard var item = try await store.responsibilities().first(where: { $0.id == id }) else { throw AsterError(.notFound, L("No encuentro ese encargo.")) }
            item.enabled = arguments.flag("enabled")
            try await store.save(item)
            return ToolOutput(LF(item.enabled ? "Reanudado: %@" : "En pausa: %@", item.title), summary: item.title)
        }
    }
}
