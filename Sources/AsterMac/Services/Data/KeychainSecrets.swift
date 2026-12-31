import AsterKit
import Foundation
import Security

/// Aster's keys and tokens as generic passwords that stay on this Mac.
///
/// A signed build uses the data protection keychain. A development build has no keychain
/// entitlement, so macOS refuses that one (`errSecMissingEntitlement`) and Aster uses the login
/// keychain instead. Values read once stay in memory for the rest of the launch: on the login
/// keychain an unsigned build makes macOS ask the person before the first read of each item.
public final class KeychainSecrets: SecretStore {
    public static let defaultService = "com.aster.desktop.secrets"
    /// Where version 0.6 kept its keys, for the one-time import.
    public static let legacyService = "com.aster.private-credentials"

    private let service: String
    private let keychain: any KeychainBackend
    private let cache = Protected<[String: String]>([:])
    private let area = Protected(KeychainArea.protected)
    // The Keychain may block while macOS asks the person: never on the shared concurrency threads.
    private let queue = DispatchQueue(label: "aster.keychain", qos: .userInitiated)

    public convenience init(service: String = KeychainSecrets.defaultService) { self.init(service: service, keychain: SystemKeychain()) }
    init(service: String, keychain: any KeychainBackend) { self.service = service; self.keychain = keychain }

    public func secret(_ account: String) async throws -> String? {
        if let cached = cache.withLock({ $0[account] }) { return cached }
        return try await onQueue { try $0.read(account) }
    }
    public func setSecret(_ value: String?, for account: String) async throws {
        try await onQueue { if let value { try $0.write(value, account) } else { try $0.delete(account) } }
    }
    /// Removes every secret of this service, from both keychains. It goes on after a failure, so as much
    /// as possible is gone, and then reports it.
    public func deleteEverything() async throws { try await onQueue { try $0.deleteAll() } }
    /// Whether a secret exists, without reading it, so macOS never has to ask for it.
    public func contains(_ account: String) async -> Bool {
        if cache.withLock({ $0[account] != nil }) { return true }
        return (try? await onQueue { secrets in
            secrets.areas().contains { secrets.keychain.exists(service: secrets.service, account: account, in: $0) == errSecSuccess }
        }) ?? false
    }

    private func onQueue<T: Sendable>(_ work: @escaping @Sendable (KeychainSecrets) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try work(self) }) }
        }
    }
    /// The area in use first; the login keychain is also read after a development build gets signed.
    private func areas() -> [KeychainArea] { area.withLock { $0 } == .protected ? [.protected, .login] : [.login] }

    private func read(_ account: String) throws -> String? {
        for candidate in areas() {
            let (status, data) = keychain.read(service: service, account: account, in: candidate)
            switch status {
            case errSecSuccess:
                guard let data, let text = String(data: data, encoding: .utf8) else { throw Self.error(errSecDecode) }
                cache.withLock { $0[account] = text }
                return text
            case errSecItemNotFound: continue
            case errSecMissingEntitlement where candidate == .protected: area.withLock { $0 = .login }
            default: throw Self.error(status)
            }
        }
        return nil
    }
    private func write(_ value: String, _ account: String) throws {
        cache.withLock { $0[account] = nil }
        let data = Data(value.utf8)
        var target = area.withLock { $0 }
        var status = store(data, account, in: target)
        if status == errSecMissingEntitlement, target == .protected {
            target = .login; area.withLock { $0 = .login }
            status = store(data, account, in: .login)
        }
        guard status == errSecSuccess else { throw Self.error(status) }
        cache.withLock { $0[account] = value }
    }
    private func store(_ data: Data, _ account: String, in area: KeychainArea) -> OSStatus {
        let updated = keychain.update(data, service: service, account: account, in: area)
        return updated == errSecItemNotFound ? keychain.add(data, service: service, account: account, in: area) : updated
    }
    private func delete(_ account: String) throws {
        cache.withLock { $0[account] = nil }
        for candidate in areas() {
            let status = keychain.delete(service: service, account: account, in: candidate)
            if status == errSecMissingEntitlement, candidate == .protected { area.withLock { $0 = .login }; continue }
            guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.error(status) }
        }
    }
    private func deleteAll() throws {
        cache.withLock { $0 = [:] }
        var failure: OSStatus?
        for candidate in areas() {
            let status = deleteAll(in: candidate)
            if status == errSecMissingEntitlement, candidate == .protected { area.withLock { $0 = .login } } else if status != errSecItemNotFound { failure = status }
        }
        if let failure { throw Self.error(failure) }
    }
    /// The login keychain removes one item each time, so it asks until nothing is left. Returns
    /// `errSecItemNotFound` when it is empty.
    private func deleteAll(in area: KeychainArea) -> OSStatus {
        // The limit only guards against a keychain that says yes and removes nothing.
        for _ in 0..<10_000 {
            let status = keychain.delete(service: service, account: nil, in: area)
            if status != errSecSuccess { return status }
        }
        return errSecInternalError
    }
    static func error(_ status: OSStatus) -> AsterError {
        switch status {
        case errSecUserCanceled, errSecAuthFailed:
            AsterError(.denied, L("macOS no ha dejado a Aster usar su clave guardada. Cuando pida la contraseña del Mac para el Llavero, escríbela y pulsa «Permitir siempre»."))
        case errSecInteractionNotAllowed, errSecNotAvailable:
            AsterError(.storage, L("El Llavero está bloqueado. Desbloquea el Mac y vuelve a intentarlo."))
        default:
            AsterError(.storage, LF("No se ha podido usar el Llavero (error %@). Desbloquea el Mac y vuelve a intentarlo.", String(status)))
        }
    }
}

/// The two places macOS keeps generic passwords.
enum KeychainArea: Sendable { case protected, login }

/// The five Keychain calls Aster makes, so their logic can be tested without a real one.
protocol KeychainBackend: Sendable {
    func read(service: String, account: String, in area: KeychainArea) -> (OSStatus, Data?)
    func exists(service: String, account: String, in area: KeychainArea) -> OSStatus
    func add(_ data: Data, service: String, account: String, in area: KeychainArea) -> OSStatus
    func update(_ data: Data, service: String, account: String, in area: KeychainArea) -> OSStatus
    /// `account` nil: any item of the service, one or all of them.
    func delete(service: String, account: String?, in area: KeychainArea) -> OSStatus
}

struct SystemKeychain: KeychainBackend {
    private func query(_ service: String, _ account: String, _ area: KeychainArea) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account, kSecUseDataProtectionKeychain: area == .protected]
    }
    /// Never synchronised, never in a backup restored elsewhere, and readable only while the Mac is unlocked.
    private func contents(_ data: Data, _ area: KeychainArea) -> [CFString: Any] {
        area == .protected ? [kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly] : [kSecValueData: data]
    }
    func read(service: String, account: String, in area: KeychainArea) -> (OSStatus, Data?) {
        var found: CFTypeRef?
        let request = query(service, account, area).merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 }
        let status = SecItemCopyMatching(request as CFDictionary, &found)
        return (status, found as? Data)
    }
    func exists(service: String, account: String, in area: KeychainArea) -> OSStatus {
        let request = query(service, account, area).merging([kSecReturnAttributes: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 }
        return SecItemCopyMatching(request as CFDictionary, nil)
    }
    func add(_ data: Data, service: String, account: String, in area: KeychainArea) -> OSStatus {
        SecItemAdd(query(service, account, area).merging(contents(data, area)) { $1 } as CFDictionary, nil)
    }
    func update(_ data: Data, service: String, account: String, in area: KeychainArea) -> OSStatus {
        SecItemUpdate(query(service, account, area) as CFDictionary, contents(data, area) as CFDictionary)
    }
    func delete(service: String, account: String?, in area: KeychainArea) -> OSStatus {
        var request = query(service, account ?? "", area)
        if account == nil { request[kSecAttrAccount] = nil }
        return SecItemDelete(request as CFDictionary)
    }
}
