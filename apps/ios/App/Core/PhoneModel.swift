import Foundation
import Network
import Observation

enum Route: Hashable { case conversation(UUID), draft }
enum Sheet: Hashable, Identifiable {
    case approval(UUID), settings
    var id: Self { self }
}

/// The link with the Mac while the app is in front. In the background there is no connection and
/// nothing runs.
@MainActor @Observable final class PhoneModel {
    private(set) var state = PhoneState()
    private(set) var pairing: RemotePairing?
    /// The code just read, until the person says that it is their Mac.
    var candidate: RemotePairing?
    var path: [Route] = []
    var sheet: Sheet?
    /// What was being written in each conversation; `nil` is the new one.
    var drafts: [UUID?: String] = [:]

    @ObservationIgnored private let vault: Vault
    @ObservationIgnored private let dial: RemoteConnection.Dial
    @ObservationIgnored private let pause: RemoteConnection.Pause
    @ObservationIgnored private let network: @Sendable () -> AsyncStream<Bool>
    @ObservationIgnored private var line: Line?
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var monitor: Task<Void, Never>?

    /// One connection and its two directions. Commands leave in the order they were given.
    private struct Line {
        let connection: RemoteConnection
        let outbox: AsyncStream<RemoteCommand>.Continuation
        let reader: Task<Void, Never>
        let writer: Task<Void, Never>
    }

    init(vault: Vault = .keychain, dial: @escaping RemoteConnection.Dial = WebSocketLink.dial, network: @escaping @Sendable () -> AsyncStream<Bool> = PhoneModel.reachability,
         pause: @escaping RemoteConnection.Pause = { try await Task.sleep(for: $0, tolerance: $0 / 5) }) {
        self.vault = vault; self.dial = dial; self.network = network; self.pause = pause
        do { pairing = try vault.pairing() } catch { state.notice = L("No se puede leer el enlace guardado. Desbloquea el iPhone y abre Aster otra vez, o enlázalo de nuevo.") }
    }

    var notice: String? { get { state.notice } set { state.notice = newValue } }
    var canSend: Bool { state.link == .online }

    // MARK: Pairing

    func pair(_ new: RemotePairing) {
        do { try vault.save(new) } catch { notice = L("No se ha podido guardar el enlace en este iPhone. Desbloquéalo y vuelve a intentarlo."); return }
        leave()
        pairing = new; candidate = nil; state = PhoneState()
        enter()
    }
    func unpair() {
        do { try vault.save(nil) } catch { notice = L("No se ha podido borrar el enlace. Desbloquea el iPhone y vuelve a intentarlo."); return }
        leave()
        pairing = nil; state = PhoneState(); path = []; sheet = nil; drafts = [:]
    }

    // MARK: In front and in the background

    func enter() {
        guard pairing != nil else { return }
        connect()
        guard monitor == nil else { return }
        let changes = network()
        monitor = Task { [weak self] in
            var available = true
            for await now in changes {
                guard let self else { return }
                state.network(now)
                // Without waiting for the next attempt, which may be a minute away.
                if now, !available { reconnect() }
                available = now
            }
        }
    }
    func leave() {
        monitor?.cancel(); monitor = nil
        disconnect()
    }
    func reconnect() { guard line != nil else { return }; disconnect(); connect() }

    private func connect() {
        guard line == nil, let pairing else { return }
        let connection = RemoteConnection(pairing: pairing, role: .phone, dial: dial, pause: pause)
        let (commands, outbox) = AsyncStream.makeStream(of: RemoteCommand.self)
        let reader = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await connection.start()
            for await event in connection.events { self?.received(event, from: connection) }
        }
        let writer = Task { [weak self] in
            for await command in commands {
                do { try await connection.send(.command, command) } catch let error as RemoteError { self?.state.fail(command.id, L(error.message)) } catch {
                    // It may have arrived: the next word from the Mac says so.
                }
            }
        }
        line = Line(connection: connection, outbox: outbox, reader: reader, writer: writer)
    }
    private func disconnect() {
        watchdog?.cancel(); watchdog = nil
        guard let line else { return }
        self.line = nil
        line.reader.cancel(); line.writer.cancel(); line.outbox.finish()
        Task { await line.connection.stop() }
        state.connection(.off)
    }
    private func received(_ event: RemoteConnection.Event, from connection: RemoteConnection) {
        guard line?.connection === connection else { return }
        switch event {
        case .status(let status):
            state.connection(status)
            watchdog?.cancel()
            guard status == .online else { return }
            // The Mac forgets which conversation is open each time the iPhone leaves.
            subscribe(); watch()
        case .packet(let packet):
            if state.receive(packet) { watch() }
        }
    }
    /// The Mac speaks every 5 seconds: two missed words and it is not there, whatever the relay says.
    private func watch() {
        watchdog?.cancel()
        watchdog = Task { [weak self, pause] in
            guard (try? await pause(.seconds(12))) != nil, !Task.isCancelled else { return }
            self?.state.wentSilent()
        }
    }

    // MARK: What the person does

    /// `nil` starts a new conversation.
    func show(_ conversation: UUID?) { state.show(conversation, drafting: conversation == nil); subscribe() }
    func hide(_ conversation: UUID?) {
        // The next screen may have appeared before this one goes away.
        guard state.open == conversation else { return }
        state.show(nil); subscribe()
    }
    func send(_ text: String, to conversation: UUID?) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend, !text.isEmpty else { return }
        let agent = state.mission(conversation)?.agentID ?? "aster"
        if give(RemoteCommand(operation: .chat, text: text, agentID: agent, missionID: conversation)) { drafts[conversation] = nil }
    }
    func retry(_ message: Outgoing) {
        guard canSend, let text = message.command.text else { return }
        state.discard(message.id)
        give(RemoteCommand(operation: .chat, text: text, agentID: message.command.agentID, missionID: message.command.missionID))
    }
    func discard(_ message: Outgoing) { state.discard(message.id) }
    func stop(_ conversation: UUID) { if canSend, !state.isStopping(conversation) { give(RemoteCommand(operation: .stopMission, missionID: conversation)) } }
    func answer(_ approval: RemoteApproval, allow: Bool) {
        guard canSend, !state.isAnswering(approval.id), !allow || approval.canAllow else { return }
        give(RemoteCommand(operation: allow ? .approve : .deny, approvalID: approval.id))
    }

    @discardableResult private func give(_ command: RemoteCommand) -> Bool {
        do { try command.validate() } catch { notice = (error as? RemoteError).map { L($0.message) }; return false }
        guard let line else { return false }
        state.sending(command); line.outbox.yield(command)
        return true
    }
    private func subscribe() { line?.outbox.yield(RemoteCommand(operation: .subscribe, missionID: state.open)) }

    nonisolated static func reachability() -> AsyncStream<Bool> {
        AsyncStream { continuation in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { continuation.yield($0.status != .unsatisfied) }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: .global(qos: .utility))
        }
    }
}
