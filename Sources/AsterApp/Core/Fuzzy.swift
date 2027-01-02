import Foundation

/// Ranking for the palette, the pickers and the composer: forgiving with case, accents and gaps.
nonisolated enum Fuzzy {
    /// Lowercase without accents, the form everything is compared in.
    static func fold(_ text: String) -> [Character] { Array(text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)) }

    /// nil when the letters of a word do not all appear, in order. Every word of the query must match.
    static func score(_ text: [Character], query: [[Character]]) -> Double? {
        var total = 0.0
        for word in query {
            guard let best = score(text, word: word) else { return nil }
            total += best
        }
        // Between equal matches, the shorter text is the more specific one.
        return total - Double(text.count) * 0.01
    }
    private static func score(_ text: [Character], word: [Character]) -> Double? {
        guard !word.isEmpty else { return 0 }
        if let start = find(word, in: text) {
            let atWord = start == 0 || !(text[start - 1].isLetter || text[start - 1].isNumber)
            return Double(word.count) * 3 + (start == 0 ? 12 : atWord ? 8 : 0)
        }
        // Letters in order with gaps ("infq4"): fewer gaps and starts of words score better.
        var index = 0, points = 0.0, last = -1
        for (position, character) in text.enumerated() where index < word.count && character == word[index] {
            let boundary = position == 0 || !(text[position - 1].isLetter || text[position - 1].isNumber)
            points += last == position - 1 ? 2 : boundary ? 1.5 : 0.2
            last = position; index += 1
        }
        // One loose letter here and there is noise, not a match.
        return index == word.count && points >= Double(word.count) ? points : nil
    }
    private static func find(_ word: [Character], in text: [Character]) -> Int? {
        guard word.count <= text.count else { return nil }
        var fallback: Int?
        for start in 0...(text.count - word.count) where text[start] == word[0] && text[start..<(start + word.count)].elementsEqual(word) {
            if start == 0 || !(text[start - 1].isLetter || text[start - 1].isNumber) { return start }
            fallback = fallback ?? start
        }
        return fallback
    }
    static func words(_ query: String) -> [[Character]] { fold(query).split(whereSeparator: \.isWhitespace).map(Array.init) }

    /// Best first; keeps the given order between equals and when the query is empty.
    static func rank<T>(_ items: [T], query: String, text: (T) -> String) -> [T] {
        let words = words(query)
        guard !words.isEmpty else { return items }
        return items.enumerated().compactMap { index, item in score(fold(text(item)), query: words).map { (index, item, $0) } }
            .sorted { $0.2 != $1.2 ? $0.2 > $1.2 : $0.0 < $1.0 }.map(\.1)
    }
}
