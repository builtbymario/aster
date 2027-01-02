import Foundation

// Everything Aster keeps for the person. Plain values; AsterStore persists them.

public enum ConversationKind: String, Sendable, Codable, Hashable {
    case chat
    /// Long work done by a team of agents.
    case mission
    /// What one agent of a mission does. It is seen in the mission, not in the lists.
    case part
    /// The one continuous conversation with Lumi.
    case lumi
    /// A session controlling the Mac.
    case flow
}

public enum RunStatus: String, Sendable, Codable, Hashable {
    case idle, running, waitingForUser, completed, failed, stopped
}

public struct Conversation: Sendable, Codable, Hashable, Identifiable {
    public var id: UUID
    public var kind: ConversationKind
    public var title: String
    public var project: UUID?
    /// nil follows the default route.
    public var route: ModelRoute?
    public var effort: Effort?
    public var status: RunStatus
    public var created: Date
    public var updated: Date
    public var pinned: Bool
    public var archived: Bool
    public var unread: Bool
    /// The conversation read content written by others. Never goes back to false.
    public var exposed: Bool
    public init(id: UUID = UUID(), kind: ConversationKind = .chat, title: String = "", project: UUID? = nil, route: ModelRoute? = nil, effort: Effort? = nil,
                status: RunStatus = .idle, created: Date = Date(), updated: Date = Date(), pinned: Bool = false, archived: Bool = false, unread: Bool = false, exposed: Bool = false) {
        self.id = id; self.kind = kind; self.title = title; self.project = project; self.route = route; self.effort = effort; self.status = status
        self.created = created; self.updated = updated; self.pinned = pinned; self.archived = archived; self.unread = unread; self.exposed = exposed
    }
}

public struct Project: Sendable, Codable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var goal: String
    /// Standing instructions and notes that go with every turn of the project.
    public var instructions: String
    /// SF Symbol.
    public var symbol: String
    public var created: Date
    public var archived: Bool
    public init(id: UUID = UUID(), name: String, goal: String = "", instructions: String = "", symbol: String = "folder", created: Date = Date(), archived: Bool = false) {
        self.id = id; self.name = name; self.goal = goal; self.instructions = instructions; self.symbol = symbol; self.created = created; self.archived = archived
    }
}

public struct Memory: Sendable, Codable, Hashable, Identifiable {
    public enum Source: String, Sendable, Codable { case user, learned, lumi }
    public var id: UUID
    public var text: String
    public var project: UUID?
    public var source: Source
    public var created: Date
    public var updated: Date
    public init(id: UUID = UUID(), text: String, project: UUID? = nil, source: Source = .user, created: Date = Date(), updated: Date = Date()) {
        self.id = id; self.text = text; self.project = project; self.source = source; self.created = created; self.updated = updated
    }
}

public struct TaskItem: Sendable, Codable, Hashable, Identifiable {
    public var id: UUID
    public var title: String
    public var notes: String
    public var due: Date?
    public var done: Bool
    public var project: UUID?
    public var conversation: UUID?
    public var created: Date
    public init(id: UUID = UUID(), title: String, notes: String = "", due: Date? = nil, done: Bool = false, project: UUID? = nil, conversation: UUID? = nil, created: Date = Date()) {
        self.id = id; self.title = title; self.notes = notes; self.due = due; self.done = done; self.project = project; self.conversation = conversation; self.created = created
    }
}

// MARK: Lumi

/// When a responsibility wakes up.
public enum Trigger: Sendable, Codable, Hashable {
    /// Lumi decides after each run, between these bounds.
    case adaptive(minimum: TimeInterval, maximum: TimeInterval)
    /// Fixed times. `weekdays` uses 1 = Sunday … 7 = Saturday; empty is every day.
    case schedule(hour: Int, minute: Int, weekdays: Set<Int>, timeZone: String)
    case interval(TimeInterval)
    /// When one of these signals changes.
    case signal([SignalKind])
}

public enum SignalKind: String, Sendable, Codable, Hashable, CaseIterable { case calendar, mail, reminders, tasks, files, missionFinished, web }

/// How far Lumi may go on its own. Enforced in code by AsterPolicy.
public enum Autonomy: String, Sendable, Codable, Hashable, CaseIterable, Comparable {
    /// Reads and tells you.
    case observe
    /// Also prepares drafts and tasks inside Aster.
    case prepare
    /// Proposes outside actions and runs each one after your yes.
    case ask
    /// Runs reversible outside actions it was given; irreversible ones still ask.
    case act
    private var rank: Int { Self.allCases.firstIndex(of: self)! }
    public static func < (a: Self, b: Self) -> Bool { a.rank < b.rank }
}

/// Something Lumi looks after between conversations.
public struct Responsibility: Sendable, Codable, Hashable, Identifiable {
    public var id: UUID
    public var title: String
    /// What to keep an eye on, what matters and what a good result looks like.
    public var brief: String
    public var trigger: Trigger
    public var autonomy: Autonomy
    public var project: UUID?
    public var route: ModelRoute?
    public var enabled: Bool
    public var created: Date
    public var ends: Date?
    public var lastRun: Date?
    public var nextRun: Date?
    /// Lumi's private notes about this work, carried from run to run.
    public var notes: String
    /// Which signals concern it and when it may wake; nil sets no limit.
    public var scope: ResponsibilityScope?
    /// Whether the company's Hub does the work, also with this Mac off. nil and false are this Mac.
    public var hub: Bool?
    /// Why the Hub could not do it the last time, for the person.
    public var problem: String?
    public init(id: UUID = UUID(), title: String, brief: String, trigger: Trigger, autonomy: Autonomy = .prepare, project: UUID? = nil, route: ModelRoute? = nil,
                enabled: Bool = true, created: Date = Date(), ends: Date? = nil, lastRun: Date? = nil, nextRun: Date? = nil, notes: String = "", scope: ResponsibilityScope? = nil) {
        self.id = id; self.title = title; self.brief = brief; self.trigger = trigger; self.autonomy = autonomy; self.project = project; self.route = route
        self.enabled = enabled; self.created = created; self.ends = ends; self.lastRun = lastRun; self.nextRun = nextRun; self.notes = notes; self.scope = scope
    }
}

/// One item in Lumi's feed.
public struct FeedCard: Sendable, Codable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Codable {
        /// Needs an answer from the person.
        case decision
        /// Something changed that matters.
        case update
        /// A useful next step Lumi noticed.
        case suggestion
        /// The morning or evening summary.
        case brief
    }
    public enum State: String, Sendable, Codable { case open, done, dismissed }
    public struct Action: Sendable, Codable, Hashable {
        public var title: String
        /// What is sent to Lumi when the person taps it.
        public var prompt: String
        public init(title: String, prompt: String) { self.title = title; self.prompt = prompt }
    }
    public var id: UUID
    public var kind: Kind
    public var title: String
    public var body: String
    public var actions: [Action]
    /// 0…1; decides whether it interrupts, waits for the digest or stays quiet.
    public var importance: Double
    public var state: State
    public var responsibility: UUID?
    public var conversation: UUID?
    public var sources: [Citation]
    /// Equal cards are not shown twice.
    public var fingerprint: String
    public var created: Date
    /// Why the person is seeing it, in one honest sentence written by Aster, not by the model.
    public var why: String?
    public init(id: UUID = UUID(), kind: Kind, title: String, body: String = "", actions: [Action] = [], importance: Double = 0.5, state: State = .open,
                responsibility: UUID? = nil, conversation: UUID? = nil, sources: [Citation] = [], fingerprint: String? = nil, created: Date = Date(), why: String? = nil) {
        self.id = id; self.kind = kind; self.title = title; self.body = body; self.actions = actions; self.importance = importance; self.state = state
        self.responsibility = responsibility; self.conversation = conversation; self.sources = sources
        self.fingerprint = fingerprint ?? kind.rawValue + "|" + title.lowercased(); self.created = created; self.why = why
    }
}

// MARK: Activity and usage

public struct RunStep: Sendable, Codable, Hashable, Identifiable {
    public var id: UUID
    public var date: Date
    public var title: String
    public var detail: String
    public var status: RunStatus
    public var milliseconds: Double?
    public init(id: UUID = UUID(), date: Date = Date(), title: String, detail: String = "", status: RunStatus = .completed, milliseconds: Double? = nil) {
        self.id = id; self.date = date; self.title = title; self.detail = detail; self.status = status; self.milliseconds = milliseconds
    }
}

/// A piece of work the person can review afterwards: a mission, a responsibility's run, a Mac task.
public struct RunRecord: Sendable, Codable, Hashable, Identifiable {
    public var id: UUID
    public var feature: String
    public var title: String
    public var status: RunStatus
    public var started: Date
    public var ended: Date?
    public var conversation: UUID?
    public var responsibility: UUID?
    public var steps: [RunStep]
    public var summary: String
    public init(id: UUID = UUID(), feature: String, title: String, status: RunStatus = .running, started: Date = Date(), ended: Date? = nil,
                conversation: UUID? = nil, responsibility: UUID? = nil, steps: [RunStep] = [], summary: String = "") {
        self.id = id; self.feature = feature; self.title = title; self.status = status; self.started = started; self.ended = ended
        self.conversation = conversation; self.responsibility = responsibility; self.steps = steps; self.summary = summary
    }
}

public struct UsageRecord: Sendable, Codable, Hashable, Identifiable {
    public var id: UUID
    public var date: Date
    public var ref: ModelRef
    public var context: UsageContext
    public var usage: TokenUsage
    /// US dollars; nil when the price is unknown or a plan covers it.
    public var cost: Double?
    /// Time to the first event, and the whole request.
    public var firstTokenMS: Double?
    public var totalMS: Double
    public init(id: UUID = UUID(), date: Date = Date(), ref: ModelRef, context: UsageContext, usage: TokenUsage, cost: Double? = nil, firstTokenMS: Double? = nil, totalMS: Double) {
        self.id = id; self.date = date; self.ref = ref; self.context = context; self.usage = usage; self.cost = cost; self.firstTokenMS = firstTokenMS; self.totalMS = totalMS
    }
}

public struct AuditEvent: Sendable, Codable, Hashable {
    public var date: Date
    /// "tool.run", "approval.decision", "flow.step", "policy.block", "model.request", "settings.change"…
    public var action: String
    /// "user", "aster", "lumi", "flow", "hub".
    public var actor: String
    /// What it acted on. Never message contents, keys or typed text.
    public var target: String
    public var outcome: String
    public var detail: [String: String]
    public init(date: Date = Date(), action: String, actor: String, target: String, outcome: String, detail: [String: String] = [:]) {
        self.date = date; self.action = action; self.actor = actor; self.target = target; self.outcome = outcome; self.detail = detail
    }
}
