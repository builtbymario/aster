import AsterKit
import Foundation

/// What the iPhone sees of the workspace.
struct RemoteView: Sendable {
    /// The agents the iPhone can write to, with the identifiers its conversations carry.
    enum Agent: String, Sendable, CaseIterable {
        case aster, lumi
        init(_ kind: ConversationKind) { self = kind == .lumi ? .lumi : .aster }
        var name: String { self == .aster ? "Aster" : "Lumi" }
        var role: String { self == .aster ? L("Asistente") : L("A tu lado") }
    }
    let store: any WorkspaceStore

    /// Everything but control sessions, which need the Mac in front.
    static func isShown(_ conversation: Conversation) -> Bool { !conversation.archived && [.chat, .mission, .lumi].contains(conversation.kind) }

    func snapshot(name: String, ready: Bool, pending: [ApprovalRequest], receipts: [RemoteReceipt]) async throws -> RemoteSnapshot {
        let conversations = try await store.conversations(kind: nil, project: nil, archived: false, limit: 90, before: nil).filter(Self.isShown).prefix(60)
        let projects = try await store.projects(archived: false).prefix(100)
        let agents = Agent.allCases.map { agent in
            RemoteAgent(id: agent.rawValue, name: agent.name, role: agent.role, busy: conversations.contains { Agent($0.kind) == agent && $0.status == .running })
        }
        let missions = conversations.map { conversation in
            let question = pending.first { $0.conversation == conversation.id }
            return RemoteMission(id: conversation.id, title: conversation.title.isEmpty ? L("Chat nuevo") : String(conversation.title.prefix(180)), agentID: Agent(conversation.kind).rawValue,
                                 status: Self.status(conversation.status), activity: question.map { LF("Pregunta: %@", String($0.title.prefix(400))) } ?? "", updated: conversation.updated)
        }
        return RemoteSnapshot(name: name, agents: agents, missions: Array(missions), companies: projects.map { RemoteCompany(id: $0.id, name: String($0.name.prefix(180))) },
                              connectionReady: ready, screenAllowed: false, controlAllowed: false, canControlRemotely: false, computerActive: false, computerPaused: false, computerPhase: "",
                              computerQuestion: "", computerResult: "", receipts: receipts, approvals: Self.approvals(pending))
    }
    /// The words version 1 uses: the iPhone compares "Trabajando".
    static func status(_ status: RunStatus) -> String {
        switch status {
        case .running: "Trabajando"
        case .waitingForUser: "Te espera"
        case .idle, .completed: "Lista"
        case .failed: "Con error"
        case .stopped: "Detenida"
        }
    }
    static func approvals(_ pending: [ApprovalRequest]) -> [RemoteApproval] {
        // The packet has a limit; the rest wait for their turn and are on the Mac meanwhile.
        pending.prefix(20).map { request in
            let fits = RemoteApprovals.canAllowRemotely(request)
            return RemoteApproval(id: request.id, missionID: request.conversation, title: fits ? request.title : String(request.title.prefix(400)),
                                  detail: fits ? request.detail : L("Es demasiado largo para leerlo aquí. Contesta en el Mac."), reason: fits ? request.reason : "",
                                  irreversible: request.effect == .irreversible, canAllow: fits)
        }
    }
    func conversation(_ id: UUID) async throws -> RemoteConversation? {
        guard let conversation = try await store.conversation(id), Self.isShown(conversation) else { return nil }
        let messages = try await store.messages(in: id, limit: 120, before: nil).filter { $0.role != .tool && !$0.isInternal && !$0.text.isEmpty }.suffix(40)
        return RemoteConversation(id: id, messages: messages.map { RemoteMessage(id: $0.id, role: $0.role.rawValue, text: String($0.text.suffix(16_000))) },
                                  error: conversation.status == .failed ? L("No se ha podido terminar. Ábrela en el Mac para ver qué ha pasado.") : nil)
    }
}
