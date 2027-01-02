import Foundation

/// Times and dates inside a sentence, in Spanish and English.
struct Moments {
    enum Part: Sendable {
        case dawn, morning, noon, afternoon, evening, night
        var minute: Int { switch self { case .dawn: 6 * 60; case .morning: 8 * 60; case .noon: 12 * 60; case .afternoon: 16 * 60; case .evening: 19 * 60; case .night: 21 * 60 } }
        /// The same number on the clock, in this part of the day: "10" at night is 22.
        func place(_ minute: Int) -> Int {
            switch self {
            case .dawn, .morning: minute >= 720 && minute < 780 && self == .dawn ? minute - 720 : minute
            case .noon: minute < 5 * 60 ? minute + 720 : minute
            case .afternoon, .evening: minute < 720 ? minute + 720 : minute
            case .night: minute >= 720 && minute < 780 ? minute - 720 : minute < 5 * 60 ? minute : minute < 720 ? minute + 720 : minute
            }
        }
    }
    struct Clock: Sendable { var minute: Int; var exact: Bool; var next: Int }

    let words: Words
    let today: Int
    let english: Bool

    static let parts: [String: Part] = [
        "madrugada": .dawn, "madrugadas": .dawn, "manana": .morning, "mananas": .morning, "mediodia": .noon, "tarde": .afternoon, "tardes": .afternoon, "noche": .night, "noches": .night,
        "morning": .morning, "mornings": .morning, "noon": .noon, "midday": .noon, "afternoon": .afternoon, "afternoons": .afternoon, "evening": .evening, "evenings": .evening, "night": .night, "nights": .night, "nightly": .night,
    ]

    /// "9", "9:30", "9h", "9 y media", "nueve", "9 am", "half past nine", and "de la tarde" after it.
    /// `exact` is false when "3" could be either 3:00 or 15:00.
    func clock(at start: Int) -> Clock? {
        var i = start, minute: Int, exact = false
        if let j = words.match("half past", at: i), let h = hour(words.plain(j)) { minute = h * 60 + 30; i = j + 1 }
        else if let j = words.match("a? quarter past", at: i), let h = hour(words.plain(j)) { minute = h * 60 + 15; i = j + 1 }
        else if let j = words.match("a? quarter to", at: i), let h = hour(words.plain(j)) { minute = h * 60 - 15; i = j + 1 }
        else if let value = compact(words.plain(i)) { minute = value.minute; exact = value.exact; i += 1 }
        else { return nil }
        if minute % 60 == 0, !exact {
            if let j = words.match("y media", at: i) { minute += 30; i = j }
            else if let j = words.match("y cuarto", at: i) { minute += 15; i = j }
            else if let j = words.match("menos cuarto", at: i) { minute -= 15; i = j }
        }
        i = words.match("en punto", at: i) ?? words.match("h|hs|hrs|horas|o'clock", at: i) ?? i
        if let j = words.match("am|a.m", at: i) { minute = minute % 720; exact = true; i = j }
        else if let j = words.match("pm|p.m", at: i) { minute = minute % 720 + 720; exact = true; i = j }
        else if let (part, j) = part(at: i) { minute = part.place(minute); exact = true; i = j }
        return 0..<1440 ~= minute ? Clock(minute: minute, exact: exact, next: i) : nil
    }
    /// "de la tarde", "por la mañana", "in the evening", "at night".
    func part(at i: Int) -> (Part, Int)? {
        guard let j = words.match("de|por|en|a la|las", at: i) ?? words.match("in the", at: i) ?? words.match("at", at: i) ?? words.match("del|al", at: i), let part = Self.parts[words.plain(j)] else { return nil }
        return (part, j + 1)
    }
    private func hour(_ text: String) -> Int? { (Int(text) ?? (text == "a" || text == "an" ? nil : Vocabulary.numbers[text])).flatMap { 0...24 ~= $0 ? $0 % 24 : nil } }
    private func compact(_ text: String) -> (minute: Int, exact: Bool)? {
        if let h = hour(text) { return (h * 60, h > 12 || h == 0 || (text.count == 2 && text.hasPrefix("0"))) }
        for (suffix, shift) in [("am", 0), ("pm", 720)] where text.hasSuffix(suffix) {
            guard let base = compact(String(text.dropLast(2))) else { return nil }
            return (base.minute % 720 + shift, true)
        }
        let pieces = text.split { ":.h".contains($0) }
        if pieces.count == 1, text.hasSuffix("h"), let h = Int(pieces[0]), 0...24 ~= h { return (h % 24 * 60, true) }
        guard pieces.count == 2, let h = Int(pieces[0]), let m = Int(pieces[1]), 0...24 ~= h, 0..<60 ~= m, pieces[1].count == 2 else { return nil }
        return (h % 24 * 60 + m, h > 12 || h == 0 || text.hasPrefix("0"))
    }

    // MARK: Dates

    struct Day: Sendable { var day: Int; var next: Int; var isWeekday = false; var wholeMonth = false }

    func number(at i: Int) -> Int? {
        let text = words.plain(i)
        return Int(text) ?? Vocabulary.numbers[text]
    }
    /// "15", "1st", "15th", "1º".
    func dayNumber(at i: Int) -> Int? {
        let text = words.plain(i), digits = text.prefix { $0.isNumber && $0.isASCII }
        guard let n = Int(digits), 1...31 ~= n, ["", "st", "nd", "rd", "th", "o"].contains(text.dropFirst(digits.count)) else { return nil }
        return n
    }

    /// A day named with or without its article: "el 15 de marzo", "march 15", "15/3", "viernes", "mañana", "fin de mes".
    func date(at start: Int) -> Day? {
        let i = words.match("el|la|the", at: start) ?? start, c = CivilTime.civil(today)
        if let j = words.match("pasado manana", at: i) ?? words.match("day after tomorrow", at: i) { return Day(day: today + 2, next: j) }
        if let j = words.match("manana|tomorrow", at: i), i == start { return Day(day: today + 1, next: j) }
        if let j = words.match("hoy|today", at: i) { return Day(day: today, next: j) }
        if let j = words.match(any: ["final|fin|finales de mes", "final|fin de este mes", "end of the|this? month"], at: i) { return Day(day: CivilTime.day(year: c.year, month: c.month, day: CivilTime.daysIn(year: c.year, month: c.month)), next: j) }
        if let j = words.match(any: ["final|fin|finales de|del ano", "end of the|this? year"], at: i) { return Day(day: CivilTime.day(year: c.year, month: 12, day: 31), next: j) }
        let named = words.match("proximo|proxima|next|this|este", at: i) ?? i
        if let weekday = Vocabulary.weekdays[words.plain(named)] {
            let ahead = (weekday - CivilTime.weekday(today) + 7) % 7
            return Day(day: today + (ahead == 0 ? 7 : ahead), next: words.match("que viene", at: named + 1) ?? named + 1, isWeekday: true)
        }
        if let full = numeric(words.plain(i)) { return Day(day: full, next: i + 1) }
        if let month = Vocabulary.months[words.plain(i)] {
            if let d = dayNumber(at: i + 1) { return dated(d, month, at: i + 2) }
            let (year, next) = year(at: i + 1) ?? (month < c.month ? c.year + 1 : c.year, i + 1)
            return Day(day: CivilTime.day(year: year, month: month, day: 1), next: next, wholeMonth: true)
        }
        let n = words.match("dia", at: i) ?? i
        if let d = dayNumber(at: n) {
            let j = words.match("de|of", at: n + 1) ?? n + 1
            if let month = Vocabulary.months[words.plain(j)] { return dated(d, month, at: j + 1) }
            if n > i { return Day(day: upcoming(d), next: n + 1) }
        }
        return nil
    }
    private func dated(_ day: Int, _ month: Int, at i: Int) -> Day? {
        let c = CivilTime.civil(today)
        if let (year, next) = year(at: i) { return valid(year, month, day).map { Day(day: $0, next: next) } }
        guard let this = valid(c.year, month, day) ?? valid(c.year + 1, month, day) else { return nil }
        return Day(day: this < today ? valid(c.year + 1, month, day) ?? this : this, next: i)
    }
    private func year(at i: Int) -> (Int, Int)? {
        let j = words.match("de|del|,", at: i) ?? i
        return Int(words.plain(j)).flatMap { 2000...2200 ~= $0 ? ($0, j + 1) : nil }
    }
    private func upcoming(_ day: Int) -> Int {
        let c = CivilTime.civil(today), month = CivilTime.day(year: c.year, month: c.month, day: 1)
        return (0..<14).lazy.map { CivilTime.adding(months: $0, to: month) + day - 1 }.first { $0 >= today && CivilTime.civil($0).day == day } ?? today
    }
    private func valid(_ year: Int, _ month: Int, _ day: Int) -> Int? {
        1...12 ~= month && 1...CivilTime.daysIn(year: year, month: month) ~= day ? CivilTime.day(year: year, month: month, day: day) : nil
    }
    /// 2027-03-15, 15/3, 15/3/27; month first in an English sentence.
    private func numeric(_ text: String) -> Int? {
        let n = text.split { "/-".contains($0) }.map { Int($0) }
        guard text.contains(where: { "/-".contains($0) }), n.count == 2 || n.count == 3, let a = n[0], let b = n[1] else { return nil }
        if a > 31 { return n.count == 3 ? n[2].flatMap { valid(a, b, $0) } : nil }
        let (day, month) = english && a <= 12 ? (b, a) : (a, b)
        if n.count == 3 { return n[2].flatMap { valid($0 < 100 ? 2000 + $0 : $0, month, day) } }
        let year = CivilTime.civil(today).year
        guard let this = valid(year, month, day) else { return nil }
        return this < today ? valid(year + 1, month, day) : this
    }
}
