import AsterKit

/// What a slash command or a skill adds to one message.
public struct TurnAddition: Sendable {
    /// Goes to the model next to that message and stays in its history.
    public var instructions: String
    /// Limits the tools of the turn; nil leaves them as they were.
    public var tools: Set<String>?
    public init(instructions: String, tools: Set<String>? = nil) { self.instructions = instructions; self.tools = tools }
}

/// Adds instructions to a turn before its first model call. It sees the message the person wrote.
public protocol TurnHook: Sendable {
    func prepare(_ turn: AgentTurn, conversation: Conversation) async -> TurnAddition?
}
