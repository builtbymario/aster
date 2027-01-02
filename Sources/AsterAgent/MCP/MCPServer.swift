import AsterKit
import Foundation

/// A server of tools the person connected. Nothing in it is secret: values live in the secret store.
public struct MCPServer: Sendable, Codable, Hashable, Identifiable {
    public enum Connection: Sendable, Codable, Hashable {
        /// A program on this computer that talks through its input and output.
        case process(command: String, arguments: [String], folder: String?)
        case web(URL)
    }
    public var id: UUID
    public var name: String
    public var connection: Connection
    /// Names of the environment variables (process) or headers (web) it needs.
    public var variables: [String]
    public var enabled: Bool
    /// The person believes what this server says about its own tools. Only then a tool that calls itself read-only counts as one.
    public var trusted: Bool
    public var disabledTools: Set<String>
    /// For services that ask for an application registered beforehand.
    public var clientID: String?

    public init(id: UUID = UUID(), name: String, connection: Connection, variables: [String] = [], enabled: Bool = true, trusted: Bool = false, disabledTools: Set<String> = [], clientID: String? = nil) {
        self.id = id; self.name = name; self.connection = connection; self.variables = variables; self.enabled = enabled; self.trusted = trusted; self.disabledTools = disabledTools; self.clientID = clientID
    }

    public var address: URL? { if case .web(let url) = connection { return url }; return nil }
    public func account(variable: String) -> String { "mcp.\(id.uuidString).variable.\(variable)" }
    public var clientSecretAccount: String { "mcp.\(id.uuidString).client-secret" }
    var grantAccount: String { "mcp.\(id.uuidString).grant" }
    /// Goes before the names of its tools.
    var prefix: String {
        let plain = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "_" }
        let text = String(plain).split(separator: "_").joined(separator: "_").prefix(20)
        return text.isEmpty ? "mcp" : String(text)
    }
}

/// One server found in a configuration of another program.
public struct MCPImport: Sendable, Hashable {
    public var server: MCPServer
    /// Values for `server.variables`, to keep in the secret store.
    public var values: [String: String]
    /// Variables the file leaves for the person to fill in.
    public var missing: [String]
    /// Why this server cannot be used as it is written.
    public var problem: String?
}

/// Reads the `mcpServers` settings of Claude Desktop and Cursor and the `servers` of VS Code.
public enum MCPImporter {
    public static func parse(_ text: String) throws -> [MCPImport] {
        guard text.utf8.count <= 1 << 20, let root = try? JSONValue(parsing: withoutComments(text)), root.object != nil else {
            throw AsterError(.invalidInput, L("No es una configuración JSON válida. Copia el archivo completo, con sus llaves."))
        }
        let servers = root["mcpServers"] ?? root["servers"] ?? root.at("mcp", "servers") ?? root.at("mcp", "mcpServers") ?? (root["command"] != nil || root["url"] != nil ? ["servidor": root] : root)
        let found = (servers.object ?? [:]).sorted { $0.key < $1.key }.compactMap { server(named: $0.key, $0.value) }
        guard !found.isEmpty else { throw AsterError(.invalidInput, L("No hay ningún servidor en esa configuración.")) }
        return found
    }

    private static func server(named name: String, _ item: JSONValue) -> MCPImport? {
        let values = (item["env"] ?? item["headers"])?.object?.compactMapValues { $0.string ?? ($0.isNull ? nil : $0.text()) } ?? [:]
        let missing = values.filter { hasPlaceholder($0.value) || $0.value.isEmpty }.keys.sorted()
        var problem: String?, connection: MCPServer.Connection
        if let command = item["command"]?.string, !command.isEmpty {
            let arguments = item["args"]?.array?.map { $0.string ?? $0.text() } ?? []
            if ([command] + arguments).contains(where: hasPlaceholder) { problem = L("Sus argumentos tienen huecos como ${…}. Escribe el valor antes de conectarlo.") }
            connection = .process(command: command, arguments: arguments, folder: item["cwd"]?.string)
        } else if let address = (item["url"] ?? item["serverUrl"] ?? item["httpUrl"])?.string {
            guard let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { return nil }
            if item["type"]?.string == "sse" { problem = L("Usa un transporte antiguo (SSE) que Aster no admite. Busca en su documentación la dirección «streamable HTTP».") }
            connection = .web(url)
        } else { return nil }
        let server = MCPServer(name: String(name.prefix(60)), connection: connection, variables: values.keys.sorted(), enabled: item["disabled"]?.bool != true)
        return MCPImport(server: server, values: values.filter { !missing.contains($0.key) }, missing: missing, problem: problem)
    }
    private static func hasPlaceholder(_ text: String) -> Bool { text.contains("${") || (text.hasPrefix("<") && text.hasSuffix(">")) }

    /// VS Code allows comments and a comma after the last item.
    private static func withoutComments(_ text: String) -> Data {
        let bytes = Array(text.utf8)
        var result: [UInt8] = [], index = 0, quoted = false
        /// Where the next meaningful byte is, past spaces and comments.
        func skip(_ start: Int) -> Int {
            var at = start
            while at < bytes.count {
                if bytes[at] == 32 || (9...13).contains(bytes[at]) { at += 1 }
                else if bytes[at] == 47, at + 1 < bytes.count, bytes[at + 1] == 47 { while at < bytes.count, bytes[at] != 10 { at += 1 } }
                else if bytes[at] == 47, at + 1 < bytes.count, bytes[at + 1] == 42 { at += 2; while at + 1 < bytes.count, !(bytes[at] == 42 && bytes[at + 1] == 47) { at += 1 }; at += 2 }
                else { break }
            }
            return min(at, bytes.count)
        }
        while index < bytes.count {
            let byte = bytes[index]
            if quoted {
                result.append(byte)
                if byte == 92, index + 1 < bytes.count { index += 1; result.append(bytes[index]) } else if byte == 34 { quoted = false }
                index += 1; continue
            }
            let next = skip(index)
            if next > index { result.append(32); index = next; continue }
            if byte == 44, case let after = skip(index + 1), after < bytes.count, bytes[after] == 125 || bytes[after] == 93 { index = after; continue }
            quoted = byte == 34
            result.append(byte); index += 1
        }
        return Data(result)
    }
}
