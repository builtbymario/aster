import AsterKit
import Foundation

/// A signal that changed and has not been looked at yet.
struct PendingSignal: Sendable, Hashable {
    var first: Date
    var last: Date
    mutating func again(_ now: Date) { last = now }
}

/// One moment to wake up, and how late the system may be to group it with other work.
struct Wake: Sendable, Hashable {
    var date: Date
    var tolerance: TimeInterval
    /// It may also run a little early when something else already woke the Mac.
    var flexible = false
}

/// When each responsibility should really wake, given the Mac and the person now. Pure.
struct Planner: Sendable {
    var zone: TimeZone
    var power = PowerState()
    var presence = Presence.active
    var quiet: QuietHours?

    static let debounce: TimeInterval = 20, longestDebounce: TimeInterval = 120, signalGap: TimeInterval = 300

    func wake(_ r: Responsibility, pending: PendingSignal?) -> Wake? {
        guard r.enabled else { return nil }
        let saving = power.lowPower || power.constrained
        switch r.trigger {
        case .signal:
            guard let pending else { return nil }
            var date = settled(pending)
            let quietEnd = quiet?.end(at: date, zone: zone), calm = saving || quietEnd != nil
            if let last = r.lastRun { date = max(date, last.addingTimeInterval(calm ? 900 : Self.signalGap)) }
            if saving { date = max(date, pending.first.addingTimeInterval(900)) }
            if let quietEnd, quiet?.allowUrgent == false { date = max(date, quietEnd) }
            return Cadence.inside(date, r.scope, civil: CivilTime(own(r))).map { Wake(date: $0, tolerance: calm ? 60 : 5) }
        case .schedule:
            // The person chose the time: only a hot Mac moves it, and not for long.
            return r.nextRun.map { Wake(date: power.constrained ? $0.addingTimeInterval(1800) : $0, tolerance: 30) }
        case .interval(let step): return r.nextRun.map { flexible($0, step: step) }
        case .adaptive(let low, _):
            guard var date = r.nextRun else { return nil }
            if let pending, let last = r.lastRun { date = min(date, max(settled(pending), last.addingTimeInterval(max(low, Self.signalGap, date.timeIntervalSince(last) / 2)))) }
            return flexible(date, step: max(low, r.lastRun.map { date.timeIntervalSince($0) } ?? low))
        }
    }

    private func settled(_ p: PendingSignal) -> Date { min(p.last.addingTimeInterval(Self.debounce), p.first.addingTimeInterval(Self.longestDebounce)) }
    private func own(_ r: Responsibility) -> TimeZone { r.scope?.timeZone.flatMap(TimeZone.init(identifier:)) ?? zone }

    /// Work without a fixed time waits for a better moment, up to a limit so it is never forgotten.
    private func flexible(_ planned: Date, step: TimeInterval) -> Wake {
        var date = planned
        if power.constrained { date = planned.addingTimeInterval(min(2 * 3600, step)) }
        else if power.lowPower { date = planned.addingTimeInterval(min(4 * 3600, step)) }
        else if presence == .busy { date = planned.addingTimeInterval(min(1800, step)) }
        if let end = quiet?.end(at: date, zone: zone) { date = end }
        let share = power.onBattery ? 0.2 : 0.1
        return Wake(date: date, tolerance: min(max(step * share, 30), 900), flexible: true)
    }

    /// One alarm for everything: the earliest wake, as late as no other one minds.
    static func alarm(_ wakes: some Sequence<Wake>) -> Wake? {
        var first: Wake?, limit = Date.distantFuture
        for wake in wakes {
            if first.map({ wake.date < $0.date }) ?? true { first = wake }
            limit = min(limit, wake.date.addingTimeInterval(wake.tolerance))
        }
        return first.map { Wake(date: $0.date, tolerance: max(0, limit.timeIntervalSince($0.date))) }
    }
}
