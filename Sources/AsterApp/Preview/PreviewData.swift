import AsterKit
import Foundation

/// The sample company of the demo: a coffee roaster that sells to hotels. Invented from top to bottom.
nonisolated enum PreviewData {
    struct Workspace: Sendable {
        var conversations: [(Conversation, [ChatMessage])] = []
        var projects: [Project] = []
        var memories: [Memory] = []
        var tasks: [TaskItem] = []
        var responsibilities: [Responsibility] = []
        var feed: [FeedCard] = []
        var runs: [RunRecord] = []
        var usage: [UsageRecord] = []
        var plans: [UUID: MissionPlan] = [:]
        var approvals: [ApprovalRequest] = []
        /// Contents of each project's folder.
        var files: [UUID: [String: String]] = [:]
        /// Entry points for the screenshots.
        var report = UUID(), mission = UUID(), mail = UUID(), launch = UUID()
    }

    static func company(now: Date = Date()) -> Workspace {
        var w = Workspace()
        func ago(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3600) }
        let opus = ModelRef(provider: "claude", model: "claude-opus-5-6"), sonnet = ModelRef(provider: "claude", model: "claude-sonnet-5-6")
        let launch = Project(name: "Lanzamiento Madrid", goal: "Abrir el primer local de tueste en Chamberí antes de abril.", instructions: "Escribe en tono cercano. Importes sin IVA. El presupuesto total es de 85.000 €.", symbol: "folder", created: ago(500))
        let close = Project(name: "Cierre del trimestre", goal: "Cuentas cerradas y enviadas a la gestoría el día 15.", symbol: "folder", created: ago(900))
        let hotels = Project(name: "Hoteles", goal: "Pasar de 14 a 25 hoteles con suscripción mensual.", instructions: "Los hoteles compran por kilo al mes. Descuento máximo: 12 %.", symbol: "folder", created: ago(1500))
        w.projects = [launch, close, hotels]; w.launch = launch.id

        let report = Conversation(title: "Informe de ventas del trimestre", project: close.id, status: .completed, created: ago(3), updated: ago(0.6), pinned: true)
        let call = ToolCall(id: "c1", name: "read_file", arguments: ["path": "ventas-q4.xlsx"])
        let call2 = ToolCall(id: "c2", name: "read_file", arguments: ["path": "clientes.csv"])
        let call3 = ToolCall(id: "c3", name: "search_workspace", arguments: ["query": "objetivo del trimestre"])
        w.report = report.id
        w.conversations.append((report, [
            ChatMessage(role: .user, text: "¿Cómo ha ido el trimestre? Compara con el anterior y dime qué me tiene que preocupar.", date: ago(0.62)),
            ChatMessage(role: .assistant, parts: [.reasoning("Conviene mirar las ventas por canal y los clientes que han dejado de pedir, no solo el total. El objetivo está en las notas del proyecto."), .toolCall(call), .toolCall(call2), .toolCall(call3)], date: ago(0.62).addingTimeInterval(2), model: opus),
            ChatMessage(role: .tool, parts: [.toolResult(.init(callID: "c1", name: "read_file", output: "Hoja «Resumen», 4 canales, 3 meses…")), .toolResult(.init(callID: "c2", name: "read_file", output: "212 clientes, 9 columnas…")), .toolResult(.init(callID: "c3", name: "search_workspace", output: "Objetivo: 240.000 €"))], date: ago(0.62).addingTimeInterval(3.2)),
            ChatMessage(role: .assistant, parts: [.text(answer), .citation(.init(title: "ventas-q4.xlsx", url: "file:///ventas-q4.xlsx")), .citation(.init(title: "Precio del café, diciembre", url: "https://www.ico.org/prices")), .citation(.init(title: "clientes.csv", url: "file:///clientes.csv"))], date: ago(0.6), model: opus),
        ]))

        let mail = Conversation(title: "Propuesta para el Hotel Miramar", project: hotels.id, status: .waitingForUser, created: ago(6), updated: ago(1.1))
        w.mail = mail.id
        w.conversations.append((mail, [
            ChatMessage(role: .user, text: "Prepara la propuesta para el Hotel Miramar: 40 kg al mes, con la máquina en cesión, y mándasela a compras.", date: ago(1.2)),
            ChatMessage(role: .assistant, text: "La propuesta está lista. Queda en **1.180 € al mes** con el descuento por volumen del 8 %, por debajo del máximo de 12 %.\n\n- 40 kg de la mezcla Atlántico, tueste medio\n- Máquina de dos grupos en cesión, con mantenimiento\n- Formación de medio día para el equipo de barra\n\nVoy a enviarla a compras.", date: ago(1.1), model: sonnet),
        ]))
        w.approvals = [ApprovalRequest(date: ago(1.1), conversation: mail.id, title: "Enviar un correo a compras@hotelmiramar.es", detail: Self.mail, tool: "send_mail", effect: .irreversible, reason: "Enviar un correo no se puede deshacer.", canRemember: false)]

        let mission = Conversation(kind: .mission, title: "Comparar proveedores de envases", project: launch.id, status: .running, created: ago(0.5), updated: ago(0.1))
        w.mission = mission.id
        w.conversations.append((mission, [
            ChatMessage(role: .user, text: "Busca proveedores de bolsas compostables para 5.000 unidades al mes y prepárame una comparativa con precios, plazos y certificados.", date: ago(0.5)),
            ChatMessage(role: .assistant, text: "He repartido el trabajo en cinco pasos. Dos personas del equipo buscan proveedores a la vez, una comprueba los certificados y al final reviso yo la comparativa.\n\nDe momento hay **siete candidatos**; tres quedan fuera por pedido mínimo.", date: ago(0.4), model: opus),
        ]))
        w.plans[mission.id] = MissionPlan(steps: [
            .init(id: UUID(), title: "Buscar proveedores en España y Portugal", assignee: "Investigación", status: .completed, cost: 0.18),
            .init(id: UUID(), title: "Buscar proveedores en el resto de Europa", assignee: "Investigación", status: .completed, cost: 0.21),
            .init(id: UUID(), title: "Comprobar certificados de compostaje", assignee: "Verificación", status: .running, cost: 0.06),
            .init(id: UUID(), title: "Preparar la comparativa", assignee: "Redacción", status: .idle),
            .init(id: UUID(), title: "Revisar cifras y fuentes", assignee: "Revisión", status: .idle),
        ], cost: 0.45, budget: 2)
        w.runs = [RunRecord(feature: "mission", title: "Comparar proveedores de envases", started: ago(0.5), conversation: mission.id, steps: [
            .init(date: ago(0.45), title: "Buscar proveedores en España y Portugal", milliseconds: 92_000), .init(date: ago(0.4), title: "Buscar proveedores en el resto de Europa", milliseconds: 118_000),
            .init(date: ago(0.1), title: "Comprobar certificados de compostaje", status: .running)])]

        let others: [(String, Project?, Double, Bool, String, String)] = [
            ("Guion para la demo del jueves", launch, 4, true, "Hazme un guion de cinco minutos para la demo.", "Abre con el problema: el café del hotel es lo último que recuerda el huésped. Después, una cata de dos tazas y el precio por servicio."),
            ("Contrato de distribución: puntos a revisar", hotels, 9, false, "Revisa el contrato de distribución y dime qué negociar.", "Tres cláusulas piden cambio: la exclusividad de tres años, el pago a 90 días y la penalización por rotura de stock."),
            ("Respuesta a una reseña en Google", nil, 22, false, "Ayúdame a responder a una reseña de dos estrellas.", "Agradece, reconoce el retraso y ofrece un canal directo. Evita justificarte."),
            ("Turnos del almacén en enero", nil, 30, false, "Cuadra los turnos de enero con cuatro personas.", "Con cuatro personas salen dos turnos de lunes a viernes y uno rotatorio los sábados."),
            ("Fórmula para el margen por kilo", close, 52, false, "¿Cómo calculo el margen por kilo descontando la merma?", "`margen = precio - coste / (1 - merma)`. Con una merma del 16 % y un coste de 7,20 €, el coste real es de 8,57 € por kilo."),
            ("Ideas para el boletín de febrero", nil, 75, false, "Dame cinco temas para el boletín.", "Origen del mes, cómo ajustar el molino, la carta de un hotel cliente, una receta fría y las fechas de cata."),
            ("Preguntas para la entrevista de barista", launch, 120, false, "Prepárame preguntas para entrevistar baristas.", "Empieza por una situación real: cola de diez personas y un molino descalibrado."),
        ]
        for (title, project, hours, unread, question, reply) in others {
            w.conversations.append((Conversation(title: title, project: project?.id, status: .completed, created: ago(hours + 0.1), updated: ago(hours), unread: unread),
                                    [ChatMessage(role: .user, text: question, date: ago(hours + 0.05)), ChatMessage(role: .assistant, text: reply, date: ago(hours), model: sonnet)]))
        }

        let inbox = Responsibility(title: "Correos de clientes", brief: "Avísame de lo que necesita respuesta hoy y prepara un borrador.", trigger: .signal([.mail]), autonomy: .prepare, project: hotels.id, created: ago(400), lastRun: ago(0.7), notes: "Lucía, del Hotel Costa Brava, prefiere que la llamen por la mañana.")
        let bills = Responsibility(title: "Facturas y vencimientos", brief: "Cada mañana, mira qué vence esta semana y qué clientes van con retraso.", trigger: .schedule(hour: 8, minute: 10, weekdays: [2, 3, 4, 5, 6], timeZone: "Europe/Madrid"), autonomy: .ask, project: close.id, created: ago(300), lastRun: ago(4), nextRun: now.addingTimeInterval(18 * 3600))
        var price = Responsibility(title: "Precio del café verde", brief: "Mira https://lonja.example/cafe-verde y dime solo si el arábica se mueve más de un 5 % en una semana.", trigger: .adaptive(minimum: 6 * 3600, maximum: 48 * 3600), autonomy: .observe, created: ago(200), lastRun: ago(11), nextRun: now.addingTimeInterval(7 * 3600))
        price.hub = true
        w.responsibilities = [inbox, bills, price]
        w.feed = [
            FeedCard(kind: .decision, title: "Tostadora: la oferta acaba mañana", body: "Giesen mantiene el 6 % de descuento si confirmas antes del viernes. Encaja en el presupuesto de Madrid y deja 11.400 € libres.", actions: [.init(title: "Preparar el pedido", prompt: "Prepara el pedido de la tostadora."), .init(title: "Pedir otra semana", prompt: "Escribe a Giesen para pedir una semana más.")], importance: 0.9, responsibility: bills.id, created: ago(0.8)),
            FeedCard(kind: .update, title: "Tres clientes necesitan respuesta hoy", body: "Hotel Costa Brava, Café Lira y Nómada. Los borradores están listos.", actions: [.init(title: "Ver borradores", prompt: "Enséñame los borradores.")], importance: 0.7, responsibility: inbox.id, created: ago(0.7)),
            FeedCard(kind: .update, title: "Vencen dos facturas esta semana", body: "Suma de 3.260 €. Transportes Ega, el martes; Envases del Norte, el jueves.", actions: [.init(title: "Crear tareas", prompt: "Crea una tarea por cada factura.")], importance: 0.6, responsibility: bills.id, created: ago(4)),
            FeedCard(kind: .suggestion, title: "El arábica ha subido un 7 %", body: "Tu tarifa a hoteles aguanta hasta un 9 %. Puede ser buen momento para cerrar el volumen de marzo.", actions: [.init(title: "Calcular el efecto", prompt: "Calcula el efecto en el margen por kilo.")], importance: 0.5, responsibility: price.id, sources: [.init(title: "ICO", url: "https://www.ico.org")], created: ago(11)),
        ]
        w.tasks = [
            TaskItem(title: "Confirmar la cata con Hotel Costa Brava", due: now.addingTimeInterval(2 * 3600), project: hotels.id, created: ago(20)),
            TaskItem(title: "Enviar el modelo 303 a la gestoría", due: now.addingTimeInterval(5 * 3600), project: close.id, created: ago(30)),
            TaskItem(title: "Pedir presupuesto del rótulo", due: now.addingTimeInterval(50 * 3600), project: launch.id, created: ago(40)),
            TaskItem(title: "Elegir el molino de la barra", project: launch.id, created: ago(41)),
            TaskItem(title: "Firmar el contrato de alquiler", done: true, project: launch.id, created: ago(80)),
        ]
        w.memories = [
            Memory(text: "Los importes van siempre sin IVA y con punto de millar.", source: .user, created: ago(300), updated: ago(300)),
            Memory(text: "El margen mínimo aceptable por kilo es de 5 €.", project: hotels.id, source: .learned, created: ago(90), updated: ago(90)),
        ]
        w.files[launch.id] = ["Presupuesto del local.csv": "partida;importe\nobra;42000\nmaquinaria;28500\nmobiliario;8200\n", "Plan de apertura.md": "# Plan de apertura\n\n1. Licencia\n2. Obra\n3. Personal\n"]
        for day in 0..<14 {
            for (index, ref) in [opus, sonnet, ModelRef(provider: "openai", model: "gpt-6-luna")].enumerated() {
                let output = 1800 + (day * 397 + index * 911) % 5200
                w.usage.append(UsageRecord(date: ago(Double(day * 24 + index)), ref: ref, context: .init(feature: ["mission", "chat", "lumi"][index], project: index == 0 ? launch.id : nil), usage: .init(input: output * 6, output: output, cachedInput: output * 3), cost: index == 2 ? Double(output) * 0.00004 : nil, firstTokenMS: 420, totalMS: 5200))
            }
        }
        return w
    }

    /// For measuring: one conversation with many messages of mixed shape.
    static func long(_ count: Int, now: Date = Date()) -> Workspace {
        var w = Workspace()
        let talk = Conversation(id: w.report, title: "Conversación larga", status: .completed, updated: now)
        let messages = (0..<count).map { index in
            ChatMessage(role: index.isMultiple(of: 2) ? .user : .assistant, text: index.isMultiple(of: 2) ? "Pregunta \(index / 2 + 1): ¿qué cambia si subimos el precio un \(index % 9 + 1) %?" : (index % 10 == 1 ? answer : "Respuesta \(index / 2 + 1). " + reply), date: now.addingTimeInterval(Double(index - count) * 60))
        }
        w.conversations = [(talk, messages)]
        return w
    }

    static func write(_ sample: Workspace, to folder: URL) {
        for (project, files) in sample.files {
            let place = folder.appending(path: project.uuidString, directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            for (name, text) in files { try? Data(text.utf8).write(to: place.appending(path: name)) }
        }
    }

    static let describe: @Sendable (ToolCall) -> String = { call in
        switch call.name {
        case "read_file": "Leer \(call.arguments["path"]?.string ?? "un archivo")"
        case "search_workspace": "Buscar «\(call.arguments["query"]?.string ?? "")» en Aster"
        case "send_mail": "Enviar un correo a \(call.arguments["to"]?.string ?? "")"
        default: call.name.replacingOccurrences(of: "_", with: " ")
        }
    }
    static let thought = "Primero compruebo qué hay ya en el proyecto y después preparo la respuesta con los datos más recientes."
    static let mail = "Asunto: Propuesta de café para el Hotel Miramar\n\nBuenos días:\n\nTal como hablamos, adjunto la propuesta para 40 kg al mes de la mezcla Atlántico, con máquina en cesión y formación incluida: 1.180 € al mes, IVA aparte. Es válida hasta el 31 de enero.\n\nUn saludo,\nMarta Olmo\nBrisa Cafés"
    static let refusal = "De acuerdo, no lo envío. El borrador queda guardado por si quieres cambiar algo antes."
    static let reply = "He revisado lo que hay en el proyecto y esto es lo que propongo:\n\n1. **Cerrar el precio** antes del viernes, mientras siga la oferta.\n2. Reservar 2.000 € para imprevistos de la obra.\n3. Avisar al equipo con el calendario definitivo.\n\nSi te parece bien, preparo el primer punto ahora."
    static let answer = """
    El trimestre cierra en **248.300 €**, un 11 % más que el anterior y un 3 % por encima del objetivo. El crecimiento viene casi todo de hoteles.

    | Canal | Este trimestre | Anterior | Cambio |
    | --- | ---: | ---: | ---: |
    | Hoteles | 131.400 € | 104.900 € | +25 % |
    | Cafeterías | 74.200 € | 78.600 € | −6 % |
    | Tienda en línea | 31.900 € | 29.800 € | +7 % |
    | Otros | 10.800 € | 10.400 € | +4 % |

    ## Lo que me preocuparía

    1. **Cafeterías pequeñas.** Seis no han pedido en 45 días; tres de ellas compraban más de 300 € al mes.
    2. **Dependencia.** Dos hoteles suman el 38 % de su canal.
    3. **Coste del verde.** Si sigue en 7,20 €/kg, el margen baja unos dos puntos en marzo.

    Para vigilarlo cada semana puedes usar esta consulta sobre `clientes.csv`:

    ```sql
    -- Clientes que han dejado de pedir
    SELECT nombre, MAX(fecha) AS ultimo_pedido
    FROM pedidos
    GROUP BY nombre
    HAVING MAX(fecha) < DATE('now', '-45 days');
    ```

    > Lo más urgente es llamar a las tres cafeterías grandes. ¿Preparo un guion?
    """

    static let events: [AgendaItem] = {
        let now = Date()
        func at(_ minutes: Double) -> Date { Date(timeIntervalSinceReferenceDate: ((now.timeIntervalSinceReferenceDate + minutes * 60) / 900).rounded(.up) * 900) }
        return [
            AgendaItem(id: "e1", title: "Cata con Hotel Costa Brava", start: at(35), end: at(80), place: "Sala de tueste"),
            AgendaItem(id: "e2", title: "Revisión de obra en Chamberí", start: at(150), end: at(210), link: URL(string: "https://meet.example.com/obra")),
            AgendaItem(id: "e3", title: "Cierre semanal con Hugo", start: at(290), end: at(320)),
        ]
    }()
    static let skills = [
        SkillInfo(id: "informe", title: "Informe con cifras y fuentes", summary: "Write a report with figures and sources."),
        SkillInfo(id: "propuesta", title: "Propuesta comercial de una página", summary: "Write a one-page proposal."),
        SkillInfo(id: "acta", title: "Acta de reunión con acuerdos y tareas", summary: "Write minutes with agreements and tasks."),
        SkillInfo(id: "traducir", title: "Traducir conservando el tono", summary: "Translate keeping the tone."),
    ]
    static let connections: [ModelConnection] = {
        func model(_ provider: String, _ id: String, _ name: String, _ context: Int?, _ capabilities: ModelCapabilities = [.tools, .vision, .reasoning], _ price: ModelPricing? = nil) -> ModelInfo {
            ModelInfo(ref: .init(provider: provider, model: id), name: name, contextWindow: context, capabilities: capabilities, pricing: price, efforts: capabilities.contains(.reasoning) ? [.low, .medium, .high] : [])
        }
        let now = Date()
        return [
            ModelConnection(id: "claude", name: "Claude", vendor: "anthropic", kind: .apiKey, models: [
                model("claude", "claude-opus-5-6", "Claude Opus 5.6", 1_000_000, [.tools, .vision, .reasoning], .init(input: 4, output: 20)),
                model("claude", "claude-sonnet-5-6", "Claude Sonnet 5.6", 1_000_000, [.tools, .vision, .reasoning], .init(input: 2, output: 10)),
                model("claude", "claude-haiku-5-5", "Claude Haiku 5.5", 1_000_000, [.tools, .vision, .reasoning], .init(input: 0.1, output: 0.5)),
            ]),
            ModelConnection(id: "codex", name: "Codex", vendor: "codex", kind: .plan, models: [model("codex", "gpt-6.2-sol", "GPT-6.2 Sol", 1_000_000)],
                            quota: QuotaSnapshot(provider: "codex", plan: "Plus", windows: [.init(label: "5 h", used: 0.42, resets: now.addingTimeInterval(7600)), .init(label: "Semana", used: 0.18, resets: now.addingTimeInterval(4 * 86400))])),
            ModelConnection(id: "openai", name: "OpenAI", vendor: "openai", kind: .apiKey, models: [
                model("openai", "gpt-6.2-sol", "GPT-6.2 Sol", 1_000_000, [.tools, .vision, .reasoning], .init(input: 2, output: 10)), model("openai", "gpt-6-luna", "GPT-6 Luna", 1_000_000, [.tools, .vision, .reasoning], .init(input: 0.1, output: 0.5)),
            ]),
            ModelConnection(id: "ollama", name: "Ollama en este Mac", vendor: "ollama", kind: .local, models: [model("ollama", "qwen3:8b", "Qwen3 8B", 40_960, [.tools])]),
            ModelConnection(id: "mistral", name: "Mistral", vendor: "mistral", kind: .apiKey, status: .failed("La clave ya no es válida. Cámbiala en Ajustes.")),
        ]
    }()
}
