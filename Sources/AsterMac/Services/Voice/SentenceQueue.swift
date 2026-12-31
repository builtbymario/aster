import Foundation

/// Cuts an answer that is still being written into sentences to say aloud, without code, tables or
/// Markdown marks.
struct SentenceQueue: Sendable {
    private var buffer = ""
    private var inCode = false

    /// The sentences that `text` completes.
    mutating func add(_ text: String) -> [String] { buffer += text; return drain(everything: false) }
    /// What was left without a full stop.
    mutating func finish() -> [String] { defer { buffer = ""; inCode = false }; return drain(everything: true) }

    private mutating func drain(everything: Bool) -> [String] {
        var found: [String] = []
        while !buffer.isEmpty {
            let line = buffer.firstIndex(of: "\n")
            if inCode || mayOpenCode {
                // Whole lines only: a fence is known when its line ends.
                guard let line else { if everything { if !inCode, !isFence(buffer) { found.append(buffer) }; buffer = "" }; break }
                let text = String(buffer[..<line]); buffer.removeSubrange(...line)
                if isFence(text) { inCode.toggle() } else if !inCode { found.append(text) }
                continue
            }
            if let end = Self.sentenceEnd(buffer[..<(line ?? buffer.endIndex)]) { found.append(String(buffer[..<end])); buffer.removeSubrange(..<end); continue }
            if let line { found.append(String(buffer[..<line])); buffer.removeSubrange(...line); continue }
            if everything { found.append(buffer); buffer = "" }
            break
        }
        return found.map(Self.spoken).filter { $0.contains { $0.isLetter || $0.isNumber } }
    }
    private var mayOpenCode: Bool { let start = buffer.prefix(8).drop { $0 == " " }; return start.hasPrefix("`") && !start.dropFirst().contains { $0 != "`" } || isFence(String(start)) }
    private func isFence(_ line: String) -> Bool { let text = line.drop { $0 == " " }; return text.hasPrefix("```") || text.hasPrefix("~~~") }

    private static let short: Set<String> = ["sr", "sra", "srta", "dr", "dra", "d", "dña", "prof", "ej", "pág", "núm", "art", "av", "tel", "aprox", "vs", "etc", "mr", "mrs", "ms", "st", "e.g", "i.e", "no", "fig", "p", "ee", "uu", "a.m", "p.m"]
    /// The position after a full stop that ends a sentence, not an abbreviation or the number of a list.
    static func sentenceEnd(_ text: Substring) -> String.Index? {
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(after: index)
            if ".!?…:;".contains(text[index]), next < text.endIndex, text[next].isWhitespace {
                let word = text[..<index].reversed().prefix { !$0.isWhitespace }.reversed().map(String.init).joined()
                let onlyNumber = !word.isEmpty && word.allSatisfy(\.isNumber) && text[..<index].count == word.count
                if text[index] != "." || !(onlyNumber || short.contains(word.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "(«\""))) ) { return next }
            }
            index = next
        }
        return nil
    }

    /// The words of a line without its marks. Empty for a row of a table or a line that only divides.
    static func spoken(_ text: String) -> String {
        var line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.hasPrefix("|") { return "" }
        line = line.replacing(/^(#{1,6}\s+|>\s*|[-*+•]\s+(\[[ xX]\]\s+)?|\d{1,3}[.)]\s+)+/, with: "")
        line = line.replacing(/!?\[([^\]]*)\]\([^)]*\)/) { String($0.1) }
        line = line.replacing(/https?:\/\/(www\.)?([^\s\/)>]+)[^\s)>]*/) { String($0.2) }
        line = line.replacing(/\*\*|__|~~|`|\*/, with: "")
        return String(line.unicodeScalars.filter { !($0.properties.isEmojiPresentation || $0.value == 0xFE0F || $0.value == 0x200D) }.map(Character.init)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
