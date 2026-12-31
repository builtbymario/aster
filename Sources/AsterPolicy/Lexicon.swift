import Foundation

/// Every word the tables know, as small numbers. Shared by all lexicons, so a label is read once.
struct Vocabulary: Sendable {
    private var ids: [UInt64: UInt16] = [:]
    /// 0 is an unknown word, 1 a word that never matters ("la", "the").
    static let unknown: UInt16 = 0, filler: UInt16 = 1
    static let seed: UInt64 = 0xcbf2_9ce4_8422_2325
    static func hash(_ bytes: some Sequence<UInt8>) -> UInt64 { bytes.reduce(seed) { extend($0, $1) } }
    static func extend(_ hash: UInt64, _ byte: UInt8) -> UInt64 { (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }

    init(fillers: [String]) { for word in fillers { ids[Self.hash(word.utf8)] = Self.filler } }
    subscript(hash: UInt64) -> UInt16 { ids[hash] ?? Self.unknown }
    mutating func add(_ word: String) -> UInt16 {
        let hash = Self.hash(word.utf8)
        if let id = ids[hash] { return id }
        let id = UInt16(ids.count + 2)
        ids[hash] = id
        return id
    }
}

/// A label read as known words.
struct Label: Sendable {
    /// `stop` marks punctuation before the word: phrases do not cross it.
    struct Word: Sendable { var id: UInt16; var stop: Bool }
    private(set) var words: [Word] = []
    /// Reordered text, or a word that mixes alphabets that look alike.
    private(set) var deceptive = false
    /// Written in an alphabet the tables do not cover.
    private(set) var unreadable = false
    /// Ends in "…": the control opens something that still has to be confirmed.
    private(set) var opensDialog = false

    init(_ text: String, _ vocabulary: Vocabulary) {
        var reader = Reader(vocabulary: vocabulary)
        words.reserveCapacity(8)
        var foreign = false, readable = false, other = false, latin = false, previousLower = false
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if v < 128 {
                let byte = UInt8(v)
                switch byte {
                case 97...122: reader.append(byte); latin = true; previousLower = true; opensDialog = false; readable = true
                case 65...90:
                    if previousLower { reader.markPiece() }
                    reader.append(byte + 32); latin = true; previousLower = false; opensDialog = false; readable = true
                case 48...57: reader.append(byte); previousLower = false; opensDialog = false
                case UInt8(ascii: "$"): reader.append(UInt8(ascii: "s"))
                case UInt8(ascii: "@"): reader.append(UInt8(ascii: "a"))
                case UInt8(ascii: "'"), UInt8(ascii: "`"): break
                default:
                    if latin && other { deceptive = true }
                    latin = false; other = false; previousLower = false
                    let gap = byte == 32 || byte == 9 || byte == UInt8(ascii: "-") || byte == UInt8(ascii: "_") || byte == UInt8(ascii: "&")
                    reader.flush(into: &words, stop: !gap)
                }
                continue
            }
            if TextFold.isInvisible(v) { if TextFold.isDirectionOverride(v) { deceptive = true }; continue }
            if TextFold.isCombining(v) || v == 0x2019 || v == 0xB4 { continue }
            var packed = TextFold.letters(v)
            if packed != 0 {
                if TextFold.isOtherAlphabet(v) { other = true } else { latin = true }
                while packed != 0 { reader.append(UInt8(packed & 0xFF)); packed >>= 8 }
                previousLower = true; opensDialog = false; readable = true
                continue
            }
            if latin && other { deceptive = true }
            latin = false; other = false; previousLower = false
            reader.flush(into: &words, stop: v != 0xA0)
            opensDialog = v == 0x2026
            if let word = Self.symbols[v] { for byte in word.utf8 { reader.append(byte) }; reader.flush(into: &words, stop: false); readable = true }
            else if v >= 0x370 && !(0x2000...0x2FFF).contains(v) && !(0x3000...0x303F).contains(v) && v < 0x1F000 { foreign = true }
        }
        if latin && other { deceptive = true }
        reader.flush(into: &words, stop: false)
        if text.utf8.count > 3, text.hasSuffix("...") { opensDialog = true }
        unreadable = foreign && !readable
    }
    /// Pictures that stand for a word on icon-only buttons.
    private static let symbols: [UInt32: String] = [0x1F5D1: "delete", 0x1F4E4: "send", 0x1F4E8: "send", 0x1F4B8: "pay"]

    /// Collects one word at a time without allocating per word.
    private struct Reader {
        let vocabulary: Vocabulary
        private var bytes: [UInt8] = []
        private var pieces: [Int] = []
        private var pendingStop = false
        /// Letters written one by one ("E n v i a r"): the word that would start at each of the last
        /// ones, and how many words there were before it.
        private var spelled: [(hash: UInt64, before: Int)] = []
        private static let longestSpelled = 12

        init(vocabulary: Vocabulary) { self.vocabulary = vocabulary; bytes.reserveCapacity(32) }
        mutating func append(_ byte: UInt8) { if bytes.count < 256 { bytes.append(byte) } }
        mutating func markPiece() { if !bytes.isEmpty { pieces.append(bytes.count) } }

        mutating func flush(into words: inout [Label.Word], stop: Bool) {
            defer { pendingStop = pendingStop || stop }
            guard !bytes.isEmpty else { return }
            defer { bytes.removeAll(keepingCapacity: true); pieces.removeAll(keepingCapacity: true); pendingStop = false }
            if bytes.count == 1 {
                if spelled.count == Self.longestSpelled { spelled.removeFirst() }
                for start in spelled.indices { spelled[start].hash = Vocabulary.extend(spelled[start].hash, bytes[0]) }
                spelled.append((Vocabulary.extend(Vocabulary.seed, bytes[0]), words.count))
                for start in 0..<max(0, spelled.count - 2) {
                    let id = vocabulary[spelled[start].hash]
                    if id != Vocabulary.unknown { words.removeSubrange(spelled[start].before...); push(id, &words); spelled.removeAll(keepingCapacity: true); return }
                }
            } else { spelled.removeAll(keepingCapacity: true) }
            var id = vocabulary[Vocabulary.hash(bytes)]
            if id == Vocabulary.unknown, bytes.contains(where: { $0 < 58 }), bytes.contains(where: { $0 > 58 }) {
                id = vocabulary[Vocabulary.hash(bytes.lazy.map { Self.digitAsLetter($0, one: 105) })]
                if id == Vocabulary.unknown { id = vocabulary[Vocabulary.hash(bytes.lazy.map { Self.digitAsLetter($0, one: 108) })] }
            }
            if id == Vocabulary.unknown, !pieces.isEmpty {
                var start = 0
                for end in pieces + [bytes.count] where end > start { push(vocabulary[Vocabulary.hash(bytes[start..<end])], &words); start = end }
                return
            }
            push(id, &words)
        }
        private mutating func push(_ id: UInt16, _ words: inout [Label.Word]) {
            if id != Vocabulary.filler { words.append(.init(id: id, stop: pendingStop && !words.isEmpty)); pendingStop = false }
        }
        private static func digitAsLetter(_ byte: UInt8, one: UInt8) -> UInt8 {
            switch byte {
            case 48: 111 // o
            case 49: one
            case 51: 101 // e
            case 52: 97 // a
            case 53: 115 // s
            case 55: 116 // t
            default: byte
            }
        }
    }
}

/// Phrases compiled to a tree of word numbers. Looking a label up takes one step per word.
struct Lexicon<Meaning: RawRepresentable<UInt8> & Sendable>: Sendable {
    private var edges: [UInt32: UInt16] = [:]
    /// Meaning of the phrase that ends in each node; 0 when none does.
    private var meanings: [UInt8] = [0]

    init(_ entries: [(Meaning, String)], _ vocabulary: inout Vocabulary) {
        for (meaning, phrases) in entries {
            for phrase in phrases.split(separator: ",") { add(phrase.split(separator: " ").map { Inflection.forms(String($0)) }, meaning, &vocabulary) }
        }
    }

    private mutating func add(_ phrase: [[String]], _ meaning: Meaning, _ vocabulary: inout Vocabulary) {
        var nodes: [UInt16] = [0]
        for alternatives in phrase {
            var next: [UInt16] = []
            let ids = Set(alternatives.map { vocabulary.add($0) })
            for node in nodes {
                for id in ids {
                    let key = UInt32(node) << 16 | UInt32(id)
                    if let known = edges[key] { next.append(known); continue }
                    let new = UInt16(meanings.count)
                    meanings.append(0); edges[key] = new; next.append(new)
                }
            }
            nodes = next
        }
        for node in nodes { meanings[Int(node)] = meaning.rawValue }
    }

    /// The longest phrase that starts at `start`.
    func match(_ words: [Label.Word], at start: Int) -> (meaning: Meaning, length: Int)? {
        var node: UInt16 = 0, best: (Meaning, Int)?, i = start
        while i < words.count, i == start || !words[i].stop, let next = edges[UInt32(node) << 16 | UInt32(words[i].id)] {
            node = next; i += 1
            if let meaning = Meaning(rawValue: meanings[Int(node)]) { best = (meaning, i - start) }
        }
        return best
    }
    /// The first phrase anywhere in the label.
    func first(in label: Label) -> Meaning? {
        for i in label.words.indices { if let found = match(label.words, at: i) { return found.meaning } }
        return nil
    }
    func contains(_ meaning: Meaning, in label: Label) -> Bool {
        var i = 0
        while i < label.words.count {
            guard let found = match(label.words, at: i) else { i += 1; continue }
            if found.meaning.rawValue == meaning.rawValue { return true }
            i += found.length
        }
        return false
    }
}

/// Word forms from a compact notation, so the tables stay readable:
/// `envi.ar` gives enviar, envía, envíe and their pronouns (envíalo, enviarme…);
/// `compr.ar!` only the infinitive, when the other forms are common nouns (compra);
/// `a|b` either word.
enum Inflection {
    private static let pronouns = ["", "lo", "la", "los", "las", "le", "les", "me", "te", "se", "nos", "melo", "selo", "selos", "telo"]
    static func forms(_ token: String) -> [String] { token.split(separator: "|").flatMap { form(String($0)) } }
    private static func form(_ token: String) -> [String] {
        guard let dot = token.firstIndex(of: ".") else { return [token] }
        let stem = String(token[..<dot]), infinitiveOnly = token.hasSuffix("!"), ending = token[token.index(after: dot)...].prefix(2)
        var bases = [stem + ending]
        if !infinitiveOnly {
            if ending == "ar" {
                // -car, -gar and -zar change spelling to keep their sound: publique, pague, autorice.
                let formal = stem.hasSuffix("c") ? stem.dropLast() + "qu" : stem.hasSuffix("g") ? stem + "u" : stem.hasSuffix("z") ? stem.dropLast() + "c" : stem[...]
                bases += [stem + "a", formal + "e"]
            } else { bases += [stem + "e", stem + "a"] }
        }
        return bases.flatMap { base in pronouns.map { base + $0 } }
    }
}
