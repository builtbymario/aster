import Foundation

/// Gaps between events, within working hours.
struct FreeTime: Sendable {
    /// Minutes from midnight.
    var dayStart = 9 * 60
    var dayEnd = 18 * 60
    /// 1 = Sunday … 7 = Saturday.
    var weekdays: Set<Int> = [2, 3, 4, 5, 6]
    var calendar = Calendar.current

    struct Slot: Sendable, Hashable { var start: Date; var end: Date }

    func slots(busy events: [CalendarEvent], from: Date, to: Date, minutes: Int) -> [Slot] {
        let length = TimeInterval(max(1, minutes) * 60)
        let busy = Self.merged(events.filter { $0.busy && $0.end > from && $0.start < to })
        var slots: [Slot] = [], next = 0
        for window in windows(from: from, to: to) {
            var cursor = window.start
            while next < busy.count, busy[next].end <= window.start { next += 1 }
            var index = next
            while index < busy.count, busy[index].start < window.end {
                if busy[index].start.timeIntervalSince(cursor) >= length { slots.append(Slot(start: cursor, end: busy[index].start)) }
                cursor = max(cursor, busy[index].end); index += 1
            }
            if window.end.timeIntervalSince(cursor) >= length { slots.append(Slot(start: cursor, end: window.end)) }
        }
        return slots
    }
    /// The working hours of each day in range. Built from the calendar, so a day with a clock change keeps its hours.
    private func windows(from: Date, to: Date) -> [Slot] {
        var windows: [Slot] = [], day = calendar.startOfDay(for: from)
        while day < to {
            if weekdays.contains(calendar.component(.weekday, from: day)), let start = time(dayStart, of: day), let end = time(dayEnd, of: day) {
                let window = Slot(start: max(start, from), end: min(end, to))
                if window.start < window.end { windows.append(window) }
            }
            guard let following = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = following
        }
        return windows
    }
    private func time(_ minutes: Int, of day: Date) -> Date? {
        if minutes >= 24 * 60 { return calendar.date(byAdding: .day, value: 1, to: day) }
        return calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day)
    }
    private static func merged(_ events: [CalendarEvent]) -> [Slot] {
        var merged: [Slot] = []
        for event in events.sorted(by: { $0.start < $1.start }) {
            if let last = merged.last, event.start <= last.end { merged[merged.count - 1].end = max(last.end, event.end) }
            else { merged.append(Slot(start: event.start, end: event.end)) }
        }
        return merged
    }
}
