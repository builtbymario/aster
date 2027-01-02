import AsterKit
import Foundation

/// Dates as the tools read and write them: ISO 8601, with or without time and offset.
enum DateText {
    static func calendar(_ zone: TimeZone) -> Calendar { var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone; return calendar }

    static func zone(_ identifier: String?) throws -> TimeZone {
        guard let identifier else { return .current }
        if let zone = TimeZone(identifier: identifier) { return zone }
        throw AsterError(.invalidInput, LF("No conozco la zona horaria «%@». Usa un nombre como Europe/Madrid.", identifier))
    }

    /// "2026-03-14", "2026-03-14T10:30", "2026-03-14 10:30:00Z" or with an offset. Without one, the zone decides.
    static func parse(_ text: String, in zone: TimeZone) throws -> Date {
        let failure = AsterError(.invalidInput, LF("«%@» no es una fecha válida. Usa AAAA-MM-DD o AAAA-MM-DDTHH:MM.", text))
        var rest = Substring(text.trimmingCharacters(in: .whitespaces))
        func digits(_ count: Int) -> Int? {
            let piece = rest.prefix(count)
            guard piece.count == count, piece.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            rest = rest.dropFirst(count); return Int(piece)
        }
        func skip(_ options: String) -> Bool { if let first = rest.first, options.contains(first) { rest = rest.dropFirst(); return true }; return false }
        guard let year = digits(4), skip("-"), let month = digits(2), skip("-"), let day = digits(2) else { throw failure }
        var parts = DateComponents(year: year, month: month, day: day, hour: 0, minute: 0, second: 0)
        var calendar = calendar(zone)
        if skip("T ") {
            guard let hour = digits(2), skip(":"), let minute = digits(2), hour < 24, minute < 60 else { throw failure }
            parts.hour = hour; parts.minute = minute
            if skip(":") { guard let second = digits(2), second < 60 else { throw failure }; parts.second = second }
            if skip(".") { rest = rest.drop { $0.isNumber } }
            if skip("Zz") { calendar.timeZone = .gmt }
            else if let sign = rest.first, sign == "+" || sign == "-" {
                rest = rest.dropFirst()
                guard let hours = digits(2) else { throw failure }
                _ = skip(":")
                let minutes = digits(2) ?? 0
                guard let offset = TimeZone(secondsFromGMT: (hours * 3600 + minutes * 60) * (sign == "-" ? -1 : 1)) else { throw failure }
                calendar.timeZone = offset
            }
        }
        guard rest.isEmpty, let date = calendar.date(from: parts) else { throw failure }
        // Calendar accepts 31 February and moves it to March: refuse instead of answering another day.
        let back = calendar.dateComponents([.year, .month, .day], from: date)
        guard back.year == year, back.month == month, back.day == day else { throw failure }
        return date
    }

    static func day(_ date: Date, in zone: TimeZone) -> String {
        let parts = calendar(zone).dateComponents([.year, .month, .day], from: date)
        return "\(pad(parts.year ?? 0, 4))-\(pad(parts.month ?? 0))-\(pad(parts.day ?? 0))"
    }
    static func minute(_ date: Date, in zone: TimeZone) -> String {
        let parts = calendar(zone).dateComponents([.hour, .minute], from: date)
        return day(date, in: zone) + " \(pad(parts.hour ?? 0)):\(pad(parts.minute ?? 0))"
    }
    static func full(_ date: Date, in zone: TimeZone) -> String {
        let offset = zone.secondsFromGMT(for: date), size = abs(offset)
        let second = calendar(zone).component(.second, from: date)
        return minute(date, in: zone).replacingOccurrences(of: " ", with: "T") + ":\(pad(second))" + (offset == 0 ? "Z" : "\(offset < 0 ? "-" : "+")\(pad(size / 3600)):\(pad(size / 60 % 60))")
    }
    static func pad(_ value: Int, _ width: Int = 2) -> String { let text = "\(value)"; return String(repeating: "0", count: max(0, width - text.count)) + text }
}
