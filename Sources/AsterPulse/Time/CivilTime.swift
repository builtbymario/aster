import Foundation

/// Wall-clock arithmetic in a time zone without `Calendar`: the same answer on every platform, and
/// cheap enough to plan hundreds of responsibilities at once.
struct CivilTime: Sendable {
    /// Days are numbers since 1970-01-01, so adding a day never meets a clock change.
    struct Moment: Sendable, Hashable { var day: Int; var minute: Int }

    let zone: TimeZone
    init(_ zone: TimeZone) { self.zone = zone }

    func moment(_ date: Date) -> Moment {
        let local = date.timeIntervalSince1970 + Double(zone.secondsFromGMT(for: date))
        let day = (local / 86_400).rounded(.down)
        return Moment(day: Int(day), minute: Int((local - day * 86_400) / 60))
    }

    /// The first instant with this wall-clock time. A time skipped by the clocks moves forward by the
    /// gap, and one that happens twice is the first of the two. Minutes past 1439 fall on later days.
    func date(day: Int, minute: Int) -> Date {
        let wall = Double(day) * 86_400 + Double(minute) * 60
        let guess = wall - offset(wall)
        let before = offset(guess - 43_200), after = offset(guess + 43_200)
        if before == after || offset(wall - before) == before { return Date(timeIntervalSince1970: wall - before) }
        if offset(wall - after) == after { return Date(timeIntervalSince1970: wall - after) }
        return Date(timeIntervalSince1970: wall - before)
    }
    private func offset(_ instant: Double) -> Double { Double(zone.secondsFromGMT(for: Date(timeIntervalSince1970: instant))) }

    func startOfDay(_ date: Date, adding days: Int = 0) -> Date { self.date(day: moment(date).day + days, minute: 0) }
    /// "2027-03-28", in this zone.
    func key(_ date: Date) -> String {
        let (y, m, d) = Self.civil(moment(date).day)
        return String(y) + (m < 10 ? "-0" : "-") + String(m) + (d < 10 ? "-0" : "-") + String(d)
    }
    /// "09:05".
    static func clock(_ minute: Int) -> String {
        let m = ((minute % 1440) + 1440) % 1440
        return (m < 600 ? "0" : "") + String(m / 60) + (m % 60 < 10 ? ":0" : ":") + String(m % 60)
    }

    // MARK: The calendar (proleptic Gregorian, from Howard Hinnant's public-domain algorithms)

    /// 1 = Sunday … 7 = Saturday.
    static func weekday(_ day: Int) -> Int { ((day + 4) % 7 + 7) % 7 + 1 }

    static func civil(_ day: Int) -> (year: Int, month: Int, day: Int) {
        let z = day + 719_468, era = (z >= 0 ? z : z - 146_096) / 146_097, doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365, doy = doe - (365 * yoe + yoe / 4 - yoe / 100), mp = (5 * doy + 2) / 153
        let month = mp < 10 ? mp + 3 : mp - 9
        return (yoe + era * 400 + (month <= 2 ? 1 : 0), month, doy - (153 * mp + 2) / 5 + 1)
    }
    static func day(year: Int, month: Int, day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year, era = (y >= 0 ? y : y - 399) / 400, yoe = y - era * 400
        let doy = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
        return era * 146_097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719_468
    }
    static func daysIn(year: Int, month: Int) -> Int {
        [31, year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1]
    }
    /// Moves a day by whole months; the 31st becomes the last day of a shorter month.
    static func adding(months: Int, to day: Int) -> Int {
        let c = civil(day), index = c.year * 12 + c.month - 1 + months
        let year = index >= 0 ? index / 12 : (index - 11) / 12, month = index - year * 12 + 1
        return Self.day(year: year, month: month, day: min(c.day, daysIn(year: year, month: month)))
    }
}
