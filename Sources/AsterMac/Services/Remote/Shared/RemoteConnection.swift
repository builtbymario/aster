import Foundation

public enum RemoteStatus: Sendable, Hashable {
    case off, connecting
    /// In the relay, waiting for the other device.
    case waiting
    /// The other device is there too.
    case online
    /// The connection was lost or the relay does not answer; Aster keeps trying.
    case retrying
}

enum RemoteIncoming: Sendable { case data(Data), text(String) }

/// One WebSocket. A protocol so the connection can be tested without a network.
protocol RemoteSocket: Sendable {
    func receive() async throws -> RemoteIncoming
    func send(_ data: Data) async throws
    /// Calls `answered` when the other end replies; never, if it is gone.
    func ping(_ answered: @escaping @Sendable () -> Void)
    func close()
}

/// The encrypted link with the other device through the relay. It connects again by itself, waiting
/// longer after each failure.
actor RemoteConnection {
    enum Event: Sendable { case status(RemoteStatus), packet(RemotePacket) }
    typealias Dial = @Sendable (RemotePairing, RemoteRole) async throws -> any RemoteSocket
    typealias Pause = @Sendable (Duration) async throws -> Void

    nonisolated let events: AsyncStream<Event>
    private let report: AsyncStream<Event>.Continuation
    private let pairing: RemotePairing
    private let role: RemoteRole
    private let dial: Dial
    private let pause: Pause
    private var cipher: RemoteCipher
    private var socket: (any RemoteSocket)?
    private var job: Task<Void, Never>?
    /// Something arrived since the last ping.
    private var alive = true
    private(set) var status = RemoteStatus.off

    init(pairing: RemotePairing, role: RemoteRole, dial: @escaping Dial = WebSocketLink.dial, pause: @escaping Pause = { try await Task.sleep(for: $0, tolerance: $0 / 5) }) {
        (events, report) = AsyncStream.makeStream(of: Event.self, bufferingPolicy: .bufferingNewest(256))
        self.pairing = pairing; self.role = role; self.dial = dial; self.pause = pause
        cipher = RemoteCipher(pairing: pairing, role: role)
    }

    func start() {
        guard job == nil else { return }
        job = Task { await self.run() }
    }
    /// Ends `events` too: a connection is used once.
    func stop() {
        job?.cancel(); job = nil
        socket?.close(); socket = nil
        set(.off); report.finish()
    }
    func send<T: Encodable & Sendable>(_ kind: RemoteKind, _ payload: T) async throws {
        guard status == .online, let socket else { throw RemoteError("El otro dispositivo no está conectado. La orden no se ha enviado.") }
        try await socket.send(cipher.seal(RemotePacket(kind, payload)))
    }

    private func set(_ new: RemoteStatus) {
        guard new != status else { return }
        status = new; report.yield(.status(new))
    }
    private func run() async {
        var failures = 0
        while !Task.isCancelled {
            set(failures == 0 ? .connecting : .retrying)
            if let link = try? await dial(pairing, role) {
                guard !Task.isCancelled else { link.close(); return }
                socket = link
                if await listen(to: link) { failures = 0 }
                link.close()
                guard !Task.isCancelled else { return }
                socket = nil
            }
            guard !Task.isCancelled else { return }
            set(.retrying)
            failures += 1
            guard (try? await pause(Self.delay(after: failures))) != nil else { return }
        }
    }
    /// Seconds before trying again, up to a minute. The random part keeps many devices from
    /// returning to a relay at the same moment.
    static func delay(after failures: Int, random: Double = .random(in: 0...1)) -> Duration {
        .seconds(min(60, pow(1.7, Double(min(failures, 9)))) * (1 + 0.3 * random))
    }
    /// Until the socket fails. True when the relay had accepted it.
    private func listen(to link: any RemoteSocket) async -> Bool {
        alive = true
        let keeper = Task { await self.keepAlive(link) }
        defer { keeper.cancel() }
        var accepted = false
        while !Task.isCancelled, let incoming = try? await link.receive() {
            // A socket that was replaced or stopped meanwhile has nothing more to say.
            guard !Task.isCancelled else { return accepted }
            alive = true
            switch incoming {
            case .text(let text):
                guard let presence = try? JSONDecoder().decode(Presence.self, from: Data(text.utf8)), presence.type == "presence" else { continue }
                accepted = true
                set(presence.online ? .online : .waiting)
            // What cannot be opened did not come from the paired device, or came late: it is ignored,
            // because closing the connection would let anyone in the relay interrupt it.
            case .data(let data): if let packet = try? cipher.open(data) { report.yield(.packet(packet)) }
            }
        }
        return accepted
    }
    /// A socket that died without saying so, as after the Mac sleeps, only shows when nobody answers.
    private func keepAlive(_ link: any RemoteSocket) async {
        while (try? await pause(.seconds(30))) != nil, !Task.isCancelled {
            guard alive else { link.close(); return }
            alive = false
            link.ping { Task { await self.answered() } }
        }
    }
    private func answered() { alive = true }
    private struct Presence: Decodable { var type: String; var online: Bool }
}

/// The real WebSocket.
final class WebSocketLink: NSObject, RemoteSocket, URLSessionTaskDelegate {
    private let session: URLSession
    private let task: URLSessionWebSocketTask
    private init(_ request: URLRequest) {
        let configuration = URLSessionConfiguration.ephemeral
        // Without a network it waits for one instead of failing again and again.
        configuration.waitsForConnectivity = true
        configuration.httpShouldSetCookies = false
        session = URLSession(configuration: configuration)
        task = session.webSocketTask(with: request)
        task.maximumMessageSize = 2_000_000
        super.init()
        task.delegate = self
        task.resume()
    }

    static let dial: RemoteConnection.Dial = { try open($0, $1, allowLocal: false) }
    static func open(_ pairing: RemotePairing, _ role: RemoteRole, allowLocal: Bool) throws -> any RemoteSocket {
        guard let url = pairing.address(allowLocal: allowLocal) else { throw RemoteError("El enlace no es válido. Usa el código creado en Aster y un servidor wss://.") }
        var request = URLRequest(url: url)
        request.setValue("Bearer " + pairing.relayToken, forHTTPHeaderField: "Authorization")
        request.setValue(pairing.room, forHTTPHeaderField: "X-Aster-Room")
        request.setValue(role.rawValue, forHTTPHeaderField: "X-Aster-Role")
        return WebSocketLink(request)
    }

    func receive() async throws -> RemoteIncoming {
        switch try await task.receive() {
        case .data(let data): .data(data)
        case .string(let text): .text(text)
        @unknown default: .text("")
        }
    }
    func send(_ data: Data) async throws { try await task.send(.data(data)) }
    func ping(_ answered: @escaping @Sendable () -> Void) { task.sendPing { @Sendable error in if error == nil { answered() } } }
    func close() { task.cancel(with: .goingAway, reason: nil); session.invalidateAndCancel() }

    /// The room's token goes to the relay in the code and to nobody else.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? { nil }
}
