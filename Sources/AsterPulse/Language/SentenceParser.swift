import AsterKit
import Foundation

/// Turns a sentence into a responsibility without a model: "cada lunes a las 9 resúmeme el correo",
/// "when an email from Ana arrives, tell me". nil from `parse` means it needs a model.
struct SentenceParser {
    private let words: Words
    private let moments: Moments
    private let now: Date
    private let zone: TimeZone
    private let civil: CivilTime
    private let english: Bool

    private var used = Set<Int>()
    private var weekdays = Set<Int>(), oneDay: Int?, everyDay = false, weekly = false, monthDays = Set<Int>()
    private var step: TimeInterval?, clocks: [Moments.Clock] = [], part: Moments.Part?, daily = false
    private var hours: (from: Int, to: Int)?, workdays = false
    private var ends: Date?, starts: Date?, relative: Date?
    private var signals: [SignalKind] = [], people: [String] = [], about: [String] = [], isEvent = false, watches = false

    static func parse(_ sentence: String, now: Date, zone: TimeZone, maximum: Autonomy = .act) -> Responsibility? {
        let text = sentence.block(2000)
        guard !text.isEmpty else { return nil }
        var parser = SentenceParser(text, now: now, zone: zone)
        parser.scan()
        return parser.build(maximum: maximum)
    }

    private init(_ text: String, now: Date, zone: TimeZone) {
        words = Words(text); self.now = now; self.zone = zone; civil = CivilTime(zone)
        let marks: Set<String> = ["the", "every", "at", "until", "when", "on", "each", "whenever", "my", "me", "daily", "weekly", "if"]
        let spanish: Set<String> = ["el", "la", "los", "las", "cada", "todos", "todas", "hasta", "cuando", "mi", "mis", "si", "del", "al"]
        english = words.tokens.count { marks.contains($0.plain) } > words.tokens.count { spanish.contains($0.plain) }
        moments = Moments(words: words, today: civil.moment(now).day, english: english)
    }

    // MARK: Reading

    private mutating func scan() {
        let rules: [(inout SentenceParser, Int) -> Int?] = [
            { $0.readEvent($1) }, { $0.readEnd($1) }, { $0.readStart($1) }, { $0.readHours($1) }, { $0.readMonthly($1) }, { $0.readInterval($1) }, { $0.readRepeated($1) },
            { $0.readClock($1) }, { $0.readPart($1) }, { $0.readRelative($1) }, { $0.readDay($1) },
        ]
        var i = 0
        while i < words.tokens.count {
            var next: Int?
            for rule in rules { next = rule(&self, i); if next != nil { break } }
            if let next, next > i { used.formUnion(i..<next); i = next } else { i += 1 }
        }
        watches = words.match(any: Self.watchWords, at: 0) != nil
    }
    private static let watchWords = ["vigila|vigilame|controla|monitoriza|sigue", "estate|estar|quedate atento|atenta|pendiente", "echa|echale un ojo", "avisame|dime|notificame si|cuando|de|en",
                                     "watch|monitor|track", "keep an eye", "let me know if|when|about", "tell|notify|alert me if|when|about"]

    /// "cuando llegue un correo de Ana", "whenever my calendar changes".
    private mutating func readEvent(_ i: Int) -> Int? {
        guard let start = words.match(any: ["cuando|si|siempre que?", "cada vez que", "en cuanto", "whenever|when|if", "every|each time", "as soon as"], at: i) else { return nil }
        var end = start
        while end < words.tokens.count, !(words.tokens[end].mark && ",;:.".contains(words.plain(end))), words.match("avisame|dimelo|dime|notificame|tell|notify|let|alert|hazme|prepara|preparame|resume|resumeme", at: end) == nil { end += 1 }
        let clause = start..<end
        func has(_ set: Set<String>) -> Bool { clause.contains { set.contains(words.plain($0)) } }
        var kinds: [SignalKind] = []
        if has(Vocabulary.mail) || has(Vocabulary.writesToMe) { kinds.append(.mail) }
        if has(Vocabulary.calendar) { kinds.append(.calendar) }
        if has(Vocabulary.reminders) { kinds.append(.reminders) }
        if has(Vocabulary.tasks) { kinds.append(.tasks) }
        if has(Vocabulary.files) { kinds.append(.files) }
        if has(Vocabulary.missions) { kinds.append(.missionFinished) }
        isEvent = true
        guard !kinds.isEmpty else { return nil }
        signals = kinds
        readPeople(clause); readTopic(clause)
        return end
    }

    /// Names are the capitalised words and addresses after "de", "from" or a verb of writing. A name in
    /// lowercase stays only in the brief: filtering by a word that is not a name would lose signals.
    private mutating func readPeople(_ clause: Range<Int>) {
        var i = clause.lowerBound, open = false
        while i < clause.upperBound {
            let word = words.plain(i)
            if ["sobre", "about", "regarding", "asunto", "subject"].contains(word) { return }
            if ["de", "del", "from", "by"].contains(word) || Vocabulary.writesToMe.contains(word) { open = true; i += 1; continue }
            // "Ana Smith writes", "Ana me escriba"
            if isName(i), let verb = (i + 1..<clause.upperBound).first(where: { !isName($0) }), Vocabulary.writesToMe.contains(words.plain(words.match("me", at: verb) ?? verb)) { open = true }
            if open, isName(i) {
                var j = i + 1
                while j < clause.upperBound, words.tokens[j].capital, isName(j) { j += 1 }
                people.append(words.tokens[i..<j].map { String($0.text) }.joined(separator: " ")); i = j; continue
            }
            if !["o", "u", "y", "e", "or", "and", ",", "el", "la", "los", "las", "the", "me"].contains(word) { open = false }
            i += 1
        }
    }
    private func isName(_ i: Int) -> Bool {
        guard words.tokens.indices.contains(i) else { return false }
        let t = words.tokens[i]
        if t.plain.contains("@") { return t.plain.count > 1 }
        return t.capital && t.plain.count > 1 && Vocabulary.weekdays[t.plain] == nil && Vocabulary.months[t.plain] == nil
    }
    private mutating func readTopic(_ clause: Range<Int>) {
        guard let i = clause.first(where: { ["sobre", "about", "regarding", "asunto", "subject", "mencione", "mentions", "mentioning"].contains(words.plain($0)) }) else { return }
        about = (i + 1..<max(i + 1, clause.upperBound)).map { words.tokens[$0] }.filter { $0.plain.count > 3 && !["para", "este", "esta", "that", "this", "with"].contains($0.plain) }.prefix(5).map { String($0.text) }
    }

    private mutating func readEnd(_ i: Int) -> Int? {
        if let j = words.match("hasta|until|till", at: i), let day = moments.date(at: j) {
            ends = lastMinute(day.wholeMonth ? CivilTime.adding(months: 1, to: day.day) - 1 : day.day); return day.next
        }
        guard let j = words.match("durante los|las? proximos|proximas?", at: i) ?? words.match("for the? next?", at: i), let n = moments.number(at: j) else { return nil }
        let today = civil.moment(now).day
        if words.match("mes|meses|month|months", at: j + 1) != nil { ends = lastMinute(CivilTime.adding(months: n, to: today)); return j + 2 }
        guard let unit = Vocabulary.units[words.plain(j + 1)], unit >= 86_400 else { return nil }
        ends = lastMinute(today + n * Int(unit / 86_400)); return j + 2
    }
    private func lastMinute(_ day: Int) -> Date { civil.date(day: day, minute: 1439).addingTimeInterval(59) }

    private mutating func readStart(_ i: Int) -> Int? {
        guard let j = words.match(any: ["a partir de|del", "desde", "empezando|comenzando el?", "starting|beginning on|from?", "from"], at: i), let day = moments.date(at: j) else { return nil }
        starts = civil.date(day: day.day, minute: 0); return day.next
    }

    /// "en horario laboral", "entre las 9 y las 14", "de 9 a 18", "from 9 to 5".
    private mutating func readHours(_ i: Int) -> Int? {
        if let j = words.match(any: ["en|durante el? horario laboral", "en|durante el? horario de oficina|trabajo", "en|durante las? horas de oficina|trabajo", "en|durante las? horas laborales|laborables",
                                     "during|in|within working|business|office|work hours"], at: i) {
            hours = (9 * 60, 18 * 60); workdays = true; return j
        }
        guard let j = words.match("entre|between las|la?", at: i) ?? words.match("de|desde|from las|la?", at: i), let from = moments.clock(at: j),
              let k = words.match("a|y|hasta|and|to|until|till las|la?", at: from.next), let to = moments.clock(at: k) else { return nil }
        let end = !to.exact && to.minute <= from.minute ? to.minute + 720 : to.minute
        hours = (from.minute, min(end, 1439)); return to.next
    }

    private mutating func readMonthly(_ i: Int) -> Int? {
        func month(_ j: Int) -> Int? { words.match("de|del|of|in? cada|the|every|each? mes|month", at: j) ?? words.match("cada|every|each mes|month", at: j) }
        if let j = words.match("a|cada? final|fin|finales de|del cada? mes", at: i) ?? words.match("at? the? end of the|every|each month", at: i) { monthDays = [-1]; return j }
        if let j = words.match("a|al principio|principios|comienzo|inicio de|del cada? mes", at: i) { monthDays = [1]; return j }
        let start = words.match("el|on|cada|every? the?", at: i) ?? i
        if let n = Vocabulary.ordinals[words.plain(start)] {
            if let j = words.match("dia|day", at: start + 1), let end = month(j) { monthDays = [n]; return end }
            if let weekday = Vocabulary.weekdays[words.plain(start + 1)], let end = month(start + 2) {
                weekdays = [weekday]; monthDays = n > 0 ? Set((n - 1) * 7 + 1...n * 7) : Set(-7 ... -1); return end
            }
        }
        let bare = words.match(any: ["cada mes", "todos los meses", "mensualmente|monthly", "every|each month", "una vez al mes", "once a month"], at: i)
        if let bare {
            let list = dayList(words.match("el|los|on? the?", at: bare) ?? bare, needsWord: true)
            if monthDays.isEmpty { monthDays = list.map { Set($0.days) } ?? [1] }
            return list?.next ?? bare
        }
        if let list = dayList(words.match("el|los|on|cada? the?", at: i) ?? i, needsWord: false) {
            if let end = month(list.next) { monthDays = Set(list.days); return end }
            if words.match("cada dia", at: i) != nil, words.match("de|h|horas|:", at: list.next) == nil { monthDays = Set(list.days); return list.next }
        }
        return nil
    }
    /// "15", "dia 15", "dias 1 y 15", "1st and 15th".
    private func dayList(_ i: Int, needsWord: Bool) -> (days: [Int], next: Int)? {
        let worded = words.match("dia|dias|day|days", at: i), first = worded ?? i
        guard let day = moments.dayNumber(at: first), !needsWord || worded != nil || words.plain(first).last?.isLetter == true else { return nil }
        var days = [day], next = first + 1
        while let j = words.match("y|and|, el|the?", at: next), let more = moments.dayNumber(at: j) { days.append(more); next = j + 1 }
        return (days, next)
    }

    private mutating func readInterval(_ i: Int) -> Int? {
        if let j = words.match(any: ["quincenalmente|fortnightly|biweekly", "cada quince dias", "cada dos semanas", "every two weeks", "every other week"], at: i) { step = 14 * 86_400; return j }
        if let j = words.match("dos veces al dia", at: i) ?? words.match("twice a? day|daily", at: i) { clocks = [9, 18].map { .init(minute: $0 * 60, exact: true, next: 0) }; everyDay = true; return j }
        if let j = words.match("tres veces al dia", at: i) ?? words.match("three times a day", at: i) { clocks = [9, 14, 20].map { .init(minute: $0 * 60, exact: true, next: 0) }; everyDay = true; return j }
        if let j = words.match("cada media hora", at: i) ?? words.match("every half an? hour", at: i) { step = 1800; return j }
        if let j = words.match("hourly", at: i) { step = 3600; return j }
        if let j = words.match("every other day", at: i) { step = 2 * 86_400; return j }
        guard let j = words.match("cada|every|each", at: i) else { return nil }
        if let n = Vocabulary.weekdays[words.plain(j + 1)], words.match("dos|other|two|second", at: j) != nil { step = 14 * 86_400; oneDay = nextDay(n); return j + 2 }
        if let unit = Vocabulary.units[words.plain(j)], unit < 86_400 { step = unit; return j + 1 }
        guard let n = moments.number(at: j), n > 0, let unit = Vocabulary.units[words.plain(j + 1)] else { return nil }
        if n == 1, unit >= 86_400 { everyDay = unit == 86_400; weekly = unit > 86_400 } else { step = Double(n) * unit }
        return j + 2
    }

    private mutating func readRepeated(_ i: Int) -> Int? {
        let prefix = words.match(any: ["todos|todas los|las", "cada|every|each", "los|las|on"], at: i), j = prefix ?? i
        if let k = words.match("dia|dias|day|days laborable|laborables|habiles|habil", at: j) ?? words.match("laborables|weekday|weekdays", at: j) ?? words.match("working|work|business days|day", at: j)
            ?? words.match("entre semana", at: i) ?? words.match("during the week", at: i) { weekdays.formUnion(2...6); return k }
        if let k = words.match("fines|fin de semana", at: j) ?? words.match("weekend|weekends", at: j), prefix != nil || words.plain(j) != "fin" { weekdays.formUnion([1, 7]); return k }
        if let k = words.match(any: ["a diario|diariamente", "diariamente|daily", "una vez al dia", "once a day"], at: i) { everyDay = true; return k }
        if let k = words.match(any: ["semanalmente|weekly", "una vez a|por la? semana", "once a week"], at: i) { weekly = true; return k }
        if prefix != nil, let k = words.match("semana|semanas|week", at: j) { weekly = true; return k }
        if prefix != nil, let k = words.match("dia|dias|day", at: j) { everyDay = true; return k }
        if prefix != nil, words.match("todos|todas|cada|every|each", at: i) != nil, let named = Moments.parts[words.plain(j)] { part = named; everyDay = true; return j + 1 }
        if let k = words.match("por las", at: i), let named = Moments.parts[words.plain(k)] { part = named; everyDay = true; return k + 1 }
        if let k = words.match("in the", at: i), words.plain(k).hasSuffix("s"), let named = Moments.parts[words.plain(k)] { part = named; everyDay = true; return k + 1 }

        // "de lunes a viernes", "monday to friday"
        let from = words.match("de|from", at: j) ?? j
        if let a = Vocabulary.weekdays[words.plain(from)], let k = words.match("a|al|to|through|hasta", at: from + 1), let b = Vocabulary.weekdays[words.plain(k)] {
            weekdays.formUnion((0...((b - a + 7) % 7)).map { (a - 1 + $0) % 7 + 1 }); return k + 1
        }
        guard let first = Vocabulary.weekdays[words.plain(j)] else { return nil }
        var list = [first], next = j + 1
        while let k = words.match(", y|and?", at: next) ?? words.match("y|e|and|o|or", at: next), let more = Vocabulary.weekdays[words.plain(words.match("los|el", at: k) ?? k)] {
            list.append(more); next = (words.match("los|el", at: k) ?? k) + 1
        }
        let plural = words.match("todos|cada|every|each|los", at: i) != nil || ["sabados", "domingos"].contains(words.plain(j)) || (words.plain(j).hasSuffix("days"))
        guard plural || list.count > 1 else { return nil }
        weekdays.formUnion(list); return next
    }

    private mutating func readClock(_ i: Int) -> Int? {
        if let j = words.match("a|al mediodia", at: i) ?? words.match("at noon|midday", at: i) { clocks.append(.init(minute: 720, exact: true, next: j)); return j }
        if let j = words.match("a medianoche", at: i) ?? words.match("at midnight", at: i) { clocks.append(.init(minute: 0, exact: true, next: j)); return j }
        guard let j = words.match(any: ["a|sobre|hacia eso? de? las|la", "a las|la", "sobre|hacia las|la", "at|around|by"], at: i), let first = moments.clock(at: j) else {
            // "9:00" or "9am" alone is a time; "9" alone is not.
            guard words.plain(i).contains(where: \.isNumber), words.plain(i).contains(where: { ":hm".contains($0) }), let bare = moments.clock(at: i) else { return nil }
            clocks.append(bare); return bare.next
        }
        clocks.append(first)
        var next = first.next
        while let k = words.match("y|and|, a|at? las|la?", at: next), k > next, words.match("y|and|, a|at", at: next) != nil, let more = moments.clock(at: k), Vocabulary.units[words.plain(more.next)] == nil {
            clocks.append(more); next = more.next
        }
        return next
    }
    private mutating func readPart(_ i: Int) -> Int? {
        if let j = words.match("esta noche", at: i) ?? words.match("tonight", at: i) { part = .night; oneDay = civil.moment(now).day; return j }
        if let j = words.match("esta|this tarde|afternoon", at: i) { part = .afternoon; oneDay = civil.moment(now).day; return j }
        if let j = words.match("esta|this manana|morning", at: i) { part = .morning; oneDay = civil.moment(now).day; return j }
        guard words.match("por|in|at|de", at: i) != nil, let (named, j) = moments.part(at: i) else { return nil }
        part = named; return j
    }
    /// "en 2 horas", "dentro de tres días", "in 20 minutes".
    private mutating func readRelative(_ i: Int) -> Int? {
        guard let j = words.match("dentro de", at: i) ?? words.match("en|in", at: i) else { return nil }
        if let k = words.match("media hora", at: j) ?? words.match("half an hour", at: j) { relative = now.addingTimeInterval(1800); return k }
        guard let n = moments.number(at: j), n > 0, let unit = Vocabulary.units[words.plain(j + 1)] else { return nil }
        if unit >= 86_400 { oneDay = civil.moment(now).day + n * Int(unit / 86_400) } else { relative = now.addingTimeInterval(Double(n) * unit) }
        return j + 2
    }
    private mutating func readDay(_ i: Int) -> Int? {
        // "por la mañana" was read before; "para mañana" is not a time to wake up.
        guard words.match("para|for", at: i - 1) == nil, let day = moments.date(at: words.match("on", at: i) ?? i), !day.wholeMonth else { return nil }
        if weekly, day.isWeekday { weekdays.insert(CivilTime.weekday(day.day)) } else { oneDay = day.day }
        return day.next
    }
    private func nextDay(_ weekday: Int) -> Int { let today = civil.moment(now).day; return today + (weekday - CivilTime.weekday(today) + 7) % 7 }

    // MARK: Building

    private func build(maximum: Autonomy) -> Responsibility? {
        let minutes = clocks.map { clock in clock.exact ? clock.minute : part?.place(clock.minute) ?? (clock.minute > 0 && clock.minute < 7 * 60 ? clock.minute + 720 : clock.minute) }
        let minute = minutes.first ?? part?.minute ?? hours?.from ?? 9 * 60
        var scope = ResponsibilityScope(moreTimes: Set(minutes.dropFirst()))
        var trigger: Trigger?, first: Date?, last = ends
        let base = max(now, starts ?? now), today = civil.moment(now).day

        if let step {
            trigger = .interval(max(Cadence.shortest, step))
            scope.weekdays = weekdays.isEmpty && workdays ? Set(2...6) : weekdays
            if let hours { scope.from = hours.from; scope.to = hours.to }
            if step >= 86_400 {
                let day = oneDay ?? weekdays.map(nextDay).min() ?? civil.moment(base).day, date = civil.date(day: day, minute: minute)
                first = date > now ? date : civil.date(day: day + (oneDay == nil && weekdays.isEmpty ? 1 : Int(step / 86_400)), minute: minute)
                if !weekdays.isEmpty { scope.weekdays = [] }
            }
            if scope != ResponsibilityScope() { scope.timeZone = zone.identifier }
        } else if !monthDays.isEmpty {
            trigger = schedule(minute, weekdays); scope.monthDays = monthDays
        } else if !weekdays.isEmpty || everyDay || weekly {
            trigger = schedule(minute, !weekdays.isEmpty ? weekdays : everyDay ? (workdays ? Set(2...6) : []) : [2])
        } else if !signals.isEmpty {
            trigger = .signal(signals); scope.people = people; scope.words = about
            if let hours { scope.from = hours.from; scope.to = hours.to; scope.weekdays = workdays ? Set(2...6) : []; scope.timeZone = zone.identifier }
        } else if let once = relative ?? oneTime(minute, today: today) {
            let up = Date(timeIntervalSince1970: (once.timeIntervalSince1970 / 60).rounded(.up) * 60)
            trigger = schedule(civil.moment(up).minute, []); first = up; last = up; scope.moreTimes = []
        } else if watches || isEvent || hours != nil {
            let kinds = mentioned()
            trigger = kinds.isEmpty ? .adaptive(minimum: 2 * 3600, maximum: 86_400) : .adaptive(minimum: 900, maximum: 12 * 3600)
            scope.signals = kinds
            if let hours { scope.from = hours.from; scope.to = hours.to; scope.weekdays = workdays ? Set(2...6) : []; scope.timeZone = zone.identifier }
        }
        guard let trigger else { return nil }

        let rest = words.rest(without: used), isSignal = if case .signal = trigger { true } else { false }
        if case .schedule = trigger, readsMail { scope.signals = [.mail]; scope.people = signals.contains(.mail) ? people : [] }
        let work = Self.isOnlyNotice(rest) || rest.isEmpty ? (isSignal ? signalTitle : words.source) : rest
        var r = Responsibility(title: Self.title(isSignal && Self.isOnlyNotice(rest) ? signalTitle : work), brief: isSignal || rest.count < 4 || !signals.isEmpty ? words.source : rest.capitalizedFirst,
                               trigger: trigger, autonomy: min(autonomy, maximum), created: now, ends: last, scope: scope.isEmpty ? nil : scope)
        // Something to keep an eye on is looked at as soon as it is saved.
        if case .adaptive = trigger, starts == nil { return r }
        r.nextRun = first ?? Cadence.next(r, after: starts.map { max(now, $0.addingTimeInterval(-1)) } ?? now, anchor: base, zone: zone)
        // A rule that can never run is a sentence that was not understood.
        if r.nextRun == nil, !isSignal { return nil }
        return r
    }
    private func schedule(_ minute: Int, _ weekdays: Set<Int>) -> Trigger { .schedule(hour: minute / 60, minute: minute % 60, weekdays: weekdays, timeZone: zone.identifier) }
    private func oneTime(_ minute: Int, today: Int) -> Date? {
        guard oneDay != nil || !clocks.isEmpty || part != nil else { return nil }
        let date = civil.date(day: oneDay ?? today, minute: minute)
        if date > now { return date }
        // "hoy a las 9" said at 10 cannot be done; "a las 9" means tomorrow.
        return oneDay == nil ? civil.date(day: today + 1, minute: minute) : nil
    }

    private func contains(_ set: Set<String>) -> Bool { words.tokens.contains { set.contains($0.plain) } }
    private var readsMail: Bool { (contains(Vocabulary.mail) || signals.contains(.mail)) && contains(Self.reading) && !contains(Self.writing) }
    private func mentioned() -> [SignalKind] {
        [(SignalKind.mail, Vocabulary.mail), (.calendar, Vocabulary.calendar), (.reminders, Vocabulary.reminders), (.tasks, Vocabulary.tasks), (.files, Vocabulary.files)].filter { contains($0.1) }.map(\.0)
    }
    private static let reading: Set<String> = ["resume", "resumeme", "resumen", "revisa", "revisame", "mira", "lee", "leeme", "dime", "avisame", "comprueba", "clasifica", "repasa", "check", "summarize", "summarise", "summary", "review", "read", "tell", "triage", "sort"]
    private static let writing: Set<String> = ["escribe", "redacta", "manda", "envia", "enviame", "mandame", "write", "draft", "send", "email"]

    private var autonomy: Autonomy {
        if words.source.plain.contains("sin preguntar") || words.source.plain.contains("without asking") { return .act }
        if contains(["envia", "enviale", "manda", "mandale", "responde", "respondele", "contesta", "contestale", "publica", "reserva", "send", "reply", "respond", "answer", "publish", "book"]) { return .ask }
        if contains(["prepara", "preparame", "redacta", "crea", "escribe", "prepare", "draft", "create", "write", "haz", "hazme", "make"]) { return .prepare }
        return isEvent || watches || Reminder(words.source) != nil ? .observe : .prepare
    }
    private var signalTitle: String {
        let who = people.joined(separator: ", ")
        switch signals.first {
        case .mail: return people.isEmpty ? (about.isEmpty ? L("Correo nuevo") : LF("Correo sobre %@", about.joined(separator: " "))) : LF("Correo de %@", who)
        case .calendar: return L("Cambios en la agenda")
        case .reminders: return L("Recordatorios")
        case .tasks: return L("Tareas")
        case .files: return L("Cambios en los archivos")
        case .missionFinished: return L("Misiones terminadas")
        case .web, nil: return words.source
        }
    }
    private static func isOnlyNotice(_ text: String) -> Bool {
        let plain = text.plain.trimmingCharacters(in: .punctuationCharacters)
        return ["avisame", "avisa", "dimelo", "dime", "notificame", "quiero saberlo", "tell me", "let me know", "notify me", "alert me", "ping me"].contains(plain)
    }
    private static func title(_ text: String) -> String { (Reminder(text)?.text ?? text).capitalizedFirst.line(60) }
}

/// "Recuérdame llamar a Ana": telling it at its time needs no model.
struct Reminder: Sendable, Hashable {
    var text: String
    init?(_ sentence: String) {
        let words = Words(sentence)
        guard let i = words.match("recuerdame que?", at: 0) ?? words.match("remind me to|that|about?", at: 0), i < words.tokens.count else { return nil }
        text = String(sentence[words.tokens[i].range.lowerBound...]).capitalizedFirst.trimmed
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
