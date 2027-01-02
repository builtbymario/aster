import AsterKit
import Foundation

/// Decides whether a web tool may open an address. The address may come from a page or a model,
/// so it must not reach this Mac, the local network or a cloud's metadata service.
///
/// Check every address: the first one, each redirect, and what the name resolves to.
public struct WebAddressGuard: Sendable {
    private let policy: CompiledPolicy
    private let localHosts: Set<String>
    /// `localHosts`: names or addresses of this network the person allowed on purpose, such as
    /// "localhost" for a developer. Company lists still apply to them.
    public init(policy: CompiledPolicy = .init(ManagedPolicy()), localHosts: Set<String> = []) {
        self.policy = policy
        self.localHosts = Set(localHosts.compactMap { Punycode.asciiHost($0) })
    }

    private static let localNames = HostTable("localhost local internal intranet lan home corp home.arpa localdomain instance-data test invalid onion")

    /// Why the address is refused, or nil.
    public func refusal(_ text: String) -> String? {
        guard let address = WebAddress(text) else { return Self.invalid }
        guard address.scheme == "https" || address.scheme == "http" else { return L("Solo se pueden abrir direcciones http o https.") }
        guard !address.hasCredentials else { return L("La dirección lleva un usuario o una contraseña y no se abre.") }
        guard policy.allowsHost(address.host) else { return LF("Tu organización no permite abrir %@.", address.host) }
        if localHosts.contains(address.host) || Self.isPublic(address.host) { return nil }
        // "256.1.1.1" or "1.2.3.4.5": programs disagree on what it means.
        return Self.isNumeric(address.host) && IPAddress(address.host) == nil ? Self.invalid : Self.inside
    }
    public func refusal(_ url: URL) -> String? {
        if let refused = refusal(url.absoluteString) { return refused }
        // The library that will connect must see the same host that was checked.
        guard let address = WebAddress(url.absoluteString), let host = url.host(percentEncoded: false), Self.plain(host) == address.host else { return Self.invalid }
        return nil
    }
    /// Checks an address the name resolved to, so a public name cannot point inside.
    public func refusal(resolved address: String, for host: String) -> String? {
        if localHosts.contains(Self.plain(host)) { return nil }
        return IPAddress(address)?.isPublic == true ? nil : Self.inside
    }
    /// The address ready to use, or an error that says why not.
    public func check(_ text: String) throws -> URL {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let reason = refusal(clean) { throw AsterError(.blockedByPolicy, reason) }
        guard let url = URL(string: clean) else { throw AsterError(.invalidInput, Self.invalid) }
        if let reason = refusal(url) { throw AsterError(.blockedByPolicy, reason) }
        return url
    }

    /// A name or number that, by itself, belongs to the public internet.
    static func isPublic(_ host: String) -> Bool {
        if let numeric = IPAddress(host) { return numeric.isPublic }
        return host.contains(".") && !localNames.contains(host) && !isNumeric(host)
    }
    private static func isNumeric(_ host: String) -> Bool { host.split(separator: ".").last?.utf8.first.map { $0 >= 48 && $0 <= 57 } ?? false }
    private static var invalid: String { L("La dirección web no es válida.") }
    private static var inside: String { L("La dirección apunta a este Mac o a una red privada y no se abre.") }
    private static func plain(_ host: String) -> String {
        var name = (Punycode.asciiHost(host) ?? host).trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if name.hasSuffix(".") { name.removeLast() }
        return name
    }
}
