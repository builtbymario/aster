import Foundation

struct RemoteAgent: Codable, Identifiable, Sendable, Hashable { var id: String; var name: String; var role: String; var busy: Bool }
/// A conversation in the list. The name is the one version 1 used.
struct RemoteMission: Codable, Identifiable, Sendable, Hashable { var id: UUID; var title: String; var agentID: String; var status: String; var activity: String; var updated: Date }
/// A project.
struct RemoteCompany: Codable, Identifiable, Sendable, Hashable { var id: UUID; var name: String }
struct RemoteMessage: Codable, Identifiable, Sendable, Hashable { var id: UUID; var role: String; var text: String }
struct RemoteConversation: Codable, Sendable, Hashable { var id: UUID; var messages: [RemoteMessage]; var error: String? }

/// A question Aster is waiting on. Added after version 1: older phones ignore it.
struct RemoteApproval: Codable, Identifiable, Sendable, Hashable {
    var id: UUID; var missionID: UUID?; var title: String
    /// Exactly what will happen. Never cut: when it does not fit, `canAllow` is false.
    var detail: String
    var reason: String; var irreversible: Bool
    /// False when it has to be read and allowed on the Mac. Denying always works.
    var canAllow: Bool
}

struct RemoteSnapshot: Codable, Sendable {
    var name: String; var agents: [RemoteAgent]; var missions: [RemoteMission]; var companies: [RemoteCompany]
    var connectionReady: Bool; var screenAllowed: Bool; var controlAllowed: Bool; var canControlRemotely: Bool
    var computerActive: Bool; var computerPaused: Bool; var computerPhase: String; var computerQuestion: String; var computerResult: String
    var receipts: [RemoteReceipt] = []
    var time = Date()
    var approvals: [RemoteApproval]?
}

struct RemoteFrame: Codable, Sendable { var id = UUID(); var width: Int; var height: Int; var jpeg: Data; var time = Date() }
struct RemotePoint: Codable, Sendable { var x: Double; var y: Double }
struct RemoteInput: Codable, Sendable {
    var action: String; var frameID: UUID?; var x: Double?; var y: Double?; var text: String?; var key: String?; var direction: String?; var app: String?; var path: [RemotePoint]?
}

enum RemoteOperation: String, Codable, Sendable {
    case snapshot, subscribe, chat, stopMission, startComputer, pauseComputer, resumeComputer, stopComputer, screenStart, screenStop, input
    // Added after version 1.
    case approve, deny
}
struct RemoteCommand: Codable, Identifiable, Sendable {
    var id = UUID(); var created = Date(); var operation: RemoteOperation
    var text: String?; var agentID: String?; var missionID: UUID?; var companyID: UUID?; var input: RemoteInput?
    var approvalID: UUID?

    func validate(now: Date = Date()) throws {
        guard abs(now.timeIntervalSince(created)) < 60, (text?.count ?? 0) <= 24_000 else { throw RemoteError("La orden ha caducado o es demasiado larga. Revisa el estado antes de enviarla de nuevo.") }
        if [.chat, .startComputer].contains(operation), (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw RemoteError("Escribe una tarea antes de enviarla.") }
    }
}

struct RemoteReceipt: Codable, Identifiable, Sendable, Hashable {
    enum Status { static let received = "received", accepted = "accepted", error = "error" }
    var id: UUID; var status: String; var message: String; var missionID: UUID?; var date = Date()
}

/// The commands already taken. A claim is saved before its effect, so neither a crash nor a repeated
/// delivery can run it twice.
struct RemoteLedger: Codable, Sendable {
    var receipts: [RemoteReceipt] = []

    /// The earlier receipt of a command that was already taken; nil when it is new, and now taken.
    mutating func claim(_ command: RemoteCommand, now: Date = Date()) throws -> RemoteReceipt? {
        if let existing = receipts.first(where: { $0.id == command.id }) { return existing }
        try command.validate(now: now)
        receipts.removeAll { now.timeIntervalSince($0.date) > 86_400 }
        guard receipts.count < 5_000 else { throw RemoteError("Se ha alcanzado el límite de órdenes del día.") }
        receipts.append(.init(id: command.id, status: RemoteReceipt.Status.received, message: "Recibida. Si la conexión se interrumpe, comprueba su resultado antes de repetirla.", date: now))
        return nil
    }
    mutating func finish(_ receipt: RemoteReceipt) { if let index = receipts.firstIndex(where: { $0.id == receipt.id }) { receipts[index] = receipt } }
    mutating func release(_ command: UUID) { receipts.removeAll { $0.id == command } }
}
