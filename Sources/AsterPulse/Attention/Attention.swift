import AsterKit
import Foundation

/// What is known when a card is ready.
public struct AttentionInput: Sendable, Hashable {
    /// 0…1, from the card. It may come from a model that read outside text, so it never decides alone.
    public var importance: Double
    public var kind: FeedCard.Kind
    /// When it stops being useful.
    public var deadline: Date?
    public var now: Date
    public var presence: Presence
    /// Set inside quiet hours.
    public var quietUntil: Date?
    public var allowUrgentInQuiet: Bool
    public var level: NotificationLevel
    public var ceiling: Int
    /// Today's interruptions, oldest first.
    public var interruptions: [Date]
    /// What the person thinks of cards like this one: -1 (never again) … 1 (useful).
    public var affinity: Double
    /// The same card, unchanged, is already there.
    public var duplicate: Bool
    /// The person asked for this run and is looking at it.
    public var requested: Bool
    public init(importance: Double, kind: FeedCard.Kind = .update, deadline: Date? = nil, now: Date, presence: Presence = .active, quietUntil: Date? = nil, allowUrgentInQuiet: Bool = true,
                level: NotificationLevel = .balanced, ceiling: Int? = nil, interruptions: [Date] = [], affinity: Double = 0, duplicate: Bool = false, requested: Bool = false) {
        self.importance = importance; self.kind = kind; self.deadline = deadline; self.now = now; self.presence = presence; self.quietUntil = quietUntil
        self.allowUrgentInQuiet = allowUrgentInQuiet; self.level = level; self.ceiling = ceiling ?? level.dailyCeiling; self.interruptions = interruptions
        self.affinity = affinity; self.duplicate = duplicate; self.requested = requested
    }
}

public struct AttentionDecision: Sendable, Hashable {
    public enum Delivery: Sendable, Hashable {
        case interrupt(sound: Bool)
        /// Stays in the feed and is told in the next brief.
        case digest
        /// Stays in the feed, or nowhere when it is a duplicate.
        case silent
    }
    public enum Reason: String, Sendable, Codable, Hashable { case duplicate, expired, requested, minor, off, quietHours, busy, away, ceiling, tooSoon, important, critical, brief, later }
    public var delivery: Delivery
    public var reason: Reason
    /// When it is worth deciding again.
    public var reconsider: Date?
}

/// The attention budget: interrupt now, wait for the next brief, or stay quiet.
public enum Attention {
    static let gap: TimeInterval = 15 * 60
    /// Critical cards pass the daily ceiling, but not without end: a model that calls everything critical stops here.
    static let criticalMargin = 3

    public static func decide(_ i: AttentionInput) -> AttentionDecision {
        if i.duplicate { return .init(delivery: .silent, reason: .duplicate) }
        if let deadline = i.deadline, deadline <= i.now { return .init(delivery: .silent, reason: .expired) }
        if i.requested { return .init(delivery: .silent, reason: .requested) }
        let left = i.deadline?.timeIntervalSince(i.now)
        let base = clean(i.importance) + min(max(i.affinity, -1), 1) * 0.3 + (i.kind == .decision ? 0.1 : 0)
        let score = base + boost(left)
        if i.kind == .brief { return brief(i) }
        if score < 0.3 { return .init(delivery: .silent, reason: .minor) }
        if i.level == .none { return .init(delivery: .digest, reason: .off) }

        let critical = score >= 0.95 && (clean(i.importance) >= 0.85 || (left ?? .infinity) <= 3600)
        let passes = score >= i.level.threshold
        if critical, i.interruptions.count < i.ceiling + criticalMargin, i.quietUntil == nil || i.allowUrgentInQuiet {
            return .init(delivery: .interrupt(sound: i.presence != .busy), reason: .critical)
        }
        /// The moment its date is close enough to be critical, when that comes before `date`.
        func soonest(_ date: Date?) -> Date? {
            [date, i.deadline.map { $0.addingTimeInterval(-3600) }].compactMap { $0 }.filter { $0 > i.now }.min()
        }
        if let quiet = i.quietUntil { return .init(delivery: .digest, reason: .quietHours, reconsider: passes ? soonest(quiet) : nil) }
        guard passes else { return .init(delivery: .digest, reason: .later, reconsider: rise(i, base: base)) }
        if i.presence == .busy { return .init(delivery: .digest, reason: .busy, reconsider: soonest(i.now.addingTimeInterval(30 * 60))) }
        // Back at the Mac is an event of its own, so nothing has to wake up to look.
        if i.presence == .away { return .init(delivery: .digest, reason: .away, reconsider: soonest(nil)) }
        if i.interruptions.count >= i.ceiling { return .init(delivery: .digest, reason: .ceiling, reconsider: soonest(nil)) }
        if let last = i.interruptions.last, (0..<gap).contains(i.now.timeIntervalSince(last)) { return .init(delivery: .digest, reason: .tooSoon, reconsider: soonest(last.addingTimeInterval(gap))) }
        return .init(delivery: .interrupt(sound: score >= 0.85), reason: .important)
    }

    /// The person chose its time, so it only waits for them to be free.
    private static func brief(_ i: AttentionInput) -> AttentionDecision {
        if i.level == .none { return .init(delivery: .silent, reason: .off) }
        if i.presence == .busy { return .init(delivery: .digest, reason: .busy, reconsider: i.now.addingTimeInterval(30 * 60)) }
        return .init(delivery: .interrupt(sound: false), reason: .brief)
    }
    private static let steps: [(TimeInterval, Double)] = [(3600, 0.3), (4 * 3600, 0.2), (86_400, 0.1)]
    private static func boost(_ left: TimeInterval?) -> Double { left.flatMap { left in steps.first { left <= $0.0 }?.1 } ?? 0 }
    /// When the date alone will make it worth an interruption.
    private static func rise(_ i: AttentionInput, base: Double) -> Date? {
        guard let deadline = i.deadline else { return nil }
        return steps.reversed().first { base + $0.1 >= i.level.threshold && deadline.addingTimeInterval(-$0.0) > i.now }.map { deadline.addingTimeInterval(-$0.0) }
    }
    private static func clean(_ value: Double) -> Double { value.isFinite ? min(max(value, 0), 1) : 0 }
}
