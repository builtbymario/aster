import Foundation

/// Something the person asked for, until the Mac has done it. Nothing is repeated on its own: when it is
/// not known whether it arrived, the person is told and decides.
struct Outgoing: Identifiable, Sendable {
    enum Stage: Hashable, Sendable { case sending, accepted, failed(String) }
    var command: RemoteCommand
    var stage = Stage.sending
    /// The connection that carried it ended before the Mac answered.
    var orphaned = false
    /// The person's messages that were already in the conversation: a new one means this one is there.
    var known: Set<UUID> = []
    var id: UUID { command.id }
}

/// Everything the screens show, changed only by what arrives from the Mac and what the person asks.
struct PhoneState: Sendable {
    enum Link: Hashable, Sendable {
        /// This iPhone has no network.
        case offline
        case connecting
        /// The Mac has not joined the meeting point.
        case waiting
        case retrying
        /// The Mac is there, but nothing readable arrives.
        case silent
        case online
    }

    private var status = RemoteStatus.off
    private var hasNetwork = true, isSynced = false, isSilent = false
    private(set) var snapshot: RemoteSnapshot?
    private(set) var conversations: [UUID: RemoteConversation] = [:]
    private(set) var outgoing: [Outgoing] = []
    private(set) var lastHeard: Date?
    /// The conversation on screen. A new one has no name until the Mac creates it.
    private(set) var open: UUID?
    private(set) var isDrafting = false
    /// What went wrong with an answer or a stop, for the person to read once.
    var notice: String?

    var link: Link {
        guard hasNetwork else { return .offline }
        return switch status {
        case .off, .connecting: .connecting
        case .waiting: .waiting
        case .retrying: .retrying
        case .online: isSilent ? .silent : isSynced ? .online : .connecting
        }
    }

    // MARK: What the screens read

    var approvals: [RemoteApproval] { snapshot?.approvals ?? [] }
    func approval(_ id: UUID) -> RemoteApproval? { approvals.first { $0.id == id } }
    func approvals(in conversation: UUID?) -> [RemoteApproval] { conversation.map { id in approvals.filter { $0.missionID == id } } ?? [] }
    func mission(_ id: UUID?) -> RemoteMission? { snapshot?.missions.first { $0.id == id } }

    struct Groups { var waiting: [RemoteMission] = [], running: [RemoteMission] = [], recent: [RemoteMission] = [] }
    /// The conversations in the order of the Mac. The ones with a question that can be answered here are
    /// left out: their question is already at the top.
    var groups: Groups {
        let asked = Set(approvals.compactMap(\.missionID))
        return (snapshot?.missions ?? []).reduce(into: Groups()) { groups, mission in
            guard !asked.contains(mission.id) else { return }
            switch mission.progress {
            case .waiting: groups.waiting.append(mission)
            case .running: groups.running.append(mission)
            case .ready, .failed, .stopped: groups.recent.append(mission)
            }
        }
    }
    /// Messages on their way, or that did not arrive. `nil` is the conversation being started.
    func messages(to conversation: UUID?) -> [Outgoing] { outgoing.filter { $0.command.operation == .chat && $0.command.missionID == conversation } }
    func isAnswering(_ approval: UUID) -> Bool { outgoing.contains { $0.command.approvalID == approval } }
    func isStopping(_ conversation: UUID) -> Bool { outgoing.contains { $0.command.operation == .stopMission && $0.command.missionID == conversation } }

    // MARK: The connection

    mutating func connection(_ new: RemoteStatus) {
        status = new
        isSynced = false; isSilent = false
        guard new != .online else { return }
        for index in outgoing.indices where outgoing[index].stage == .sending { outgoing[index].orphaned = true }
    }
    mutating func network(_ available: Bool) { hasNetwork = available }
    mutating func wentSilent() { if status == .online { isSilent = true } }

    // MARK: What the Mac says

    /// False when it is nothing this version understands.
    mutating func receive(_ packet: RemotePacket, now: Date = Date()) -> Bool {
        switch packet.kind {
        case .snapshot:
            guard let value = try? packet.decode(RemoteSnapshot.self) else { return false }
            take(value)
        case .conversation:
            guard let value = try? packet.decode(RemoteConversation.self) else { return false }
            take(value)
        case .receipt:
            guard let value = try? packet.decode(RemoteReceipt.self) else { return false }
            settle(value)
        case .hello, .command, .frame, .screenEnded: return false
        }
        lastHeard = now; isSilent = false
        return true
    }
    private mutating func take(_ new: RemoteSnapshot) {
        let receipts = Dictionary(new.receipts.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        for sent in outgoing where sent.stage == .sending {
            if let receipt = receipts[sent.id] {
                // Taken but never finished: Aster closed in the middle.
                if receipt.status == RemoteReceipt.Status.received, new.time.timeIntervalSince(receipt.date) > 30 { fail(sent.id, L("Tu Mac lo recibió, pero no dijo cómo acabó. Compruébalo antes de repetirlo.")) } else { settle(receipt) }
            } else if sent.orphaned { fail(sent.id, L("No llegó a tu Mac. Envíalo otra vez.")) }
        }
        snapshot = new; isSynced = true
        // Done when its effect shows: until then its button stays busy instead of offering the same again.
        outgoing = outgoing.filter { sent in
            guard sent.stage == .accepted else { return true }
            return switch sent.command.operation {
            case .approve, .deny: approvals.contains { $0.id == sent.command.approvalID }
            case .stopMission: [.running, .waiting].contains(mission(sent.command.missionID)?.progress)
            default: true
            }
        }
        let alive = Set(new.missions.map(\.id))
        conversations = conversations.filter { alive.contains($0.key) || $0.key == open }
    }
    private mutating func take(_ conversation: RemoteConversation) {
        conversations[conversation.id] = conversation
        let written = conversation.messages.filter(\.isMine).map(\.id)
        var arrived: Set<UUID> = []
        for sent in messages(to: conversation.id) {
            if case .failed = sent.stage { continue }
            guard let message = written.first(where: { !sent.known.contains($0) && !arrived.contains($0) }) else { continue }
            arrived.insert(message)
            outgoing.removeAll { $0.id == sent.id }
        }
        for index in outgoing.indices where outgoing[index].command.missionID == conversation.id { outgoing[index].known.formUnion(arrived) }
    }
    private mutating func settle(_ receipt: RemoteReceipt) {
        guard let index = outgoing.firstIndex(where: { $0.id == receipt.id }), outgoing[index].stage == .sending else { return }
        switch receipt.status {
        case RemoteReceipt.Status.accepted:
            outgoing[index].stage = .accepted
            guard outgoing[index].command.operation == .chat, outgoing[index].command.missionID == nil, let id = receipt.missionID else { return }
            outgoing[index].command.missionID = id
            if isDrafting, open == nil { open = id }
        case RemoteReceipt.Status.error: fail(receipt.id, receipt.message)
        default: break
        }
    }

    // MARK: What the person does

    mutating func show(_ conversation: UUID?, drafting: Bool = false) { open = conversation; isDrafting = drafting }
    mutating func sending(_ command: RemoteCommand) {
        let known = command.missionID.flatMap { conversations[$0] }?.messages.filter(\.isMine).map(\.id) ?? []
        outgoing.append(Outgoing(command: command, known: Set(known)))
    }
    /// A message stays where it was written, to send it again; anything else is told and forgotten.
    mutating func fail(_ id: UUID, _ reason: String) {
        guard let index = outgoing.firstIndex(where: { $0.id == id }) else { return }
        if outgoing[index].command.operation == .chat { outgoing[index].stage = .failed(reason) } else { outgoing.remove(at: index); notice = reason }
    }
    mutating func discard(_ id: UUID) { outgoing.removeAll { $0.id == id } }
}

extension RemoteMission {
    enum Progress: Hashable, Sendable { case running, waiting, ready, failed, stopped }
    /// The words of version 1. An unknown one, from a newer Mac, is a conversation at rest.
    var progress: Progress {
        switch status {
        case "Trabajando": .running
        case "Te espera": .waiting
        case "Con error": .failed
        case "Detenida": .stopped
        default: .ready
        }
    }
}
extension RemoteMessage { var isMine: Bool { role == "user" } }
