import AsterKit
import Foundation
import Testing

/// Repeatable randomness for the fuzz tests.
struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

@Suite struct ServerSentEventsTests {
    private func parse(_ bytes: [UInt8], splitAt points: [Int] = []) throws -> [ServerSentEvent] {
        var parser = ServerSentEvents(), events: [ServerSentEvent] = [], start = 0
        for end in points + [bytes.count] { try parser.feed(Data(bytes[start..<end])) { events.append($0) }; start = end }
        try parser.finish { events.append($0) }
        return events
    }

    @Test func readsNamesCommentsAndSeveralLines() throws {
        let text = ": OPENROUTER PROCESSING\n\nevent: uno\ndata: a\ndata:b\ndata:  c\nid: 7\nretry: 250\n\ndata\n\nevent: vacío\n\ndata: fin"
        let events = try parse(Array(text.utf8))
        #expect(events.map(\.name) == ["uno", "message", "message"])
        #expect(events.map(\.text) == ["a\nb\n c", "", "fin"])
        #expect(events[0].id == "7" && events[0].retry == 250 && events[1].retry == nil)
    }

    @Test(arguments: ["\n", "\r\n", "\r"]) func anySplitGivesTheSameEvents(ending: String) throws {
        let text = "\u{FEFF}event: á\ndata: {\"t\":\"ñ🌸\"}\n\n: ping\ndata: uno\ndata: dos\n\ndata: [DONE]\n\n".replacingOccurrences(of: "\n", with: ending)
        let bytes = Array(text.utf8)
        let whole = try parse(bytes)
        #expect(whole.map(\.text) == ["{\"t\":\"ñ🌸\"}", "uno\ndos", "[DONE]"])
        #expect(whole[0].name == "á")
        for point in 0...bytes.count { #expect(try parse(bytes, splitAt: [point]) == whole) }
        #expect(try parse(bytes, splitAt: Array(1..<bytes.count)) == whole)
    }

    @Test func randomBytesAndSplitsNeverDisagree() throws {
        var random = SplitMix(state: 42)
        let pieces = ["data", ":", " ", "\n", "\r", "\r\n", "event", "id", "retry", "x", "\n\n", "é", "\0", "12"].map { Array($0.utf8) }
        for _ in 0..<400 {
            let bytes = (0..<Int.random(in: 0...60, using: &random)).flatMap { _ in pieces.randomElement(using: &random) ?? [] }
            let points = (0..<4).map { _ in Int.random(in: 0...bytes.count, using: &random) }.sorted()
            #expect(try parse(bytes, splitAt: points) == parse(bytes))
        }
    }

    @Test func refusesAnEventWithoutEnd() throws {
        var parser = ServerSentEvents(limit: 1000)
        #expect(throws: AsterError.self) { for _ in 0..<100 { try parser.feed(Data("data: 0123456789\n".utf8)) { _ in } } }
        var unfinished = ServerSentEvents(limit: 1000)
        #expect(throws: AsterError.self) { for _ in 0..<200 { try unfinished.feed(Data("0123456789".utf8)) { _ in } } }
    }
}

@Suite struct JSONTests {
    @Test(arguments: ["", "{", "[1,]", "{\"a\":}", "{\"a\" 1}", "01", "1.", "-", "1e", "tru", "\"a", "\"\\x\"", "\"\\u12\"", "[1] 2", "{'a':1}", "NaN", "\"\n\"", "1e999"])
    func rejects(text: String) { #expect(throws: (any Error).self) { try JSONValue(parsing: text) } }

    @Test func readsEveryKindOfValue() throws {
        let value = try JSONValue(parsing: " {\"a\":[1,-2.5,1e3,true,false,null],\"b\":\"\\u00e1\\n\\ud83c\\udf38\\ud83c\\/\",\"c\":{},\"d\":[],\"big\":123456789012345678901234567890} ")
        #expect(value["a"] == [1, -2.5, 1000, true, false, nil])
        #expect(value["b"] == "á\n🌸\u{FFFD}/")
        #expect(value["c"] == [:] && value["d"] == [])
        #expect(value["big"]?.number == 1.2345678901234568e29)
    }

    @Test func deepNestingFailsInsteadOfCrashing() {
        #expect(throws: (any Error).self) { try JSONValue(parsing: String(repeating: "[", count: 200_000)) }
    }

    @Test func agreesWithFoundation() throws {
        var random = SplitMix(state: 7)
        func make(_ depth: Int) -> JSONValue {
            switch Int.random(in: 0...(depth > 3 ? 4 : 6), using: &random) {
            case 0: .null
            case 1: .bool(.random(using: &random))
            case 2: .int(.random(in: -1_000_000...1_000_000, using: &random))
            case 3: .double(Double.random(in: -1000...1000, using: &random))
            case 4: .string(String((0..<Int.random(in: 0...12, using: &random)).compactMap { _ in "ab\"\\\n\t/é🌸\u{1}\u{7f}".randomElement(using: &random) }))
            case 5: .array((0..<Int.random(in: 0...4, using: &random)).map { _ in make(depth + 1) })
            default: .object(Dictionary((0..<Int.random(in: 0...4, using: &random)).map { ("k\($0)", make(depth + 1)) }, uniquingKeysWith: { $1 }))
            }
        }
        for _ in 0..<300 {
            let value = make(0), data = value.data()
            #expect(try JSONValue(parsing: data) == value)
            #expect(try JSONDecoder().decode(JSONValue.self, from: data) == value)
        }
    }
}
