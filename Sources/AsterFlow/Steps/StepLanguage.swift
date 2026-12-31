import AsterKit
import Foundation

/// The language models write: one JSON object per line. Unknown verbs, keys and wrong types are
/// refused rather than repaired, because a repaired step is a guess.
public struct StepError: Error, Sendable, Hashable, CustomStringConvertible {
    /// In English: only the model reads it.
    public var description: String
    init(_ description: String) { self.description = description }
}

extension FlowStep {
    static let longestText = 20_000
    private static let comments: Set<String> = ["do", "why", "note", "reason"]

    public init(json: JSONValue) throws(StepError) {
        guard let object = json.object, let verb = object["do"]?.string else { throw StepError("each step needs a \"do\"") }
        var used = Self.comments
        func value(_ key: String) -> JSONValue? { used.insert(key); return object[key].flatMap { $0.isNull ? nil : $0 } }
        func text(_ key: String, optional: Bool = false) throws(StepError) -> String {
            guard let found = value(key) else { if optional { return "" }; throw StepError("\(verb) needs \"\(key)\"") }
            guard let string = found.string ?? found.int.map(String.init), string.count <= Self.longestText else { throw StepError("\"\(key)\" must be a text") }
            if !optional, string.isEmpty { throw StepError("\"\(key)\" is empty") }
            return string
        }
        func flag(_ key: String, _ fallback: Bool) throws(StepError) -> Bool {
            guard let found = value(key) else { return fallback }
            guard let flag = found.bool else { throw StepError("\"\(key)\" must be true or false") }
            return flag
        }
        func target(_ key: String = "target") throws(StepError) -> Target {
            guard let found = value(key) else { throw StepError("\(verb) needs \"\(key)\"") }
            if let ref = found.int { return Target(ref: ref) }
            guard let string = found.string?.trimmingCharacters(in: .whitespaces), !string.isEmpty, string.count <= 300 else { throw StepError("\"\(key)\" must be an element number or a description") }
            if string.hasPrefix("#"), let ref = Int(string.dropFirst()) { return Target(ref: ref) }
            return Target(string)
        }
        func strings(_ key: String) throws(StepError) -> [String] {
            guard let found = value(key) else { return [] }
            guard let list = found.array, list.count <= 12 else { throw StepError("\"\(key)\" must be a list of texts") }
            let texts = list.compactMap(\.string).filter { !$0.isEmpty }
            guard texts.count == list.count else { throw StepError("\"\(key)\" must be a list of texts") }
            return texts
        }

        let step: FlowStep
        switch verb {
        case "open":
            if object["file"] != nil { step = .openFile(try text("file")) }
            else if object["url"] != nil { step = .openURL(try Self.address(try text("url"))) }
            else { step = .openApp(try text("app")) }
        case "url": step = .openURL(try Self.address(try text("url")))
        case "press":
            let kind = try text("kind", optional: true)
            guard let click = kind.isEmpty ? .single : ClickKind(rawValue: kind) else { throw StepError("kind must be single, double, secondary or open") }
            step = .press(try target(), click)
        case "point":
            guard let x = value("x")?.int, let y = value("y")?.int, (0...1000).contains(x), (0...1000).contains(y) else { throw StepError("point needs x and y between 0 and 1000") }
            step = .point(x: x, y: y, what: try text("what"))
        case "check": step = .check(try target(), on: try flag("on", true))
        case "set": step = .set(try target(), try text("text"), enter: try flag("enter", false))
        case "type": step = .type(try text("text"), enter: try flag("enter", false))
        case "key":
            guard let chord = KeyChord(parsing: try text("keys")) else { throw StepError("unknown keys") }
            let times = value("times")?.int ?? 1
            guard (1...50).contains(times) else { throw StepError("times must be between 1 and 50") }
            step = .key(chord, times: times)
        case "menu":
            let path = try strings("path")
            guard !path.isEmpty else { throw StepError("menu needs \"path\"") }
            step = .menu(path)
        case "scroll":
            guard let direction = ScrollDirection(rawValue: try text("dir")) else { throw StepError("dir must be up, down, left or right") }
            let amount = value("amount")?.number ?? 1
            guard amount > 0, amount <= 20 else { throw StepError("amount must be between 0 and 20 pages") }
            step = .scroll(object["target"] == nil ? nil : try target(), direction, amount: amount)
        case "select": step = .select(option: try text("option"), from: object["target"] == nil ? nil : try target())
        case "search": step = .search(try text("text"))
        case "wait":
            if object["for"] != nil { step = .wait(.appears(try text("for"))) }
            else if object["gone"] != nil { step = .wait(.disappears(try text("gone"))) }
            else if let ms = value("ms")?.int {
                guard (1...60_000).contains(ms) else { throw StepError("ms must be between 1 and 60000") }
                step = .wait(.time(milliseconds: ms))
            } else { step = .wait(.settled) }
        case "close": step = .closeWindow
        case "quit": step = .quitApp(try text("app"))
        case "ask": step = .ask(try text("text"), options: try strings("options"))
        case "look": step = .look(image: try flag("image", false))
        case "say": step = .say(try text("text"))
        case "done": step = .done(try text("text", optional: true))
        default: throw StepError("unknown step \"\(verb.prefix(40))\"")
        }
        if let extra = object.keys.first(where: { !used.contains($0) }) { throw StepError("\(verb) does not take \"\(extra.prefix(40))\"") }
        self = step
    }

    private static func address(_ text: String) throws(StepError) -> String {
        guard let url = Places.webAddress(text) else { throw StepError("url must be an http or https address") }
        return url
    }

    /// The same language, for prompts, history and recipes. Reading it back gives the same step.
    public var json: JSONValue {
        func object(_ verb: String, _ pairs: (String, JSONValue?)...) -> JSONValue {
            var map: [String: JSONValue] = ["do": .string(verb)]
            for (key, value) in pairs { if let value { map[key] = value } }
            return .object(map)
        }
        func name(_ target: Target) -> JSONValue { target.ref.map { .int($0) } ?? .string(target.text) }
        switch self {
        case .openApp(let app): return object("open", ("app", .string(app)))
        case .openURL(let url): return object("url", ("url", .string(url)))
        case .openFile(let path): return object("open", ("file", .string(path)))
        case .press(let target, let kind): return object("press", ("target", name(target)), ("kind", kind == .single ? nil : .string(kind.rawValue)))
        case .point(let x, let y, let what): return object("point", ("x", .int(x)), ("y", .int(y)), ("what", .string(what)))
        case .check(let target, let on): return object("check", ("target", name(target)), ("on", .bool(on)))
        case .set(let target, let text, let enter): return object("set", ("target", name(target)), ("text", .string(text)), ("enter", enter ? true : nil))
        case .type(let text, let enter): return object("type", ("text", .string(text)), ("enter", enter ? true : nil))
        case .key(let chord, let times): return object("key", ("keys", .string(chord.description)), ("times", times == 1 ? nil : .int(times)))
        case .menu(let path): return object("menu", ("path", .array(path.map { .string($0) })))
        case .scroll(let target, let direction, let amount): return object("scroll", ("dir", .string(direction.rawValue)), ("amount", amount == 1 ? nil : .double(amount)), ("target", target.map(name)))
        case .select(let option, let target): return object("select", ("option", .string(option)), ("target", target.map(name)))
        case .search(let text): return object("search", ("text", .string(text)))
        case .wait(.time(let ms)): return object("wait", ("ms", .int(ms)))
        case .wait(.appears(let text)): return object("wait", ("for", .string(text)))
        case .wait(.disappears(let text)): return object("wait", ("gone", .string(text)))
        case .wait(.settled): return object("wait")
        case .closeWindow: return object("close")
        case .quitApp(let app): return object("quit", ("app", .string(app)))
        case .ask(let text, let options): return object("ask", ("text", .string(text)), ("options", options.isEmpty ? nil : .array(options.map { .string($0) })))
        case .look(let image): return object("look", ("image", image ? true : nil))
        case .say(let text): return object("say", ("text", .string(text)))
        case .done(let text): return object("done", ("text", text.isEmpty ? nil : .string(text)))
        }
    }
}

extension FlowStep: Codable {
    public init(from decoder: Decoder) throws { try self.init(json: JSONValue(from: decoder)) }
    public func encode(to encoder: Encoder) throws { try json.encode(to: encoder) }
}
