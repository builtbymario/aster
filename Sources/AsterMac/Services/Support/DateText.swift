import AsterKit
import Foundation

/// Dates as a model writes and reads them: ISO 8601 in the person's own time zone.
enum DateText {
    /// "2026-12-31", "2026-12-31T10:00", with seconds, and with "Z" or an offset. Without an offset it is local time.
    static func parse(_ text: String, calendar: Calendar = .current) -> (date: Date, hasTime: Bool)? {
        guard let match = text.trimmingCharacters(in: .whitespaces).wholeMatch(of: pattern) else { return nil }
        guard let year = Int(match.1), let month = Int(match.2), let day = Int(match.3) else { return nil }
        var parts = DateComponents(year: year, month: month, day: day)
        guard let hour = match.4.flatMap({ Int($0) }), let minute = match.5.flatMap({ Int($0) }) else {
            return exact(parts, calendar).map { ($0, false) }
        }
        parts.hour = hour; parts.minute = minute; parts.second = match.6.flatMap { Int($0) } ?? 0
        var calendar = calendar
        if let zone = match.7 {
            guard let offset = offset(String(zone)), let zone = TimeZone(secondsFromGMT: offset) else { return nil }
            calendar.timeZone = zone
        }
        return exact(parts, calendar).map { ($0, true) }
    }
    static func text(_ date: Date, allDay: Bool = false, zone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        let p = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let day = padded(p.year, 4) + "-" + padded(p.month) + "-" + padded(p.day)
        if allDay { return day }
        let offset = zone.secondsFromGMT(for: date), minutes = abs(offset) / 60
        return day + "T" + padded(p.hour) + ":" + padded(p.minute) + (offset == 0 ? "Z" : (offset < 0 ? "-" : "+") + padded(minutes / 60) + ":" + padded(minutes % 60))
    }
    /// For cards and approvals: "jue, 31 dic, 10:00".
    static func readable(_ date: Date, allDay: Bool = false) -> String {
        let locale = Locale(identifier: Localization.language)
        let day = Date.FormatStyle(locale: locale).weekday(.abbreviated).day().month(.abbreviated)
        return date.formatted(allDay ? day : day.hour().minute())
    }

    nonisolated(unsafe) private static let pattern = /(\d{4})-(\d{2})-(\d{2})(?:[T ](\d{2}):(\d{2})(?::(\d{2})(?:\.\d+)?)?\s*(Z|[+-]\d{2}:?\d{2})?)?/
    private static func padded(_ value: Int?, _ width: Int = 2) -> String {
        let digits = String(value ?? 0)
        return String(repeating: "0", count: max(0, width - digits.count)) + digits
    }
    private static func offset(_ zone: String) -> Int? {
        if zone == "Z" { return 0 }
        let digits = zone.filter(\.isNumber)
        guard digits.count == 4, let hours = Int(digits.prefix(2)), let minutes = Int(digits.suffix(2)), hours <= 14, minutes < 60 else { return nil }
        return (zone.hasPrefix("-") ? -1 : 1) * (hours * 3600 + minutes * 60)
    }
    /// Refuses 30 February instead of turning it into March.
    private static func exact(_ parts: DateComponents, _ source: Calendar) -> Date? {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = source.timeZone
        guard let date = calendar.date(from: parts) else { return nil }
        let back = calendar.dateComponents([.year, .month, .day], from: date)
        guard back.year == parts.year, back.month == parts.month, back.day == parts.day, (parts.hour ?? 0) < 24, (parts.minute ?? 0) < 60, (parts.second ?? 0) < 61 else { return nil }
        return date
    }
}
