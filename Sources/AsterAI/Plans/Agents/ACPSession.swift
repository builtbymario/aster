import AsterKit
import Foundation

/// What an ACP agent lets its client choose in a session: the model, the effort and the mode.
struct ACPSession: Sendable {
    struct Choice: Sendable, Hashable { var value: String; var name: String }
    /// How to change a choice: with a configuration option, or with the calls that came before them.
    enum Setter: Sendable, Hashable { case option(String), mode, model }
    struct Selector: Sendable { var setter: Setter; var current: String?; var choices: [Choice] }

    let id: String
    private(set) var model: Selector?
    private(set) var effort: Selector?
    private(set) var mode: Selector?

    init?(_ answer: JSONValue) {
        guard let id = answer["sessionId"]?.string, !id.isEmpty else { return nil }
        self.id = id
        read(options: answer["configOptions"])
        if mode == nil { mode = Self.selector(.mode, answer.at("modes", "currentModeId"), answer.at("modes", "availableModes"), key: "id") }
        // Removed from the protocol before it was final, but several agents still answer it.
        if model == nil { model = Self.selector(.model, answer.at("models", "currentModelId"), answer.at("models", "availableModels"), key: "modelId") }
    }
    /// Every change answers with the whole list, because the efforts depend on the model.
    mutating func read(options: JSONValue?) {
        guard let options = options?.array else { return }
        func find(_ category: String) -> Selector? {
            let match = options.first { $0["category"]?.string == category } ?? options.first { $0["id"]?.string == category }
            guard let match, let id = match["id"]?.string else { return nil }
            // Some agents group their models by maker.
            let flat = (match["options"]?.array ?? []).flatMap { $0["options"]?.array ?? [$0] }
            return Self.selector(.option(id), match["currentValue"], .array(flat), key: "value")
        }
        model = find("model") ?? model
        mode = find("mode") ?? mode
        effort = find("thought_level")
    }
    private static func selector(_ setter: Setter, _ current: JSONValue?, _ list: JSONValue?, key: String) -> Selector? {
        let choices = (list?.array ?? []).compactMap { item in item[key]?.string.map { Choice(value: $0, name: item["name"]?.string ?? $0) } }
        return choices.isEmpty ? nil : Selector(setter: setter, current: current?.string, choices: choices)
    }

    // MARK: Modes that do not ask

    /// "https://…/session-modes#autopilot", "accept-edits" and "acceptEdits" are written alike.
    private static func plain(_ mode: String) -> String {
        (mode.split(separator: "#").last.map(String.init) ?? mode).lowercased().filter { $0.isLetter }
    }
    private static let unattended: Set<String> = ["auto", "yolo", "autopilot", "bypass", "bypasspermissions", "acceptedits", "autoedit", "dontask", "fullaccess", "fullauto", "alwaysapprove", "autoapprove"]
    private static let cautious = ["default", "ask", "manual", "normal", "agent", "plan", "readonly"]

    enum Caution: Sendable, Hashable { case fine, change(String), impossible }
    /// Aster never lets an agent act without asking, whatever it was set to when used on its own.
    var caution: Caution {
        guard let mode, let current = mode.current, Self.unattended.contains(Self.plain(current)) else { return .fine }
        for name in Self.cautious { if let choice = mode.choices.first(where: { Self.plain($0.value) == name }) { return .change(choice.value) } }
        return .impossible
    }
}
