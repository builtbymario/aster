import CryptoKit
import Foundation

// The files in this folder are also compiled by the iPhone app: only Foundation and CryptoKit here,
// and the wire format of version 1 must not change.

public struct RemoteError: LocalizedError, Hashable {
    /// Says what to do. In Spanish, the key of its translation.
    public let message: String
    init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public enum RemoteRole: String, Codable, Sendable { case mac, phone; var peer: Self { self == .mac ? .phone : .mac } }

/// What a Mac and an iPhone share. Whoever has the code can talk to the Mac: show it only as a QR
/// on the Mac's screen, and keep it in the Keychain on both sides.
public struct RemotePairing: Codable, Equatable, Identifiable, Sendable {
    var version = 1
    public let relay: String
    var room = UUID().uuidString.lowercased()
    let secret: Data
    /// The Mac's name.
    public let name: String
    /// Names the pairing. It is not secret: the relay sees it.
    public var id: String { room }

    public init(relay: String, name: String, allowLocal: Bool = false) throws {
        self.relay = relay.trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = String(name.prefix(80))
        secret = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        try validate(allowLocal: allowLocal)
    }
    /// `allowLocal` accepts a relay without encryption on this same machine, to develop it.
    func validate(allowLocal: Bool = false) throws {
        guard version == 1, secret.count == 32, room.utf8.count == 36, room == room.lowercased(), UUID(uuidString: room) != nil, !name.isEmpty, name.count <= 80, address(allowLocal: allowLocal) != nil else {
            throw RemoteError("El enlace no es válido. Usa el código creado en Aster y un servidor wss://.")
        }
    }
    /// Where to connect, only when the relay is one Aster may use.
    func address(allowLocal: Bool = false) -> URL? {
        guard var url = URLComponents(string: relay), let host = url.host, !host.isEmpty, url.user == nil, url.password == nil, url.query == nil, url.fragment == nil, url.path.isEmpty || url.path == "/",
              url.scheme == "wss" || (allowLocal && url.scheme == "ws" && ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host)) else { return nil }
        url.path = "/v1/connect"
        return url.url
    }

    /// The text of the QR.
    public var code: String { get throws { "aster://pair#" + (try JSONEncoder().encode(self)).base64URL } }
    public static func parse(_ code: String, allowLocal: Bool = false) throws -> Self {
        let code = code.trimmingCharacters(in: .whitespacesAndNewlines), prefix = "aster://pair#"
        guard code.utf8.count < 3_000, code.hasPrefix(prefix), let data = Data(base64URL: String(code.dropFirst(prefix.count))), let pairing = try? JSONDecoder().decode(Self.self, from: data) else {
            throw RemoteError("Ese código de enlace no es válido.")
        }
        try pairing.validate(allowLocal: allowLocal)
        return pairing
    }

    private func derived(_ purpose: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret), salt: Data(room.utf8), info: Data(("aster-remote-v1/" + purpose).utf8), outputByteCount: 32)
    }
    /// Opens the room in the relay. It says nothing about the keys that encrypt the content.
    var relayToken: String { derived("relay-auth").withUnsafeBytes { Data($0) }.base64URL }
    func cipherKey(sender: RemoteRole) -> SymmetricKey { derived("cipher/" + sender.rawValue) }
}

extension Data {
    var base64URL: String { base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
    init?(base64URL text: String) {
        let text = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: text + String(repeating: "=", count: (4 - text.count % 4) % 4))
    }
}
