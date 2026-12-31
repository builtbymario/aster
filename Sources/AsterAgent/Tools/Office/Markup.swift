import Foundation

/// A forgiving reader of tags for HTML pages and for the XML inside office files. It never loads
/// anything, never expands custom entities and runs in linear time whatever the input.
struct MarkupScanner {
    enum Token: Equatable { case open(String, [String: String], empty: Bool), close(String), text(String) }
    private let bytes: [UInt8]
    private let html: Bool
    private var position = 0
    /// Inside <script> or <style>, where only the closing tag means something.
    private var raw: String?

    init(_ text: String, html: Bool) { bytes = Array(text.utf8); self.html = html }

    mutating func next() -> Token? {
        while position < bytes.count {
            if let name = raw { raw = nil; if let text = rawText(until: name) { return .text(text) } }
            guard position < bytes.count else { return nil }
            if bytes[position] == UInt8(ascii: "<"), let token = tag() { switch token { case .some(let token): return token; case .none: continue } }
            else if let text = text() { return .text(text) }
        }
        return nil
    }

    private mutating func text() -> String? {
        let start = position
        position += 1
        while position < bytes.count, bytes[position] != UInt8(ascii: "<") { position += 1 }
        return Entities.decode(String(decoding: bytes[start..<position], as: UTF8.self))
    }
    /// nil: this `<` is plain text. `.some(nil)`: a comment or declaration to skip.
    private mutating func tag() -> Token?? {
        guard position + 1 < bytes.count else { return nil }
        let start = position, second = bytes[position + 1]
        if second == UInt8(ascii: "!") || second == UInt8(ascii: "?") {
            if starts("<!--") { skip(past: "-->", from: position + 4); return .some(nil) }
            if starts("<![CDATA[") {
                let begin = position + 9
                skip(past: "]]>", from: begin)
                return .some(.text(String(decoding: bytes[begin..<max(begin, position - (position == bytes.count ? 0 : 3))], as: UTF8.self)))
            }
            skip(past: ">", from: position + 1); return .some(nil)
        }
        let closing = second == UInt8(ascii: "/")
        position += closing ? 2 : 1
        guard position < bytes.count, isLetter(bytes[position]) else { position = start; return nil }
        let name = word()
        var attributes: [String: String] = [:], empty = false
        while position < bytes.count, bytes[position] != UInt8(ascii: ">") {
            let byte = bytes[position]
            if byte == UInt8(ascii: "/") { empty = position + 1 < bytes.count && bytes[position + 1] == UInt8(ascii: ">"); position += 1; continue }
            if isSpace(byte) { position += 1; continue }
            let before = position, key = word()
            if position == before { position += 1; continue }
            skipSpaces()
            var value = ""
            if position < bytes.count, bytes[position] == UInt8(ascii: "=") { position += 1; skipSpaces(); value = attributeValue() }
            if attributes[key] == nil, attributes.count < 64 { attributes[key] = Entities.decode(value) }
        }
        position = min(position + 1, bytes.count)
        if closing { return .some(.close(name)) }
        if html, ["script", "style", "textarea", "title", "noscript", "iframe", "xmp"].contains(name) { raw = name }
        return .some(.open(name, attributes, empty: empty))
    }
    private mutating func attributeValue() -> String {
        guard position < bytes.count else { return "" }
        let quote = bytes[position], start: Int
        if quote == UInt8(ascii: "\"") || quote == UInt8(ascii: "'") {
            position += 1; start = position
            while position < bytes.count, bytes[position] != quote { position += 1 }
            defer { position = min(position + 1, bytes.count) }
            return String(decoding: bytes[start..<position], as: UTF8.self)
        }
        start = position
        while position < bytes.count, !isSpace(bytes[position]), bytes[position] != UInt8(ascii: ">") { position += 1 }
        return String(decoding: bytes[start..<position], as: UTF8.self)
    }
    private mutating func rawText(until name: String) -> String? {
        let start = position, end = Array(("</" + name).utf8)
        while position < bytes.count {
            if bytes[position] == UInt8(ascii: "<"), position + end.count <= bytes.count, zip(bytes[position...], end).allSatisfy({ lower($0) == $1 }) { break }
            position += 1
        }
        guard position > start else { return nil }
        let text = String(decoding: bytes[start..<position], as: UTF8.self)
        return name == "title" || name == "textarea" ? Entities.decode(text) : text
    }

    private mutating func word() -> String {
        let start = position
        while position < bytes.count, !isSpace(bytes[position]), !"/>=<\"'".utf8.contains(bytes[position]) { position += 1 }
        let slice = bytes[start..<position]
        if html { return String(decoding: slice.map(lower), as: UTF8.self) }
        // Office files use namespace prefixes that carry no meaning here: "w:p" is "p". Relation ids keep theirs.
        let name = String(decoding: slice, as: UTF8.self)
        return name.hasPrefix("r:") || name.hasPrefix("xml:") ? name : String(name.split(separator: ":").last ?? "")
    }
    private mutating func skipSpaces() { while position < bytes.count, isSpace(bytes[position]) { position += 1 } }
    private mutating func skip(past mark: String, from start: Int) {
        let mark = Array(mark.utf8)
        position = min(start, bytes.count)
        while position + mark.count <= bytes.count { if bytes[position] == mark[0], bytes[position..<(position + mark.count)].elementsEqual(mark) { position += mark.count; return }; position += 1 }
        position = bytes.count
    }
    private func starts(_ text: String) -> Bool { bytes[position...].starts(with: text.utf8) }
    private func isSpace(_ byte: UInt8) -> Bool { byte == 32 || (9...13).contains(byte) }
    private func isLetter(_ byte: UInt8) -> Bool { (65...90).contains(byte) || (97...122).contains(byte) || byte == UInt8(ascii: "_") }
    private func lower(_ byte: UInt8) -> UInt8 { (65...90).contains(byte) ? byte + 32 : byte }
}

enum Entities {
    private static let names: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "iexcl": "¡", "iquest": "¿", "copy": "©", "reg": "®", "trade": "™", "deg": "°", "ordf": "ª", "ordm": "º",
        "euro": "€", "pound": "£", "yen": "¥", "cent": "¢", "sect": "§", "para": "¶", "middot": "·", "bull": "•", "hellip": "…", "ndash": "–", "mdash": "—", "laquo": "«", "raquo": "»",
        "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”", "sbquo": "‚", "bdquo": "„", "times": "×", "divide": "÷", "plusmn": "±", "frac12": "½", "frac14": "¼", "frac34": "¾",
        "aacute": "á", "eacute": "é", "iacute": "í", "oacute": "ó", "uacute": "ú", "ntilde": "ñ", "uuml": "ü", "Aacute": "Á", "Eacute": "É", "Iacute": "Í", "Oacute": "Ó", "Uacute": "Ú", "Ntilde": "Ñ", "Uuml": "Ü",
        "agrave": "à", "egrave": "è", "igrave": "ì", "ograve": "ò", "ugrave": "ù", "acirc": "â", "ecirc": "ê", "icirc": "î", "ocirc": "ô", "ucirc": "û", "auml": "ä", "euml": "ë", "iuml": "ï", "ouml": "ö",
        "Auml": "Ä", "Ouml": "Ö", "szlig": "ß", "ccedil": "ç", "Ccedil": "Ç", "atilde": "ã", "otilde": "õ", "aring": "å", "oslash": "ø", "aelig": "æ", "larr": "←", "rarr": "→", "uarr": "↑", "darr": "↓",
        "check": "✓", "minus": "−", "ne": "≠", "le": "≤", "ge": "≥", "asymp": "≈", "infin": "∞", "ensp": " ", "emsp": " ", "thinsp": " ", "zwnj": "", "zwj": "", "shy": ""]

    static func decode(_ text: String) -> String {
        guard text.utf8.contains(UInt8(ascii: "&")) else { return text }
        var result = "", rest = Substring(text)
        while let start = rest.firstIndex(of: "&") {
            result += rest[..<start]
            let tail = rest[rest.index(after: start)...]
            if let end = tail.prefix(12).firstIndex(of: ";"), let value = value(tail[..<end]) { result += value; rest = tail[tail.index(after: end)...] }
            else { result += "&"; rest = tail }
        }
        return result + rest
    }
    private static func value(_ name: Substring) -> String? {
        guard name.first == "#" else { return names[String(name)] }
        let digits = name.dropFirst()
        let code = digits.first == "x" || digits.first == "X" ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
        return code.flatMap(Unicode.Scalar.init).map { $0.value == 0 ? "\u{fffd}" : String(Character($0)) }
    }
    static func escape(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            // Control characters are not allowed in XML at all: a single one makes Office refuse the file.
            case _ where scalar.value < 32 && scalar != "\n" && scalar != "\t" && scalar != "\r", "\u{fffe}", "\u{ffff}": continue
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result
    }
}
