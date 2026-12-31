import AsterKit
import Foundation

/// Streamable HTTP: each message is a POST and the answer comes as JSON or as a stream of events.
final class MCPWebChannel: MCPChannel {
    /// The token to use. `rejected` is the one the server has just refused, so a fresh one is needed.
    typealias Authorize = @Sendable (_ rejected: String?) async throws -> String?
    let isWeb = true
    private let url: URL
    private let headers: [String: String]
    private let transport: any HTTPTransport
    private let authorize: Authorize
    /// Called with the server's `WWW-Authenticate` when it wants the person to sign in.
    private let challenged: @Sendable (String) async -> Void
    private let session = Locked<String?>(nil)
    private static let answerLimit = 16 << 20

    init(url: URL, headers: [String: String], transport: any HTTPTransport, authorize: @escaping Authorize, challenged: @escaping @Sendable (String) async -> Void) {
        self.url = url; self.headers = headers; self.transport = transport; self.authorize = authorize; self.challenged = challenged
    }
    var isOpen: Bool { true }

    func exchange(_ request: MCPRequest, receive: @escaping MCPReceive) async throws -> JSONValue {
        var extra = request.headers
        if request.isModern {
            extra["Mcp-Method"] = request.method
            if let name = request.name { extra["Mcp-Name"] = MCPHeader.encode(name) }
        }
        let (response, body) = try await post(request.message, version: request.version, extra: extra, idle: request.method == "subscriptions/listen" ? 86_400 : 300)
        if request.method == "initialize", let id = response.headers["mcp-session-id"] { session.withLock { $0 = id } }
        guard (200..<300).contains(response.status) else {
            let data = try await collect(body, limit: 1 << 20)
            if let answer = try? JSONValue(parsing: data), answer["error"]?["code"] != nil { return answer }
            if response.status == 404, session.current != nil { session.withLock { $0 = nil }; throw MCPChannelError.sessionLost }
            throw MCPChannelError.status(response.status)
        }
        func isAnswer(_ message: JSONValue) -> Bool { message["id"]?.int == request.id && message["method"] == nil }
        guard response.headers["content-type"]?.lowercased().hasPrefix("text/event-stream") == true else {
            guard let answer = try? JSONValue(parsing: try await collect(body, limit: Self.answerLimit)) else { throw AsterError(.invalidResponse, L("El servidor ha respondido algo que no sigue el protocolo.")) }
            // One early version could answer with a list of messages.
            for message in answer.array ?? [answer] { if isAnswer(message) { return message }; await receive(message) }
            throw AsterError(.invalidResponse, L("El servidor ha respondido algo que no sigue el protocolo."))
        }
        var events = ServerSentEvents(limit: Self.answerLimit)
        for try await chunk in body {
            var messages: [JSONValue] = []
            try events.feed(chunk) { event in if let message = try? JSONValue(parsing: event.data) { messages.append(message) } }
            for message in messages { if isAnswer(message) { return message }; await receive(message) }
        }
        throw MCPChannelError.ended
    }
    func send(_ message: JSONValue, version: String?) async throws {
        let (response, _) = try await post(message, version: version, extra: version == MCPVersion.modern ? ["Mcp-Method": message["method"]?.string ?? ""] : [:], idle: 30)
        guard (200..<300).contains(response.status) else { throw MCPChannelError.status(response.status) }
    }
    func close() async {
        guard let id = session.withLock({ value in defer { value = nil }; return value }) else { return }
        var request = HTTPRequest("DELETE", url, headers: headers.merging(["MCP-Session-Id": id]) { $1 }, idleTimeout: 5, followRedirects: false)
        if let token = try? await authorize(nil) { request.headers["Authorization"] = "Bearer " + token }
        _ = try? await transport.send(request, limit: 1 << 16)
    }

    private func post(_ message: JSONValue, version: String?, extra: [String: String], idle: TimeInterval) async throws -> (HTTPResponse, AsyncThrowingStream<Data, Error>) {
        var rejected: String?
        while true {
            let token = try await authorize(rejected)
            var all = headers.merging(["Content-Type": "application/json", "Accept": "application/json, text/event-stream"]) { $1 }
            if let version { all["MCP-Protocol-Version"] = version }
            if let id = session.current { all["MCP-Session-Id"] = id }
            if let token { all["Authorization"] = "Bearer " + token }
            all.merge(extra) { $1 }
            let (response, body) = try await transport.open(HTTPRequest("POST", url, headers: all, body: message.data(), idleTimeout: idle, followRedirects: false))
            switch response.status {
            case 401:
                if let token, rejected == nil { rejected = token; continue }
                await challenged(response.headers["www-authenticate"] ?? "")
                throw AsterError(.unauthorized, L("Hay que iniciar sesión en este servicio. Conéctalo en Ajustes › Modelos y planes."))
            case 403:
                let challenge = response.headers["www-authenticate"] ?? ""
                if challenge.contains("insufficient_scope") { await challenged(challenge); throw AsterError(.unauthorized, L("Falta un permiso en este servicio. Vuelve a conectarlo en Ajustes › Modelos y planes.")) }
                throw AsterError(.denied, L("El servicio no permite esta acción con tu cuenta."))
            // Following it would hand the token to another address.
            case 300..<400: throw AsterError(.invalidResponse, LF("El servicio ha cambiado de dirección%@. Corrígela en Ajustes › Modelos y planes.", response.headers["location"].map { ": " + $0.clipped(200) } ?? ""))
            default: return (response, body)
            }
        }
    }
    private func collect(_ body: AsyncThrowingStream<Data, Error>, limit: Int) async throws -> Data {
        var data = Data()
        for try await chunk in body { data.append(chunk); guard data.count <= limit else { throw AsterError(.invalidResponse, L("La respuesta del servidor es demasiado grande.")) } }
        return data
    }
}

/// Values that travel in headers, and the arguments a server wants repeated there.
enum MCPHeader {
    static func encode(_ text: String) -> String {
        let plain = text.utf8.allSatisfy { (32...126).contains($0) } && text.first != " " && text.last != " " && !(text.hasPrefix("=?base64?") && text.hasSuffix("?="))
        return plain ? text : "=?base64?\(Data(text.utf8).base64EncodedString())?="
    }
    /// The arguments marked with `x-mcp-header`, or nil when a mark breaks the rules and the tool cannot be used.
    static func marks(in schema: JSONValue) -> [(path: [String], header: String)]? {
        var found: [(path: [String], header: String)] = [], names: Set<String> = [], valid = true
        func visit(_ schema: JSONValue, _ path: [String]) {
            for (key, property) in (schema["properties"]?.object ?? [:]).sorted(by: { $0.key < $1.key }) where path.count < 8 {
                if let mark = property["x-mcp-header"] {
                    let name = mark.string ?? "", kind = property["type"]?.string ?? ""
                    let token = !name.isEmpty && name.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || "!#$%&'*+-.^_`|~".utf8.contains($0) }
                    if token, ["string", "integer", "boolean"].contains(kind), names.insert(name.lowercased()).inserted { found.append((path + [key], name)) } else { valid = false }
                }
                visit(property, path + [key])
            }
        }
        visit(schema, [])
        return valid ? found : nil
    }
    static func values(_ schema: JSONValue, _ arguments: JSONValue) -> [String: String] {
        var result: [String: String] = [:]
        for (path, header) in marks(in: schema) ?? [] {
            guard let value = path.reduce(Optional(arguments), { $0?[$1] }), !value.isNull else { continue }
            result["Mcp-Param-" + header] = encode(value.string ?? value.text())
        }
        return result
    }
}
