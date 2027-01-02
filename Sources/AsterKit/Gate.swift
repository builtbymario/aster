import Foundation

// One gate for every action, whoever proposes it: a chat, a mission, Lumi or Estela.
// AsterPolicy implements it. It decides from code and settings, never from what a model says.

/// What the gate knows about the moment an action is proposed.
public struct ActionState: Sendable, Hashable {
    /// "chat", "mission", "lumi", "flow".
    public var feature: String
    public var conversation: UUID?
    /// The conversation has read content written by others.
    public var exposed: Bool
    /// Set when Lumi acts on its own; nil when the person is driving.
    public var autonomy: Autonomy?
    /// What the person literally asked for in this turn, to recognise a requested action.
    public var request: String
    public init(feature: String, conversation: UUID? = nil, exposed: Bool = false, autonomy: Autonomy? = nil, request: String = "") {
        self.feature = feature; self.conversation = conversation; self.exposed = exposed; self.autonomy = autonomy; self.request = request
    }
}

public enum Verdict: Sendable, Hashable {
    case allow
    case ask(reason: String, canRemember: Bool)
    /// The person has to do this step: a password, a captcha, a payment confirmation.
    case handOff(reason: String)
    case block(reason: String)
}

/// One step Estela is about to take on the Mac, in words.
public struct ControlStep: Sendable, Hashable {
    public var bundleID: String
    public var app: String
    public var window: String
    /// The page, when the app is a browser.
    public var url: String?
    /// "press", "set", "type", "key", "open", "menu", "scroll", "drag".
    public var verb: String
    /// The control's visible name.
    public var target: String
    /// Text to type, when there is any.
    public var text: String?
    public var secureField: Bool
    public init(bundleID: String, app: String, window: String = "", url: String? = nil, verb: String, target: String = "", text: String? = nil, secureField: Bool = false) {
        self.bundleID = bundleID; self.app = app; self.window = window; self.url = url; self.verb = verb
        self.target = target; self.text = text; self.secureField = secureField
    }
}

public struct Redaction: Sendable, Hashable {
    public var text: String
    /// Placeholder → original, to restore the model's answer locally ("[EMAIL_1]" → "ana@…").
    public var replacements: [String: String]
    public init(text: String, replacements: [String: String] = [:]) { self.text = text; self.replacements = replacements }
    /// One pass from left to right that never re-reads what it put back: an original may itself look like a placeholder.
    public func restore(_ answer: String) -> String {
        guard let longest = replacements.keys.map(\.count).max() else { return answer }
        var out = "", rest = answer[...]
        while let open = rest.firstIndex(of: "[") {
            out += rest[..<open]; rest = rest[open...]
            if let close = rest.prefix(longest).firstIndex(of: "]"), let value = replacements[String(rest[...close])] { out += value; rest = rest[rest.index(after: close)...] } else { out.append(rest.removeFirst()) }
        }
        return out + rest
    }
}

/// What may leave the Mac in place of a file: the same one, its text with data hidden, or the picture
/// with some lines covered.
public struct FileRedaction: Sendable, Hashable {
    public var file: Blob
    public var replacements: [String: String]
    public init(file: Blob, replacements: [String: String] = [:]) { self.file = file; self.replacements = replacements }
    /// The file whose text was searched: the same one when there was nothing to hide, or else the text without it.
    public init(_ file: Blob, type: String? = nil, hidden: Redaction) {
        guard !hidden.replacements.isEmpty else { self.init(file: file); return }
        self.init(file: Blob(name: file.name, mimeType: type ?? file.mimeType, data: Data(hidden.text.utf8)), replacements: hidden.replacements)
    }
}

public protocol PolicyGate: Sendable {
    /// The merged company policy; empty when there is none.
    func managed() async -> ManagedPolicy
    func review(_ tool: ToolSpec, arguments: JSONValue, state: ActionState) async -> Verdict
    /// Synchronous and allocation-light: Estela calls it before every step.
    func review(_ step: ControlStep, state: ActionState) -> Verdict
    /// Remembers an "always allow" the person chose.
    func remember(_ request: ApprovalRequest) async
    /// nil when the model may be used; otherwise why not.
    func refusal(model: ModelRef, vendor: String, kind: ConnectionKind) async -> String?
    /// Hides personal data and secrets when the policy or the person asks for it; otherwise returns the text as is.
    func redact(_ text: String) async -> Redaction
    /// The same for a file. One that cannot be checked becomes a note that says so.
    func redact(_ file: Blob) async -> FileRedaction
}
extension PolicyGate {
    /// Only text files: looking inside the others takes more than a gate usually has.
    public func redact(_ file: Blob) async -> FileRedaction {
        guard let text = file.text else { return FileRedaction(file: file) }
        return FileRedaction(file, hidden: await redact(text))
    }
}
