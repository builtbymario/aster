import Foundation
import LocalAuthentication
import Security

/// Where the pairing lives. A value, so tests and the demo keep it in memory.
struct Vault: Sendable {
    var read: @Sendable () throws -> Data?
    var write: @Sendable (Data?) throws -> Void

    func pairing() throws -> RemotePairing? {
        guard let data = try read() else { return nil }
        let pairing = try JSONDecoder().decode(RemotePairing.self, from: data)
        try pairing.validate()
        return pairing
    }
    func save(_ pairing: RemotePairing?) throws { try write(pairing.map { try JSONEncoder().encode($0) }) }

    /// The Keychain, only while the iPhone is unlocked and never in a backup or another device.
    static let keychain = Vault(read: {
        var query = item; query[kSecReturnData] = true
        var result: CFTypeRef?
        switch SecItemCopyMatching(query as CFDictionary, &result) {
        case errSecSuccess: return result as? Data
        case errSecItemNotFound: return nil
        case let status: throw Failure(status: status)
        }
    }, write: { data in
        let removed = SecItemDelete(item as CFDictionary)
        guard removed == errSecSuccess || removed == errSecItemNotFound else { throw Failure(status: removed) }
        guard let data else { return }
        var query = item; query[kSecValueData] = data; query[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let added = SecItemAdd(query as CFDictionary, nil)
        guard added == errSecSuccess else { throw Failure(status: added) }
    })
    struct Failure: Error { var status: OSStatus }
    private static var item: [CFString: Any] { [kSecClass: kSecClassGenericPassword, kSecAttrService: "com.aster.remote", kSecAttrAccount: "remote-phone-pairing"] }
}

/// Face ID, Touch ID or the code of the iPhone before allowing something.
enum Owner {
    static let key = "confirmOwner"
    static var isAvailable: Bool { LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) }
    /// An iPhone without a code has nothing to ask for.
    static func confirm(_ reason: String) async -> Bool {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { return true }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }
}
