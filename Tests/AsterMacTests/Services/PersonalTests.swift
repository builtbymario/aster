import AsterKit
import Foundation
import Testing
@testable import AsterMac

@Suite struct FreeTimeTests {
    private let calendar: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Madrid") ?? .gmt; return c }()
    private func at(_ text: String) -> Date { DateText.parse(text, calendar: calendar)?.date ?? .distantPast }
    private func event(_ start: String, _ end: String, busy: Bool = true) -> CalendarEvent { CalendarEvent(id: start, title: "x", start: at(start), end: at(end), busy: busy) }
    private func slots(_ events: [CalendarEvent], _ from: String, _ to: String, _ minutes: Int) -> [String] {
        var finder = FreeTime(); finder.calendar = calendar
        return finder.slots(busy: events, from: at(from), to: at(to), minutes: minutes).map { DateText.text($0.start, zone: calendar.timeZone).suffix(14).prefix(8) + "/" + DateText.text($0.end, zone: calendar.timeZone).suffix(11).prefix(5) }
    }

    @Test func findsGapsBetweenOverlappingEvents() {
        // 2026-06-10 is a Wednesday.
        let events = [event("2026-06-10T10:00", "2026-06-10T11:00"), event("2026-06-10T10:30", "2026-06-10T12:00"), event("2026-06-10T15:00", "2026-06-10T15:30"), event("2026-06-10T13:00", "2026-06-10T14:00", busy: false)]
        #expect(slots(events, "2026-06-10", "2026-06-11", 60) == ["10T09:00/10:00", "10T12:00/15:00", "10T15:30/18:00"])
        #expect(slots(events, "2026-06-10", "2026-06-11", 150) == ["10T12:00/15:00", "10T15:30/18:00"])
    }
    @Test func skipsWeekendsAndRespectsTheRange() {
        #expect(slots([], "2026-06-12T16:00", "2026-06-15T10:00", 30) == ["12T16:00/18:00", "15T09:00/10:00"])
        #expect(slots([event("2026-06-11T00:00", "2026-06-13T00:00")], "2026-06-11", "2026-06-13", 30).isEmpty, "An event of several days covers both")
        #expect(slots([], "2026-06-13", "2026-06-13", 30).isEmpty)
    }
    @Test func daysWithAClockChangeKeepTheirHours() {
        var finder = FreeTime(); finder.calendar = calendar; finder.weekdays = Set(1...7)
        let slots = finder.slots(busy: [], from: at("2026-03-28"), to: at("2026-03-31"), minutes: 30)
        #expect(slots.map { calendar.component(.hour, from: $0.start) } == [9, 9, 9])
        #expect(slots.allSatisfy { $0.end.timeIntervalSince($0.start) == 9 * 3600 })
    }
}

@Suite struct OccurrenceIDTests {
    @Test func identifiersTravelWithTheirDate() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(OccurrenceID(OccurrenceID(event: "A:B@google.com", start: start).text) == OccurrenceID(event: "A:B@google.com", start: start))
        #expect(OccurrenceID("A:B@google.com") == OccurrenceID(event: "A:B@google.com", start: nil))
        #expect(OccurrenceID("") == nil)
    }
}

@Suite struct CardNotificationTests {
    private let card = FeedCard(kind: .decision, title: "**Factura** de [Ana](https://x.example/very/long)", body: "# Resumen\n- Vence `hoy`\n- 120 €", importance: 0.9, responsibility: UUID(), conversation: UUID())

    @Test func mapsACard() {
        let note = CardNotification(card, sound: true, shown: false)
        #expect(note.title == "Factura de Ana" && note.body == "Resumen Vence hoy 120 €")
        #expect(note.sound && note.level == .timeSensitive && note.thread == card.responsibility?.uuidString)
        #expect(note.identifier == card.id.uuidString)
    }
    @Test func updatingIsSilent() {
        let note = CardNotification(card, sound: true, shown: true)
        #expect(!note.sound && note.level == .passive && note.identifier == card.id.uuidString)
    }
    @Test func quietCardsDoNotInterrupt() {
        let quiet = CardNotification(FeedCard(kind: .update, title: "x", importance: 4), sound: false, shown: false)
        #expect(quiet.level == .passive && quiet.relevance == 1 && quiet.thread == "aster.lumi")
        #expect(CardNotification.plain(String(repeating: "palabra ", count: 200), limit: 240).count <= 240)
    }
    @Test func readsTheAnswer() throws {
        let info = CardNotification(card, sound: true, shown: false).userInfo
        let open = try #require(CardResponse(actionIdentifier: "com.apple.UNNotificationDefaultActionIdentifier", isDefault: true, userInfo: info))
        #expect(open.action == .open && open.card == card.id && open.conversation == card.conversation && open.responsibility == card.responsibility)
        #expect(CardResponse(actionIdentifier: "aster.less", isDefault: false, userInfo: info)?.action == .lessLikeThis)
        #expect(CardResponse(actionIdentifier: "com.apple.UNNotificationDismissActionIdentifier", isDefault: false, userInfo: info) == nil)
        #expect(CardResponse(actionIdentifier: "aster.done", isDefault: false, userInfo: ["card": "no"]) == nil)
    }
}
