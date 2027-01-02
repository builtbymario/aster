import AsterKit
import Foundation

/// The conversation with the model about one task: what it sees, what it answered and what came of it.
struct FlowPlanner: Sendable {
    /// A first request made before the person finished speaking.
    struct Opening: Sendable { var planner: FlowPlanner; var stream: AsyncThrowingStream<ModelEvent, Error> }

    let router: any ModelRouting, route: ModelRoute, usage: UsageContext, gate: any PolicyGate
    let task: String
    private(set) var refs = RefTable()
    private var messages: [ChatMessage] = []
    private var shown: ElementIndex?
    /// Everything that happened, in case the conversation starts over.
    private var history: [String] = []
    private var replacements: [String: String] = [:]
    /// Older looks only cost tokens: after a few turns it starts over with a full one.
    private static let longest = 7

    init(router: any ModelRouting, route: ModelRoute, usage: UsageContext, gate: any PolicyGate, task: String) {
        self.router = router; self.route = route; self.usage = usage; self.gate = gate; self.task = task
    }

    /// Whether a model may see this window. Some apps never leave the Mac.
    static func refusal(to index: ElementIndex, gate: any PolicyGate, state: ActionState) -> String? {
        let step = ControlStep(bundleID: index.snapshot.app.bundleID, app: index.snapshot.app.name, window: index.place, url: index.snapshot.url, verb: "look")
        switch gate.review(step, state: state) {
        case .allow, .ask: return nil
        case .block(let reason), .handOff(let reason): return reason
        }
    }

    /// Adds what the window looks like now and what came of the last steps.
    mutating func observe(_ index: ElementIndex, notes: [String] = [], picture: Blob? = nil) async {
        history += notes
        let options = SnapshotEncoder.Options(task: task)
        // Only the last picture is worth its tokens.
        for i in messages.indices { messages[i].parts.removeAll { if case .image = $0 { true } else { false } } }
        var text = ""
        if messages.last?.role == .assistant, messages.count < Self.longest, let shown, let changes = SnapshotEncoder.diff(from: shown, to: index, refs: &refs, options: options) {
            text = "Results:\n" + notes.joined(separator: "\n") + "\nWhat changed on screen (+ new, ~ changed, - gone):\n<screen>\n" + changes.text + "</screen>"
        } else if messages.last?.role == .assistant, messages.count < Self.longest {
            text = "Results:\n" + notes.joined(separator: "\n") + "\n<screen>\n" + SnapshotEncoder.encode(index, refs: &refs, options: options).text + "</screen>"
        } else {
            messages = []
            let past = history.isEmpty ? "" : "\nAlready happened:\n" + history.suffix(30).joined(separator: "\n")
            text = "Task: " + task + past + "\n<screen>\n" + SnapshotEncoder.encode(index, refs: &refs, options: options).text + "</screen>"
        }
        shown = index
        let hidden = await gate.redact(text)
        replacements.merge(hidden.replacements) { $1 }
        var parts = [ContentPart.text(hidden.text)]
        if let picture {
            let shown = await gate.redact(picture).file
            parts.append(shown.text.map(ContentPart.text) ?? .image(shown))
        }
        messages.append(ChatMessage(role: .user, parts: parts))
    }

    func stream() -> AsyncThrowingStream<ModelEvent, Error> {
        router.stream(ModelRequest(model: "", instructions: FlowPrompt.instructions, messages: messages, effort: .low, maxOutputTokens: 1500, cacheKey: FlowPrompt.cacheKey), using: route, context: usage)
    }

    /// The steps that were used, exactly as the model wrote them.
    mutating func answered(_ steps: [FlowStep]) {
        guard !steps.isEmpty else { return }
        messages.append(ChatMessage(role: .assistant, text: steps.map { $0.json.text() }.joined(separator: "\n")))
    }

    /// Puts back what was hidden from the model.
    func restored(_ step: FlowStep) -> FlowStep {
        guard !replacements.isEmpty else { return step }
        return (try? FlowStep(json: step.json.mapStrings(Redaction(text: "", replacements: replacements).restore))) ?? step
    }

    func seesPictures() async -> Bool {
        guard let ref = try? await router.resolve(route), let info = await router.info(for: ref) else { return false }
        return info.capabilities.contains(.vision)
    }
}

extension JSONValue {
    func mapStrings(_ change: (String) -> String) -> JSONValue {
        switch self {
        case .string(let text): .string(change(text))
        case .array(let values): .array(values.map { $0.mapStrings(change) })
        case .object(let object): .object(object.mapValues { $0.mapStrings(change) })
        default: self
        }
    }
}
