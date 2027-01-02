import AsterKit
import Foundation

/// What Lumi remembers about one responsibility besides the responsibility itself.
struct WatchState: Sendable, Codable {
    var seen = SeenSet()
    /// When it last read every source and dealt with what it found: the next reading starts there.
    var looked: Date?
    /// The first look only takes note of what was already there.
    var started = false
    var interval: TimeInterval?
    /// The closest date it knows about: it looks more often as it comes.
    var nearest: Date?
    var conversation: UUID?
    var runsInConversation = 0
    /// It has read text written by others; its notes and conversations carry that from then on.
    var exposed = false
    /// Average cost of a full turn, in US dollars.
    var averageCost: Double?
    var failures = 0
    /// Upcoming events, to notice one that disappears.
    var upcoming: [String: Upcoming] = [:]
    /// Signals of a run that was cut, to look at them again.
    var pending: [SignalItem] = []
    struct Upcoming: Sendable, Codable, Hashable { var title: String; var date: Date }

    /// These are dealt with.
    mutating func settle(_ found: Gathered, now: Date) {
        seen.insert(found.items, now: now); pending = []
        if found.complete, !found.kinds.isEmpty { looked = now }
    }

    static func key(_ id: UUID) -> String { "lumi.watch." + id.uuidString }
}

/// A run that spends money or may change something. It is on disk before it starts.
struct InFlight: Sendable, Codable, Hashable {
    enum Stage: String, Sendable, Codable { case triage, work }
    var run: UUID
    var started: Date
    var stage: Stage
    var attempts: Int
    var items: [SignalItem]
}

/// A card that is waiting for a better moment or for the next brief.
struct HeldCard: Sendable, Codable, Hashable {
    var card: UUID
    var deadline: Date?
    var reconsider: Date?
    /// It would interrupt if the person were free.
    var ready: Bool
}

public enum BriefKind: String, Sendable, Codable, Hashable { case morning, evening }

/// Lumi's own memory between launches, small and in one place.
struct Ledger: Sendable, Codable {
    static let key = "lumi.ledger"
    /// The day `spent` and `interruptions` belong to, in the person's time zone.
    var day = ""
    var spent = 0.0
    var interruptions: [Date] = []
    var quietChecks = 0
    var feedback = FeedbackMemory()
    var held: [HeldCard] = []
    var inFlight: [UUID: InFlight] = [:]
    var home: UUID?
    var paused = false
    var pausedUntil: Date?
    var briefs: [String: String] = [:]
    var lastBrief: Date?
    var budgetNotice = ""
    var suggestion = SuggestionState()
    /// What each recent card was about, for feedback.
    var topics: [UUID: [String]] = [:]
    private(set) var topicOrder: [UUID] = []

    mutating func remember(_ card: UUID, topics keys: [String]) {
        if topics.updateValue(keys, forKey: card) == nil { topicOrder.append(card) }
        while topicOrder.count > 200 { topics[topicOrder.removeFirst()] = nil }
    }
    mutating func roll(to today: String) {
        guard day != today else { return }
        day = today; spent = 0; interruptions = []; quietChecks = 0
    }
}
