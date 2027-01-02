import AsterKit
import Foundation
import Testing
@testable import AsterMac

/// The conversations, projects and settings `RemoteHost` uses; the rest of the workspace is empty.
actor ShelfStore: WorkspaceStore {
    private var all: [UUID: Conversation] = [:], texts: [UUID: [ChatMessage]] = [:], list: [Project] = [], values: [String: Data] = [:]
    private let changed = Broadcaster<StoreChange> { _ in {} }
    nonisolated func changes() -> AsyncStream<StoreChange> { changed.stream(.unbounded) }
    func conversations(kind: ConversationKind?, project: UUID?, archived: Bool, limit: Int, before: Date?) -> [Conversation] {
        Array(all.values.filter { (kind == nil || $0.kind == kind) && $0.archived == archived }.sorted { $0.updated > $1.updated }.prefix(limit))
    }
    func conversation(_ id: UUID) -> Conversation? { all[id] }
    func save(_ conversation: Conversation) { all[conversation.id] = conversation; changed.emit(.conversation(conversation.id)) }
    func deleteConversation(_ id: UUID) { all[id] = nil }
    func messages(in conversation: UUID, limit: Int, before: Date?) -> [ChatMessage] { Array((texts[conversation] ?? []).suffix(limit)) }
    func save(_ message: ChatMessage, in conversation: UUID) { texts[conversation, default: []].append(message); changed.emit(.messages(conversation)) }
    func deleteMessages(_ ids: [UUID], in conversation: UUID) {}
    func projects(archived: Bool) -> [Project] { list }
    func save(_ project: Project) { list.append(project) }
    func deleteProject(_ id: UUID) {}
    func memories(project: UUID?) -> [Memory] { [] }
    func memories(matching text: String, project: UUID?, limit: Int) -> [Memory] { [] }
    func save(_ memory: Memory) {}
    func deleteMemory(_ id: UUID) {}
    func tasks(project: UUID?, includeDone: Bool) -> [TaskItem] { [] }
    func save(_ task: TaskItem) {}
    func deleteTask(_ id: UUID) {}
    func responsibilities() -> [Responsibility] { [] }
    func save(_ responsibility: Responsibility) {}
    func deleteResponsibility(_ id: UUID) {}
    func feed(state: FeedCard.State?, limit: Int) -> [FeedCard] { [] }
    func save(_ card: FeedCard) -> Bool { true }
    func runs(feature: String?, limit: Int, before: Date?) -> [RunRecord] { [] }
    func save(_ run: RunRecord) {}
    func record(_ usage: UsageRecord) {}
    func usage(from: Date, to: Date, by: UsageGrouping) -> [UsageTotal] { [] }
    func search(_ text: String, limit: Int) -> [SearchHit] { [] }
    func value<T: Codable & Sendable>(_ type: T.Type, for key: String) throws -> T? { try values[key].map { try JSONDecoder().decode(type, from: $0) } }
    func set<T: Codable & Sendable>(_ value: T?, for key: String) throws { values[key] = try value.map { try JSONEncoder().encode($0) } }
}
/// Answers "eco: …" and, when the text asks for it, waits for a permission first.
private struct EchoAgent: AgentRunning {
    let store: ShelfStore
    let approvals: any ApprovalCenter
    let stopped = Protected<[UUID]>([])
    func run(_ turn: AgentTurn) -> AsyncThrowingStream<AgentEvent, any Error> {
        AsyncThrowingStream { events in
            Task {
                var conversation = await store.conversation(turn.conversation) ?? Conversation(id: turn.conversation)
                if let message = turn.message { await store.save(message, in: conversation.id) }
                let text = turn.message?.text ?? ""
                if text.hasPrefix("permiso") {
                    conversation.status = .waitingForUser; await store.save(conversation)
                    let detail = text.hasSuffix("largo") ? String(repeating: "a", count: RemoteApprovals.longestDetail) : "a: ana@empresa.example"
                    let decision = await approvals.ask(ApprovalRequest(conversation: conversation.id, title: "Enviar un correo", detail: detail, tool: "mail_send", effect: .irreversible, reason: "Sale del Mac", canRemember: false))
                    await store.save(ChatMessage(role: .assistant, text: "decisión: " + decision.rawValue), in: conversation.id)
                } else { await store.save(ChatMessage(role: .assistant, text: "eco: " + text), in: conversation.id) }
                conversation.status = .completed; await store.save(conversation)
                events.finish()
            }
        }
    }
    func stop(conversation: UUID) async { stopped.withLock { $0.append(conversation) } }
}
/// The Mac's card: waits until the person answers there or the question is withdrawn.
private final class Desk: ApprovalCenter {
    let reply = Reply<ApprovalDecision>()
    let withdrawn = Protected(false)
    func ask(_ request: ApprovalRequest) async -> ApprovalDecision {
        do { return try await reply.value() } catch { withdrawn.withLock { $0 = true }; return .deny }
    }
}
private actor Pockets: SecretStore {
    private var values: [String: String] = [:]
    func secret(_ account: String) -> String? { values[account] }
    func setSecret(_ value: String?, for account: String) { values[account] = value }
}
/// A relay in memory: joins the two sockets of a room and says who is there.
private actor Relay {
    final class Wire: RemoteSocket {
        let relay: Relay, role: RemoteRole
        private let box: AsyncStream<RemoteIncoming>, inbox: AsyncStream<RemoteIncoming>.Continuation
        init(_ relay: Relay, _ role: RemoteRole) { self.relay = relay; self.role = role; (box, inbox) = AsyncStream.makeStream() }
        func deliver(_ incoming: RemoteIncoming) { inbox.yield(incoming) }
        func receive() async throws -> RemoteIncoming { for await next in box { return next }; throw CancellationError() }
        func send(_ data: Data) async throws { await relay.pass(data, from: self) }
        func ping(_ answered: @escaping @Sendable () -> Void) { answered() }
        func close() { inbox.finish(); Task { await relay.leave(self) } }
    }
    private var room: [RemoteRole: Wire] = [:]
    /// Everything the relay carries.
    private(set) var traffic: [Data] = []
    func join(_ role: RemoteRole) -> any RemoteSocket { let wire = Wire(self, role); room[role] = wire; announce(); return wire }
    func pass(_ data: Data, from wire: Wire) { guard room[wire.role] === wire else { return }; traffic.append(data); room[wire.role.peer]?.deliver(.data(data)) }
    func leave(_ wire: Wire) { if room[wire.role] === wire { room[wire.role] = nil; announce() } }
    private func announce() { for role in [RemoteRole.mac, .phone] { room[role]?.deliver(.text(#"{"type":"presence","online":\#(room[role.peer] != nil)}"#)) } }
    nonisolated var dial: RemoteConnection.Dial { { _, role in await self.join(role) } }
}

@Suite(.timeLimit(.minutes(1))) struct RemoteHostTests {
    /// The heartbeat and the reconnection never come: only events move these tests.
    private static let never: RemoteConnection.Pause = { if $0 > .seconds(1) { try await Task.sleep(for: .seconds(3_600)) } else { try await Task.sleep(for: .milliseconds(1)) } }

    private struct World {
        let store = ShelfStore(), relay = Relay(), desk = Desk(), secrets = Pockets(), allowed = Protected(true)
        let folder = FileManager.default.temporaryDirectory.appending(path: "aster-remote-" + UUID().uuidString)
        let agent: EchoAgent, host: RemoteHost
        let dial: RemoteConnection.Dial
        init(dial: RemoteConnection.Dial? = nil) {
            let approvals = RemoteApprovals(desk), dial = dial ?? relay.dial
            self.dial = dial
            agent = EchoAgent(store: store, approvals: approvals)
            host = RemoteHost(store: store, agent: agent, approvals: approvals, secrets: secrets, folder: folder, isAllowed: { [allowed] in allowed.withLock { $0 } }, isReady: { true }, dial: dial, pause: RemoteHostTests.never)
        }
        func phone() async throws -> Phone {
            let pairing: RemotePairing
            if let existing = try await host.pairing() { pairing = existing } else { pairing = try await host.pair(relay: "wss://relay.example", name: "Mac") }
            let connection = RemoteConnection(pairing: pairing, role: .phone, dial: dial, pause: RemoteHostTests.never)
            await connection.start()
            return Phone(connection: connection)
        }
    }
    private final class Phone: Sendable {
        let connection: RemoteConnection
        private let arrived = Protected<[RemotePacket]>([])
        init(connection: RemoteConnection) { self.connection = connection }
        func send(_ command: RemoteCommand) async throws { try await connection.send(.command, command) }
        /// The first packet that fits, after `skipping` others, among those that arrived and those to come.
        func wait<T: Decodable>(_ kind: RemoteKind, _ type: T.Type, skipping: Int = 0, where fits: (T) -> Bool = { _ in true }) async throws -> T {
            var left = skipping
            func take(_ packet: RemotePacket) throws -> T? {
                guard packet.kind == kind, case let value = try packet.decode(type), fits(value) else { return nil }
                left -= 1
                return left < 0 ? value : nil
            }
            for packet in arrived.withLock({ $0 }) { if let value = try take(packet) { return value } }
            for await event in connection.events {
                guard case .packet(let packet) = event else { continue }
                arrived.withLock { $0.append(packet) }
                if let value = try take(packet) { return value }
            }
            throw CancellationError()
        }
    }

    @Test func aConversationFromTheIPhone() async throws {
        let world = World(), phone = try await world.phone()
        let first = try await phone.wait(.snapshot, RemoteSnapshot.self)
        #expect(await world.host.lastSeen() == nil)
        #expect(first.agents.map(\.id) == ["aster", "lumi"] && first.missions.isEmpty && first.connectionReady && !first.screenAllowed)
        let command = RemoteCommand(operation: .chat, text: "Hola")
        try await phone.send(command)
        let receipt = try await phone.wait(.receipt, RemoteReceipt.self)
        #expect(receipt.id == command.id && receipt.status == "accepted")
        #expect(await world.host.lastSeen().map { abs($0.timeIntervalSinceNow) < 30 } == true)
        let answer = try await phone.wait(.conversation, RemoteConversation.self) { $0.messages.count == 2 }
        #expect(answer.id == receipt.missionID && answer.messages.map(\.text) == ["Hola", "eco: Hola"] && answer.messages.map(\.role) == ["user", "assistant"])
        // The same order again, as when the answer got lost: the earlier receipt, and no second conversation.
        try await phone.send(command)
        #expect(try await phone.wait(.receipt, RemoteReceipt.self, skipping: 1).missionID == receipt.missionID)
        #expect(await world.store.conversations(kind: nil, project: nil, archived: false, limit: 10, before: nil).count == 1)
        #expect(await world.relay.traffic.allSatisfy { $0.range(of: Data("Hola".utf8)) == nil })
        await world.host.halt()
    }
    /// The same through the real relay, with real sockets. scripts/ci/relay-live.sh starts it on this machine, where it needs no certificate.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ASTER_RELAY"] != nil)) func aConversationThroughTheRealRelay() async throws {
        let relay = try #require(ProcessInfo.processInfo.environment["ASTER_RELAY"])
        let world = World { pairing, role in
            let code = String(decoding: try JSONEncoder().encode(pairing), as: UTF8.self).replacingOccurrences(of: "relay.example", with: relay).replacingOccurrences(of: "wss:", with: "ws:")
            return try WebSocketLink.open(JSONDecoder().decode(RemotePairing.self, from: Data(code.utf8)), role, allowLocal: true)
        }
        let phone = try await world.phone()
        _ = try await phone.wait(.snapshot, RemoteSnapshot.self)
        try await phone.send(RemoteCommand(operation: .chat, text: "Hola"))
        let answer = try await phone.wait(.conversation, RemoteConversation.self) { $0.messages.count == 2 }
        #expect(answer.messages.map(\.text) == ["Hola", "eco: Hola"])
        await phone.connection.stop()
        await world.host.halt()
    }
    @Test func theIPhoneAnswersAPermission() async throws {
        let world = World(), phone = try await world.phone()
        _ = try await phone.wait(.snapshot, RemoteSnapshot.self)
        try await phone.send(RemoteCommand(operation: .chat, text: "permiso"))
        let question = try #require(try await phone.wait(.snapshot, RemoteSnapshot.self) { $0.approvals?.isEmpty == false }.approvals?.first)
        #expect(question.detail == "a: ana@empresa.example" && question.irreversible && question.canAllow)
        try await phone.send(RemoteCommand(operation: .approve, approvalID: question.id))
        let answer = try await phone.wait(.conversation, RemoteConversation.self) { $0.messages.count == 2 }
        #expect(answer.messages.last?.text == "decisión: allowOnce")
        while !world.desk.withdrawn.withLock({ $0 }) { await Task.yield() }
        let late = RemoteCommand(operation: .deny, approvalID: question.id)
        try await phone.send(late)
        #expect(try await phone.wait(.receipt, RemoteReceipt.self) { $0.id == late.id }.status == "error")
        await world.host.halt()
    }
    @Test func aQuestionTooLongToReadIsAllowedOnTheMac() async throws {
        let world = World(), phone = try await world.phone()
        _ = try await phone.wait(.snapshot, RemoteSnapshot.self)
        try await phone.send(RemoteCommand(operation: .chat, text: "permiso largo"))
        let question = try #require(try await phone.wait(.snapshot, RemoteSnapshot.self) { $0.approvals?.isEmpty == false }.approvals?.first)
        #expect(!question.canAllow)
        let command = RemoteCommand(operation: .approve, approvalID: question.id)
        try await phone.send(command)
        #expect(try await phone.wait(.receipt, RemoteReceipt.self) { $0.id == command.id }.status == "error")
        world.desk.reply.resolve(.success(.allowAlways))
        #expect(try await phone.wait(.conversation, RemoteConversation.self) { $0.messages.count == 2 }.messages.last?.text == "decisión: allowAlways")
        await world.host.halt()
    }
    @Test func stopsOnlyWhatIsRunning() async throws {
        let world = World(), running = Conversation(title: "Larga", status: .running), done = Conversation(status: .completed)
        await world.store.save(running); await world.store.save(done)
        let phone = try await world.phone()
        #expect(try await phone.wait(.snapshot, RemoteSnapshot.self).missions.first { $0.id == running.id }?.status == "Trabajando")
        for (id, status) in [(running.id, "accepted"), (done.id, "error"), (UUID(), "error")] {
            let command = RemoteCommand(operation: .stopMission, missionID: id)
            try await phone.send(command)
            #expect(try await phone.wait(.receipt, RemoteReceipt.self) { $0.id == command.id }.status == status)
        }
        #expect(world.agent.stopped.withLock { $0 } == [running.id])
        await world.host.halt()
    }
    @Test func refusesWhatItDoesNotOffer() async throws {
        let world = World(), phone = try await world.phone()
        _ = try await phone.wait(.snapshot, RemoteSnapshot.self)
        for command in [RemoteCommand(operation: .screenStart), RemoteCommand(operation: .chat, text: "x", agentID: "otro"), RemoteCommand(operation: .chat, text: "x", missionID: UUID()), RemoteCommand(operation: .chat, text: "x", companyID: UUID()),
                        RemoteCommand(created: Date().addingTimeInterval(-70), operation: .chat, text: "tarde")] {
            try await phone.send(command)
            #expect(try await phone.wait(.receipt, RemoteReceipt.self) { $0.id == command.id }.status == "error")
        }
        #expect(await world.store.conversations(kind: nil, project: nil, archived: false, limit: 10, before: nil).isEmpty)
        await world.host.halt()
    }
    @Test func theCompanyCanTurnItOff() async throws {
        let world = World(), phone = try await world.phone()
        _ = try await phone.wait(.snapshot, RemoteSnapshot.self)
        world.allowed.withLock { $0 = false }
        try await phone.send(RemoteCommand(operation: .chat, text: "Hola"))
        for await status in await world.host.changes() where status == .off { break }
        #expect(await world.store.conversations(kind: nil, project: nil, archived: false, limit: 10, before: nil).isEmpty)
        await #expect { try await world.host.start() } throws: { ($0 as? AsterError)?.code == .blockedByPolicy }
    }
    @Test func unpairingForgetsEverything() async throws {
        let world = World(), phone = try await world.phone()
        _ = try await phone.wait(.snapshot, RemoteSnapshot.self)
        try await phone.send(RemoteCommand(operation: .chat, text: "Hola"))
        _ = try await phone.wait(.receipt, RemoteReceipt.self)
        #expect(try FileManager.default.contentsOfDirectory(atPath: world.folder.path).count == 1)
        try await world.host.unpair()
        #expect(try await world.host.pairing() == nil)
        #expect(await world.host.lastSeen() == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: world.folder.path).isEmpty)
        await #expect { try await world.host.start() } throws: { ($0 as? AsterError)?.code == .notConfigured }
        try? FileManager.default.removeItem(at: world.folder)
    }
}
