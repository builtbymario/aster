import Foundation

extension String {
    /// Lowercase and without accents, to compare what people write.
    var plain: String { folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased() }
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    /// One line of at most `limit` characters, without control or invisible formatting characters.
    func line(_ limit: Int) -> String { flat.cut(limit) }
    /// At most `limit` characters, keeping line breaks.
    func block(_ limit: Int) -> String {
        split(separator: "\n", omittingEmptySubsequences: false).map { String($0).flat }.joined(separator: "\n").trimmed.cut(limit)
    }
    private var flat: String {
        let clean = String(String.UnicodeScalarView(unicodeScalars.map { $0.properties.generalCategory == .control ? " " : $0 }.filter { $0.properties.generalCategory != .format }))
        return clean.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    func cut(_ limit: Int) -> String {
        guard count > limit else { return self }
        let head = prefix(max(0, limit - 1))
        let end = head.lastIndex(of: " ").flatMap { head.distance(from: head.startIndex, to: $0) > limit * 2 / 3 ? $0 : nil } ?? head.endIndex
        return head[..<end].trimmingCharacters(in: .whitespaces) + "…"
    }
}

/// FNV-1a, 64 bits: stable between launches, unlike `Hasher`. Seeded per installation.
struct StableHash {
    private(set) var value: UInt64
    init(seed: UInt64 = 0) { value = 0xcbf2_9ce4_8422_2325 ^ seed }
    mutating func add(_ text: String) {
        var text = text
        text.withUTF8 { for byte in $0 { value = (value ^ UInt64(byte)) &* 0x100_0000_01b3 } }
        value = (value ^ 0xff) &* 0x100_0000_01b3 // 0xff is never in UTF-8, so "ab"+"c" and "a"+"bc" differ.
    }
    static func text(_ parts: String...) -> String { var h = StableHash(); for p in parts { h.add(p) }; return String(h.value, radix: 36) }
}
