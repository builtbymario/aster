import Foundation
import Synchronization
import Testing
@testable import Aster

/// The real connection and encryption against a Mac in this process.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PhoneModelTests {
    private final class Dials: Sendable {
        let macs = Mutex<[LocalMac]>([])
        var last: LocalMac? { macs.withLock { $0.last } }
        var count: Int { macs.withLock { $0.count } }
    }
    private let dials = Dials()
    private let pairing: RemotePairing
    private let network = AsyncStream.makeStream(of: Bool.self)
    init() throws { pairing = try RemotePairing(relay: "wss://relay.example", name: "Mac de Ana") }

    /// `hears` decides which waits end: none, so nothing depends on the clock.
    private func model(_ vault: Vault? = nil, pause: @escaping RemoteConnection.Pause = { _ in try await Task.sleep(for: .seconds(3_600)) }) -> PhoneModel {
        PhoneModel(vault: vault ?? .memory(pairing), dial: { [dials] pairing, _ in let mac = LocalMac(pairing); dials.macs.withLock { $0.append(mac) }; return mac }, network: { [network] in network.stream }, pause: pause)
    }
    private func until(_ what: Comment, _ condition: () -> Bool) async throws {
        for _ in 0..<2_000 { if condition() { return }; try await Task.sleep(for: .milliseconds(2)) }
        Issue.record(what)
        throw CancellationError()
    }
    private func connected(_ snapshot: RemoteSnapshot, _ model: PhoneModel) async throws -> LocalMac {
        let before = dials.count
        model.enter()
        try await until("It dials") { dials.count > before }
        let mac = try #require(dials.last)
        mac.presence(true); try await mac.say(snapshot)
        try await until("It is online") { model.state.link == .online }
        return mac
    }
    private func next(_ mac: LocalMac, _ operation: RemoteOperation) async -> RemoteCommand? { for await command in mac.commands where command.operation == operation { return command }; return nil }

    @Test func aCodeIsKeptUntilItIsUnlinked() async throws {
        let vault = Vault.memory(), model = model(vault)
        model.enter(); #expect(dials.count == 0, "Nobody to call")
        model.pair(try RemotePairing.parse(pairing.code))
        #expect(try vault.pairing() == pairing && model.pairing == pairing)
        try await until("It dials") { dials.count == 1 }
        model.unpair()
        #expect(try vault.pairing() == nil && model.pairing == nil && model.state.snapshot == nil)
    }
    @Test func aVaultThatFailsIsTold() {
        struct Locked: Error {}
        let model = model(Vault(read: { throw Locked() }, write: { _ in throw Locked() }))
        #expect(model.pairing == nil && model.notice != nil)
        model.notice = nil; model.pair(pairing)
        #expect(model.pairing == nil && model.notice != nil)
    }
    @Test func sendsWhatThePersonWrites() async throws {
        let id = UUID(), model = model(), mac = try await connected(snapshot([mission(id: id, agent: "lumi")]), model)
        model.show(id); model.drafts[id] = " Hola "
        model.send(" Hola ", to: id)
        let command = try #require(await next(mac, .chat))
        #expect(command.text == "Hola" && command.missionID == id && command.agentID == "lumi" && model.drafts[id] == nil)
        try await mac.say(.receipt, RemoteReceipt(id: command.id, status: "error", message: "No"))
        try await until("It failed") { model.state.messages(to: id).first?.stage == .failed("No") }
        model.retry(model.state.messages(to: id)[0])
        #expect(try #require(await next(mac, .chat)).id != command.id)
        model.send(String(repeating: "a", count: 24_001), to: id)
        #expect(model.notice != nil && model.state.messages(to: id).count == 1)
    }
    @Test func answersOnceAndOnlyWhatIsAllowedHere() async throws {
        let long = approval(canAllow: false), question = approval(), model = model(), mac = try await connected(snapshot(approvals: [long, question]), model)
        model.answer(long, allow: true); model.answer(question, allow: true); model.answer(question, allow: false)
        #expect(model.state.outgoing.map(\.command.operation) == [.approve])
        #expect(await next(mac, .approve)?.approvalID == question.id)
        model.answer(long, allow: false)
        #expect(await next(mac, .deny)?.approvalID == long.id)
    }
    @Test func nothingIsConnectedInTheBackground() async throws {
        let id = UUID(), model = model(), first = try await connected(snapshot([mission(id: id)]), model)
        model.show(id); model.leave()
        #expect(model.state.link == .connecting && !model.canSend && model.state.snapshot != nil)
        for await _ in first.commands {}
        model.send("Hola", to: id); #expect(model.state.outgoing.isEmpty)
        let second = try await connected(snapshot([mission(id: id)]), model)
        #expect(await next(second, .subscribe)?.missionID == id, "The Mac forgot what was open")
    }
    @Test func aNetworkThatReturnsIsUsedAtOnce() async throws {
        let model = model(); _ = try await connected(snapshot(), model)
        network.continuation.yield(false)
        try await until("It says so") { model.state.link == .offline }
        network.continuation.yield(true)
        try await until("It calls again") { dials.count == 2 }
    }
    @Test func aMacThatSaysNothingIsNotThere() async throws {
        let model = model(pause: { if $0 != .seconds(12) { try await Task.sleep(for: .seconds(3_600)) } })
        model.enter()
        try await until("It dials") { dials.count == 1 }
        dials.last?.presence(true)
        try await until("It notices") { model.state.link == .silent }
    }
}
