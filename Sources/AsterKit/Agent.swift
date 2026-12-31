import Foundation

// How the app, Lumi and the command line run a model with tools. AsterAgent implements it.

public struct AgentTurn: Sendable {
    public var conversation: UUID
    /// The person's message; nil continues after an approval, a stop or a wake-up.
    public var message: ChatMessage?
    public var route: ModelRoute?
    public var effort: Effort?
    /// Extra standing instructions for this turn, after the project's own.
    public var instructions: String
    /// Names of the tools to offer; nil offers every tool the policy allows for the feature.
    public var tools: Set<String>?
    public var webSearch: Bool
    public var feature: String
    /// Set for Lumi's own runs.
    public var autonomy: Autonomy?
    public init(conversation: UUID, message: ChatMessage? = nil, route: ModelRoute? = nil, effort: Effort? = nil, instructions: String = "", tools: Set<String>? = nil,
                webSearch: Bool = false, feature: String = "chat", autonomy: Autonomy? = nil) {
        self.conversation = conversation; self.message = message; self.route = route; self.effort = effort; self.instructions = instructions
        self.tools = tools; self.webSearch = webSearch; self.feature = feature; self.autonomy = autonomy
    }
}

public enum AgentEvent: Sendable {
    /// A new assistant message started; its deltas follow.
    case started(message: UUID, model: ModelRef)
    case text(message: UUID, String)
    case reasoning(message: UUID, String)
    /// A tool is about to run, or waits for approval. `title` is the human sentence from `describe`.
    case toolStarted(ToolCall, title: String)
    case toolProgress(callID: String, String)
    case toolFinished(ToolResult, summary: String?)
    case activity(String)
    case waiting(ApprovalRequest)
    case resumed
    /// A complete message, already saved in the store.
    case saved(ChatMessage)
    case usage(TokenUsage, cost: Double?)
    case finished(RunStatus)
}

public protocol AgentRunning: Sendable {
    /// Runs the turn to the end: model, tools, approvals, again. Cancelling the consumer stops it and
    /// keeps what was already written.
    func run(_ turn: AgentTurn) -> AsyncThrowingStream<AgentEvent, Error>
    func stop(conversation: UUID) async
}

/// The tools available now. Built-in, Mac, skills and MCP tools register here.
public protocol ToolProviding: Sendable {
    func tools() async -> [any AgentTool]
}
