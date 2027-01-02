import AsterKit
import Foundation

/// Long work done by a team: a goal, the parts it was split into and what each one gave.
/// Its id is also the id of its conversation, where the goal and the conclusion are.
public struct Mission: Sendable, Codable, Hashable, Identifiable {
    public enum Status: String, Sendable, Codable, Hashable {
        case planning
        /// The plan is ready for the person to read, edit and start.
        case planned
        case running, paused, completed, stopped, failed
    }
    public var id: UUID
    public var goal: String
    public var project: UUID?
    public var status: Status
    /// The goal is small: one agent does it in the mission's own conversation, without a plan.
    public var single: Bool
    public var items: [MissionItem]
    public var budget: MissionBudget
    /// What the person added after starting.
    public var notes: [String]
    /// Overrides the model of every agent; nil lets each part use the tier it needs.
    public var route: ModelRoute?
    public var webSearch: Bool
    /// Why it is paused or failed, or what the person should know.
    public var notice: String?
    /// Planning, reviews and the conclusion.
    public var overhead: MissionSpend
    public var created: Date
    public var ended: Date?
    /// The results already in the conversation, so a conclusion that was cut goes on instead of starting again.
    var delivered = false
    var goalMessage: UUID
    /// The person asked for it to begin without looking at the plan.
    var startsWhenPlanned = false

    public var spent: MissionSpend { items.reduce(overhead) { $0 + $1.spent } }
    public func item(_ id: UUID) -> MissionItem? { items.first { $0.id == id } }
    /// The parts that somebody already worked on, also those that wait to go on after a pause or a failure.
    var begun: [MissionItem] { items.filter { $0.state != .pending || $0.conversation != nil } }
    /// Changes the parts of the plan. What the ones that leave had spent still counts. Returns the
    /// conversations nobody needs any more.
    mutating func setItems(_ new: [MissionItem]) -> [UUID] {
        let conversations = Set(new.compactMap(\.conversation)), ids = Set(new.map(\.id))
        overhead = items.reduce(overhead) { ids.contains($1.id) ? $0 : $0 + $1.spent }
        let orphans = items.compactMap(\.conversation).filter { !conversations.contains($0) }
        items = new
        return orphans
    }
    /// The person's own words: the only ones that count as asking for an action.
    var request: String { ([goal] + notes).joined(separator: "\n") }
}

public struct MissionItem: Sendable, Codable, Hashable, Identifiable {
    public enum State: String, Sendable, Codable, Hashable {
        case pending, running
        /// Needs the person's yes for an action.
        case waiting
        case reviewing, done
        /// Finished, but the reviewer still found it short of what was asked.
        case flawed
        case failed
        /// Not done because a part it needs failed or the budget ran out.
        case skipped
        case stopped
        /// Nothing more will happen to it on its own.
        public var isSettled: Bool { [.done, .flawed, .failed, .skipped, .stopped].contains(self) }
        public var hasResult: Bool { self == .done || self == .flawed }
    }
    public var id: UUID
    public var title: String
    public var brief: String
    public var dependencies: [UUID]
    public var tier: ModelTier
    /// Tool names it may use; nil is every tool the policy allows.
    public var tools: Set<String>?
    public var expected: String
    /// What the reviewer checks.
    public var check: String
    public var state: State
    /// The isolated conversation of the agent that does it.
    public var conversation: UUID?
    public var model: ModelRef?
    public var result: MissionArtifact?
    public var review: MissionReview?
    /// Why it failed, was skipped or stopped.
    public var problem: String?
    public var spent: MissionSpend
    public var started: Date?
    public var ended: Date?
    var attempts = 0
    var sentBack = false

    public init(id: UUID = UUID(), title: String, brief: String, dependencies: [UUID] = [], tier: ModelTier = .balanced, tools: Set<String>? = nil, expected: String = "", check: String = "") {
        self.id = id; self.title = title; self.brief = brief; self.dependencies = dependencies; self.tier = tier; self.tools = tools
        self.expected = expected; self.check = check; state = .pending; spent = MissionSpend()
    }
    /// What the person can change in the plan is the same in both.
    func asksTheSame(as other: MissionItem) -> Bool {
        title == other.title && brief == other.brief && dependencies == other.dependencies && tier == other.tier && tools == other.tools && expected == other.expected && check == other.check
    }
}

/// What a part gives to the others and to the conclusion.
public struct MissionArtifact: Sendable, Codable, Hashable {
    public var summary: String
    public var body: String
    public var sources: [Citation]
    /// What it could not find or do, in its own words.
    public var missing: [String]
    /// It was made after reading content written by others.
    public var exposed: Bool
}

public struct MissionReview: Sendable, Codable, Hashable {
    public var passed: Bool
    public var reasons: [String]
}

public struct MissionBudget: Sendable, Codable, Hashable {
    public var usd: Double?
    public var tokens: Int?
    public init(usd: Double? = nil, tokens: Int? = nil) { self.usd = usd; self.tokens = tokens }
}

public struct MissionSpend: Sendable, Codable, Hashable {
    public var usage: TokenUsage
    /// US dollars; nil as soon as one price is unknown.
    public var cost: Double?
    public init(usage: TokenUsage = TokenUsage(), cost: Double? = 0) { self.usage = usage; self.cost = cost }
    public static func + (a: Self, b: Self) -> Self { .init(usage: a.usage + b.usage, cost: a.cost.flatMap { one in b.cost.map { one + $0 } }) }
}

public enum MissionEvent: Sendable {
    /// The whole mission: first of all when you subscribe, and when its plan or status changes.
    case mission(Mission)
    /// One part changed state, model or cost.
    case item(MissionItem)
    /// What an agent is doing now; nil is the one that plans, concludes or works alone.
    case activity(item: UUID?, String)
    /// An action needs the person's yes.
    case waiting(item: UUID?, ApprovalRequest)
    /// Everything an agent emits, to follow it live.
    case agent(item: UUID?, AgentEvent)
    case spent(MissionSpend)
}

/// What the computer can afford now.
public enum MissionPower: Sendable, Hashable { case full, battery, saving }

public struct MissionOptions: Sendable {
    /// Agents at once, at most.
    public var parallel = 4
    public var maximumItems = 10
    public var reviews = true
    /// Asked before each launch; call `powerChanged()` when it changes.
    public var power: @Sendable () async -> MissionPower = { .full }
    public init() {}
}

// MARK: The plan as a graph

enum MissionGraph {
    /// Why a plan cannot run, in words for a model or a person; empty when it can.
    static func problems(_ items: [MissionItem], maximum: Int) -> [String] {
        var problems: [String] = []
        let ids = Set(items.map(\.id))
        if ids.count != items.count { problems.append("two items have the same id") }
        if items.count > maximum { problems.append("more than \(maximum) items") }
        for item in items {
            if item.title.trimmed.isEmpty || item.brief.trimmed.isEmpty { problems.append("an item has no title or brief") }
            if item.dependencies.contains(where: { !ids.contains($0) }) { problems.append("\"\(item.title)\" depends on an item that does not exist") }
        }
        if levels(items) == nil { problems.append("the dependencies form a circle") }
        return problems
    }
    /// How many parts can run at each step; nil when they wait for each other in a circle.
    static func levels(_ items: [MissionItem]) -> [Int]? {
        var settled: Set<UUID> = [], left = items, widths: [Int] = []
        let ids = Set(items.map(\.id))
        while !left.isEmpty {
            let ready = left.filter { $0.dependencies.allSatisfy { settled.contains($0) || !ids.contains($0) } }
            if ready.isEmpty { return nil }
            widths.append(ready.count)
            settled.formUnion(ready.map(\.id))
            left.removeAll { settled.contains($0.id) }
        }
        return widths
    }
    /// A short chain gains nothing from several agents: one does it with less waiting and less cost.
    static func isWorthATeam(_ items: [MissionItem]) -> Bool { items.count > 3 || (items.count > 1 && (levels(items)?.max() ?? 1) > 1) }
}
