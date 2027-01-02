import Foundation

/// What a person said about a control, taken apart: "el segundo botón Guardar al lado de Total".
public struct ElementQuery: Sendable, Hashable {
    /// What the control is wanted for. A button and a field may share a name; the purpose decides.
    public enum Purpose: Sendable, Hashable { case any, press, edit, toggle, choose }
    public var purpose: Purpose
    /// Every word said, without the leading article: compared first, in case it is literally the label.
    let whole: String
    var words: [String]
    var roles: [UIRole] = []
    var ordinal: Int?
    var relation: Lexicon.Relation?
    var anchor: [String] = []

    public init(_ description: String, purpose: Purpose = .any) { self.init(description, purpose: purpose, placed: true) }

    private init(_ description: String, purpose: Purpose, placed: Bool) {
        self.purpose = purpose
        var words = Fold.words(description)
        // "+" and "×" have no letters; people and models still name buttons by them.
        if words.isEmpty, let sign = Lexicon.signs[description.trimmingCharacters(in: .whitespaces)]?.first { words = [sign] }
        while words.count > 1, let first = words.first, Lexicon.articles.contains(first) { words.removeFirst() }
        whole = words.joined(separator: " ")
        self.words = words
        if placed { takeRelation() }
        takeOrdinal(); takeRole()
        self.words = Self.trimmed(self.words)
        if self.words.isEmpty, roles.isEmpty, ordinal == nil, relation == nil { self.words = words }
    }
    /// Without reading a place in it: "la política de privacidad", "el botón de guardar".
    var unplaced: ElementQuery { ElementQuery(whole, purpose: purpose, placed: false) }
    /// The words as they were said, in case "en la nube" or "segundo" are part of the name.
    var literal: ElementQuery {
        var copy = self
        copy.relation = nil; copy.anchor = []; copy.roles = []; copy.ordinal = nil
        copy.words = whole.split(separator: " ").map(String.init)
        return copy
    }

    private static func trimmed(_ words: [String]) -> [String] {
        var words = words[...]
        while let first = words.first, Lexicon.smallWords.contains(first), words.count > 1 || Lexicon.articles.contains(first) { words.removeFirst() }
        while let last = words.last, Lexicon.smallWords.contains(last), words.count > 1 { words.removeLast() }
        return Array(words)
    }

    private mutating func takeRelation() {
        for start in words.indices {
            for (phrase, relation) in Lexicon.relations where words[start...].starts(with: phrase) {
                let rest = Self.trimmed(Array(words[(start + phrase.count)...]))
                guard !rest.isEmpty, start > 0 || relation != .inside else { continue }
                self.relation = relation; anchor = rest; words = Array(words[..<start])
                return
            }
        }
    }
    private mutating func takeOrdinal() {
        if let index = words.firstIndex(where: { Lexicon.ordinals[$0] != nil }) { ordinal = Lexicon.ordinals[words[index]]; words.remove(at: index); return }
        // "la opción 2", "número 3", but never "Capítulo 3": only after a role word.
        guard words.count == 2, let number = Int(words[1]) ?? Lexicon.numbers[words[1]], (1...99).contains(number) else { return }
        let counts = words[0] == "numero" || words[0] == "number"
        guard counts || Lexicon.roleWords[words[0]] != nil && words[0] != "tecla" && words[0] != "boton" else { return }
        ordinal = number; words = counts ? [] : [words[0]]
    }
    private mutating func takeRole() {
        for length in stride(from: min(3, words.count), to: 0, by: -1) {
            if let found = Lexicon.roleWords[words.prefix(length).joined(separator: " ")] { roles = found; words.removeFirst(length); return }
            // English puts it at the end: "the save button".
            if words.count > length, let found = Lexicon.roleWords[words.suffix(length).joined(separator: " ")] { roles = found; words.removeLast(length); return }
        }
    }
}
