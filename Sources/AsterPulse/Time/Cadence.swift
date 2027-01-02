import AsterKit
import Foundation

/// When a responsibility wakes next. Pure: everything it needs comes in.
enum Cadence {
    /// Nothing wakes more often than this, whatever was asked.
    static let shortest: TimeInterval = 300

    /// The next wake-up strictly after `after`, or nil when it has none (a signal, or it has ended).
    /// `anchor` is the planned time of the last run, so an interval does not drift with late runs.
    static func next(_ r: Responsibility, after: Date, anchor: Date? = nil, adaptive: TimeInterval? = nil, zone: TimeZone) -> Date? {
        let own = r.scope?.timeZone.flatMap(TimeZone.init(identifier:)) ?? zone
        let date: Date?
        switch r.trigger {
        case .schedule(let hour, let minute, let weekdays, let name):
            let civil = CivilTime(TimeZone(identifier: name) ?? own)
            let times = Set([hour * 60 + minute]).union(r.scope?.moreTimes ?? []).filter { 0..<1440 ~= $0 }.sorted()
            date = firstTime(times, after: after, civil: civil) { weekdays.isEmpty || weekdays.contains(CivilTime.weekday($0)) ? allows($0, r.scope) : false }
        case .interval(let step): date = interval(max(shortest, step.isFinite ? step : 86_400), r, after: after, anchor: anchor ?? r.created, civil: CivilTime(own))
        case .adaptive(let low, let high):
            let bounds = bounds(low, high)
            date = inside(after.addingTimeInterval(min(max(adaptive ?? start(low, high), bounds.lowerBound), bounds.upperBound)), r.scope, civil: CivilTime(own))
        case .signal: date = nil
        }
        guard let date, r.ends.map({ date <= $0 }) ?? true else { return nil }
        return date
    }

    // MARK: Adaptive

    enum Outcome: Sendable { case quiet, minor, news }

    static func bounds(_ low: TimeInterval, _ high: TimeInterval) -> ClosedRange<TimeInterval> {
        let low = max(shortest, low.isFinite ? low : shortest)
        return low...max(low, high.isFinite ? high : low)
    }
    /// Between the bounds in proportion, not in the middle: 15 min and 24 h start at about 2.5 h.
    static func start(_ low: TimeInterval, _ high: TimeInterval) -> TimeInterval { let b = bounds(low, high); return (b.lowerBound * b.upperBound).squareRoot() }

    /// Quiet results lengthen the interval, news shortens it, and a date that gets close shortens it more.
    /// A look that found nothing worth telling cost a model call, so it lengthens too: in a steady stream of mail
    /// the interval settles where about four looks in ten are useful, instead of falling to the minimum.
    static func adapt(_ current: TimeInterval?, low: TimeInterval, high: TimeInterval, outcome: Outcome, hint: TimeInterval? = nil, nearest: Date? = nil, now: Date, saving: Bool = false) -> TimeInterval {
        let b = bounds(low, high)
        var next = (current ?? start(low, high)) * (outcome == .quiet ? 1.5 : outcome == .minor ? 1.3 : 0.7)
        if let hint, hint > 0, hint.isFinite { next = hint }
        if saving { next *= 1.5 }
        if let left = nearest?.timeIntervalSince(now), left > 0 { next = min(next, left / 4) }
        return min(max(next, b.lowerBound), b.upperBound)
    }

    // MARK: Days and hours

    static func allows(_ day: Int, _ scope: ResponsibilityScope?) -> Bool {
        guard let scope else { return true }
        if !scope.weekdays.isEmpty, !scope.weekdays.contains(CivilTime.weekday(day)) { return false }
        if scope.monthDays.isEmpty { return true }
        let c = CivilTime.civil(day), length = CivilTime.daysIn(year: c.year, month: c.month)
        return scope.monthDays.contains { $0 > 0 ? min($0, length) == c.day : max(1, length + 1 + $0) == c.day }
    }

    /// Two years cover any real rule ("Friday the 13th"); one that never matches has no next time.
    private static let horizon = 800

    private static func firstTime(_ times: [Int], after: Date, civil: CivilTime, allowed: (Int) -> Bool) -> Date? {
        let today = civil.moment(after).day
        for day in today - 1...today + horizon where allowed(day) {
            for time in times { let date = civil.date(day: day, minute: time); if date > after { return date } }
        }
        return nil
    }

    private static func interval(_ step: TimeInterval, _ r: Responsibility, after: Date, anchor: Date, civil: CivilTime) -> Date? {
        let days = Int(step / 86_400)
        if step.truncatingRemainder(dividingBy: 86_400) == 0 {
            // Whole days keep the hour when the clocks change.
            let start = civil.moment(anchor), now = civil.moment(after).day
            var day = start.day + max(0, (now - start.day) / days) * days
            for _ in 0..<horizon {
                let date = civil.date(day: day, minute: start.minute)
                if date > after, allows(day, r.scope) { return date }
                day += days
            }
            return nil
        }
        if let from = r.scope?.from, let to = r.scope?.to {
            // Within hours the grid starts again every day at the first one: 9, 11, 13…
            let end = to >= from ? to : to + 1440, minutes = max(5, Int(step / 60))
            return firstTime(Array(stride(from: from, through: end, by: minutes)), after: after, civil: civil) { allows($0, r.scope) }
        }
        let missed = max(0, (after.timeIntervalSince(anchor) / step).rounded(.down))
        return inside(anchor.addingTimeInterval((missed + 1) * step), r.scope, civil: civil)
    }

    /// The date itself, or the start of the next allowed stretch.
    static func inside(_ date: Date, _ scope: ResponsibilityScope?, civil: CivilTime) -> Date? {
        guard let scope, scope.from != nil || !scope.weekdays.isEmpty || !scope.monthDays.isEmpty else { return date }
        let from = scope.from ?? 0, to = scope.to ?? 1439, m = civil.moment(date)
        let open = from <= to ? (from...to ~= m.minute ? m.day : nil) : (m.minute >= from ? m.day : m.minute <= to ? m.day - 1 : nil)
        if let open, allows(open, scope) { return date }
        return firstTime([from], after: date, civil: civil) { allows($0, scope) }
    }
}
