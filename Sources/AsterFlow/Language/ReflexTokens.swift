import Foundation

/// A command split into words that remember where they were, so names and dictated text come out
/// exactly as they were said.
struct ReflexTokens {
    enum Kind { case word, quote, comma, stop, arrow }
    struct Token { var kind: Kind; var folded: String; var range: Range<String.Index>; var text: String }
    let source: String
    let tokens: [Token]

    init(_ source: String) {
        self.source = source
        var tokens: [Token] = []
        var i = source.startIndex
        let closing: [Character: Character] = ["\"": "\"", "“": "”", "«": "»", "‘": "’"]
        while i < source.endIndex {
            let c = source[i]
            if c.isWhitespace || "¿¡?!".contains(c) { i = source.index(after: i); continue }
            let next = source.index(after: i)
            if let close = closing[c], let end = source[next...].firstIndex(of: close) {
                tokens.append(Token(kind: .quote, folded: Fold.string(String(source[next..<end])), range: next..<end, text: String(source[next..<end])))
                i = source.index(after: end); continue
            }
            if c == "," || c == ";" || c == ":" { tokens.append(Token(kind: c == ";" ? .stop : .comma, folded: String(c), range: i..<next, text: String(c))); i = next; continue }
            if c == ">" || c == "→" || c == "›" || c == "▸" { tokens.append(Token(kind: .arrow, folded: ">", range: i..<next, text: String(c))); i = next; continue }
            var end = i
            while end < source.endIndex, !source[end].isWhitespace, !",;>→›▸?!".contains(source[end]) || source[i..<end].contains("://") { end = source.index(after: end) }
            // A final full stop ends the sentence; one inside a word belongs to it (elpais.com).
            var word = i..<end, ends = false
            while word.upperBound > word.lowerBound, ".…:".contains(source[source.index(before: word.upperBound)]), source.distance(from: word.lowerBound, to: word.upperBound) > 1 {
                word = word.lowerBound..<source.index(before: word.upperBound); ends = true
            }
            let text = String(source[word])
            tokens.append(Token(kind: .word, folded: Fold.string(text), range: word, text: text))
            if ends { tokens.append(Token(kind: source[word.upperBound] == ":" ? .comma : .stop, folded: ".", range: word.upperBound..<end, text: ".")) }
            i = end
        }
        self.tokens = tokens
    }

    /// The original text between two tokens, a lone quotation without its quotes.
    func text(_ range: Range<Int>) -> String {
        guard !range.isEmpty else { return "" }
        if range.count == 1 { return tokens[range.lowerBound].text }
        var lower = tokens[range.lowerBound].range.lowerBound, upper = tokens[range.upperBound - 1].range.upperBound
        if tokens[range.lowerBound].kind == .quote { lower = source.index(before: lower) }
        if tokens[range.upperBound - 1].kind == .quote { upper = source.index(after: upper) }
        return String(source[lower..<upper])
    }
    /// The words folded and joined, for looking phrases up.
    func folded(_ range: Range<Int>) -> String { range.lazy.map { tokens[$0].folded }.filter { !$0.isEmpty }.joined(separator: " ") }

    /// The longest phrase of `phrases` that starts at `start` (or ends at `end`), in number of tokens.
    func longest(in phrases: some PhraseSet, at start: Int, upTo end: Int, maximum: Int = 5) -> Int? {
        for length in stride(from: min(maximum, end - start), to: 0, by: -1) {
            let range = start..<(start + length)
            if range.allSatisfy({ tokens[$0].kind == .word }), phrases.has(folded(range)) { return length }
        }
        return nil
    }
    func longest(in phrases: some PhraseSet, endingAt end: Int, from start: Int) -> Int? {
        for length in stride(from: min(3, end - start), to: 0, by: -1) {
            let range = (end - length)..<end
            if range.allSatisfy({ tokens[$0].kind == .word }), phrases.has(folded(range)) { return length }
        }
        return nil
    }
}

protocol PhraseSet { func has(_ phrase: String) -> Bool }
extension Set<String>: PhraseSet { func has(_ phrase: String) -> Bool { contains(phrase) } }
extension [String: String]: PhraseSet { func has(_ phrase: String) -> Bool { self[phrase] != nil } }
