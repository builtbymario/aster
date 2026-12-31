import Foundation

/// The identifier of one occurrence. EventKit gives every occurrence of a repeating event the same one,
/// so its start travels with it.
struct OccurrenceID: Hashable {
    var event: String
    var start: Date?
    var text: String { start.map { event + "@" + String(Int($0.timeIntervalSince1970)) } ?? event }
    init(event: String, start: Date?) { self.event = event; self.start = start }
    init?(_ text: String) {
        guard !text.isEmpty else { return nil }
        guard let mark = text.lastIndex(of: "@"), let seconds = Int(text[text.index(after: mark)...]) else { event = text; start = nil; return }
        event = String(text[..<mark]); start = Date(timeIntervalSince1970: TimeInterval(seconds))
    }
}
