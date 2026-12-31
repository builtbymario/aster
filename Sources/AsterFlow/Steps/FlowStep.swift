import AsterKit
import Foundation

/// A control, by the number the model read in the snapshot, by a description a person would use, or both.
public struct Target: Sendable, Hashable {
    public var ref: Int?
    public var text: String
    public init(_ text: String) { self.text = text }
    public init(ref: Int, text: String = "") { self.ref = ref; self.text = text }
}

public enum ClickKind: String, Sendable, Hashable {
    case single, double, secondary
    /// Open an item: a click on the web, a double click on a file or a message.
    case open
}

public enum WaitCondition: Sendable, Hashable {
    case time(milliseconds: Int)
    case appears(String)
    case disappears(String)
    /// The window stops changing (a page finished loading).
    case settled
}

/// One thing to do on the Mac. Reflexes, recipes and models all write these, and one executor runs them.
public enum FlowStep: Sendable, Hashable {
    case openApp(String)
    case openURL(String)
    case openFile(String)
    case press(Target, ClickKind)
    /// A point of the last picture, in thousandths of its width and height. Only after a `look` with an image.
    case point(x: Int, y: Int, what: String)
    case check(Target, on: Bool)
    /// Gives a control a value: text in a field, an option in a popup, on or off in a switch.
    case set(Target, String, enter: Bool)
    /// Types into whatever has the focus.
    case type(String, enter: Bool)
    case key(KeyChord, times: Int)
    case menu([String])
    case scroll(Target?, ScrollDirection, amount: Double)
    case select(option: String, from: Target?)
    /// Searches inside the front app.
    case search(String)
    case wait(WaitCondition)
    case closeWindow
    case quitApp(String)
    case ask(String, options: [String])
    /// Read the screen again before going on; with `image`, also a picture.
    case look(image: Bool)
    case say(String)
    case done(String)

    /// Talks or thinks, without touching the Mac.
    public var isConversational: Bool {
        switch self { case .ask, .look, .say, .done: true; default: false }
    }
    /// The control it acts on, when it names one.
    var target: Target? {
        switch self { case .press(let target, _), .check(let target, _), .set(let target, _, _): target; case .select(_, let list): list; case .scroll(let place, _, _): place; default: nil }
    }
    /// The step's own text, which is never written to the audit nor to a learned recipe as it is.
    var typedText: String? {
        switch self { case .set(_, let text, _), .type(let text, _), .search(let text): text; default: nil }
    }
}

// MARK: Keys

extension KeyChord: CustomStringConvertible {
    private static let names: [String: String] = {
        var map = ["enter": "return", "intro": "return", "retorno": "return", "return": "return", "tab": "tab", "tabulador": "tab", "tabulacion": "tab", "space": "space", "espacio": "space", "barra espaciadora": "space",
                   "escape": "escape", "esc": "escape", "delete": "delete", "backspace": "delete", "borrar": "delete", "retroceso": "delete", "suprimir": "delete", "up": "up", "arriba": "up", "flecha arriba": "up", "down": "down", "abajo": "down", "flecha abajo": "down",
                   "left": "left", "izquierda": "left", "flecha izquierda": "left", "right": "right", "derecha": "right", "flecha derecha": "right", "up arrow": "up", "down arrow": "down", "left arrow": "left", "right arrow": "right",
                   "home": "home", "end": "end", "fin": "end", "pageup": "pageup", "page up": "pageup", "retroceder pagina": "pageup", "pagedown": "pagedown", "page down": "pagedown", "avanzar pagina": "pagedown",
                   "↩": "return", "⏎": "return", "⇥": "tab", "⎋": "escape", "⌫": "delete", "↑": "up", "↓": "down", "←": "left", "→": "right"]
        for number in 1...12 { map["f\(number)"] = "f\(number)" }
        return map
    }()
    /// Letters as speech recognition writes them.
    private static let letters = ["ce": "c", "uve": "v", "ve": "v", "equis": "x", "zeta": "z", "ese": "s", "te": "t", "ene": "n", "efe": "f", "pe": "p", "erre": "r", "cu": "q", "be": "b", "de": "d", "ele": "l", "eme": "m", "ka": "k", "jota": "j", "hache": "h", "ge": "g", "see": "c", "vee": "v", "ess": "s"]
    private static let modifierNames: [String: Modifiers] = ["cmd": .command, "command": .command, "comando": .command, "meta": .command, "⌘": .command, "shift": .shift, "mayus": .shift, "mayusculas": .shift, "⇧": .shift,
        "alt": .option, "option": .option, "opcion": .option, "opt": .option, "⌥": .option, "ctrl": .control, "control": .control, "⌃": .control]

    /// "cmd+shift+s", "⇧⌘S", "comando mayúsculas ese", "intro". nil when any part is unknown.
    public init?(parsing text: String) {
        var modifiers: Modifiers = [], rest = text.trimmingCharacters(in: .whitespaces)
        while let first = rest.first, let modifier = Self.modifierNames[String(first)] { modifiers.insert(modifier); rest.removeFirst() }
        // "cmd++" and "cmd+-" carry a separator as their key.
        var signKey: String?
        if let last = rest.last, "+-".contains(last), rest.count > 1 { signKey = String(last); rest = String(rest.dropLast()) }
        let parts = rest.lowercased().folding(options: .diacriticInsensitive, locale: nil).split(whereSeparator: { $0 == "+" || $0 == " " || $0 == "-" }).map(String.init)
        var index = 0
        while index < parts.count, let modifier = Self.modifierNames[parts[index]] { modifiers.insert(modifier); index += 1 }
        let remaining = parts[index...].joined(separator: " ")
        if let signKey, remaining.isEmpty { self.init(signKey, modifiers); return }
        if let name = Self.names[remaining] { self.init(name, modifiers); return }
        if signKey == nil, remaining.count == 1 { self.init(remaining, modifiers); return }
        if remaining.isEmpty, rest.count == 1, !rest.isEmpty { self.init(rest.lowercased(), modifiers); return }
        guard !modifiers.isEmpty, let letter = Self.letters[remaining] else { return nil }
        self.init(letter, modifiers)
    }

    /// "cmd+shift+s": the form the policy, the model and the audit read.
    public var description: String {
        let parts: [(Modifiers, String)] = [(.control, "ctrl"), (.option, "alt"), (.shift, "shift"), (.command, "cmd")]
        return (parts.filter { modifiers.contains($0.0) }.map(\.1) + [key]).joined(separator: "+")
    }
    var isReturn: Bool { key == "return" }
}
