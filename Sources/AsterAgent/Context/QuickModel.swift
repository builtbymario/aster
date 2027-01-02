import AsterKit
import AsterPolicy
import Foundation

/// One question and one answer, without tools or history: titles, summaries, memories, plans, reviews.
struct QuickModel: Sendable {
    struct Answer: Sendable { var text: String; var usage: TokenUsage; var cost: Double?; var model: ModelRef }
    let models: any ModelRouting
    let gate: any PolicyGate

    func ask(_ question: String, instructions: String, route: ModelRoute = .automatic(.fast), effort: Effort? = .minimal, schema: JSONValue? = nil,
             maxTokens: Int? = nil, context: UsageContext) async throws -> Answer {
        let model = try await models.resolve(route), info = await models.info(for: model)
        let local = await models.isLocal(model)
        let redactor = OutgoingRedactor(gate: gate)
        let words = local ? question : await redactor.redact(question)
        let system = local ? instructions : await redactor.redact(instructions)
        let request = ModelRequest(model: model.model, instructions: system, messages: [ChatMessage(role: .user, text: words)], effort: effort,
                                   maxOutputTokens: maxTokens, responseSchema: schema)
        var text = "", usage = TokenUsage(), reason: FinishReason?
        // A local model is asked by name, so that nothing unredacted can fall back to a cloud one.
        for try await event in models.stream(request, using: local ? .exact(model) : route, context: context) {
            switch event {
            case .text(let piece): text += piece
            case .usage(let latest): usage = usage.merged(latest)
            case .finished(let why): reason = why
            default: break
            }
        }
        try Task.checkCancellation()
        if reason == .refusal { throw AsterError.refused }
        if text.trimmed.isEmpty { throw AsterError(.invalidResponse, L("El modelo no ha devuelto ninguna respuesta. Inténtalo de nuevo o elige otro modelo.")) }
        let restored = StreamRestorer(await redactor.originals).restore(text)
        return Answer(text: restored, usage: usage, cost: info?.pricing.map(usage.cost), model: model)
    }

    /// Asks for data that follows a schema; a wrong answer is sent back once with what is wrong.
    func askJSON(_ question: String, instructions: String, route: ModelRoute = .automatic(.fast), effort: Effort? = .minimal, schema: JSONValue,
                 maxTokens: Int? = nil, context: UsageContext, check: @Sendable (JSONValue) -> [String] = { _ in [] }) async throws -> (value: JSONValue, answer: Answer) {
        var prompt = question, spent = TokenUsage(), cost: Double? = 0
        for attempt in 0..<2 {
            var answer = try await ask(prompt, instructions: instructions + "\n\nAnswer only with one JSON object that follows this schema:\n" + schema.text(),
                                       route: route, effort: effort, schema: schema, maxTokens: maxTokens, context: context)
            spent = spent + answer.usage
            cost = cost.flatMap { total in answer.cost.map { total + $0 } }
            answer.usage = spent; answer.cost = cost
            let value = JSONValue(lastObjectIn: answer.text)
            let problems = value.map { value in SchemaCheck.problems(value, schema).ifEmpty(check(value)) } ?? ["the answer is not a JSON object"]
            if let value, problems.isEmpty { return (value, answer) }
            if attempt == 0 { prompt = question + "\n\nYour previous answer was:\n" + answer.text.shortened(to: 6_000) + "\n\nIt is not valid: " + problems.prefix(8).joined(separator: "; ") + ". Send the corrected object." }
        }
        throw AsterError(.invalidResponse, L("El modelo no ha respondido con el formato esperado. Inténtalo de nuevo o elige otro modelo."))
    }
}

private extension [String] { func ifEmpty(_ other: @autoclosure () -> [String]) -> [String] { isEmpty ? other() : self } }

extension AsterError {
    static var refused: AsterError { AsterError(.refused, L("El modelo no ha querido responder a esto. Reformula la petición o prueba con otro modelo.")) }
}
extension ModelRouting {
    /// Whether what is sent stays on this Mac or the local network.
    func isLocal(_ ref: ModelRef) async -> Bool {
        let kind = await kind(of: ref)
        return kind == .local || kind == .onDevice
    }
}
extension TokenUsage {
    /// Providers report usage in pieces or as a growing total; the largest of each field covers both.
    func merged(_ other: TokenUsage) -> TokenUsage {
        TokenUsage(input: max(input, other.input), output: max(output, other.output), cachedInput: max(cachedInput, other.cachedInput), cacheWrite: max(cacheWrite, other.cacheWrite))
    }
    var total: Int { input + output }
}
