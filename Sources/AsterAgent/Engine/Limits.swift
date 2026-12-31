import AsterKit
import Foundation

/// How far one run may go before it stops and says what is missing.
public struct AgentLimits: Sendable, Hashable {
    /// Model calls.
    public var steps: Int
    /// US dollars, when the price is known.
    public var cost: Double?
    /// Input and output tokens, cached ones included.
    public var tokens: Int?
    /// Seconds one tool may take. Mac control has none: the person sees it work and can stop it.
    public var toolTimeout: TimeInterval
    public init(steps: Int = 80, cost: Double? = 5, tokens: Int? = 6_000_000, toolTimeout: TimeInterval = 900) {
        self.steps = steps; self.cost = cost; self.tokens = tokens; self.toolTimeout = toolTimeout
    }
    func lowered(to ceiling: RunCeiling?) -> AgentLimits {
        var lowered = self
        lowered.cost = [cost, ceiling?.usd].compactMap { $0 }.min()
        lowered.tokens = [tokens, ceiling?.tokens].compactMap { $0 }.min()
        return lowered
    }
}

/// What a run has used. The cost is unknown as soon as one part of it is.
struct Spending: Sendable {
    private(set) var usage = TokenUsage()
    private(set) var cost: Double? = 0
    private(set) var steps = 0
    mutating func add(_ more: TokenUsage, cost added: Double?, isStep: Bool = true) {
        usage = usage + more
        if isStep { steps += 1 }
        cost = cost.flatMap { total in added.map { total + $0 } }
    }
    func exceeded(_ limits: AgentLimits) -> WrapUpReason? {
        if steps >= limits.steps { return .steps }
        if let limit = limits.cost, let cost, cost >= limit { return .cost }
        if let limit = limits.tokens, usage.total >= limit { return .tokens }
        return nil
    }
}

/// Notices a model that asks for the same thing and gets the same answer again and again.
struct LoopGuard {
    private var seen: [String: (output: Int, count: Int)] = [:]
    private(set) var refusals = 0
    var isLooping: Bool { refusals >= 3 }

    private func key(_ call: ToolCall) -> String { call.name + call.arguments.text() }
    /// What to tell the model instead of running the call again.
    mutating func refusal(_ call: ToolCall) -> String? {
        guard let entry = seen[key(call)], entry.count >= 3 else { return nil }
        refusals += 1
        return "Not run: you made this exact call \(entry.count) times and the result was always the same. Use what you have, try something different or finish."
    }
    mutating func record(_ call: ToolCall, output: String) {
        let hash = output.hashValue, entry = seen[key(call)]
        seen[key(call)] = (hash, entry?.output == hash ? (entry?.count ?? 0) + 1 : 1)
    }
}
