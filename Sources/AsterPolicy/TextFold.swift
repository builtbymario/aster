import Foundation

/// Reduces any way of writing a word to plain lowercase letters: accents, full-width and
/// mathematical letters, look-alikes from other alphabets and invisible characters. A button that
/// looks like «Enviar» has to read as "enviar" however it is spelled underneath.
enum TextFold {
    /// Characters nobody sees: soft hyphen, zero-width and direction marks, fillers, tags.
    static func isInvisible(_ v: UInt32) -> Bool {
        switch v {
        case 0xAD, 0x34F, 0x61C, 0x115F, 0x1160, 0x17B4, 0x17B5, 0x3164, 0xFEFF, 0xFFA0: true
        case 0x180B...0x180F, 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x206F, 0xFE00...0xFE0F, 0xFFF9...0xFFFB, 0xE0000...0xE0FFF: true
        default: false
        }
    }
    /// These reorder text on screen, so what is shown is not what is written.
    static func isDirectionOverride(_ v: UInt32) -> Bool { (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v) }
    static func isCombining(_ v: UInt32) -> Bool {
        switch v {
        case 0x300...0x36F, 0x483...0x489, 0x1AB0...0x1AFF, 0x1DC0...0x1DFF, 0x20D0...0x20FF, 0xFE20...0xFE2F: true
        default: false
        }
    }

    /// Letters of other alphabets drawn like Latin ones, after lowercasing by table.
    private static let lookalikes: [(String, String)] = [
        ("аΑАαɑ", "a"), ("ВвΒβьЬ", "b"), ("сСϲⅽСᴄ", "c"), ("ԁⅾ", "d"), ("еЕΕеєЄ℮ɛ", "e"), ("ƒ", "f"), ("ɡցԌ", "g"), ("һНнΗհ", "h"), ("іІΙιıɩӏ", "i"), ("јЈϳ", "j"),
        ("КкΚκ", "k"), ("ⅼʟ", "l"), ("МмΜⅿ", "m"), ("ΝոηпП", "n"), ("оОΟοσօዐ", "o"), ("рРΡρ", "p"), ("ԛզ", "q"), ("гГᴦ", "r"), ("ѕЅՏ", "s"), ("ТтΤτ", "t"), ("υսцԱ", "u"),
        ("νѵѴⅴ", "v"), ("ԝωшա", "w"), ("хХΧχⅹ", "x"), ("уУΥүҮγ", "y"), ("ΖᴢᏃ", "z"),
        ("æ", "ae"), ("Æ", "ae"), ("œ", "oe"), ("Œ", "oe"), ("ß", "ss"), ("ẞ", "ss"), ("øØ", "o"), ("đĐðÐ", "d"), ("łŁ", "l"), ("ħĦ", "h"), ("ŧŦ", "t"), ("þÞ", "th"), ("ŋŊ", "n")
    ]
    /// Up to four ASCII letters packed in a UInt32, lowest byte first.
    private static func pack(_ text: String) -> UInt32 { text.utf8.prefix(4).reversed().reduce(0) { $0 << 8 | UInt32($1) } }

    private static let table: [UInt32: UInt32] = {
        var out: [UInt32: UInt32] = [:]
        let ranges: [ClosedRange<UInt32>] = [0xAA...0x24F, 0x2B0...0x2B8, 0x1D2C...0x1D6A, 0x1E00...0x1EFF, 0x2070...0x209C, 0x2100...0x214F, 0x2160...0x217F, 0x2460...0x24FF,
                                             0xFB00...0xFB06, 0xFF10...0xFF5A, 0x1D400...0x1D7FF, 0x1F110...0x1F149]
        for range in ranges {
            for value in range {
                guard let scalar = Unicode.Scalar(value) else { continue }
                let plain = String(scalar).decomposedStringWithCompatibilityMapping.lowercased().utf8.filter { ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) }
                if (1...4).contains(plain.count) { out[value] = pack(String(decoding: plain, as: UTF8.self)) }
            }
        }
        // Circled and squared letters without a decomposition, and flag letters.
        for base: UInt32 in [0x1F150, 0x1F170, 0x1F1E6] { for i in 0..<UInt32(26) { out[base + i] = 97 + i } }
        for (letters, plain) in lookalikes { for scalar in letters.unicodeScalars { out[scalar.value] = pack(plain) } }
        return out
    }()
    /// Direct access for the letters of European languages, where nearly every accent falls.
    private static let near: [UInt32] = (0..<0x250).map { table[$0] ?? 0 }

    /// The plain letters of a non-ASCII character, packed; 0 when it has none.
    static func letters(_ v: UInt32) -> UInt32 { v < 0x250 ? near[Int(v)] : table[v] ?? 0 }
    static func isOtherAlphabet(_ v: UInt32) -> Bool { (0x370...0x58F).contains(v) || (0x13A0...0x13FF).contains(v) }

    /// Lowercase words of a text, for comparisons where speed does not matter.
    static func words(_ text: String) -> [String] {
        var out: [String] = [], word: [UInt8] = []
        func flush() { if !word.isEmpty { out.append(String(decoding: word, as: UTF8.self)); word.removeAll(keepingCapacity: true) } }
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if v < 128 {
                let byte = UInt8(v)
                switch byte {
                case 97...122, 48...57: word.append(byte)
                case 65...90: word.append(byte + 32)
                case UInt8(ascii: "'"): break
                default: flush()
                }
            } else if isInvisible(v) || isCombining(v) || v == 0x2019 { continue }
            else {
                var packed = letters(v)
                if packed == 0 { flush() }
                while packed != 0 { word.append(UInt8(packed & 0xFF)); packed >>= 8 }
            }
        }
        flush()
        return out
    }
}
