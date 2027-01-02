import AsterKit
import Foundation
import Testing
@testable import AsterAI

@Suite struct HistoryTests {
    private func prepare(_ messages: [ChatMessage], record: ModelRecord? = nil, model: String = "m", ids: CallIDStyle = .standard) throws -> [History.Turn] {
        try History.prepare(messages, .init(provider: "c", model: model, record: record, callIDs: ids))
    }
    private func call(_ id: String) -> ContentPart { .toolCall(ToolCall(id: id, name: "f", arguments: [:])) }
    private func result(_ id: String, _ output: String) -> ContentPart { .toolResult(ToolResult(callID: id, name: "f", output: output)) }

    @Test func orphansLateResultsAndRepeatedIdentifiers() throws {
        let turns = try prepare([
            ChatMessage(role: .assistant, parts: [.text("hola")]),
            ChatMessage(role: .user, text: "  \n"),
            ChatMessage(role: .assistant, parts: [call("call_0"), call("call_1")]),
            ChatMessage(role: .tool, parts: [result("ghost", "nadie lo pidió"), result("call_1", "uno")]),
            ChatMessage(role: .user, text: "sigue"),
            ChatMessage(role: .tool, parts: [result("call_0", "tarde")]),
            // This server starts again from call_0 in each turn.
            ChatMessage(role: .assistant, parts: [call("call_0")]),
        ])
        guard case .user = turns[0], case .assistant(let first) = turns[1], case .results(let results) = turns[2], case .user(let next) = turns[3], case .assistant(let second) = turns[4], case .results(let last) = turns[5] else {
            Issue.record("unexpected turns: \(turns)"); return
        }
        #expect(first.count == 3)
        #expect(results.map(\.output) == ["tarde", "uno"])
        #expect(next == [.text("sigue")])
        #expect(last.map(\.output) == [History.interrupted] && last[0].isError)
        guard case .toolCall(let repeated)? = second.first else { Issue.record("no call"); return }
        #expect(repeated.id != "call_0" && repeated.id == last[0].callID)
    }

    @Test func sameInputSameOutput() throws {
        let messages = [ChatMessage(role: .user, text: "a"), ChatMessage(role: .assistant, parts: [call("weird id/ñ")]), ChatMessage(role: .tool, parts: [result("weird id/ñ", "b")])]
        func identifiers() throws -> [String] { try prepare(messages).flatMap { turn in if case .results(let results) = turn { return results.map(\.callID) }; return [] } }
        #expect(try identifiers() == identifiers())
        #expect(try identifiers()[0].range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil)
    }

    @Test func onlyItsOwnBlocksGoBack() throws {
        let block = ContentPart.opaque(provider: "c", ["type": "thinking"]), foreign = ContentPart.opaque(provider: "other", ["type": "reasoning"])
        func kept(_ writer: ModelRef?) throws -> Int {
            let turns = try prepare([ChatMessage(role: .user, text: "a"), ChatMessage(role: .assistant, parts: [block, foreign, .text("b")], model: writer), ChatMessage(role: .user, text: "c")])
            guard case .assistant(let parts) = turns[1] else { return -1 }
            return parts.count - 1
        }
        #expect(try kept(ModelRef(provider: "c", model: "m")) == 1 && kept(nil) == 1)
        #expect(try kept(ModelRef(provider: "c", model: "another")) == 0 && kept(ModelRef(provider: "other", model: "m")) == 0)
    }

    @Test func whatTheModelCannotReadIsSaid() throws {
        let blind = ModelRecord(ModelInfo(ref: ModelRef(provider: "c", model: "m"), name: "M", capabilities: [.tools]))
        let parts: [ContentPart] = [.image(Blob(name: "foto.png", mimeType: "image/png", data: Data([1]))), .file(Blob(name: "notas.csv", mimeType: "text/csv", data: Data("a;b".utf8))), .file(Blob(name: "x.zip", mimeType: "application/zip", data: Data([0, 1])))]
        guard case .user(let sent) = try prepare([ChatMessage(role: .user, parts: parts)], record: blind)[0] else { Issue.record("no user turn"); return }
        let texts = sent.compactMap { if case .text(let text) = $0 { return text }; return nil }
        #expect(texts.count == 3)
        #expect(texts[0].contains("foto.png") && texts[1].contains("a;b") && texts[2].contains("x.zip"))
    }

    @Test func nothingToSendIsAnErrorForThePerson() {
        #expect(throws: AsterError.self) { try prepare([ChatMessage(role: .user, text: " ")]) }
    }
}
