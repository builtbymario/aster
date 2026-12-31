import AsterKit
import Foundation
import Testing
@testable import AsterPulse

@Suite struct TimeTests {
    private func every(_ hour: Int, _ minute: Int, _ zone: TimeZone, days: Set<Int> = [], scope: ResponsibilityScope? = nil, ends: Date? = nil) -> Responsibility {
        Responsibility(title: "x", brief: "x", trigger: .schedule(hour: hour, minute: minute, weekdays: days, timeZone: zone.identifier), created: at("2027-01-01T00:00"), ends: ends, scope: scope)
    }
    private func run(_ r: Responsibility, from: Date, count: Int, zone: TimeZone) -> [String] {
        var date = from, out: [String] = []
        while out.count < count, let next = Cadence.next(r, after: date, anchor: date, zone: zone) { out.append(local(next, zone)); date = next }
        return out
    }

    @Test func civilTimeAgreesWithFoundation() {
        for zone in [madrid, boise, TimeZone(identifier: "Asia/Kolkata")!, TimeZone(identifier: "Australia/Lord_Howe")!, TimeZone(identifier: "UTC")!] {
            var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
            let civil = CivilTime(zone)
            for step in 0..<2000 {
                let date = Date(timeIntervalSince1970: 1_700_000_000 + Double(step) * 50_000), m = civil.moment(date), c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .weekday], from: date), d = CivilTime.civil(m.day)
                #expect(d.year == c.year && d.month == c.month && d.day == c.day && m.minute == c.hour! * 60 + c.minute! && CivilTime.weekday(m.day) == c.weekday)
                #expect(CivilTime.day(year: d.year, month: d.month, day: d.day) == m.day)
                #expect(civil.moment(civil.date(day: m.day, minute: m.minute)) == m)
            }
        }
    }

    @Test func clocksForwardAndBackRunOncePerDay() {
        // Madrid: 28 March 2027 skips 2:00–3:00; 31 October repeats it.
        #expect(run(every(2, 30, madrid), from: at("2027-03-26T12:00"), count: 4, zone: madrid) == ["2027-03-27T02:30", "2027-03-28T03:30", "2027-03-29T02:30", "2027-03-30T02:30"])
        #expect(run(every(2, 30, madrid), from: at("2027-10-30T00:00"), count: 3, zone: madrid) == ["2027-10-30T02:30", "2027-10-31T02:30", "2027-11-01T02:30"])
        // Boise: 14 March and 7 November.
        #expect(run(every(2, 30, boise), from: at("2027-03-13T00:00", boise), count: 3, zone: boise) == ["2027-03-13T02:30", "2027-03-14T03:30", "2027-03-15T02:30"])
        #expect(run(every(1, 30, boise), from: at("2027-11-06T00:00", boise), count: 3, zone: boise) == ["2027-11-06T01:30", "2027-11-07T01:30", "2027-11-08T01:30"])
        // The hour on the clock does not move, so real days last 23 and 25 hours.
        let nine = every(9, 0, madrid), before = Cadence.next(nine, after: at("2027-03-27T08:00"), zone: madrid)!, after = Cadence.next(nine, after: before, zone: madrid)!
        #expect(after.timeIntervalSince(before) == 23 * 3600)
    }

    @Test func aFixedZoneDoesNotFollowTheTraveller() {
        let next = Cadence.next(every(9, 0, madrid), after: at("2027-06-01T00:00", boise), zone: boise)
        #expect(local(next, madrid) == "2027-06-01T09:00" || local(next, madrid) == "2027-06-02T09:00")
        #expect(local(next, boise).hasSuffix("01:00"))
    }

    @Test func monthEndsAndRareDays() {
        #expect(run(every(9, 0, madrid, scope: .init(monthDays: [31])), from: at("2027-01-30T00:00"), count: 4, zone: madrid) == ["2027-01-31T09:00", "2027-02-28T09:00", "2027-03-31T09:00", "2027-04-30T09:00"])
        #expect(run(every(9, 0, madrid, scope: .init(monthDays: [-1])), from: at("2028-02-01T00:00"), count: 2, zone: madrid) == ["2028-02-29T09:00", "2028-03-31T09:00"])
        #expect(run(every(9, 0, madrid, days: [6], scope: .init(monthDays: [13])), from: at("2027-01-01T00:00"), count: 1, zone: madrid) == ["2027-08-13T09:00"])
        #expect(CivilTime.civil(CivilTime.adding(months: 1, to: CivilTime.day(year: 2027, month: 1, day: 31))) == (2027, 2, 28))
        #expect(CivilTime.civil(CivilTime.adding(months: -2, to: CivilTime.day(year: 2027, month: 1, day: 5))) == (2026, 11, 5))
    }

    @Test func endDatesAreTheLastDayItRuns() {
        let r = every(9, 0, madrid, ends: at("2027-01-03"))
        #expect(run(r, from: at("2027-01-01T00:00"), count: 9, zone: madrid) == ["2027-01-01T09:00", "2027-01-02T09:00", "2027-01-03T09:00"])
    }

    @Test func intervalsDoNotDriftAndKeepTheHourAcrossDST() {
        var r = Responsibility(title: "x", brief: "x", trigger: .interval(7200), created: at("2027-01-01T10:00"))
        // Planned at 12:00, ran at 12:07 or three days later: the grid stays on even hours.
        #expect(local(Cadence.next(r, after: at("2027-01-01T12:07"), anchor: at("2027-01-01T12:00"), zone: madrid)) == "2027-01-01T14:00")
        #expect(local(Cadence.next(r, after: at("2027-01-04T13:10"), anchor: at("2027-01-01T12:00"), zone: madrid)) == "2027-01-04T14:00")
        r.trigger = .interval(2 * 86_400)
        #expect(local(Cadence.next(r, after: at("2027-03-27T09:00"), anchor: at("2027-03-27T09:00"), zone: madrid)) == "2027-03-29T09:00")
        r.trigger = .interval(7200); r.scope = .init(from: 540, to: 1080, weekdays: [2, 3, 4, 5, 6])
        #expect(run(r, from: at("2027-02-12T16:00"), count: 3, zone: madrid) == ["2027-02-12T17:00", "2027-02-15T09:00", "2027-02-15T11:00"])
        r.scope = .init(from: 22 * 60, to: 120)
        #expect(run(r, from: at("2027-02-12T21:00"), count: 4, zone: madrid) == ["2027-02-12T22:00", "2027-02-13T00:00", "2027-02-13T02:00", "2027-02-13T22:00"])
        r.trigger = .interval(1); r.scope = nil
        #expect(Cadence.next(r, after: r.created, anchor: r.created, zone: madrid) == r.created.addingTimeInterval(300))
        r.trigger = .interval(.nan)
        #expect(Cadence.next(r, after: r.created, zone: madrid) != nil)
    }

    @Test func adaptiveLengthensWhenQuietAndShortensWithNewsOrDates() {
        let now = at("2027-01-01T10:00"), low = 900.0, high = 86_400.0
        var interval = Cadence.start(low, high), quiet: [Double] = []
        for _ in 0..<12 { interval = Cadence.adapt(interval, low: low, high: high, outcome: .quiet, now: now); quiet.append(interval) }
        #expect(quiet == quiet.sorted() && quiet.last == high)
        #expect((low..<7200).contains(Cadence.adapt(7200, low: low, high: high, outcome: .news, now: now)))
        #expect((7200.1..<10_800).contains(Cadence.adapt(7200, low: low, high: high, outcome: .minor, now: now)))
        #expect(Cadence.adapt(7200, low: low, high: high, outcome: .quiet, nearest: now.addingTimeInterval(7200), now: now) == 1800)
        #expect(Cadence.adapt(7200, low: low, high: high, outcome: .quiet, nearest: now.addingTimeInterval(60), now: now) == low)
        #expect(Cadence.adapt(7200, low: low, high: high, outcome: .quiet, hint: 1e12, now: now) == high)
        #expect(Cadence.bounds(100, 50) == 300...300)
    }

    // MARK: Planner

    @Test func batteryHeatQuietHoursAndCallsDelayOnlyWhatCanWait() {
        let planned = at("2027-01-01T12:00"), quiet = QuietHours()
        var flexible = Responsibility(title: "x", brief: "x", trigger: .adaptive(minimum: 3600, maximum: 86_400), created: planned, nextRun: planned)
        var fixed = every(12, 0, madrid); fixed.nextRun = planned
        func wake(_ r: Responsibility, _ power: PowerState = .init(), _ presence: Presence = .active) -> String { local(Planner(zone: madrid, power: power, presence: presence, quiet: quiet).wake(r, pending: nil)?.date) }
        #expect(wake(flexible) == "2027-01-01T12:00"); #expect(wake(fixed) == "2027-01-01T12:00")
        #expect(wake(flexible, .init(lowPower: true)) == "2027-01-01T13:00"); #expect(wake(fixed, .init(lowPower: true)) == "2027-01-01T12:00")
        #expect(wake(flexible, .init(constrained: true)) == "2027-01-01T13:00"); #expect(wake(fixed, .init(constrained: true)) == "2027-01-01T12:30")
        #expect(wake(flexible, .init(), .busy) == "2027-01-01T12:30"); #expect(wake(fixed, .init(), .busy) == "2027-01-01T12:00")
        flexible.nextRun = at("2027-01-01T23:30"); #expect(wake(flexible) == "2027-01-02T08:00")
        fixed.nextRun = at("2027-01-02T03:00"); #expect(wake(fixed) == "2027-01-02T03:00")
        flexible.enabled = false; #expect(wake(flexible) == "nil")
    }

    @Test func signalsAreDebouncedAndSpaced() {
        let now = at("2027-01-01T12:00"), planner = Planner(zone: madrid, quiet: QuietHours())
        var r = Responsibility(title: "x", brief: "x", trigger: .signal([.mail]), created: now)
        #expect(planner.wake(r, pending: nil) == nil)
        #expect(planner.wake(r, pending: .init(first: now, last: now))?.date == now.addingTimeInterval(20))
        // A steady stream does not postpone it for ever.
        #expect(planner.wake(r, pending: .init(first: now, last: now.addingTimeInterval(600)))?.date == now.addingTimeInterval(120))
        r.lastRun = now.addingTimeInterval(-60)
        #expect(planner.wake(r, pending: .init(first: now, last: now))?.date == now.addingTimeInterval(240))
    }

    @Test func theAlarmIsTheEarliestAndNoLaterThanAnybodyAllows() {
        let now = at("2027-01-01T12:00")
        let alarm = Planner.alarm([Wake(date: now.addingTimeInterval(100), tolerance: 900), Wake(date: now.addingTimeInterval(200), tolerance: 30), Wake(date: now.addingTimeInterval(5000), tolerance: 0)])
        #expect(alarm == Wake(date: now.addingTimeInterval(100), tolerance: 130)); #expect(Planner.alarm([]) == nil)
    }

    @Test func quietHoursAcrossMidnightAndDST() {
        let quiet = QuietHours(start: 22 * 60, end: 8 * 60)
        #expect(local(quiet.end(at: at("2027-03-27T23:00"), zone: madrid)) == "2027-03-28T08:00"); #expect(local(quiet.end(at: at("2027-03-28T01:00"), zone: madrid)) == "2027-03-28T08:00")
        #expect(quiet.end(at: at("2027-03-28T08:00"), zone: madrid) == nil); #expect(quiet.end(at: at("2027-03-28T21:59"), zone: madrid) == nil)
        #expect(QuietHours(start: 60, end: 60).end(at: at("2027-03-28T01:00"), zone: madrid) == nil)
    }
}
