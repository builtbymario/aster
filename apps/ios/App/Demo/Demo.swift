#if DEBUG
import Foundation

/// `-demo screen` opens the app with sample data and a Mac that only exists in this process: to look at
/// the screens without a Mac. It is not in the version people install.
enum Demo {
    @MainActor static func model() -> PhoneModel? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-demo"), let pairing = try? RemotePairing(relay: "wss://aster.ejemplo.com", name: "MacBook de Ana") else { return nil }
        let screen = arguments.dropFirst(index + 1).first ?? "list", isUnpaired = ["pair", "confirm"].contains(screen)
        let model = PhoneModel(vault: .memory(isUnpaired ? nil : pairing), dial: { pairing, _ in
            let mac = LocalMac(pairing)
            mac.presence(screen != "waiting")
            if screen != "waiting" { Task { var desk = Desk(); try await desk.serve(mac) } }
            return mac
        }, network: { AsyncStream { $0.yield(true) } })
        switch screen {
        case "confirm": model.candidate = pairing
        case "conversation": model.path = [.conversation(Desk.budget)]
        case "running": model.path = [.conversation(Desk.insurance)]
        case "draft": model.path = [.draft]
        case "approval": model.sheet = .approval(Desk.question)
        case "settings": model.sheet = .settings
        default: break
        }
        return model
    }
}

/// Answers like a Mac, with invented conversations.
private struct Desk {
    static let budget = UUID(), insurance = UUID(), question = UUID()
    private var snapshot: RemoteSnapshot
    private var conversations: [UUID: RemoteConversation]
    private var open: UUID?

    init() {
        func mission(_ id: UUID, _ title: String, _ status: String, _ minutes: Double, agent: String = "aster") -> RemoteMission {
            RemoteMission(id: id, title: title, agentID: agent, status: status, activity: "", updated: Date().addingTimeInterval(-60 * minutes))
        }
        let meeting = UUID()
        snapshot = RemoteSnapshot(name: "MacBook de Ana", agents: [], missions: [
            mission(Self.budget, "Presupuesto de la reforma", "Te espera", 1), mission(Self.insurance, "Comparar seguros del coche", "Trabajando", 2),
            mission(meeting, "Resumen de la reunión del martes", "Lista", 48), mission(UUID(), "Qué hay que renovar este mes", "Lista", 190, agent: "lumi"),
            mission(UUID(), "Ordenar la carpeta Descargas", "Con error", 1_500), mission(UUID(), "Ideas para el viaje a Lisboa", "Lista", 4_400),
        ], companies: [], connectionReady: true, screenAllowed: false, controlAllowed: false, canControlRemotely: false, computerActive: false, computerPaused: false, computerPhase: "", computerQuestion: "", computerResult: "", approvals: [
            RemoteApproval(id: Self.question, missionID: Self.budget, title: "Enviar un correo a Marta Ruiz", detail: """
            Para: marta@ejemplo.com
            Asunto: Presupuesto revisado

            Hola, Marta:

            Te mando el presupuesto con los cambios que hablamos. El total baja a 8.450 € porque quitamos el falso techo del pasillo.

            ¿Te va bien empezar el día 14?

            Un saludo,
            Ana
            """, reason: "Un correo enviado no se puede recuperar.", irreversible: true, canAllow: true),
        ])
        func message(_ role: String, _ text: String) -> RemoteMessage { RemoteMessage(id: UUID(), role: role, text: text) }
        conversations = [
            Self.budget: RemoteConversation(id: Self.budget, messages: [
                message("user", "Quita el falso techo del presupuesto y dime en cuánto se queda."),
                message("assistant", "Sin el falso techo se queda en **8.450 €**, 1.150 € menos.\n\n| Partida | Antes | Ahora |\n|---|---:|---:|\n| Cocina | 5.200 € | 5.200 € |\n| Pasillo | 2.300 € | 1.150 € |\n| Pintura | 2.100 € | 2.100 € |\n\nHay dos cosas que conviene confirmar:\n\n1. La fecha de inicio, que sigue siendo el día 14.\n2. Si la pintura incluye las puertas."),
                message("user", "Perfecto. Mándaselo a Marta y pregúntale por la fecha."),
            ]),
            Self.insurance: RemoteConversation(id: Self.insurance, messages: [
                message("user", "Compara mi seguro del coche con otros tres. Quiero lunas y asistencia desde casa."),
                message("assistant", "He leído tu póliza: pagas 412 € al año, con lunas y sin asistencia desde casa.\n\nAhora miro las condiciones de otras tres compañías."),
            ]),
            meeting: RemoteConversation(id: meeting, messages: [message("user", "Resume la reunión del martes."), message("assistant", "Se decidieron tres cosas:\n\n- Abrir la tienda el día 3.\n- Pedir otro horno.\n- Revisar los horarios en febrero.")]),
        ]
    }

    mutating func serve(_ mac: LocalMac) async throws {
        try await mac.say(snapshot)
        let heart = Task { while true { try await Task.sleep(for: .seconds(5)); try await mac.beat() } }
        defer { heart.cancel() }
        for await command in mac.commands {
            var receipt = RemoteReceipt(id: command.id, status: RemoteReceipt.Status.accepted, message: "")
            switch command.operation {
            case .subscribe: open = command.missionID; try await publish(mac); continue
            case .approve, .deny:
                snapshot.approvals = []
                set(Self.budget, "Lista")
            case .stopMission: if let id = command.missionID { set(id, "Detenida") }
            case .chat:
                let id = command.missionID ?? UUID()
                if command.missionID == nil { snapshot.missions.insert(RemoteMission(id: id, title: "Demostración", agentID: "aster", status: "Trabajando", activity: "", updated: Date()), at: 0) }
                receipt.missionID = id; open = id
                set(id, "Trabajando")
                conversations[id, default: RemoteConversation(id: id, messages: [])].messages.append(RemoteMessage(id: UUID(), role: "user", text: command.text ?? ""))
                try await mac.say(.receipt, receipt); try await publish(mac)
                try await Task.sleep(for: .seconds(2))
                conversations[id]?.messages.append(RemoteMessage(id: UUID(), role: "assistant", text: "Esto es una demostración: aquí contestaría tu Mac."))
                set(id, "Lista")
                try await publish(mac); continue
            default: break
            }
            try await mac.say(.receipt, receipt); try await publish(mac)
        }
    }
    private mutating func set(_ id: UUID, _ status: String) { if let index = snapshot.missions.firstIndex(where: { $0.id == id }) { snapshot.missions[index].status = status; snapshot.missions[index].updated = Date() } }
    private func publish(_ mac: LocalMac) async throws {
        try await mac.say(snapshot)
        if let open, let conversation = conversations[open] { try await mac.say(.conversation, conversation) }
    }
}
#endif
