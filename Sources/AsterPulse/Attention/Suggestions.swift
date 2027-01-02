import AsterKit
import Foundation

struct SuggestionState: Sendable, Codable, Hashable {
    var checked: Date?
    var proposed: Date?
    var never: Set<String> = []
}

/// Finds what the person does again and again from the titles of their conversations. Local
/// statistics only: no model, and nothing leaves the Mac.
enum Suggestions {
    struct Habit: Sendable, Hashable {
        /// Identifies the habit, to not propose it twice.
        var key: String
        var title: String
        /// nil is every day.
        var weekday: Int?
        var hour: Int
        var times: Int
        /// The sentence that creates it, for `Lumi.draft(from:)`.
        var sentence: String
    }

    static func habit(in conversations: [Conversation], existing: [Responsibility], state: SuggestionState, now: Date, zone: TimeZone) -> Habit? {
        let civil = CivilTime(zone), recent = conversations.filter { $0.kind == .chat && now.timeIntervalSince($0.created) < 8 * 7 * 86_400 && $0.created <= now }
        let chats = recent.prefix(400).map { ($0, words($0.title)) }.filter { $0.1.count >= 2 }
        let known = existing.map { words($0.title + " " + $0.brief) }
        var used = Set<UUID>(), best: Habit?
        for (chat, topic) in chats where !used.contains(chat.id) {
            let group = chats.filter { !used.contains($0.0.id) && similarity($0.1, topic) >= 0.6 }
            guard group.count >= 3 else { continue }
            used.formUnion(group.map(\.0.id))
            let key = topic.sorted().joined(separator: "-")
            guard !state.never.contains(key), !known.contains(where: { topic.subtracting($0).count * 3 <= topic.count }) else { continue }
            if let habit = pattern(group.map { civil.moment($0.0.created) }, key: key, title: chat.title.line(80)), habit.times > best?.times ?? 0 { best = habit }
        }
        return best
    }

    private static func pattern(_ moments: [CivilTime.Moment], key: String, title: String) -> Habit? {
        let minutes = moments.map(\.minute).sorted(), middle = minutes[minutes.count / 2]
        // The hour has to repeat too; otherwise it is an interest, not a habit.
        let close = moments.filter { abs($0.minute - middle) <= 120 }, hour = middle / 60
        guard close.count * 4 >= moments.count * 3 else { return nil }
        let days = Set(close.map(\.day)), byWeekday = Dictionary(grouping: days, by: CivilTime.weekday)
        if let (weekday, same) = byWeekday.max(by: { $0.value.count < $1.value.count }), same.count >= 3, same.count * 4 >= days.count * 3 {
            return Habit(key: key, title: title, weekday: weekday, hour: hour, times: same.count, sentence: LF("%@ a las %@: %@", weekdayName(weekday), String(hour), title))
        }
        guard days.count >= 5, let last = days.max(), days.filter({ last - $0 < 10 }).count >= 5 else { return nil }
        return Habit(key: key, title: title, weekday: nil, hour: hour, times: days.count, sentence: LF("cada día a las %@: %@", String(hour), title))
    }
    private static func weekdayName(_ day: Int) -> String {
        [L("cada domingo"), L("cada lunes"), L("cada martes"), L("cada miércoles"), L("cada jueves"), L("cada viernes"), L("cada sábado")][day - 1]
    }

    static func words(_ text: String) -> Set<String> {
        Set(text.plain.split { !$0.isLetter }.map(String.init).filter { $0.count > 2 && !common.contains($0) })
    }
    private static func similarity(_ a: Set<String>, _ b: Set<String>) -> Double { Double(a.intersection(b).count) / Double(max(1, a.union(b).count)) }
    private static let common: Set<String> = ["los", "las", "del", "una", "uno", "para", "por", "con", "que", "como", "cual", "sobre", "este", "esta", "hoy", "ayer", "semana", "dia",
                                              "the", "and", "for", "with", "what", "how", "about", "this", "that", "today", "week", "nuevo", "nueva", "chat", "new"]
}
