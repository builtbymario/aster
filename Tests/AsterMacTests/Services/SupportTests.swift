import AsterKit
import Foundation
import Testing
@testable import AsterMac

private var madrid: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Madrid") ?? .gmt; return c }

@Suite struct DateTextTests {
    @Test func readsTheFormsAModelWrites() throws {
        let day = try #require(DateText.parse("2026-12-31", calendar: madrid))
        #expect(!day.hasTime)
        #expect(DateText.text(day.date, zone: madrid.timeZone) == "2026-12-31T00:00+01:00")
        let local = try #require(DateText.parse("2026-07-01T10:30", calendar: madrid))
        #expect(local.hasTime)
        #expect(DateText.text(local.date, zone: madrid.timeZone) == "2026-07-01T10:30+02:00")
        #expect(DateText.parse("2026-07-01T08:30:00Z", calendar: madrid)?.date == local.date)
        #expect(DateText.parse("2026-07-01T04:30:00.000-04:00", calendar: madrid)?.date == local.date)
        #expect(DateText.parse("2026-07-01 10:30", calendar: madrid)?.date == local.date)
    }
    @Test(arguments: ["", "mañana", "2026-02-30", "2026-13-01", "2026-01-01T25:00", "2026-01-01T10:61", "2026-01-01T10:00+99:00", "01/02/2026", "2026-1-1"])
    func refusesWhatIsNotADate(_ text: String) { #expect(DateText.parse(text, calendar: madrid) == nil) }
    @Test func roundTrips() throws {
        let zone = try #require(TimeZone(identifier: "America/Boise"))
        let date = Date(timeIntervalSince1970: 1_798_700_400)
        #expect(DateText.parse(DateText.text(date, zone: zone))?.date == date)
    }
}

@Suite struct AppleScriptTests {
    @Test func literalsCannotBeClosedFromInside() {
        #expect(AppleScript.literal("Hola") == "\"Hola\"")
        #expect(AppleScript.literal("a\" & (do shell script \"rm\") & \"") == "\"a\\\" & (do shell script \\\"rm\\\") & \\\"\"")
        #expect(AppleScript.literal("fin\\") == "\"fin\\\\\"")
        #expect(AppleScript.literal("\\\"") == "\"\\\\\\\"\"")
        #expect(AppleScript.literal("uno\ndos\r\ntres\rcuatro") == "\"uno\\ndos\\ntres\\ncuatro\"")
        #expect(AppleScript.literal("a\u{0}\u{1E}\u{1F}b\tc") == "\"ab\\tc\"")
        #expect(AppleScript.literal("ñ 👩‍💻") == "\"ñ 👩‍💻\"")
        #expect(AppleScript.list(["a", "\""]) == "{\"a\", \"\\\"\"}")
    }
    @Test func rowsWithTheWrongShapeAreDropped() {
        #expect(AppleScript.rows("1\u{1F}a\u{1E}2\u{1F}b\u{1F}forged\u{1E}3\u{1F}", fields: 2) == [["1", "a"], ["3", ""]])
        #expect(AppleScript.rows("", fields: 2).isEmpty)
    }
    @Test func datesComeBackInLocalTime() throws {
        let date = try #require(AppleScript.date("2026-7-1-37800", calendar: madrid))
        #expect(DateText.text(date, zone: madrid.timeZone) == "2026-07-01T10:30+02:00")
        #expect(AppleScript.date("") == nil && AppleScript.date("2026-7-1") == nil)
    }
    @Test func errorsSayWhatToDo() {
        #expect(AppleScript.error("36:52: execution error: Not authorized to send Apple events to Mail. (-1743)\n", app: "Mail").code == .permissionMissing)
        #expect(AppleScript.error("execution error: Can’t get message. (-1728)", app: "Mail").code == .notFound)
        #expect(AppleScript.error("execution error: AppleEvent timed out. (-1712)", app: "Mail").code == .timeout)
        #expect(AppleScript.error("algo (raro)", app: "Mail").code == .internalError)
        #expect(AppleScript.error("", app: "Notas").message.contains("Notas"))
    }
}

@Suite struct BroadcasterTests {
    @Test func observesOnlyWhileSomebodyListens() async {
        let log = Protected<[String]>([]), send = Protected<(@Sendable (Int) -> Void)?>(nil)
        let source = Broadcaster<Int> { emit in
            log.withLock { $0.append("start") }; send.withLock { $0 = emit }
            return { log.withLock { $0.append("stop") } }
        }
        #expect(!source.isObserving)
        do {
            let first = source.stream(.unbounded), second = source.stream(.unbounded)
            source.emit(1); send.withLock { $0 }?(2)
            var a = first.makeAsyncIterator(), b = second.makeAsyncIterator()
            #expect(await a.next() == 1); #expect(await a.next() == 2); #expect(await b.next() == 1)
            #expect(log.withLock { $0 } == ["start"])
        }
        #expect(log.withLock { $0 } == ["start", "stop"])
        #expect(!source.isObserving)
        _ = source.stream()
        #expect(log.withLock { $0 } == ["start", "stop", "start", "stop"])
    }
    @Test func onlyTheFirstAnswerCounts() async throws {
        let reply = Reply<Int>()
        #expect(reply.resolve(.success(1))); #expect(!reply.resolve(.success(2)))
        #expect(try await reply.value() == 1)
        let waiting = Task { try await Reply<Int>().value() }
        waiting.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }
    }
}

@Suite struct CappedOutputTests {
    @Test func keepsTheBeginningAndTheEnd() {
        var output = CappedOutput(limit: 10)
        for digit in 0..<100 { output.append(ArraySlice(Array(String(digit % 10).utf8))) }
        let text = output.text
        #expect(text.hasPrefix("01234\n") && text.hasSuffix("\n56789") && output.omitted == 90)
        var short = CappedOutput(limit: 10); short.append(ArraySlice(Array("añb".utf8)))
        #expect(short.text == "añb" && short.omitted == 0)
    }
}
