import Foundation
import Testing
@testable import Aster

func snapshot(_ missions: [RemoteMission] = [], approvals: [RemoteApproval]? = [], receipts: [RemoteReceipt] = [], time: Date = Date()) -> RemoteSnapshot {
    RemoteSnapshot(name: "Mac", agents: [], missions: missions, companies: [], connectionReady: true, screenAllowed: false, controlAllowed: false, canControlRemotely: false, computerActive: false, computerPaused: false,
                   computerPhase: "", computerQuestion: "", computerResult: "", receipts: receipts, time: time, approvals: approvals)
}
func mission(_ status: String = "Lista", id: UUID = UUID(), agent: String = "aster") -> RemoteMission { RemoteMission(id: id, title: "Informe", agentID: agent, status: status, activity: "", updated: Date()) }
func approval(in mission: UUID? = nil, canAllow: Bool = true) -> RemoteApproval { RemoteApproval(id: UUID(), missionID: mission, title: "Borrar un archivo", detail: "informe.pdf", reason: "", irreversible: false, canAllow: canAllow) }

@Suite struct PhoneStateTests {
    private func online(_ snapshot: RemoteSnapshot) throws -> PhoneState {
        var state = PhoneState()
        state.connection(.online)
        #expect(try state.receive(RemotePacket(.snapshot, snapshot)))
        return state
    }
    private func hear(_ state: inout PhoneState, _ snapshot: RemoteSnapshot) throws { #expect(try state.receive(RemotePacket(.snapshot, snapshot))) }
    private func hear(_ state: inout PhoneState, _ receipt: RemoteReceipt) throws { #expect(try state.receive(RemotePacket(.receipt, receipt))) }

    @Test func saysWhereTheConnectionStands() throws {
        var state = PhoneState()
        #expect(state.link == .connecting)
        state.connection(.waiting); #expect(state.link == .waiting)
        state.connection(.online); #expect(state.link == .connecting, "Until the Mac says something that can be read")
        state.wentSilent(); #expect(state.link == .silent)
        try hear(&state, snapshot()); #expect(state.link == .online && state.lastHeard != nil)
        state.wentSilent(); #expect(state.link == .silent)
        state.connection(.retrying); #expect(state.link == .retrying && state.snapshot != nil, "What was seen stays on screen")
        state.wentSilent(); #expect(state.link == .retrying)
        state.network(false); #expect(state.link == .offline)
        state.network(true); state.connection(.online); #expect(state.link == .connecting, "What it knows is from before")
    }
    @Test func whatCannotBeReadChangesNothing() throws {
        var state = try online(snapshot([mission()]))
        #expect(try !state.receive(RemotePacket(.snapshot, "otra cosa")))
        #expect(try !state.receive(RemotePacket(.command, RemoteCommand(operation: .chat, text: "x"))))
        #expect(state.snapshot?.missions.count == 1)
    }
    @Test func groupsByWhatNeedsThePerson() throws {
        let asked = mission("Te espera"), old = mission("Te espera"), running = mission("Trabajando"), rest = [mission(), mission("Con error"), mission("Detenida"), mission("Otra palabra")]
        let state = try online(snapshot([rest[0], asked, old, running] + rest.dropFirst(), approvals: [approval(in: asked.id), approval()]))
        #expect(state.groups.waiting == [old] && state.groups.running == [running] && state.groups.recent == rest)
        #expect(state.approvals.count == 2 && state.approvals(in: asked.id).count == 1 && state.approvals(in: nil).isEmpty)
        #expect(try online(snapshot([asked], approvals: nil)).groups.waiting == [asked], "An older Mac only says that it waits")
    }
    @Test func aMessageStaysUntilItIsInTheConversation() throws {
        let id = UUID(), mine = RemoteMessage(id: UUID(), role: "user", text: "Hola")
        var state = try online(snapshot([mission(id: id)]))
        #expect(try state.receive(RemotePacket(.conversation, RemoteConversation(id: id, messages: [mine]))))
        let first = RemoteCommand(operation: .chat, text: "Hola", missionID: id), second = RemoteCommand(operation: .chat, text: "Otra", missionID: id)
        state.sending(first); state.sending(second)
        try hear(&state, RemoteReceipt(id: first.id, status: "accepted", message: "", missionID: id))
        #expect(try state.receive(RemotePacket(.conversation, RemoteConversation(id: id, messages: [mine]))))
        #expect(state.messages(to: id).map(\.stage) == [.accepted, .sending], "The same text was already there")
        let arrived = RemoteMessage(id: UUID(), role: "user", text: "Hola")
        for _ in 0..<2 { #expect(try state.receive(RemotePacket(.conversation, RemoteConversation(id: id, messages: [mine, arrived])))) }
        #expect(state.messages(to: id).map(\.id) == [second.id], "One new message is one of the two")
    }
    @Test func aNewConversationGetsItsName() throws {
        var state = try online(snapshot())
        state.show(nil, drafting: true)
        let command = RemoteCommand(operation: .chat, text: "Hola"), id = UUID()
        state.sending(command)
        #expect(state.messages(to: nil).count == 1)
        try hear(&state, RemoteReceipt(id: command.id, status: "accepted", message: "", missionID: id))
        #expect(state.open == id && state.messages(to: id).count == 1 && state.messages(to: nil).isEmpty)
        // The person went elsewhere before the answer.
        let other = RemoteCommand(operation: .chat, text: "Otra")
        state.show(nil); state.sending(other)
        try hear(&state, RemoteReceipt(id: other.id, status: "accepted", message: "", missionID: UUID()))
        #expect(state.open == nil)
    }
    @Test func aCutConnectionIsSettledByTheNextWord() throws {
        let id = UUID(), done = RemoteCommand(operation: .chat, text: "Una", missionID: id), lost = RemoteCommand(operation: .chat, text: "Dos", missionID: id), halfway = RemoteCommand(operation: .chat, text: "Tres", missionID: id)
        var state = try online(snapshot([mission(id: id)]))
        for command in [done, lost, halfway] { state.sending(command) }
        try hear(&state, snapshot([mission(id: id)]))
        #expect(state.messages(to: id).allSatisfy { $0.stage == .sending }, "A snapshot that crossed them says nothing")
        state.connection(.retrying); state.connection(.online)
        let now = Date(), receipts = [RemoteReceipt(id: done.id, status: "accepted", message: "", missionID: id), RemoteReceipt(id: halfway.id, status: "received", message: "", date: now.addingTimeInterval(-5))]
        try hear(&state, snapshot([mission(id: id)], receipts: receipts, time: now))
        let stages = state.messages(to: id).map(\.stage)
        #expect(stages[0] == .accepted && stages[2] == .sending)
        guard case .failed = stages[1] else { Issue.record("It never arrived"); return }
        try hear(&state, snapshot([mission(id: id)], receipts: receipts, time: now.addingTimeInterval(60)))
        guard case .failed = state.messages(to: id)[2].stage else { Issue.record("Nobody will finish it"); return }
        state.discard(lost.id)
        #expect(state.messages(to: id).count == 2)
    }
    @Test func anAnswerIsBusyUntilTheQuestionGoes() throws {
        let question = approval(), command = RemoteCommand(operation: .approve, approvalID: question.id)
        var state = try online(snapshot(approvals: [question]))
        state.sending(command)
        try hear(&state, RemoteReceipt(id: command.id, status: "accepted", message: ""))
        #expect(state.isAnswering(question.id))
        try hear(&state, snapshot()); #expect(!state.isAnswering(question.id) && state.outgoing.isEmpty)
        try hear(&state, snapshot(approvals: [question])); state.sending(command)
        try hear(&state, RemoteReceipt(id: command.id, status: "error", message: "Esa pregunta ya se ha contestado."))
        #expect(!state.isAnswering(question.id) && state.notice == "Esa pregunta ya se ha contestado.")
    }
    @Test func stoppingIsBusyWhileItRuns() throws {
        let id = UUID(), command = RemoteCommand(operation: .stopMission, missionID: id)
        var state = try online(snapshot([mission("Trabajando", id: id)]))
        state.sending(command)
        try hear(&state, RemoteReceipt(id: command.id, status: "accepted", message: ""))
        try hear(&state, snapshot([mission("Trabajando", id: id)])); #expect(state.isStopping(id))
        try hear(&state, snapshot([mission("Detenida", id: id)])); #expect(!state.isStopping(id))
    }
    @Test func forgetsConversationsDeletedOnTheMac() throws {
        let id = UUID()
        var state = try online(snapshot([mission(id: id)]))
        #expect(try state.receive(RemotePacket(.conversation, RemoteConversation(id: id, messages: []))))
        try hear(&state, snapshot()); #expect(state.conversations.isEmpty)
    }
}
