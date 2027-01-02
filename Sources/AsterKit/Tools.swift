import Foundation

/// What running a tool can change. The policy decides from this, never from the model's words.
public enum ToolEffect: String, Sendable, Codable, Hashable {
    /// Reads Aster's own workspace.
    case readLocal
    /// Reads content written by others (mail, web, files, MCP results): exposes the conversation.
    case readExternal
    /// Changes Aster's own workspace, always undoable.
    case writeLocal
    /// Changes something outside Aster: files, calendar, a connected service.
    case writeExternal
    /// Leaves the Mac or cannot be undone: send, publish, pay, delete.
    case irreversible
    /// Operates the Mac through Flow, which reviews every step on its own.
    case control
}

public struct ToolSpec: Sendable, Codable, Hashable {
    /// `[a-zA-Z0-9_-]{1,64}`, accepted by every provider.
    public var name: String
    public var description: String
    /// JSON Schema of an object.
    public var parameters: JSONValue
    public var effect: ToolEffect
    public init(name: String, description: String, parameters: JSONValue, effect: ToolEffect) {
        self.name = name; self.description = description; self.parameters = parameters; self.effect = effect
    }
}

public struct ToolOutput: Sendable, Hashable {
    /// What the model reads.
    public var text: String
    public var images: [Blob]
    /// One line for the person ("3 eventos mañana").
    public var summary: String?
    public init(_ text: String, images: [Blob] = [], summary: String? = nil) { self.text = text; self.images = images; self.summary = summary }
}

public struct ToolContext: Sendable {
    public var conversation: UUID
    public var project: UUID?
    /// "chat", "mission", "lumi".
    public var feature: String
    /// What the gate knew when it let this call run, for a tool whose own steps go through the gate too:
    /// who is driving, what the person literally asked for and whether outside text has been read.
    public var state: ActionState
    /// Reports progress shown under the tool's card.
    public var progress: @Sendable (String) -> Void
    public init(conversation: UUID, project: UUID? = nil, feature: String = "chat", state: ActionState? = nil, progress: @escaping @Sendable (String) -> Void = { _ in }) {
        self.conversation = conversation; self.project = project; self.feature = feature; self.progress = progress
        // Without a state, the careful assumption.
        self.state = state ?? ActionState(feature: feature, conversation: conversation, exposed: true)
    }
}

public protocol AgentTool: Sendable {
    var spec: ToolSpec { get }
    /// Shown on the tool's card and in approvals: "Crear evento «Demo» mañana 10:00".
    func describe(_ arguments: JSONValue) -> String
    /// Whether the output holds text written by others, whatever the tool changes. MCP tools answer true.
    /// It exposes the conversation and reaches the model marked as untrusted data.
    var returnsExternalContent: Bool { get }
    /// The effect of this exact call, when it depends on the arguments: a terminal command that deletes.
    /// It goes in the spec given to the gate. Never milder than `spec.effect`.
    func effect(_ arguments: JSONValue) -> ToolEffect
    func run(_ arguments: JSONValue, context: ToolContext) async throws -> ToolOutput
}
extension AgentTool {
    public func describe(_ arguments: JSONValue) -> String { spec.name }
    public var returnsExternalContent: Bool { spec.effect == .readExternal || spec.effect == .control }
    public func effect(_ arguments: JSONValue) -> ToolEffect { spec.effect }
}

// MARK: Approvals

public struct ApprovalRequest: Sendable, Codable, Hashable, Identifiable {
    public var id: UUID
    public var date: Date
    public var conversation: UUID?
    /// "Enviar un correo a ana@empresa.com".
    public var title: String
    /// Exactly what will happen, in full.
    public var detail: String
    public var tool: String
    public var effect: ToolEffect
    /// Why Aster is asking ("La conversación ha leído contenido externo").
    public var reason: String
    /// Whether "always allow" may be offered. False for irreversible actions and exposed conversations.
    public var canRemember: Bool
    public init(id: UUID = UUID(), date: Date = Date(), conversation: UUID? = nil, title: String, detail: String, tool: String, effect: ToolEffect, reason: String, canRemember: Bool) {
        self.id = id; self.date = date; self.conversation = conversation; self.title = title; self.detail = detail
        self.tool = tool; self.effect = effect; self.reason = reason; self.canRemember = canRemember
    }
}

public enum ApprovalDecision: String, Sendable, Codable, Hashable { case allowOnce, allowAlways, deny }

/// Asks the person. The app shows a card in the conversation, the control bar or Lumi's feed.
public protocol ApprovalCenter: Sendable {
    func ask(_ request: ApprovalRequest) async -> ApprovalDecision
}
