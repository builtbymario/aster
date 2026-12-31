import AsterKit
import Foundation
@testable import AsterAI

func fixture(_ name: String) throws -> Data {
    guard let url = Bundle.module.url(forResource: "Fixtures/" + name, withExtension: nil) else { throw AsterError(.notFound, name) }
    return try Data(contentsOf: url)
}

extension WireCodec {
    /// What an answer means, fed in pieces that end at `cuts`.
    func decode(_ data: Data, cuts: [Int] = []) throws -> [ModelEvent] {
        var parser = ServerSentEvents(), decoder = decoder(), events: [ModelEvent] = [], start = 0, problem: (any Error)?
        func read(_ event: ServerSentEvent) { do { try decoder.read(event) { events.append($0) } } catch { problem = problem ?? error } }
        for end in cuts + [data.count] { try parser.feed(data[start..<end], read); start = end }
        try parser.finish(read)
        if let problem { throw problem }
        try decoder.finish { events.append($0) }
        return events
    }
    func decode(_ text: String) throws -> [ModelEvent] { try decode(Data(text.utf8)) }
}
extension [ModelEvent] {
    var text: String { compactMap { if case .text(let text) = $0 { return text }; return nil }.joined() }
    var reasoning: String { compactMap { if case .reasoning(let text) = $0 { return text }; return nil }.joined() }
    var calls: [ToolCall] { compactMap { if case .toolCall(let call) = $0 { return call }; return nil } }
    var opaque: [ContentPart] { compactMap { if case .opaque(let provider, let value) = $0 { return .opaque(provider: provider, value) }; return nil } }
    var usage: TokenUsage? { reversed().lazy.compactMap { if case .usage(let usage) = $0 { return usage }; return nil }.first }
    var activities: [String] { compactMap { if case .activity(let text) = $0 { return text }; return nil } }
    /// The message an agent would store: blocks, text and calls in the order they came.
    var message: ChatMessage {
        var parts: [ContentPart] = []
        for event in self {
            switch event {
            case .text(let text): if case .text(let earlier)? = parts.last { parts[parts.count - 1] = .text(earlier + text) } else { parts.append(.text(text)) }
            case .opaque(let provider, let value): parts.append(.opaque(provider: provider, value))
            case .toolCall(let call): parts.append(.toolCall(call))
            default: break
            }
        }
        return ChatMessage(role: .assistant, parts: parts)
    }
}

/// Answers from a script, in order, and remembers what was asked.
final class ScriptedTransport: HTTPTransport {
    struct Answer: Sendable {
        var status = 200
        var headers: [String: String] = ["content-type": "text/event-stream"]
        var body = Data()
        static func json(_ value: JSONValue, status: Int = 200, headers: [String: String] = [:]) -> Answer {
            Answer(status: status, headers: headers.merging(["content-type": "application/json"]) { own, _ in own }, body: value.data())
        }
    }
    private let state: Locked<(answers: [Answer], requests: [HTTPRequest])>
    private let respond: (@Sendable (HTTPRequest) -> Answer?)?
    init(_ answers: [Answer]) { state = Locked((answers, [])); respond = nil }
    init(_ respond: @escaping @Sendable (HTTPRequest) -> Answer?) { state = Locked(([], [])); self.respond = respond }
    var requests: [HTTPRequest] { state.withLock { $0.requests } }
    func open(_ request: HTTPRequest) async throws -> (HTTPResponse, AsyncThrowingStream<Data, Error>) {
        let next = state.withLock { state -> Answer? in
            state.requests.append(request)
            return respond == nil && !state.answers.isEmpty ? state.answers.removeFirst() : nil
        }
        guard let answer = next ?? respond?(request) else { throw AsterError(.network, "no answer") }
        return (HTTPResponse(status: answer.status, headers: answer.headers), AsyncThrowingStream { $0.yield(answer.body); $0.finish() })
    }
}
extension HTTPRequest {
    var json: JSONValue { body.flatMap { try? JSONValue(parsing: $0) } ?? .null }
}

final class MemorySecrets: SecretStore {
    private let values = Locked<[String: String]>([:])
    init(_ initial: [String: String] = [:]) { values.withLock { $0 = initial } }
    var all: [String: String] { values.current }
    func secret(_ account: String) -> String? { values.current[account] }
    func setSecret(_ value: String?, for account: String) { values.withLock { $0[account] = value } }
}

struct StubGate: PolicyGate {
    var policy = ManagedPolicy()
    var blocked: @Sendable (ModelRef, String, ConnectionKind) -> String? = { _, _, _ in nil }
    func managed() -> ManagedPolicy { policy }
    func review(_ tool: ToolSpec, arguments: JSONValue, state: ActionState) -> Verdict { .allow }
    func review(_ step: ControlStep, state: ActionState) -> Verdict { .allow }
    func remember(_ request: ApprovalRequest) {}
    func refusal(model: ModelRef, vendor: String, kind: ConnectionKind) -> String? { blocked(model, vendor, kind) }
    func redact(_ text: String) -> Redaction { Redaction(text: text) }
}
extension JSONValue {
    /// Follows keys and positions.
    func dig(_ path: Any...) -> JSONValue? {
        path.reduce(self as JSONValue?) { value, step in (step as? String).flatMap { value?[$0] } ?? (step as? Int).flatMap { value?[$0] } }
    }
}
