import Foundation

/// What narrows a responsibility: the signals that concern it and the days and hours it may wake.
/// Everything is optional; an empty scope changes nothing.
public struct ResponsibilityScope: Sendable, Codable, Hashable {
    /// What it watches. nil: adaptive and signal responsibilities watch every signal the person allows,
    /// schedules and intervals do their work each time. An empty list also means "do the work each time".
    public var signals: [SignalKind]?
    /// Only signals from (or naming) one of these people.
    public var people: [String]
    /// Only signals that mention one of these words.
    public var words: [String]
    /// Minutes of the day (0…1439) between which it may wake. `from` after `to` crosses midnight.
    public var from: Int?
    public var to: Int?
    /// 1 = Sunday … 7 = Saturday; empty is every day.
    public var weekdays: Set<Int>
    /// Days of the month: 1…31, or from the end: -1 is the last day. A day the month does not have is
    /// its last one. With `weekdays` too, both must match ("the first Monday" is Monday within 1…7).
    public var monthDays: Set<Int>
    /// More times of the day, in minutes, for a schedule that runs several times.
    public var moreTimes: Set<Int>
    /// For intervals and hours; nil follows the person's current time zone.
    public var timeZone: String?
    public init(signals: [SignalKind]? = nil, people: [String] = [], words: [String] = [], from: Int? = nil, to: Int? = nil,
                weekdays: Set<Int> = [], monthDays: Set<Int> = [], moreTimes: Set<Int> = [], timeZone: String? = nil) {
        self.signals = signals; self.people = people; self.words = words; self.from = from; self.to = to
        self.weekdays = weekdays; self.monthDays = monthDays; self.moreTimes = moreTimes; self.timeZone = timeZone
    }
    public var isEmpty: Bool { self == ResponsibilityScope() }
}
