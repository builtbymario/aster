import AsterKit
import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// Checks a signature: message, signature, public key.
public struct SignatureVerifier: Sendable {
    public var verify: @Sendable (_ message: Data, _ signature: Data, _ key: Data) throws -> Bool
    public init(_ verify: @escaping @Sendable (Data, Data, Data) throws -> Bool) { self.verify = verify }

    /// Ed25519 from the system. Elsewhere it refuses, so an unverified policy is never accepted.
    public static let ed25519 = SignatureVerifier { message, signature, key in
        #if canImport(CryptoKit)
        try Curve25519.Signing.PublicKey(rawRepresentation: key).isValidSignature(signature, for: message)
        #else
        throw AsterError(.unsupported, L("Este sistema no puede comprobar la firma de la política."))
        #endif
    }
}

public enum HubAddress {
    /// The Hub's base address from what a person types ("hub.empresa.com"). Only https, except on this Mac.
    public static func url(_ text: String) -> URL? {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let full = clean.contains("://") ? clean : "https://" + clean
        guard let address = WebAddress(full), !address.hasCredentials, !address.host.isEmpty, !address.rest.contains("?"), !address.rest.contains("#") else { return nil }
        let own = ["localhost", "127.0.0.1", "::1"].contains(address.host)
        guard address.scheme == "https" || (address.scheme == "http" && own), LookalikeHosts.imitated(by: address.host) == nil || own else { return nil }
        var base = full
        while base.hasSuffix("/") { base.removeLast() }
        return URL(string: base)
    }

    /// Reads `aster://enroll?hub=…&code=…`. Any web page can open such a link, so show the Hub's
    /// host and ask before enrolling with it.
    public static func invitation(from link: URL) -> (hub: URL, code: String)? {
        guard link.scheme == "aster", link.host() == "enroll", let items = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems,
              let hub = items.first(where: { $0.name == "hub" })?.value.flatMap(url), let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty else { return nil }
        return (hub, code)
    }
    /// Where the person signs in with the company's account.
    public static func signIn(hub: URL) -> URL { hub.appending(path: "v1/sso/start").appending(queryItems: [.init(name: "redirect", value: "aster://enroll")]) }
}

public struct HubDevice: Sendable, Hashable {
    /// Shown to the administrator.
    public var name: String
    public var platform: String
    public var appVersion: String
    public init(name: String, platform: String = "macOS", appVersion: String) { self.name = name; self.platform = platform; self.appVersion = appVersion }
}

public struct HubInfo: Sendable, Codable, Hashable {
    public var name: String
    public var version: String
    public var sso: Bool
    public var enrollment: [String]
}

/// Who this Mac is for the Hub. The token is not here: it lives in the Keychain.
public struct HubAccount: Sendable, Codable, Hashable {
    public struct User: Sendable, Codable, Hashable { public var id: String, name: String, email: String?, team: String? }
    public struct Organization: Sendable, Codable, Hashable { public var id: String, name: String }
    public var hub: URL
    public var user: User
    public var organization: Organization
    /// Fixed when enrolling: a Hub that changes its key needs a new enrollment.
    var policyKey: Data
    var tokenIssued: Date
    var tokenExpires: Date
}

/// What the client keeps between launches. Nothing secret.
public struct HubState: Sendable, Codable {
    struct Signed: Sendable, Codable { var payload: String, signature: Data, etag: String? }
    var account: HubAccount
    var policy: Signed?
    /// Last audit entry the Hub confirmed.
    var auditCursor: String?
}

/// The company policy now in force and how fresh it is.
public struct HubPolicy: Sendable, Hashable {
    public var policy: ManagedPolicy
    public var issued: Date?
    /// After this date without contact the policy still applies; only the notice changes.
    public var expires: Date?
    /// False while no signed policy has arrived: `ManagedPolicy.careful` applies meanwhile.
    public var verified: Bool
}

/// An audit entry as the Hub receives it. `id` must be stable: the Hub ignores one it already has.
public struct HubAuditEvent: Sendable, Codable, Hashable {
    public var id: String
    public var date: Date
    public var action: String, actor: String, target: String, outcome: String
    public var detail: [String: String]
    public init(id: String, event: AuditEvent) {
        self.id = id; date = event.date; action = event.action; actor = event.actor; target = event.target; outcome = event.outcome; detail = event.detail
    }
}
/// Reads the local audit in order: up to `limit` entries after the one with this id (nil from the start).
public typealias AuditSource = @Sendable (_ after: String?, _ limit: Int) async throws -> [HubAuditEvent]

public struct AuditUpload: Sendable, Hashable {
    public var sent = 0
    /// Entries the Hub rejected as malformed. They stay in the local audit.
    public var refused = 0
}

/// The parts of the outside world the client needs, replaced in tests.
public struct HubEnvironment: Sendable {
    public var verifier: SignatureVerifier
    public var now: @Sendable () -> Date
    public var sleep: @Sendable (TimeInterval) async throws -> Void
    /// 0…1, spreads retries so a thousand Macs do not come back at the same second.
    public var jitter: @Sendable () -> Double
    public init(verifier: SignatureVerifier = .ed25519, now: @escaping @Sendable () -> Date = { Date() }, sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
                jitter: @escaping @Sendable () -> Double = { Double.random(in: 0...1) }) {
        self.verifier = verifier; self.now = now; self.sleep = sleep; self.jitter = jitter
    }
}
