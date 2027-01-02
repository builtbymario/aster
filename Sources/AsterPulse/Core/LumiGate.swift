import AsterKit
import Foundation

/// The person's own rules for Lumi, in front of the general gate. It only acts on Lumi's runs. It can
/// make an answer stricter; it turns a question into a yes only for reversible actions the person
/// allowed for good, in a responsibility that may act, away from outside text and company limits.
public final class LumiGate: PolicyGate {
    private let base: any PolicyGate
    private let rules = Locked<[LumiActionKind: ActionRule]>([:])
    public init(_ base: any PolicyGate) { self.base = base }

    func use(_ preferences: LumiPreferences) { rules.withLock { $0 = preferences.actions } }

    public func managed() async -> ManagedPolicy { await base.managed() }
    public func remember(_ request: ApprovalRequest) async { await base.remember(request) }
    public func refusal(model: ModelRef, vendor: String, kind: ConnectionKind) async -> String? { await base.refusal(model: model, vendor: vendor, kind: kind) }
    public func redact(_ text: String) async -> Redaction { await base.redact(text) }
    public func redact(_ file: Blob) async -> FileRedaction { await base.redact(file) }

    public func review(_ tool: ToolSpec, arguments: JSONValue, state: ActionState) async -> Verdict {
        let verdict = await base.review(tool, arguments: arguments, state: state)
        guard state.feature == "lumi", [.writeExternal, .irreversible, .control].contains(tool.effect), let rule = rules.current[Self.kind(of: tool)] else { return verdict }
        if rule == .allow, case .ask = verdict, tool.effect == .writeExternal, !state.exposed, state.autonomy == .act {
            let policy = await base.managed()
            return policy.alwaysAskForWrites == true || policy.maximumAutonomy.map({ $0 < .act }) ?? false ? verdict : .allow
        }
        return Self.stricter(verdict, rule, state)
    }
    public func review(_ step: ControlStep, state: ActionState) -> Verdict {
        let verdict = base.review(step, state: state)
        guard state.feature == "lumi", let rule = rules.current[.mac] else { return verdict }
        return Self.stricter(verdict, rule, state)
    }

    private static func stricter(_ verdict: Verdict, _ rule: ActionRule, _ state: ActionState) -> Verdict {
        switch (rule, verdict) {
        case (_, .block), (_, .handOff), (.allow, _): verdict
        case (.handOff, _): .handOff(reason: L("Elegiste hacer tú este tipo de acción."))
        case (.ask, .allow): .ask(reason: L("Elegiste que Lumi pregunte antes."), canRemember: false)
        // On its own initiative Lumi was not asked for it, whatever its brief says.
        case (.allowWhenRequested, .allow) where state.autonomy != nil: .ask(reason: L("Elegiste que Lumi haga esto solo si se lo pides."), canRemember: false)
        default: verdict
        }
    }

    static func kind(of tool: ToolSpec) -> LumiActionKind {
        if tool.effect == .control { return .mac }
        let words = Set(tool.name.lowercased().split { !$0.isLetter }.map(String.init))
        func has(_ names: String...) -> Bool { names.contains { name in words.contains(name) || words.contains(name + "s") } }
        if has("mail", "email", "gmail", "message") { return .mail }
        if has("calendar", "event", "meeting") { return .calendar }
        if has("reminder") { return .reminders }
        if has("pay", "payment", "buy", "purchase", "order", "checkout") { return .purchases }
        if has("file", "folder", "document") { return .files }
        if has("web", "http", "url", "publish", "post", "browser") { return .web }
        return .other
    }
}
