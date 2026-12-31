import AsterKit
import Foundation

/// Hours without interruptions, on the person's clock. `start` after `end` crosses midnight.
public struct QuietHours: Sendable, Codable, Hashable {
    /// Minutes of the day.
    public var start: Int
    public var end: Int
    /// Something critical (a flight in one hour) may still interrupt.
    public var allowUrgent: Bool
    public init(start: Int = 22 * 60, end: Int = 8 * 60, allowUrgent: Bool = true) { self.start = start; self.end = end; self.allowUrgent = allowUrgent }

    /// When the current quiet stretch ends; nil outside it.
    func end(at date: Date, zone: TimeZone) -> Date? {
        guard start != end else { return nil }
        let civil = CivilTime(zone), m = civil.moment(date)
        let quiet = start < end ? start..<end ~= m.minute : m.minute >= start || m.minute < end
        return quiet ? civil.date(day: start > end && m.minute >= start ? m.day + 1 : m.day, minute: end) : nil
    }
}

public enum NotificationLevel: String, Sendable, Codable, Hashable, CaseIterable {
    /// Never a notification: everything waits in Lumi's feed.
    case none
    /// Only what cannot wait.
    case essential
    case balanced
    /// Anything of some interest.
    case all
    var threshold: Double { switch self { case .none: .infinity; case .essential: 0.85; case .balanced: 0.65; case .all: 0.4 } }
    var dailyCeiling: Int { switch self { case .none: 0; case .essential: 3; case .balanced: 6; case .all: 15 } }
}

/// A kind of outside action the person can set a rule for.
public enum LumiActionKind: String, Sendable, Codable, Hashable, CaseIterable { case mail, calendar, reminders, files, web, purchases, mac, other }

public struct BriefTime: Sendable, Codable, Hashable {
    /// Minutes of the day, on the person's clock.
    public var minute: Int
    /// 1 = Sunday … 7 = Saturday; empty is every day.
    public var weekdays: Set<Int>
    public init(minute: Int, weekdays: Set<Int> = []) { self.minute = minute; self.weekdays = weekdays }
}

/// How the person wants Lumi to be. Kept in the workspace under `key`.
public struct LumiPreferences: Sendable, Codable, Hashable {
    public static let key = "lumi.preferences"

    public var enabled = true
    public var name = "Lumi"
    /// In the person's words: "breve y directo", "cercano, con algo de humor".
    public var tone = ""
    /// Standing rules in the person's words. They guide the model; what is enforced is `actions`.
    public var guidance = ""
    /// What to do with each kind of outside action. A missing one follows the responsibility's autonomy.
    public var actions: [LumiActionKind: ActionRule] = [:]
    public var quietHours: QuietHours? = QuietHours()
    public var notifications = NotificationLevel.balanced
    /// Interruptions a day; nil uses the level's own ceiling.
    public var maximumInterruptions: Int?
    /// US dollars; nil sets no limit here (the company's and the router's still apply).
    public var dailyBudget: Double? = 1
    public var maximumRunMinutes = 10
    /// Signals Lumi may read.
    public var signals = Set(SignalKind.allCases)
    public var morningBrief: BriefTime? = BriefTime(minute: 8 * 60)
    public var eveningBrief: BriefTime?
    /// Lumi may propose a responsibility from what the person repeats, at most once a week.
    public var suggestions = true
    public init() {}

    /// Settings written by another version keep what they have and take defaults for the rest.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self), d = LumiPreferences()
        func read<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback }
        func optional<T: Decodable>(_ key: CodingKeys, _ fallback: T?) -> T? { c.contains(key) ? (try? c.decodeIfPresent(T.self, forKey: key)) ?? nil : fallback }
        enabled = read(.enabled, d.enabled); name = read(.name, d.name); tone = read(.tone, d.tone); guidance = read(.guidance, d.guidance)
        actions = read(.actions, d.actions); quietHours = optional(.quietHours, d.quietHours); notifications = read(.notifications, d.notifications)
        maximumInterruptions = optional(.maximumInterruptions, nil); dailyBudget = optional(.dailyBudget, d.dailyBudget)
        maximumRunMinutes = min(max(read(.maximumRunMinutes, d.maximumRunMinutes), 1), 120); signals = read(.signals, d.signals)
        morningBrief = optional(.morningBrief, d.morningBrief); eveningBrief = optional(.eveningBrief, nil); suggestions = read(.suggestions, d.suggestions)
    }
    /// Written in full, so that "no quiet hours" is not read back as "never chosen".
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled); try c.encode(name, forKey: .name); try c.encode(tone, forKey: .tone); try c.encode(guidance, forKey: .guidance)
        try c.encode(actions, forKey: .actions); try c.encode(quietHours, forKey: .quietHours); try c.encode(notifications, forKey: .notifications)
        try c.encode(maximumInterruptions, forKey: .maximumInterruptions); try c.encode(dailyBudget, forKey: .dailyBudget)
        try c.encode(maximumRunMinutes, forKey: .maximumRunMinutes); try c.encode(signals, forKey: .signals)
        try c.encode(morningBrief, forKey: .morningBrief); try c.encode(eveningBrief, forKey: .eveningBrief); try c.encode(suggestions, forKey: .suggestions)
    }
    private enum CodingKeys: String, CodingKey {
        case enabled, name, tone, guidance, actions, quietHours, notifications, maximumInterruptions, dailyBudget, maximumRunMinutes, signals, morningBrief, eveningBrief, suggestions
    }

    var ceiling: Int { max(0, maximumInterruptions ?? notifications.dailyCeiling) }
}
