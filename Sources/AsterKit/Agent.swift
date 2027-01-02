import Foundation

// How the app, Lumi and the command line run a model with tools. AsterAgent implements it.

/// The most a run may spend, when whoever starts it has a budget to keep.
public struct RunCeiling: Sendable, Codable, Hashable {
    /// US dollars; it only counts when the price is known.
    public var usd: Double?
    public var tokens: Int?
    public init(usd: Double? = nil, tokens: Int? = nil) { self.usd = usd; self.tokens = tokens }
}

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
    /// What the person literally asked for, when `message` was not written by the person (a mission's
    /// brief, Lumi's own prompt). nil uses the message's text. The gate recognises requested actions by it.
    public var request: String?
    /// Lowers the engine's own limits. On reaching it the agent closes with what it has and says what is missing.
    public var ceiling: RunCeiling?
    public init(conversation: UUID, message: ChatMessage? = nil, route: ModelRoute? = nil, effort: Effort? = nil, instructions: String = "", tools: Set<String>? = nil,
                webSearch: Bool = false, feature: String = "chat", autonomy: Autonomy? = nil, request: String? = nil, ceiling: RunCeiling? = nil) {
        self.conversation = conversation; self.message = message; self.route = route; self.effort = effort; self.instructions = instructions
        self.tools = tools; self.webSearch = webSearch; self.feature = feature; self.autonomy = autonomy; self.request = request; self.ceiling = ceiling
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
    /// The whole run so far, after each model call: the latest one replaces the previous. `cost` is nil when a price is unknown.
    case usage(TokenUsage, cost: Double?)
    case finished(RunStatus)
}

public protocol AgentRunning: Sendable {
    /// Runs the turn to the end: model, tools, approvals, again. Cancelling the consumer stops it and
    /// keeps what was already written. In a conversation that is already running, the message is queued
    /// for the next model call: that stream yields its `saved` when it is delivered and ends.
    func run(_ turn: AgentTurn) -> AsyncThrowingStream<AgentEvent, Error>
    func stop(conversation: UUID) async
}

/// The tools available now. Built-in, Mac, skills and MCP tools register here.
public protocol ToolProviding: Sendable {
    func tools() async -> [any AgentTool]
    /// The tools to offer now in one conversation. Read before every model call: when there are many,
    /// only a few are listed and the ones the model finds with `find_tools` join the list afterwards.
    func tools(feature: String, conversation: UUID) async -> [any AgentTool]
}
extension ToolProviding {
    public func tools(feature: String, conversation: UUID) async -> [any AgentTool] { await tools() }
}
