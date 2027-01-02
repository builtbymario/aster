import AsterKit
import AsterPolicy
import Foundation

/// Serves the paired iPhone over the encrypted relay: its conversations, the questions Aster is
/// waiting on and the stop button. What it asks goes through the same agent, gate and approvals as
/// what is typed on the Mac.
public actor RemoteHost {
    static let account = "remote-mac-pairing"
    static let enabledKey = "remote.enabled", seenKey = "remote.seen"

    private let store: any WorkspaceStore
    private let agent: any AgentRunning
    private let approvals: RemoteApprovals
    private let secrets: any SecretStore
    private let audit: any AuditLog
    private let folder: URL
    private let isAllowed: @Sendable () async -> Bool
    private let isReady: @Sendable () async -> Bool
    private let dial: RemoteConnection.Dial
    private let pause: RemoteConnection.Pause
    private let allowLocal: Bool
    private let view: RemoteView
    private let statuses = Broadcaster<RemoteStatus> { _ in {} }

    private struct Session {
        var pairing: RemotePairing
        var connection: RemoteConnection
        var ledger: RemoteLedgerFile
        var reader: Task<Void, Never>
        /// Only while the iPhone is there.
        var updates: [Task<Void, Never>] = []
        var awake: (any NSObjectProtocol)?
        /// The conversation open on the iPhone, and whether it changed since it was last sent.
        var open: UUID?
        var openChanged = false
    }
    private var session: Session?
    public private(set) var status = RemoteStatus.off
    private var seen: Date?
    private var runs: [UUID: Task<Void, Never>] = [:]

    /// `isAllowed` is the company's `allowRemote`; `isReady` says whether some model can answer.
    public init(store: any WorkspaceStore, agent: any AgentRunning, approvals: RemoteApprovals, secrets: any SecretStore, folder: URL, audit: any AuditLog = NoAuditLog(),
                isAllowed: @escaping @Sendable () async -> Bool, isReady: @escaping @Sendable () async -> Bool) {
        self.init(store: store, agent: agent, approvals: approvals, secrets: secrets, folder: folder, audit: audit, isAllowed: isAllowed, isReady: isReady, dial: WebSocketLink.dial, pause: { try await Task.sleep(for: $0, tolerance: $0 / 5) })
    }
    init(store: any WorkspaceStore, agent: any AgentRunning, approvals: RemoteApprovals, secrets: any SecretStore, folder: URL, audit: any AuditLog = NoAuditLog(), isAllowed: @escaping @Sendable () async -> Bool,
         isReady: @escaping @Sendable () async -> Bool, dial: @escaping RemoteConnection.Dial, pause: @escaping RemoteConnection.Pause, allowLocal: Bool = false) {
        self.store = store; self.agent = agent; self.approvals = approvals; self.secrets = secrets; self.folder = folder; self.audit = audit
        self.isAllowed = isAllowed; self.isReady = isReady; self.dial = dial; self.pause = pause; self.allowLocal = allowLocal; view = RemoteView(store: store)
    }

    // MARK: Pairing

    /// The current pairing: its `code` is the QR to show.
    public func pairing() async throws -> RemotePairing? {
        if let session { return session.pairing }
        guard let saved = try await secrets.secret(Self.account) else { return nil }
        guard let pairing = try? JSONDecoder().decode(RemotePairing.self, from: Data(saved.utf8)), (try? pairing.validate(allowLocal: allowLocal)) != nil else {
            throw AsterError(.storage, L("El enlace con el iPhone está dañado. Vuelve a enlazarlo en Ajustes › iPhone."))
        }
        return pairing
    }
    /// Makes a new code, which cancels the previous one, and starts to listen for that iPhone.
    @discardableResult public func pair(relay: String, name: String) async throws -> RemotePairing {
        try await checkAllowed()
        let pairing: RemotePairing
        do { pairing = try RemotePairing(relay: relay, name: name, allowLocal: allowLocal) } catch { throw AsterError(.invalidInput, L("Escribe la dirección de un servidor que empiece por wss://.")) }
        try await unpair()
        try await secrets.setSecret(String(decoding: JSONEncoder().encode(pairing), as: UTF8.self), for: Self.account)
        try await start()
        await note("remote.pair", "ok")
        return pairing
    }
    /// Forgets the iPhone. Its code stops working at once.
    public func unpair() async throws {
        let room = try? await pairing()?.room
        await halt()
        try await secrets.setSecret(nil, for: Self.account)
        try await store.set(false, for: Self.enabledKey)
        seen = nil
        try await store.set(Date?.none, for: Self.seenKey)
        if let room { RemoteLedgerFile.delete(room: room, in: folder); await note("remote.unpair", "ok") }
    }

    /// When the paired iPhone last said something; nil if it has not joined yet.
    public func lastSeen() async -> Date? {
        if let seen { return seen }
        return (try? await store.value(Date.self, for: Self.seenKey)) ?? nil
    }
    /// Saved at most once a minute: the iPhone talks more often than that.
    private func sawPhone() async {
        let now = Date(), saved = seen
        guard saved.map({ now.timeIntervalSince($0) > 60 }) ?? true else { return }
        seen = now
        try? await store.set(now, for: Self.seenKey)
    }

    // MARK: On and off

    /// Goes on when it was on the last time Aster ran.
    public func resume() async throws { if try await store.value(Bool.self, for: Self.enabledKey) == true { try await start() } }

    public func start() async throws {
        guard session == nil else { return }
        try await checkAllowed()
        guard let pairing = try await pairing() else { throw AsterError(.notConfigured, L("Enlaza primero tu iPhone en Ajustes › iPhone.")) }
        let ledger = try RemoteLedgerFile(room: pairing.room, in: folder)
        try await store.set(true, for: Self.enabledKey)
        // Another call may have started it while this one waited.
        guard session == nil else { return }
        let connection = RemoteConnection(pairing: pairing, role: .mac, dial: dial, pause: pause)
        let reader = Task { [weak self] in
            for await event in connection.events { await self?.received(event, from: connection) }
        }
        session = Session(pairing: pairing, connection: connection, ledger: ledger, reader: reader)
        await connection.start()
    }
    /// Work already started goes on; the iPhone just stops seeing it.
    public func stop() async throws {
        await halt()
        try await store.set(false, for: Self.enabledKey)
    }
    /// The current state and each change.
    public func changes() -> AsyncStream<RemoteStatus> {
        let stream = statuses.stream()
        statuses.emit(status)
        return stream
    }

    /// Also for closing Aster: the choice of being on is kept.
    public func halt() async {
        guard let ended = session else { return }
        session = nil
        ended.reader.cancel(); quiet(ended)
        await ended.connection.stop()
        report(.off)
    }
    private func checkAllowed() async throws {
        guard await isAllowed() else { throw AsterError(.blockedByPolicy, L("Tu empresa no permite usar Aster desde el iPhone.")) }
    }
    private func report(_ new: RemoteStatus) { if new != status { status = new; statuses.emit(new) } }

    // MARK: Incoming

    private func received(_ event: RemoteConnection.Event, from connection: RemoteConnection) async {
        guard let current = session, current.connection === connection else { return }
        switch event {
        case .status(let status):
            report(status)
            if status == .online { attend() } else { quiet(current); session?.updates = []; session?.awake = nil; session?.open = nil }
        case .packet(let packet):
            await sawPhone()
            guard packet.kind == .command, let command = try? packet.decode(RemoteCommand.self) else { return }
            await take(command)
        }
    }
    private func take(_ command: RemoteCommand) async {
        // The company may have withdrawn the permission since the iPhone connected.
        guard await isAllowed() else { await halt(); return }
        guard let connection = session?.connection else { return }
        switch command.operation {
        case .snapshot: await publish(); return
        case .subscribe: session?.open = command.missionID; session?.openChanged = true; await publish(); return
        default: break
        }
        var receipt = RemoteReceipt(id: command.id, status: RemoteReceipt.Status.accepted, message: L("Orden recibida en el Mac."))
        do {
            if let earlier = try session?.ledger.claim(command) { try? await connection.send(.receipt, earlier); return }
            receipt.missionID = try await perform(command)
            if command.operation == .stopMission { receipt.message = L("Aster se está deteniendo.") }
        } catch {
            receipt.status = RemoteReceipt.Status.error
            receipt.message = (error as? AsterError)?.message ?? (error as? RemoteError).map { L($0.message) } ?? L("No se ha podido hacer. Inténtalo en el Mac.")
        }
        await note("remote." + command.operation.rawValue, receipt.status)
        // Without the final receipt on disk the command stays claimed: it can be asked about, not repeated.
        if session?.connection === connection { try? session?.ledger.finish(receipt) }
        try? await connection.send(.receipt, receipt)
        await publish()
    }
    /// Returns the conversation it is about.
    private func perform(_ command: RemoteCommand) async throws -> UUID? {
        switch command.operation {
        case .chat: return try await chat(command)
        case .stopMission:
            guard let id = command.missionID, let conversation = try await store.conversation(id), [.running, .waitingForUser].contains(conversation.status) else {
                throw AsterError(.notFound, L("Esa conversación ya no está en marcha."))
            }
            await agent.stop(conversation: id)
            return id
        case .approve, .deny:
            guard let id = command.approvalID else { throw AsterError(.invalidInput, L("Falta la pregunta que quieres contestar.")) }
            try approvals.answer(id, allow: command.operation == .approve)
            return nil
        case .startComputer, .pauseComputer, .resumeComputer, .stopComputer, .screenStart, .screenStop, .input:
            throw AsterError(.unsupported, L("Esta versión de Aster no comparte la pantalla del Mac con el iPhone."))
        case .snapshot, .subscribe: return nil
        }
    }
    private func chat(_ command: RemoteCommand) async throws -> UUID {
        guard await isReady() else { throw AsterError(.notConfigured, L("Conecta un modelo en el Mac antes de escribir desde el iPhone.")) }
        guard let agentKind = RemoteView.Agent(rawValue: command.agentID ?? RemoteView.Agent.aster.rawValue) else { throw AsterError(.notFound, L("Ese agente ya no está disponible.")) }
        var conversation: Conversation
        if let id = command.missionID {
            guard let found = try await store.conversation(id), RemoteView.isShown(found), RemoteView.Agent(found.kind) == agentKind else { throw AsterError(.notFound, L("Esa conversación ya no está disponible.")) }
            conversation = found
        } else if agentKind == .lumi, let found = try await store.conversations(kind: .lumi, project: nil, archived: false, limit: 1, before: nil).first {
            conversation = found
        } else {
            if let project = command.companyID, try await !store.projects(archived: false).contains(where: { $0.id == project }) { throw AsterError(.notFound, L("Ese proyecto ya no está disponible.")) }
            conversation = Conversation(kind: agentKind == .lumi ? .lumi : .chat, project: command.companyID)
            try await store.save(conversation)
        }
        let id = conversation.id, key = UUID()
        let turn = AgentTurn(conversation: id, message: ChatMessage(role: .user, text: command.text ?? ""), route: conversation.route, effort: conversation.effort, feature: conversation.kind == .mission ? "mission" : "chat")
        session?.open = id; session?.openChanged = true
        // The answer reaches the iPhone through the store, like on the Mac. A failure is saved in the
        // conversation by the engine.
        runs[key] = Task { [agent] in
            do { for try await _ in agent.run(turn) {} } catch { self.failed(id) }
            self.runs[key] = nil
        }
        return id
    }
    /// The engine saves the state of a turn that failed; the iPhone still needs a fresh look.
    private func failed(_ conversation: UUID) { if session?.open == conversation { session?.openChanged = true } }

    // MARK: Outgoing

    /// Sends what changes while the iPhone is there.
    private func attend() {
        guard session?.updates.isEmpty == true else { return }
        let (ticks, tick) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let changes = store.changes(), questions = approvals.changes(), pause = pause
        session?.awake = ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled, reason: L("Aster está conectado con tu iPhone"))
        session?.updates = [
            Task { [weak self] in
                for await change in changes {
                    guard let self else { return }
                    if await self.matters(change) { tick.yield() }
                }
            },
            Task { for await _ in questions { tick.yield() } },
            // The iPhone takes the Mac for lost after 8 seconds without a word.
            Task { while (try? await pause(.seconds(5))) != nil { tick.yield() } },
            Task { [weak self] in
                await self?.publish()
                for await _ in ticks {
                    await self?.publish()
                    // Changes come in bursts while a model writes: at most two updates each second.
                    guard (try? await pause(.milliseconds(500))) != nil else { return }
                }
            },
        ]
    }
    private func quiet(_ session: Session) {
        for task in session.updates { task.cancel() }
        if let awake = session.awake { ProcessInfo.processInfo.endActivity(awake) }
    }
    private func matters(_ change: StoreChange) -> Bool {
        switch change {
        case .conversation(let id), .messages(let id):
            if session?.open == id { session?.openChanged = true }
            return true
        case .projects: return true
        default: return false
        }
    }
    private func publish() async {
        guard let session, status == .online else { return }
        let connection = session.connection, ready = await isReady()
        if let snapshot = try? await view.snapshot(name: session.pairing.name, ready: ready, pending: approvals.pending(), receipts: Array(session.ledger.ledger.receipts.suffix(80))) {
            try? await connection.send(.snapshot, snapshot)
        }
        guard self.session?.openChanged == true, let id = self.session?.open else { return }
        self.session?.openChanged = false
        if let conversation = try? await view.conversation(id) { try? await connection.send(.conversation, conversation) }
    }
    private func note(_ action: String, _ outcome: String) async { await audit.append(AuditEvent(action: action, actor: "user", target: "iphone", outcome: outcome)) }
}
