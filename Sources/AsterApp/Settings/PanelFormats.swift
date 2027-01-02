import AppKit
import AsterKit
import AsterMac

/// Numbers, dates and rules as a person says them. Pure, so the tests can pin the date and the zone.
nonisolated enum PanelFormat {
    static var locale: Locale { Format.locale }

    static func percent(_ value: Double) -> String { value.formatted(.percent.precision(.fractionLength(0)).locale(locale)) }
    /// Estela's steps are quick enough to count milliseconds: "84 ms", "1,2 s".
    static func fine(milliseconds: Double) -> String {
        milliseconds < 1 ? "< 1 ms" : milliseconds < 999.5 ? "\(Int(milliseconds.rounded())) ms" : Format.duration(milliseconds: milliseconds)
    }

    static func time(_ date: Date, zone: TimeZone = .current) -> String { format(date, "HH:mm", zone) }
    /// "hoy a las 14:30", "mañana a las 8:10", "ayer…", "el lunes…" within a week, "el 3 ene…" beyond.
    static func moment(_ date: Date, now: Date = Date(), zone: TimeZone = .current) -> String {
        LF("%@ a las %@", day(date, now: now, zone: zone), time(date, zone: zone))
    }
    /// What follows "hasta": "las 14:30" today, "mañana a las 8:10" and the like later.
    static func limit(_ date: Date, now: Date = Date(), zone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        return calendar.isDate(date, inSameDayAs: now) ? LF("las %@", time(date, zone: zone)) : moment(date, now: now, zone: zone)
    }
    static func day(_ date: Date, now: Date = Date(), zone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        switch days {
        case 0: return L("hoy")
        case 1: return L("mañana")
        case -1: return L("ayer")
        case 2...6: return LF("el %@", format(date, "EEEE", zone))
        default: return LF("el %@", format(date, calendar.component(.year, from: date) == calendar.component(.year, from: now) ? "d MMM" : "d MMM yyyy", zone))
        }
    }
    private static func format(_ date: Date, _ pattern: String, _ zone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale; formatter.timeZone = zone; formatter.dateFormat = pattern
        return formatter.string(from: date)
    }

    static func minutes(_ minute: Int) -> String { String(format: "%d:%02d", minute / 60, minute % 60) }
    /// "a, b y c"
    static func list(_ items: [String]) -> String {
        guard let last = items.last, items.count > 1 else { return items.first ?? "" }
        return LF("%@ y %@", items.dropLast().joined(separator: ", "), last)
    }

    // MARK: When Lumi looks

    /// "Cada día laborable a las 8:10", "Cuando llega correo", "Lumi decide, entre 6 h y 2 días".
    static func trigger(_ trigger: Trigger) -> String {
        switch trigger {
        case .adaptive(let low, let high): LF("Lumi decide, entre %@ y %@", interval(low), interval(high))
        case .schedule(let hour, let minute, let weekdays, _): LF("%@ a las %@", days(weekdays), minutes(hour * 60 + minute))
        case .interval(let step): LF("Cada %@", interval(step))
        case .signal(let kinds): kinds.isEmpty ? L("Cuando cambie algo") : LF("Cuando %@", list(SignalKind.allCases.filter(kinds.contains).map(signal)))
        }
    }
    static func signal(_ kind: SignalKind) -> String {
        switch kind {
        case .calendar: L("cambia tu calendario")
        case .mail: L("llega correo")
        case .reminders: L("cambia un recordatorio")
        case .tasks: L("cambia una tarea")
        case .files: L("cambia un archivo")
        case .missionFinished: L("acaba una misión")
        case .web: L("cambia una web")
        }
    }
    static func interval(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int((seconds / 60).rounded()))
        if minutes < 60 { return "\(minutes) min" }
        if minutes % 1440 == 0 { return minutes == 1440 ? L("1 día") : LF("%@ días", "\(minutes / 1440)") }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }
    /// 1 = Sunday … 7 = Saturday.
    static func days(_ weekdays: Set<Int>) -> String {
        if weekdays.isEmpty || weekdays.count == 7 { return L("Cada día") }
        if weekdays == [2, 3, 4, 5, 6] { return L("De lunes a viernes") }
        if weekdays == [1, 7] { return L("Los fines de semana") }
        return LF("Cada %@", list(weekOrder.filter(weekdays.contains).map { weekday($0) }))
    }
    /// Monday first.
    static let weekOrder = [2, 3, 4, 5, 6, 7, 1]
    static func weekday(_ number: Int) -> String {
        let names = [L("domingo"), L("lunes"), L("martes"), L("miércoles"), L("jueves"), L("viernes"), L("sábado")]
        return names.indices.contains(number - 1) ? names[number - 1] : ""
    }
}

/// What a key pressed in the shortcut field means.
enum ShortcutRules {
    enum Outcome: Equatable { case accept(HotKey), clear, cancel, reject(String) }
    static func read(_ event: NSEvent) -> Outcome {
        let plain = event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift])
        if event.keyCode == 53, plain { return .cancel }
        if event.keyCode == 51, plain { return .clear }
        guard let key = HotKey(event) else { return .reject(L("Añade ⌥ o ⌃.")) }
        // ⌘C, ⌘Q or ⇧⌘Z would stop working in every other app.
        if key.modifiers.contains(.command), key.modifiers.isDisjoint(with: [.option, .control]) { return .reject(L("Muchas apps ya usan ⌘ así. Añade ⌥ o ⌃.")) }
        return .accept(key)
    }
}
