#if DEBUG
import Foundation
import Synchronization

/// The Mac's end of the link in this same process, with the real encryption: for the demo and the tests.
actor LocalMac: RemoteSocket {
    nonisolated let commands: AsyncStream<RemoteCommand>
    private nonisolated let received: AsyncStream<RemoteCommand>.Continuation
    private nonisolated let incoming: AsyncStream<RemoteIncoming>
    private nonisolated let feed: AsyncStream<RemoteIncoming>.Continuation
    private var cipher: RemoteCipher
    private var last: RemoteSnapshot?

    init(_ pairing: RemotePairing) {
        cipher = RemoteCipher(pairing: pairing, role: .mac)
        (commands, received) = AsyncStream.makeStream(of: RemoteCommand.self)
        (incoming, feed) = AsyncStream.makeStream(of: RemoteIncoming.self)
    }
    /// What the relay says about the Mac.
    nonisolated func presence(_ online: Bool) { feed.yield(.text(#"{"type":"presence","online":\#(online)}"#)) }
    func say(_ snapshot: RemoteSnapshot) throws { last = snapshot; try say(.snapshot, snapshot) }
    func say<T: Encodable & Sendable>(_ kind: RemoteKind, _ value: T) throws { feed.yield(.data(try cipher.seal(RemotePacket(kind, value)))) }
    /// The Mac speaks every few seconds, also when nothing changes.
    func beat() throws { if var last { last.time = Date(); try say(last) } }

    func receive() async throws -> RemoteIncoming {
        for await next in incoming { return next }
        throw CancellationError()
    }
    func send(_ data: Data) throws { received.yield(try cipher.open(data).decode(RemoteCommand.self)) }
    nonisolated func ping(_ answered: @escaping @Sendable () -> Void) { answered() }
    nonisolated func close() { feed.finish(); received.finish() }
}

extension Vault {
    static func memory(_ pairing: RemotePairing? = nil) -> Vault {
        final class Box: Sendable { let data: Mutex<Data?>; init(_ data: Data?) { self.data = Mutex(data) } }
        let box = Box(pairing.flatMap { try? JSONEncoder().encode($0) })
        return Vault(read: { box.data.withLock { $0 } }, write: { new in box.data.withLock { $0 = new } })
    }
}
#endif
