import Foundation

/// A key combination however it is written: "cmd+shift+delete", "⇧⌘⌫", "Command-Q".
struct Chord: Hashable, Sendable {
    struct Modifiers: OptionSet, Hashable, Sendable {
        let rawValue: UInt8
        static let command = Self(rawValue: 1), shift = Self(rawValue: 2), option = Self(rawValue: 4), control = Self(rawValue: 8), function = Self(rawValue: 16)
    }
    var key: String
    var modifiers: Modifiers = []

    private static let modifierNames: [String: Modifiers] = [
        "cmd": .command, "command": .command, "comando": .command, "meta": .command, "super": .command, "⌘": .command, "shift": .shift, "mayus": .shift, "mayusculas": .shift, "⇧": .shift,
        "opt": .option, "option": .option, "alt": .option, "opcion": .option, "⌥": .option, "ctrl": .control, "control": .control, "⌃": .control, "^": .control, "fn": .function, "globe": .function
    ]
    private static let keyNames: [String: String] = [
        "⌫": "delete", "backspace": "delete", "retroceso": "delete", "borrar": "delete", "suprimir": "forwarddelete", "⌦": "forwarddelete", "del": "forwarddelete",
        "⏎": "return", "↩": "return", "↵": "return", "enter": "return", "intro": "return", "⌤": "return", "esc": "escape", "⎋": "escape", "⇥": "tab", "␣": "space", "espacio": "space", "barra": "space"
    ]
    private static let known: Set<String> = Set(keyNames.values).union(["up", "down", "left", "right", "home", "end", "pageup", "pagedown", "power", "eject", "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8", "f9", "f10", "f11", "f12"])

    init(_ key: String, _ modifiers: Modifiers) { self.key = key; self.modifiers = modifiers }

    init?(_ text: String) {
        guard !text.isEmpty, text.utf8.count <= 48 else { return nil }
        var modifiers: Modifiers = [], key: String?, word = ""
        func take(_ word: String) -> Bool {
            if let modifier = Self.modifierNames[word] { modifiers.insert(modifier); return true }
            guard key == nil else { return false }
            let name = Self.keyNames[word] ?? word
            guard name.count == 1 || Self.known.contains(name) else { return false }
            key = name
            return true
        }
        var rest = text.lowercased()[...]
        // "cmd++" and "⌘-" are the zoom keys: a last sign with nothing to separate is the key.
        if let last = rest.last, last == "+" || last == "-", rest.dropLast().last.map({ "+ -".contains($0) || !$0.isASCII }) ?? true { key = String(last); rest.removeLast() }
        for character in rest {
            let separates = "+ -_".contains(character), symbol = !character.isASCII && !character.isLetter
            if separates || symbol {
                if !word.isEmpty { guard take(word) else { return nil }; word = "" }
                if symbol, character != "\u{FE0F}", !take(String(character)) { return nil }
            } else { word.append(character) }
        }
        if !word.isEmpty, !take(word) { return nil }
        guard let key else { return nil }
        self.init(key, modifiers)
    }
}

/// Combinations that lose work, delete, send or leave the session.
enum ChordRisk: Sendable {
    /// Moves to the Trash or deletes a message, except where it only deletes a line of text.
    case deletes
    case deletesForGood, forceQuit
    /// Only worth asking when the window says there is unsaved work.
    case quits
    case leavesSession
    /// ⌘⏎: the usual "send" of mail, chat and web forms.
    case sends

    static let table: [Chord: ChordRisk] = [
        Chord("delete", .command): .deletes, Chord("forwarddelete", .command): .deletes,
        Chord("delete", [.command, .option]): .deletesForGood, Chord("forwarddelete", [.command, .option]): .deletesForGood, Chord("delete", [.command, .shift]): .deletesForGood,
        Chord("delete", [.command, .shift, .option]): .deletesForGood,
        Chord("escape", [.command, .option]): .forceQuit, Chord("escape", [.command, .option, .shift]): .forceQuit,
        Chord("q", .command): .quits, Chord("q", [.command, .option]): .quits,
        Chord("q", [.command, .shift]): .leavesSession, Chord("q", [.command, .shift, .option]): .leavesSession, Chord("q", [.command, .control]): .leavesSession,
        Chord("power", [.command, .control]): .leavesSession, Chord("eject", [.command, .control]): .leavesSession, Chord("eject", [.command, .option, .control]): .leavesSession,
        Chord("return", .command): .sends, Chord("d", [.command, .shift]): .sends
    ]
}
