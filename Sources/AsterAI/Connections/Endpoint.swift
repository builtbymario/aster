import AsterKit
import Foundation

/// Where a connection sends its requests and how it identifies itself.
struct Endpoint: Sendable {
    let context: ProviderFactory.Context
    /// Without a trailing slash.
    let base: String

    init(_ context: ProviderFactory.Context) throws {
        self.context = context
        base = try Self.fill(context.connection.baseURL ?? context.preset.baseURL, context)
        _ = try Self.check(base, name: context.connection.name)
    }
    var name: String { context.connection.name }
    /// A "local" connection that points outside the local network is a cloud one, whatever its preset says.
    var kind: ConnectionKind {
        let kind = context.connection.kind
        guard kind == .local, let host = URL(string: base)?.host else { return kind }
        return LocalNetwork.contains(host) ? .local : .apiKey
    }

    /// `path` is relative to the base; "root:/…" to the server; a full URL stays as it is.
    func url(_ path: String) throws -> URL {
        let filled = try Self.fill(path, context)
        if filled.contains("://") { return try Self.check(filled, name: name) }
        guard filled.hasPrefix("root:") else { return try Self.check(base + filled, name: name) }
        guard var parts = URLComponents(string: base) else { throw Self.invalid(base) }
        parts.path = ""; parts.query = nil
        return try Self.check((parts.string ?? base) + filled.dropFirst(5), name: name)
    }

    func headers() async throws -> [String: String] {
        var headers = ["User-Agent": context.userAgent]
        let key = context.preset.auth.acceptsKey ? try await context.key()?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        switch context.preset.auth {
        case .bearer, .optionalBearer: if let key, !key.isEmpty { headers["Authorization"] = "Bearer " + key }
        case .header(let field): if let key, !key.isEmpty { headers[field] = key }
        case .none, .custom: break
        }
        if context.preset.auth.needsKey, key?.isEmpty ?? true {
            throw AsterError(.notConfigured, LF("Falta la clave de «%@». Añádela en Ajustes › Modelos y planes.", name))
        }
        let kept = try await context.secrets.secret(context.connection.headersAccount).flatMap { try? JSONValue(parsing: $0).object } ?? [:]
        for (field, value) in context.connection.headers { headers[field] = kept[field]?.string ?? value }
        return headers
    }

    private static func fill(_ template: String, _ context: ProviderFactory.Context) throws -> String {
        var text = template
        for field in context.preset.fields where text.contains("{\(field.id)}") {
            let value = (context.connection.fields[field.id] ?? field.value).trimmingCharacters(in: .whitespaces)
            let isSafe = !value.isEmpty && value.utf8.allSatisfy { UInt8(ascii: "-") == $0 || UInt8(ascii: "_") == $0 || UInt8(ascii: ".") == $0 || Character(UnicodeScalar($0)).isLetter && $0 < 128 || (0x30...0x39).contains($0) }
            guard isSafe else { throw AsterError(.notConfigured, LF("Revisa «%@» en la conexión «%@».", L(field.label), context.connection.name)) }
            text = text.replacingOccurrences(of: "{\(field.id)}", with: value)
        }
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }
    private static func invalid(_ text: String) -> AsterError { AsterError(.notConfigured, LF("La dirección «%@» no es válida. Debe empezar por https://.", text)) }
    /// Keys never travel in the clear outside this Mac and its network.
    private static func check(_ text: String, name: String) throws -> URL {
        guard !text.isEmpty else { throw AsterError(.notConfigured, LF("Escribe la dirección del servidor de «%@».", name)) }
        guard let url = URL(string: text), let host = url.host, !host.isEmpty, let scheme = url.scheme?.lowercased(), url.user == nil else { throw invalid(text) }
        guard scheme == "https" || (scheme == "http" && LocalNetwork.contains(host)) else { throw invalid(text) }
        return url
    }
}

/// Names and addresses that stay on this Mac or on the local network.
enum LocalNetwork {
    static func contains(_ host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: ["[", "]"])
        if host.contains(":") { return host == "::1" || host.hasPrefix("fe80:") || host.hasPrefix("fc") || host.hasPrefix("fd") }
        let numbers = host.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        if numbers.count == 4, let a = numbers[0], let b = numbers[1], numbers[2] != nil, numbers[3] != nil {
            return a == 127 || a == 10 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168) || (a == 169 && b == 254) || (a == 100 && (64...127).contains(b))
        }
        return host == "localhost" || !host.contains(".") || [".local", ".localhost", ".internal", ".lan", ".home.arpa"].contains { host.hasSuffix($0) }
    }
    static func isThisMac(_ host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: ["[", "]"])
        return host == "localhost" || host == "::1" || host.hasPrefix("127.")
    }
}
