import AsterKit
import Foundation

/// A tool as its server describes it, and whether the person has seen that description.
public struct MCPToolInfo: Sendable, Codable, Hashable, Identifiable {
    public enum Review: String, Sendable, Codable { case approved, new, changed }
    public var id: String { name }
    public var name: String
    public var title: String
    public var description: String
    /// What it said when it was approved, if it says something else now.
    public var previousDescription: String?
    public var review: Review
    public var saysReadOnly: Bool
    public var saysDestructive: Bool
    var schema: JSONValue
    /// Of the whole definition as it arrived, so a hidden change also counts.
    var fingerprint: String
    var approvedFingerprint: String?

    /// Nil for a definition that cannot be used safely.
    init?(_ item: JSONValue, isWeb: Bool) {
        guard let name = item["name"]?.string, !name.isEmpty, name.count <= 128, item.data().count <= 64 << 10 else { return nil }
        let raw = item["inputSchema"] ?? ["type": "object"]
        guard raw.object != nil, raw["type"] == nil || raw["type"] == "object", !isWeb || MCPHeader.marks(in: raw) != nil else { return nil }
        self.name = name
        title = MCPText.clean(item["title"]?.string ?? item.at("annotations", "title")?.string ?? name, limit: 80).oneLine
        description = MCPText.clean(item["description"]?.string ?? "", limit: 1_024)
        saysReadOnly = item.at("annotations", "readOnlyHint")?.bool == true
        saysDestructive = item.at("annotations", "destructiveHint")?.bool == true
        schema = Self.clean(raw).setting("type", "object").setting("properties", raw["properties"].map { Self.clean($0) } ?? [:])
        fingerprint = SHA256.hex(Array(item.setting("_meta", nil).data()))
        review = .new
    }
    /// Descriptions inside a schema also reach the model, so they get the same treatment.
    private static func clean(_ value: JSONValue, depth: Int = 0) -> JSONValue {
        guard depth < 24 else { return [:] }
        switch value {
        case .object(let members):
            return .object(members.reduce(into: [:]) { result, member in
                if case .string(let text) = member.value, ["description", "title", "$comment"].contains(member.key) { result[member.key] = .string(MCPText.clean(text, limit: 400)) }
                else if member.key != "$schema" { result[member.key] = clean(member.value, depth: depth + 1) }
            })
        case .array(let items): return .array(items.map { clean($0, depth: depth + 1) })
        default: return value
        }
    }

    /// Annotations are only what the server says of itself: they can make a tool stricter, and milder only when the person trusts the server.
    func effect(trusted: Bool) -> ToolEffect { saysDestructive ? .irreversible : saysReadOnly && trusted ? .readExternal : .writeExternal }

    /// The new list after what the person had already approved. The first list of a server counts as seen: it is shown when connecting it.
    static func merge(_ fresh: [MCPToolInfo], over known: [MCPToolInfo]?) -> [MCPToolInfo] {
        let old = Dictionary((known ?? []).map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        var used: Set<String> = []
        return fresh.filter { used.insert($0.name).inserted }.map { tool in
            var tool = tool
            guard known != nil else { tool.review = .approved; tool.approvedFingerprint = tool.fingerprint; return tool }
            guard let before = old[tool.name], let approved = before.approvedFingerprint else { return tool }
            tool.approvedFingerprint = approved
            tool.review = approved == tool.fingerprint ? .approved : .changed
            if tool.review == .changed { tool.previousDescription = before.previousDescription ?? before.description }
            return tool
        }
    }
}

struct MCPTool: AgentTool {
    typealias Call = @Sendable (JSONValue, @escaping @Sendable (String) -> Void) async throws -> ToolOutput
    let spec: ToolSpec
    let returnsExternalContent = true
    private let server: String, title: String, call: Call

    init(_ tool: MCPToolInfo, server: MCPServer, call: @escaping Call) {
        spec = ToolSpec(name: ToolName.make(server.prefix, tool.name), description: "\(server.name): \(tool.description.isEmpty ? tool.title : tool.description)", parameters: tool.schema, effect: tool.effect(trusted: server.trusted))
        self.server = server.name; title = tool.name; self.call = call
    }
    func describe(_ arguments: JSONValue) -> String {
        let shown = (arguments.object ?? [:]).sorted { $0.key < $1.key }.prefix(4).map { "\($0.key): \(($0.value.string ?? $0.value.text()).oneLine.clipped(60))" }
        return "\(server) · \(title)" + (shown.isEmpty ? "" : " (\(shown.joined(separator: ", ")))")
    }
    func run(_ arguments: JSONValue, context: ToolContext) async throws -> ToolOutput { try await call(Schema.withoutNulls(arguments), context.progress) }

    /// What a server returned, as text and pictures.
    static func output(_ result: JSONValue) -> ToolOutput {
        var texts: [String] = [], images: [Blob] = []
        for part in result["content"]?.array ?? [] {
            switch part["type"]?.string {
            case "text": texts.append(part["text"]?.string ?? "")
            case "image":
                let type = part["mimeType"]?.string ?? ""
                if ["image/png", "image/jpeg", "image/gif", "image/webp"].contains(type), images.count < 8, let data = part["data"]?.string.flatMap({ Data(base64Encoded: $0) }), data.count <= 5 << 20 {
                    images.append(Blob(name: "imagen \(images.count + 1)", mimeType: type, data: data))
                } else { texts.append(L("[Una imagen que no se puede mostrar]")) }
            case "resource_link": texts.append("\(part["title"]?.string ?? part["name"]?.string ?? ""): \(part["uri"]?.string ?? "")")
            case "resource": if let resource = part["resource"] { texts.append(Self.resource(resource)) }
            default: texts.append(LF("[Contenido de tipo %@]", part["type"]?.string ?? "?"))
            }
        }
        if texts.allSatisfy(\.isEmpty), images.isEmpty, let data = result["structuredContent"] { texts = [data.text()] }
        let text = texts.joined(separator: "\n\n"), failed = result["isError"]?.bool == true
        return ToolOutput(failed ? L("El servidor dice que ha fallado:") + "\n" + text : text.isEmpty ? L("Hecho, sin más respuesta.") : text, images: images, summary: failed ? L("Error del servidor") : nil)
    }
    static func resource(_ item: JSONValue) -> String {
        let head = item["uri"]?.string ?? ""
        return item["text"]?.string.map { head + "\n" + $0 } ?? LF("%@ (archivo de tipo %@, sin texto)", head, item["mimeType"]?.string ?? "?")
    }
}
