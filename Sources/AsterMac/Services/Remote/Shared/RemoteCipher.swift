import CryptoKit
import Foundation

enum RemoteKind: String, Codable, Sendable { case hello, snapshot, conversation, command, receipt, frame, screenEnded }

struct RemotePacket: Codable, Sendable {
    var version = 1
    var id = UUID()
    var sentAt = Date()
    var kind: RemoteKind
    var payload: Data
    init<T: Encodable>(_ kind: RemoteKind, _ value: T) throws { self.kind = kind; payload = try JSONEncoder().encode(value) }
    func decode<T: Decodable>(_ type: T.Type) throws -> T { try JSONDecoder().decode(type, from: payload) }
}

/// Seals what one side sends and opens what the other sent: AES-GCM with one key per direction, so a
/// packet cannot be sent back to its author. Late and repeated packets are refused.
struct RemoteCipher: Sendable {
    /// The relay accepts messages of up to two million bytes.
    static let largest = 1_900_000
    /// How far the clocks of both devices may differ, delivery included.
    static let window: TimeInterval = 90
    let pairing: RemotePairing
    let role: RemoteRole
    private var seen: [UUID: Date] = [:]
    init(pairing: RemotePairing, role: RemoteRole) { self.pairing = pairing; self.role = role }

    private func context(_ sender: RemoteRole) -> Data { Data((pairing.room + "/" + sender.rawValue).utf8) }

    func seal(_ packet: RemotePacket) throws -> Data {
        let data = try JSONEncoder().encode(packet)
        guard data.count < Self.largest, let sealed = try AES.GCM.seal(data, using: pairing.cipherKey(sender: role), authenticating: context(role)).combined else { throw RemoteError("El mensaje es demasiado grande.") }
        return sealed
    }
    mutating func open(_ data: Data, now: Date = Date()) throws -> RemotePacket {
        guard data.count <= 2_000_000 else { throw RemoteError("Mensaje remoto demasiado grande.") }
        let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: pairing.cipherKey(sender: role.peer), authenticating: context(role.peer))
        let packet = try JSONDecoder().decode(RemotePacket.self, from: plain)
        guard packet.version == 1, abs(now.timeIntervalSince(packet.sentAt)) < Self.window, seen[packet.id] == nil else { throw RemoteError("Mensaje remoto caducado o repetido.") }
        // A packet dated in the future stays valid for up to twice the window.
        seen = seen.filter { now.timeIntervalSince($0.value) < 2 * Self.window }
        guard seen.count < 6_000 else { throw RemoteError("Demasiados mensajes remotos.") }
        seen[packet.id] = now
        return packet
    }
}
