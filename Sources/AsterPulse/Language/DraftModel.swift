import AsterKit
import Foundation

/// The fast model reads the sentences the local parser does not. Its answer is checked like any input.
enum DraftModel {
    static func request(_ sentence: String, now: Date, zone: TimeZone, language: String) -> ModelRequest {
        let civil = CivilTime(zone), m = civil.moment(now)
        let instructions = """
        Turn the person's sentence into a standing responsibility for a companion that wakes up by itself. Do not carry it out.
        - wakes: "schedule" for clock times (hour, minute, weekdays 1=Sunday…7=Saturday, month_days 1…31 or -1 for the last), "interval" for every N minutes, "signal" when something in signals changes, "adaptive" to keep an eye on something.
        - signals: only what it has to watch among calendar, mail, reminders, tasks, files, missionFinished. people and words: only names and terms in the sentence that filter those signals.
        - first and ends: local "yyyy-MM-ddTHH:mm" or null. autonomy: observe (read and tell), prepare (drafts), ask (propose outside actions), act (only if told to act without asking).
        - title under 60 characters; brief: what to do and what a good result is, faithful to the sentence, without the schedule. Language code "\(language)".
        Answer only with the JSON.
        """
        let text = "Now: \(civil.key(now)) \(CivilTime.clock(m.minute)), weekday \(CivilTime.weekday(m.day)), \(zone.identifier)\nSentence: \(JSONValue.string(sentence).text())"
        return ModelRequest(model: "", instructions: instructions, messages: [ChatMessage(role: .user, text: text, date: now)], effort: .minimal, maxOutputTokens: 600, responseSchema: schema)
    }

    private static let schema: JSONValue = {
        let number: JSONValue = ["type": ["integer", "null"]], text: JSONValue = ["type": ["string", "null"]], numbers: JSONValue = ["type": "array", "items": ["type": "integer"]], texts: JSONValue = ["type": "array", "items": ["type": "string"]]
        let fields: [String: JSONValue] = ["title": ["type": "string"], "brief": ["type": "string"], "wakes": ["type": "string", "enum": ["schedule", "interval", "signal", "adaptive"]], "hour": number, "minute": number, "weekdays": numbers,
                                           "month_days": numbers, "every_minutes": number, "signals": texts, "people": texts, "words": texts, "first": text, "ends": text, "autonomy": ["type": "string", "enum": ["observe", "prepare", "ask", "act"]]]
        return ["type": "object", "additionalProperties": false, "required": .array(fields.keys.sorted().map(JSONValue.string)), "properties": .object(fields)]
    }()

    static func parse(_ answer: String, sentence: String, now: Date, zone: TimeZone, maximum: Autonomy) throws -> Responsibility {
        let unclear = AsterError(.invalidInput, L("No he entendido cuándo debe hacerlo. Prueba con algo como «cada lunes a las 9, resume el correo»."))
        guard let v = JSONValue.embedded(in: answer), let wakes = v["wakes"]?.string else { throw unclear }
        func numbers(_ key: String, _ range: ClosedRange<Int>) -> Set<Int> { Set((v[key]?.array ?? []).compactMap(\.int).filter { range.contains($0) && $0 != 0 }) }
        func texts(_ key: String) -> [String] { (v[key]?.array ?? []).compactMap { $0.string?.line(60) }.filter { !$0.isEmpty && Relevance.mentions($0, in: sentence.plain) }.prefix(6).map { $0 } }
        let signals = (v["signals"]?.array ?? []).compactMap { $0.string.flatMap(SignalKind.init) }
        var scope = ResponsibilityScope(people: texts("people"), words: texts("words"), monthDays: numbers("month_days", -7...31))
        let trigger: Trigger
        switch wakes {
        case "schedule":
            guard let hour = v["hour"]?.int, 0...23 ~= hour, 0...59 ~= v["minute"]?.int ?? 0 else { throw unclear }
            trigger = .schedule(hour: hour, minute: v["minute"]?.int ?? 0, weekdays: numbers("weekdays", 1...7), timeZone: zone.identifier)
            if signals == [.mail] { scope.signals = signals }
        case "interval":
            guard let every = v["every_minutes"]?.int, 1...525_600 ~= every else { throw unclear }
            trigger = .interval(max(Cadence.shortest, Double(every) * 60)); scope.weekdays = numbers("weekdays", 1...7)
        case "signal":
            guard !signals.isEmpty else { throw unclear }
            trigger = .signal(signals)
        default: trigger = signals.isEmpty ? .adaptive(minimum: 2 * 3600, maximum: 86_400) : .adaptive(minimum: 900, maximum: 12 * 3600); scope.signals = signals
        }
        let title = (v["title"]?.string ?? "").line(60), brief = (v["brief"]?.string ?? "").block(1500)
        var r = Responsibility(title: title.isEmpty ? sentence.line(60) : title, brief: brief.isEmpty ? sentence : brief, trigger: trigger, autonomy: min(v["autonomy"]?.string.flatMap(Autonomy.init) ?? .prepare, maximum),
                               created: now, ends: LocalDate.parse(v["ends"]?.string, now: now, zone: zone).flatMap { $0 > now ? $0 : nil }, scope: scope.isEmpty ? nil : scope)
        let first = LocalDate.parse(v["first"]?.string, now: now, zone: zone).flatMap { $0 > now ? $0 : nil }
        switch trigger { case .signal: return r; case .adaptive where first == nil: return r; default: break }
        r.nextRun = Cadence.next(r, after: first.map { $0.addingTimeInterval(-1) } ?? now, anchor: first ?? now, zone: zone)
        guard r.nextRun != nil else { throw unclear }
        return r
    }
}
