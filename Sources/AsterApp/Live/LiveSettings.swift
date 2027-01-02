import AsterAgent
import AsterKit
import AsterPolicy
import AsterStore
import Foundation
import Security

/// Where each choice is kept in the workspace.
nonisolated enum SavedKey {
    static let policy = "policy.settings", rules = "policy.rules", hub = "hub.state", hubWork = "hub.work"
    static let estela = "estela.preferences", voice = "voice.preferences", shortcuts = "shortcuts", retention = "privacy.retention"
    static let search = "web.search", relay = "remote.relay"
}

nonisolated extension PersonalSettings {
    /// Keys and passwords are hidden until the person decides otherwise.
    static func saved(in store: any WorkspaceStore) async throws -> PersonalSettings {
        try await store.value(PersonalSettings.self, for: SavedKey.policy) ?? PersonalSettings(hideSecrets: true)
    }
}

/// The key that makes the audit log impossible to rewrite from outside Aster.
nonisolated enum AuditKey {
    private static let account = "audit.key"
    static func current(in secrets: any SecretStore) async throws -> [UInt8] {
        if let saved = try await secrets.secret(account), let data = Data(base64Encoded: saved), data.count == 32 { return Array(data) }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw AsterError(.internalError, L("macOS no ha podido crear la clave del registro. Reinicia el Mac y vuelve a abrir Aster.")) }
        try await secrets.setSecret(Data(bytes).base64EncodedString(), for: account)
        return bytes
    }
}

/// The audit log as the company's Hub reads it.
nonisolated enum AuditFeed {
    static func source(_ audit: AuditDatabase) -> AuditSource {
        { after, limit in
            if let last = after.flatMap(number) { try await audit.markSent(through: last) }
            // The start of the hash keeps the id unique if the log is ever started again.
            return try await audit.unsent(limit: limit).map { HubAuditEvent(id: "\($0.sequence)-" + $0.hash.prefix(6).map { String(format: "%02x", $0) }.joined(), event: $0.event) }
        }
    }
    private static func number(_ id: String) -> Int? { id.split(separator: "-").first.flatMap { Int($0) } }
    /// What the person did before joining a company is theirs: it never goes to the Hub.
    static func startNow(_ audit: AuditDatabase) async throws {
        try await audit.flush()
        if let last = try await audit.entries(limit: 1).first { try await audit.markSent(through: last.sequence) }
    }
}

/// The search service for models that cannot search by themselves.
nonisolated struct WebSearchChoice: Codable, Hashable, Sendable {
    var service: WebSearchService
    /// Under which name its key is kept in the keychain.
    static func account(_ service: WebSearchService) -> String { "web." + service.name.lowercased().replacingOccurrences(of: " ", with: "-") }

    static func client(store: any WorkspaceStore, secrets: any SecretStore, transport: any HTTPTransport, policy: PolicyEngine) async -> (any WebSearchProvider)? {
        guard let choice = try? await store.value(WebSearchChoice.self, for: SavedKey.search) else { return nil }
        return WebSearchClient(service: choice.service, transport: transport, rules: { policy.webGuard(localHosts: $0) }) { try await secrets.secret(account(choice.service)) }
    }
}
