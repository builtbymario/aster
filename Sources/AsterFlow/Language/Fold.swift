import Foundation

/// Text reduced to what matters when comparing: lower case, no accents, punctuation as one space.
/// Works on bytes because every label of a window passes through it on each change.
enum Fold {
    static let space = UInt8(ascii: " ")
    private static let latin1 = Array("aaaaaaaceeeeiiiidnooooo ouuuuytsaaaaaaaceeeeiiiidnooooo ouuuuyty".utf8)
    private static let latinExtended = Array(("aaaaaa" + "cccccccc" + "dddd" + "eeeeeeeeee" + "gggggggg" + "hhhh" + "iiiiiiiiii" + "ii" + "jj" + "kkk" + "llllllllll"
        + "nnnnnnnnn" + "oooooo" + "oo" + "rrrrrr" + "ssssssss" + "tttttt" + "uuuuuuuuuuuu" + "ww" + "yyy" + "zzzzzz" + "s").utf8)
    /// 0 separates words, 1 is dropped (apostrophes), anything else is the folded byte.
    private static let ascii: [UInt8] = (0..<128).map { value in
        switch UInt8(value) {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"): UInt8(value)
        case UInt8(ascii: "A")...UInt8(ascii: "Z"): UInt8(value) | 0x20
        case UInt8(ascii: "'"): 1
        default: 0
        }
    }

    /// Appends the folded text and returns how many bytes it added. Stops near `limit`.
    @discardableResult static func append(_ text: String, to out: inout [UInt8], limit: Int = 4096) -> Int {
        let start = out.count
        var pending = false
        func separate(_ out: inout [UInt8]) { if pending { if out.count > start { out.append(space) }; pending = false } }
        var text = text
        text.withUTF8 { bytes in
            var i = 0
            while i < bytes.count, out.count - start < limit {
                let byte = bytes[i]
                if byte < 0x80 {
                    i += 1
                    let folded = ascii[Int(byte)]
                    if folded == 0 { pending = true } else if folded != 1 { separate(&out); out.append(folded) }
                    continue
                }
                let length = byte >= 0xF0 ? 4 : byte >= 0xE0 ? 3 : 2
                guard i + length <= bytes.count else { break }
                var value = UInt32(byte) & (length == 4 ? 0x07 : length == 3 ? 0x0F : 0x1F)
                for offset in 1..<length { value = value << 6 | UInt32(bytes[i + offset] & 0x3F) }
                i += length
                switch value {
                case 0xC0...0xFF:
                    let folded = latin1[Int(value - 0xC0)]
                    if folded == space { pending = true } else { separate(&out); out.append(folded) }
                case 0x100...0x17F: separate(&out); out.append(latinExtended[Int(value - 0x100)])
                case 0x300...0x36F, 0x2019, 0xAD: break
                default:
                    guard let scalar = Unicode.Scalar(value), scalar.properties.isAlphabetic || scalar.properties.numericType != nil else { pending = true; continue }
                    separate(&out); out.append(contentsOf: scalar.properties.lowercaseMapping.utf8)
                }
            }
        }
        return out.count - start
    }

    static func string(_ text: String) -> String {
        var out: [UInt8] = []; out.reserveCapacity(text.utf8.count)
        append(text, to: &out)
        return String(decoding: out, as: UTF8.self)
    }
    static func words(_ text: String) -> [String] { string(text).split(separator: " ").map(String.init) }

    /// "saveButton" → "save Button", so developer identifiers can be read as words.
    static func splitCamelCase(_ text: String) -> String {
        var out = "", previousLower = false
        for c in text {
            if c.isUppercase, previousLower { out.append(" ") }
            out.append(c); previousLower = c.isLowercase || c.isNumber
        }
        return out
    }
}

extension Collection where Element == UInt8 {
    var fnv1a: UInt64 { reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x0100_0000_01b3 } }
}

/// How many typing or hearing mistakes separate two words, with a bound to stay cheap.
enum Typos {
    /// Mistakes tolerated for a word: none in short words, where one letter changes the meaning.
    static func allowed(_ length: Int) -> Int { length < 4 ? 0 : length < 8 ? 1 : 2 }

    /// Edit distance counting a swap of neighbours as one mistake; nil when it is above `limit`.
    static func distance(_ a: some Collection<UInt8>, _ b: some Collection<UInt8>, limit: Int) -> Int? {
        let n = a.count, m = b.count
        guard abs(n - m) <= limit, n <= 64, m <= 64 else { return nil }
        if limit == 0 { return a.elementsEqual(b) ? 0 : nil }
        return withUnsafeTemporaryAllocation(of: Int.self, capacity: 3 * (m + 1)) { rows -> Int? in
            let width = m + 1
            for j in 0...m { rows[width + j] = j; rows[j] = 0 }
            var previousA: UInt8 = 0
            for (i, x) in a.enumerated() {
                let current = ((i + 2) % 3) * width, last = ((i + 1) % 3) * width, before = (i % 3) * width
                rows[current] = i + 1
                var best = i + 1, previousB: UInt8 = 0
                for (j, y) in b.enumerated() {
                    var cost = Swift.min(rows[last + j + 1] + 1, rows[current + j] + 1, rows[last + j] + (x == y ? 0 : 1))
                    if i > 0, j > 0, x == previousB, previousA == y { cost = Swift.min(cost, rows[before + j - 1] + 1) }
                    rows[current + j + 1] = cost; best = Swift.min(best, cost); previousB = y
                }
                if best > limit { return nil }
                previousA = x
            }
            let result = rows[((n + 1) % 3) * width + m]
            return result <= limit ? result : nil
        }
    }
    static func close(_ a: String, _ b: String) -> Bool {
        let limit = allowed(Swift.min(a.utf8.count, b.utf8.count))
        return limit > 0 ? distance(a.utf8, b.utf8, limit: limit) != nil : a == b
    }
}
