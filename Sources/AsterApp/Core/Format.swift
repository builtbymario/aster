import AsterKit
import Foundation

/// Numbers, times and sizes as the person reads them, in the language of the interface.
nonisolated enum Format {
    static var locale: Locale {
        let language = Localization.language
        // The person's own region (separators, 24 h) when it goes with the language.
        return Locale.current.language.languageCode?.identifier == language ? .current : Locale(identifier: language == "es" ? "es_ES" : "en_US")
    }
    /// US dollars, with as many decimals as they need.
    static func money(_ value: Double) -> String {
        if value > 0, value < 0.01 { return "< " + dollars(0.01, digits: 2) }
        return dollars(value, digits: value < 100 ? 2 : 0)
    }
    /// "3 $" for a price per million tokens.
    static func price(_ value: Double) -> String { dollars(value, digits: value.rounded() == value ? 0 : 2) }
    /// "3 $" in Spanish, "$3" in English.
    private static func dollars(_ value: Double, digits: Int) -> String {
        let amount = number(value, digits: digits)
        return Localization.language == "es" ? amount + " $" : "$" + amount
    }
    static func number(_ value: Double, digits: Int) -> String { value.formatted(.number.precision(.fractionLength(digits)).locale(locale)) }
    /// "0,4 s", "12 s", "1 min 32 s"
    static func duration(milliseconds: Double) -> String {
        let seconds = max(0, milliseconds / 1000)
        if seconds < 10 { return number(seconds, digits: 1) + " s" }
        let whole = Int(seconds.rounded())
        if whole < 60 { return "\(whole) s" }
        if whole < 3600 { return whole % 60 == 0 ? "\(whole / 60) min" : "\(whole / 60) min \(whole % 60) s" }
        return "\(whole / 3600) h \(whole % 3600 / 60) min"
    }
    /// "200 k", "1 M"
    static func tokens(_ count: Int) -> String {
        if count >= 1_000_000 { return number(Double(count) / 1_000_000, digits: count % 1_000_000 < 50_000 ? 0 : 1) + " M" }
        return count >= 1000 ? "\(Int((Double(count) / 1000).rounded())) k" : "\(count)"
    }
    static func bytes(_ count: Int) -> String {
        if count < 1000 { return "\(count) B" }
        let kilo = Double(count) / 1000
        return kilo < 1000 ? number(kilo, digits: 0) + " KB" : number(kilo / 1000, digits: 1) + " MB"
    }
    static func time(_ date: Date) -> String { date.formatted(Date.FormatStyle(locale: locale).hour().minute()) }
    static func day(_ date: Date) -> String { date.formatted(Date.FormatStyle(locale: locale).weekday(.wide).day().month(.wide)) }
    /// "ahora", "hace 5 min", "hace 2 h", "ayer", "12 dic"
    static func ago(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let minutes = Int(now.timeIntervalSince(date) / 60)
        if minutes < 1 { return L("ahora") }
        if minutes < 60 { return LF("hace %@ min", "\(minutes)") }
        if calendar.isDate(date, inSameDayAs: now) || minutes < 6 * 60 { return LF("hace %@ h", "\(minutes / 60)") }
        if let before = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: before) { return L("ayer") }
        return date.formatted(Date.FormatStyle(locale: locale).day().month(.abbreviated))
    }
    /// "a las 18:00" today, "el 3 ene" later.
    static func until(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        calendar.isDate(date, inSameDayAs: now) ? LF("a las %@", time(date)) : LF("el %@", date.formatted(Date.FormatStyle(locale: locale).day().month(.abbreviated)))
    }
}
