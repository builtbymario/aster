import Foundation

/// What a hidden value was; the raw value is the name inside its placeholder.
public enum SensitiveKind: String, Sendable, CaseIterable {
    case email = "EMAIL", phone = "PHONE", iban = "IBAN", card = "CARD", identity = "ID", ssn = "SSN"
    case key = "KEY", token = "TOKEN", password = "PASSWORD"
    /// Text that already looked like a placeholder. Hiding it stops a page from writing "[KEY_1]"
    /// and getting the real key put in its place.
    case literal = "TEXT"
    var isSecret: Bool { self == .key || self == .token || self == .password }
}

public struct SensitiveScope: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    /// Keys, tokens, passwords, private keys.
    public static let secrets = Self(rawValue: 1)
    /// Mail addresses, phones, cards, bank accounts and identity numbers.
    public static let personal = Self(rawValue: 2)
    public static let all: Self = [.secrets, .personal]
}

/// Finds secrets and personal data in one pass over the bytes. Hand-written scanners with bounded
/// look-ahead: the time grows with the length of the text and nothing else.
enum SensitiveData {
    struct Finding: Sendable, Hashable { var range: Range<Int>; var kind: SensitiveKind }

    static func find(_ text: String, _ scope: SensitiveScope = .all) -> [Finding] {
        var text = text
        return text.withUTF8 { var scanner = Scanner(bytes: $0, scope: scope); return scanner.run() }
    }
    /// Something a person should type themselves: a key, a password or a card number.
    static func containsSecret(_ text: String) -> Bool {
        text.utf8.count >= 8 && find(text).contains { $0.kind.isSecret || $0.kind == .card }
    }

    // MARK: Tables

    /// Known key formats: how they start, how long the rest is at least, and the marks it may have.
    private static let vendors: [(prefix: String, minimum: Int, marks: String)] = [
        ("sk-", 20, "-_"), ("sk_live_", 16, "_"), ("sk_test_", 16, "_"), ("rk_live_", 16, "_"), ("rk_test_", 16, "_"), ("whsec_", 20, ""), ("AKIA", 16, ""), ("ASIA", 16, ""),
        ("ghp_", 30, ""), ("gho_", 30, ""), ("ghu_", 30, ""), ("ghs_", 30, ""), ("ghr_", 30, ""), ("github_pat_", 30, "_"), ("glpat-", 18, "-_"), ("gldt-", 18, "-_"),
        ("xoxb-", 10, "-"), ("xoxp-", 10, "-"), ("xoxa-", 10, "-"), ("xoxr-", 10, "-"), ("xoxs-", 10, "-"), ("xoxe-", 10, "-."), ("xapp-", 10, "-"),
        ("AIza", 30, "-_"), ("ya29.", 20, "-_."), ("GOCSPX-", 20, "-_"), ("1//0", 30, "-_"), ("SG.", 40, "-_."), ("npm_", 30, ""), ("pypi-", 30, "-_"), ("hf_", 30, ""), ("r8_", 30, ""),
        ("dop_v1_", 40, ""), ("shpat_", 30, ""), ("shpss_", 30, ""), ("sq0atp-", 20, "-_"), ("sq0csp-", 40, "-_"), ("xai-", 40, "-_"), ("gsk_", 40, ""), ("pplx-", 40, ""), ("tvly-", 20, "-_"),
        ("ntn_", 40, ""), ("secret_", 40, ""), ("lin_api_", 30, ""), ("figd_", 30, "-_"), ("sbp_", 40, ""), ("dckr_pat_", 20, "-_"), ("NRAK-", 20, ""), ("PMAK-", 40, "-"), ("hvs.", 24, "-_"),
        ("ATATT3", 40, "-_="), ("glsa_", 30, "_"), ("sntrys_", 40, "_=+/"), ("dapi", 32, "-"), ("AGE-SECRET-KEY-1", 40, ""), ("fc-", 32, ""), ("vcp_", 20, "")
    ]
    private static let vendorsByFirst: [[Vendor]] = {
        var out = [[Vendor]](repeating: [], count: 256)
        for (id, row) in vendors.enumerated() { let bytes = Array(row.prefix.utf8); out[Int(bytes[0])].append(.init(id: id, prefix: bytes, minimum: row.minimum, marks: Array(row.marks.utf8))) }
        return out
    }()
    private struct Vendor { let id: Int, prefix: [UInt8], minimum: Int, marks: [UInt8] }

    /// Names of settings that hold a secret. The first group also counts at the end of a longer name (DB_PASSWORD).
    private static let strongNames = ["password", "passwd", "passphrase", "contraseña", "contrasena", "apikey", "secretkey", "accesskey", "accountkey", "privatekey", "clientsecret", "authtoken", "accesstoken", "refreshtoken", "sessiontoken", "bearertoken", "apitoken", "appsecret", "secretaccesskey"].map { Array($0.utf8) }
    private static let weakNames = Set(["pwd", "pass", "secret", "token", "clave", "claveacceso"].map { Array($0.utf8) })
    private static let notValues = Set(["null", "none", "nil", "true", "false", "undefined", "string", "required", "optional", "requerida", "obligatoria", "opcional", "yes", "no"].map { Array($0.utf8) })
    private static let phoneWords = ["tel", "vil", "phone", "fono", "llama", "whatsapp", "call", "fax", "mobile", "cell"].map { Array($0.utf8) }
    private static let identityLetters = Array("TRWAGMYFPDXBNJZSQVHLCKE".utf8)
    private static let ibanLengths: [UInt16: Int] = Dictionary(uniqueKeysWithValues: """
    AD24 AE23 AL28 AT20 AZ28 BA20 BE16 BG22 BH22 BR29 BY28 CH21 CR22 CY28 CZ24 DE22 DK18 DO28 EE20 EG29 ES24 FI18 FO18 FR27 GB22 GE22 GI23 GL18 GR27 GT28 HR21 HU28 IE22 IL23 IQ23 IS26 IT27 \
    JO30 KW30 KZ20 LB28 LI21 LT20 LU20 LV21 MC27 MD24 ME22 MK19 MR27 MT31 MU30 NL18 NO15 PK24 PL28 PS29 PT25 QA29 RO24 RS22 SA24 SC31 SE24 SI19 SK24 SM27 TN24 TR26 UA29 VA22 VG24 XK20
    """.split(separator: " ").map { let b = Array($0.utf8); return (UInt16(b[0]) << 8 | UInt16(b[1]), Int(b[2] - 48) * 10 + Int(b[3] - 48)) })

    private static func isDigit(_ b: UInt8) -> Bool { b >= 48 && b <= 57 }
    private static func isLetter(_ b: UInt8) -> Bool { (b | 32) >= 97 && (b | 32) <= 122 }
    private static func isWord(_ b: UInt8) -> Bool { isDigit(b) || isLetter(b) || b >= 0x80 }
    private static func lower(_ b: UInt8) -> UInt8 { b >= 65 && b <= 90 ? b + 32 : b }

    static func luhn(_ digits: some BidirectionalCollection<UInt8>) -> Bool {
        var sum = 0, double = false
        for digit in digits.reversed() { let value = double ? Int(digit) * 2 : Int(digit); sum += value > 9 ? value - 9 : value; double.toggle() }
        return sum % 10 == 0
    }

    // MARK: The scanner

    private struct Scanner {
        let bytes: UnsafeBufferPointer<UInt8>
        let scope: SensitiveScope
        private var found: [Finding] = []
        /// Everything before this is already hidden.
        private var floor = 0
        /// A run already read to its end that holds no signed token.
        private var noTokenBefore = 0
        /// The same for each vendor's keys, so "sk-sk-sk-…" is read once and not once per "sk-".
        private var noKeyBefore: [Int: Int] = [:]

        init(bytes: UnsafeBufferPointer<UInt8>, scope: SensitiveScope) { self.bytes = bytes; self.scope = scope }

        private func at(_ i: Int) -> UInt8 { i >= 0 && i < bytes.count ? bytes[i] : 0 }
        private func has(_ word: [UInt8], at i: Int) -> Bool { i >= 0 && i + word.count <= bytes.count && !word.indices.contains { bytes[i + $0] != word[$0] } }
        private func hasIgnoringCase(_ word: StaticString, at i: Int) -> Bool {
            word.withUTF8Buffer { word in i + word.count <= bytes.count && !word.indices.contains { lower(bytes[i + $0]) != word[$0] } }
        }

        mutating func run() -> [Finding] {
            var i = 0, boundary = true
            while i < bytes.count {
                let byte = bytes[i]
                if isWord(byte), !(byte == 0xC2 && at(i + 1) == 0xA0), byte != 0xE2 {
                    let start = i
                    if boundary, let end = word(at: i) { i = end; boundary = false; continue }
                    while i < bytes.count, isWord(bytes[i]), !(bytes[i] == 0xC2 && at(i + 1) == 0xA0), bytes[i] != 0xE2 { i += 1 }
                    if boundary, let end = afterWord(start, i) { i = end }
                    boundary = false
                    continue
                }
                boundary = true
                var end: Int?
                switch byte {
                case UInt8(ascii: "@") where scope.contains(.personal): end = email(at: i)
                case UInt8(ascii: ":") where scope.contains(.secrets): end = at(i + 1) == 47 && at(i + 2) == 47 ? credentials(at: i) : assignment(at: i)
                case UInt8(ascii: "=") where scope.contains(.secrets): end = assignment(at: i)
                case UInt8(ascii: "+") where scope.contains(.personal): end = international(at: i)
                case UInt8(ascii: "(") where scope.contains(.personal): end = local(at: i)
                case UInt8(ascii: "-") where scope.contains(.secrets): end = privateKey(at: i)
                case UInt8(ascii: "["): end = placeholder(at: i)
                default: break
                }
                i = end ?? i + (byte == 0xE2 ? 3 : byte == 0xC2 ? 2 : 1)
            }
            return found
        }

        private mutating func hide(_ range: Range<Int>, _ kind: SensitiveKind) -> Int {
            found.append(.init(range: range, kind: kind)); floor = range.upperBound
            return range.upperBound
        }

        /// Things recognised by how a word starts.
        private mutating func word(at i: Int) -> Int? {
            let byte = bytes[i]
            if scope.contains(.secrets) {
                for vendor in SensitiveData.vendorsByFirst[Int(byte)] where has(vendor.prefix, at: i) { if let end = vendorKey(vendor, at: i) { return hide(i..<end, .key) } }
                if byte == UInt8(ascii: "e"), i >= noTokenBefore, at(i + 1) == UInt8(ascii: "y"), at(i + 2) == UInt8(ascii: "J"), let end = signedToken(at: i) { return hide(i..<end, .token) }
            }
            guard scope.contains(.personal) else { return nil }
            if isDigit(byte) { return number(at: i) }
            if isLetter(byte), isLetter(at(i + 1)), isDigit(at(i + 2)), let end = iban(at: i) { return hide(i..<end, .iban) }
            if (UInt8(ascii: "x")...UInt8(ascii: "z")).contains(byte | 32), isDigit(at(i + 1)) || at(i + 1) == 45, let end = foreignID(at: i) { return hide(i..<end, .identity) }
            return nil
        }

        /// "Bearer …" and "la contraseña es …": the secret comes after the word.
        private mutating func afterWord(_ start: Int, _ end: Int) -> Int? {
            guard scope.contains(.secrets), (4...11).contains(end - start), at(end) == 32 else { return nil }
            switch lower(bytes[start]) {
            case UInt8(ascii: "b") where hasIgnoringCase("bearer ", at: start):
                let stop = run(from: end + 1, marks: "-_.~+/=")
                return stop - end > 16 && mixed(end + 1, stop) ? hide(end + 1..<stop, .token) : nil
            case UInt8(ascii: "b") where hasIgnoringCase("basic ", at: start) && hasIgnoringCase("authorization:", at: max(0, start - 15)):
                let stop = run(from: end + 1, marks: "+/=")
                return stop - end > 8 ? hide(end + 1..<stop, .password) : nil
            case UInt8(ascii: "p"), UInt8(ascii: "c"):
                guard let name = name(start..<end), name.strong || name.text == Array("clave".utf8), hasIgnoringCase(" es ", at: end) || hasIgnoringCase(" is ", at: end) else { return nil }
                guard let value = value(from: end + 4), convincing(value) else { return nil }
                return hide(value, .password)
            default: return nil
            }
        }

        // MARK: Secrets

        /// End of the run of letters, digits and `marks`.
        private func run(from start: Int, marks: StaticString) -> Int {
            marks.withUTF8Buffer { marks in
                var i = start
                while i < bytes.count, isDigit(bytes[i]) || isLetter(bytes[i]) || marks.contains(bytes[i]) { i += 1 }
                return i
            }
        }
        private func mixed(_ start: Int, _ end: Int) -> Bool {
            var letter = false, digit = false
            for i in start..<end { if isDigit(bytes[i]) { digit = true } else if isLetter(bytes[i]) { letter = true }; if letter && digit { return true } }
            return false
        }
        private mutating func vendorKey(_ vendor: Vendor, at start: Int) -> Int? {
            if let read = noKeyBefore[vendor.id], start < read { return nil }
            let body = start + vendor.prefix.count
            var i = body, letter = false, digit = false
            while i < bytes.count {
                let byte = bytes[i]
                if isDigit(byte) { digit = true } else if isLetter(byte) { letter = true } else if !vendor.marks.contains(byte) { break }
                i += 1
            }
            let end = i
            while i > body, bytes[i - 1] == UInt8(ascii: ".") || bytes[i - 1] == UInt8(ascii: "-") { i -= 1 }
            // Words like "sk-learn" have no digits.
            if i - body >= vendor.minimum, letter, digit { return i }
            noKeyBefore[vendor.id] = end
            return nil
        }
        /// A JWT: three parts of base64 separated by dots.
        private mutating func signedToken(at start: Int) -> Int? {
            var i = start, dots = 0, part = 0
            while i < bytes.count {
                let byte = bytes[i]
                if byte == UInt8(ascii: ".") { if part < 8 || dots == 2 { break }; dots += 1; part = 0 }
                else if isDigit(byte) || isLetter(byte) || byte == UInt8(ascii: "-") || byte == UInt8(ascii: "_") { part += 1 } else { break }
                i += 1
            }
            if dots == 2, part >= 8 { return i }
            noTokenBefore = i
            return nil
        }
        private mutating func privateKey(at i: Int) -> Int? {
            guard has(Array("-----BEGIN ".utf8), at: i) else { return nil }
            var j = i + 11, line = 0
            while j < bytes.count, line < 40, bytes[j] != UInt8(ascii: "-") { j += 1; line += 1 }
            guard has(Array("PRIVATE KEY".utf8), at: j - 11) || has(Array("PRIVATE KEY BLOCK".utf8), at: j - 17) else { return nil }
            // Without its end the rest of the text may be the key.
            while j < bytes.count, !(bytes[j] == UInt8(ascii: "-") && has(Array("-----END ".utf8), at: j)) { j += 1 }
            j = min(j + 9, bytes.count)
            while j < bytes.count, bytes[j] != UInt8(ascii: "-"), !bytes[j].isNewline { j += 1 }
            while j < bytes.count, bytes[j] == UInt8(ascii: "-") { j += 1 }
            return hide(i..<j, .key)
        }
        /// `scheme://user:password@host`.
        private mutating func credentials(at i: Int) -> Int? {
            let start = i + 3, limit = min(bytes.count, start + 256)
            var j = start, colon: Int?, mark: Int?
            while j < limit, !bytes[j].isSpace, ![47, 63, 35, 34, 39, 60, 62].contains(bytes[j]) {
                if bytes[j] == UInt8(ascii: ":"), colon == nil { colon = j }
                if bytes[j] == UInt8(ascii: "@") { mark = j }
                j += 1
            }
            guard let mark, mark > start, ![UInt8(ascii: "$"), UInt8(ascii: "{")].contains(at((colon ?? start - 1) + 1)) else { return nil }
            if let colon, colon < mark - 1 { return hide(colon + 1..<mark, .password) + 1 }
            return colon == nil && mark - start >= 16 && mixed(start, mark) ? hide(start..<mark, .token) + 1 : nil
        }

        /// The setting's name before `:` or `=`, when it is one that holds a secret.
        private func name(_ range: Range<Int>) -> (text: [UInt8], strong: Bool)? {
            var text: [UInt8] = []
            for i in range where isWord(bytes[i]) { text.append(lower(bytes[i])) }
            for name in SensitiveData.strongNames where text.count >= name.count && text.suffix(name.count).elementsEqual(name) { return (text, true) }
            // Short names only count alone or as the last part: DB_PASS, app.secret; not "compass".
            let last = range.reversed().first { !isWord(bytes[$0]) }.map { bytes[($0 + 1)..<range.upperBound].map(lower) } ?? text
            return SensitiveData.weakNames.contains(last) ? (last, false) : nil
        }
        private func value(from start: Int) -> Range<Int>? {
            var i = start
            while i < start + 4, at(i) == 32 || at(i) == 9 { i += 1 }
            let quote = at(i)
            if quote == 34 || quote == 39 || quote == 96 {
                var j = i + 1
                while j < min(bytes.count, i + 512), bytes[j] != quote, !bytes[j].isNewline { j += 1 }
                return at(j) == quote && j - i > 4 ? i + 1..<j : nil
            }
            var j = i
            while j < min(bytes.count, i + 512), !bytes[j].isSpace, ![34, 39, 96, 44, 59, 60, 62, 125, 93].contains(bytes[j]) { j += 1 }
            if j > i, bytes[j - 1] == UInt8(ascii: ".") { j -= 1 }
            return j - i >= 4 ? i..<j : nil
        }
        /// Looks like a password and not like a word of the sentence.
        private func convincing(_ range: Range<Int>) -> Bool {
            let inside = range.dropFirst()
            return mixed(range.lowerBound, range.upperBound) || inside.contains { !isWord(bytes[$0]) && ![45, 46, 47, 41].contains(bytes[$0]) } || (inside.contains { bytes[$0] >= 65 && bytes[$0] <= 90 } && inside.contains { bytes[$0] >= 97 && bytes[$0] <= 122 })
        }
        private mutating func assignment(at i: Int) -> Int? {
            var end = i
            while end > floor, i - end < 3, at(end - 1) == 32 { end -= 1 }
            if at(end - 1) == 34 || at(end - 1) == 39 { end -= 1 }
            var start = end
            while start > floor, end - start < 48, isWord(bytes[start - 1]) || [45, 46, 95].contains(bytes[start - 1]) { start -= 1 }
            guard end - start >= 3, let name = name(start..<end) else { return nil }
            var from = i + 1
            while at(from) == UInt8(ascii: "=") || at(from) == UInt8(ascii: ">") { from += 1 }
            guard let value = value(from: from) else { return nil }
            let first = bytes[value.lowerBound], quoted = value.lowerBound > 0 && [34, 39, 96].contains(bytes[value.lowerBound - 1])
            // Variables, templates, calls and masks are not the secret itself.
            if [36, 60, 123, 37, 91, 42].contains(first) || value.contains(where: { bytes[$0] == 40 }) || value.allSatisfy({ bytes[$0] == first }) { return nil }
            if value.count < 12, SensitiveData.notValues.contains(value.map { lower(bytes[$0]) }) { return nil }
            if has(Array("process.env".utf8), at: value.lowerBound) || has(Array("os.environ".utf8), at: value.lowerBound) || has(Array("[".utf8), at: value.lowerBound) { return nil }
            let tight = quoted || (bytes[i] == UInt8(ascii: "=") && value.lowerBound == from)
            // `password: correcthorse` alone on its line is a configuration file, not a sentence.
            let alone = (start == 0 || at(start - 1).isSpace && line(before: start)) && (value.upperBound == bytes.count || at(value.upperBound).isNewline)
            guard convincing(value) || (name.strong && (tight || alone)) else { return nil }
            return hide(value, .password)
        }
        private func line(before start: Int) -> Bool {
            var i = start
            while i > 0, start - i < 16, at(i - 1) == 32 || at(i - 1) == 9 { i -= 1 }
            return i == 0 || at(i - 1).isNewline
        }

        // MARK: Personal data

        private mutating func placeholder(at i: Int) -> Int? {
            guard let end = Placeholder.end(in: bytes, from: i) else { return nil }
            return hide(i..<end, .literal)
        }
        private mutating func email(at i: Int) -> Int? {
            var start = i
            while start > floor, i - start < 64 {
                let byte = bytes[start - 1]
                if isDigit(byte) || isLetter(byte) || [46, 95, 37, 43, 45].contains(byte) { start -= 1 }
                else if byte >= 0x80, start - 1 > floor, bytes[start - 2] == 0xC3 { start -= 2 } else { break }
            }
            while start < i, bytes[start] == 46 || bytes[start] == 45 { start += 1 }
            var j = i + 1, label = j, dots = 0
            while j < min(bytes.count, i + 254) {
                if bytes[j] == 46, j > label { dots += 1; label = j + 1 } else if !(isDigit(bytes[j]) || isLetter(bytes[j]) || bytes[j] == 45) { break }
                j += 1
            }
            if j == label { j -= 1; dots -= 1; while j > i, bytes[j - 1] != 46 { j -= 1 }; label = j; j = run(from: label, marks: "-") }
            guard start < i, dots >= 1, j - label >= 2, !(label..<j).contains(where: { !isLetter(bytes[$0]) }) else { return nil }
            // "logo@2x.png" is a file and "git@github.com:" a repository.
            if isDigit(at(i + 1)), at(i + 2) | 32 == UInt8(ascii: "x"), at(i + 3) == 46 { return nil }
            if i - start == 3, hasIgnoringCase("git@", at: start) { return nil }
            return hide(start..<j, .email)
        }

        /// Digits with single separators, in groups. Reads at most 40 bytes.
        private struct Digits { var values: [UInt8] = [], ends: [Int] = [], groups: [Int] = [], separators: [UInt8] = [] }
        private func digits(from start: Int, limit: Int) -> Digits {
            var out = Digits(), i = start, group = 0
            out.values.reserveCapacity(20); out.ends.reserveCapacity(20)
            while i < bytes.count, out.values.count < limit {
                if isDigit(bytes[i]) { out.values.append(bytes[i] - 48); out.ends.append(i + 1); group += 1; i += 1; continue }
                guard group > 0 else { break }
                var next = i, mark: UInt8 = 0
                while next < i + 6, let length = separator(at: next) { mark = mark == 0 || mark == 32 ? (length == 1 ? bytes[next] : 32) : mark; next += length }
                guard next > i, next - i <= 3 || bytes[i] >= 0x80, isDigit(at(next)) else { break }
                out.groups.append(group); out.separators.append(mark); group = 0; i = next
            }
            if group > 0 { out.groups.append(group) }
            return out
        }
        private func separator(at i: Int) -> Int? {
            switch at(i) {
            case 32, 45, 46, 40, 41: 1
            case 0xC2 where at(i + 1) == 0xA0: 2
            // Narrow no-break space and non-breaking hyphens.
            case 0xE2 where at(i + 1) == 0x80 && [0xAF, 0x90, 0x91].contains(at(i + 2)): 3
            default: nil
            }
        }
        /// Not in the middle of a longer number, a decimal, an amount of money or a mail address.
        private func standsAlone(_ start: Int, _ end: Int) -> Bool {
            if [46, 44, 45, 47, 95, 35, 36].contains(at(start - 1)) && start > 0 { return false }
            var next = end
            if isWord(at(next)) && at(next) < 0x80 || at(next) == 64 || at(next) == 95 { return false }
            if [46, 44, 45, 47].contains(at(next)), isDigit(at(next + 1)) { return false }
            while let length = separator(at: next), next < end + 4, at(next) != 46 { next += length }
            return !(at(next) == 36 || at(next) == 37 || (at(next) == 0xE2 && at(next + 1) == 0x82) || hasIgnoringCase("eur", at: next) || hasIgnoringCase("usd", at: next))
        }

        private mutating func number(at i: Int) -> Int? {
            let digits = digits(from: i, limit: 20)
            guard digits.values.count >= 8 else { return nil }
            if let end = card(digits) { return hide(i..<end, .card) }
            if let end = nationalID(digits) { return hide(i..<end, .identity) }
            if digits.groups.count >= 3, digits.groups.prefix(3).elementsEqual([3, 2, 4]), digits.separators[0] == digits.separators[1], digits.separators[0] != 46 {
                let v = digits.values, area = Int(v[0]) * 100 + Int(v[1]) * 10 + Int(v[2]), end = digits.ends[8]
                if area != 0, area != 666, area < 900, v[3] + v[4] > 0, v[5...8].contains(where: { $0 > 0 }), standsAlone(i, end) { return hide(i..<end, .ssn) }
            }
            return phone(digits, from: i).map { hide(i..<$0, .phone) }
        }
        private func card(_ digits: Digits) -> Int? {
            let v = digits.values
            guard v.count >= 13 else { return nil }
            let two = Int(v[0]) * 10 + Int(v[1]), four = two * 100 + Int(v[2]) * 10 + Int(v[3])
            let lengths: [Int]
            switch four {
            case 4000...4999: lengths = [16, 19, 13]
            case 5100...5599, 2221...2720, 3528...3589: lengths = [16]
            case 3400...3499, 3700...3799: lengths = [15]
            case 3000...3059, 3600...3699, 3800...3999: lengths = [14]
            case 6011, 6440...6599, 6200...6299, 5000...5099, 5600...5899, 6300...6399, 6700...6799: lengths = [16, 19, 18, 17]
            default: return nil
            }
            for length in lengths where v.count >= length && SensitiveData.luhn(v[..<length]) {
                let end = digits.ends[length - 1]
                if !(isWord(at(end)) && at(end) < 0x80) { return end }
            }
            return nil
        }
        /// Spanish DNI: eight digits and the letter that checks them.
        private func nationalID(_ digits: Digits) -> Int? {
            guard digits.groups[0] == 8 || (digits.groups.count >= 3 && digits.groups.prefix(3).elementsEqual([2, 3, 3])) else { return nil }
            return checkLetter(digits.values[..<8].reduce(0) { $0 * 10 + Int($1) }, at: digits.ends[7])
        }
        private func checkLetter(_ number: Int, at end: Int) -> Int? {
            let gap = at(end) == 45 || at(end) == 32 ? 1 : 0, letter = at(end + gap)
            // After a space a lowercase letter is a word: "12345678 y".
            guard isLetter(letter), at(end) != 32 || letter < 97, !isWord(at(end + gap + 1)), letter & 0xDF == SensitiveData.identityLetters[number % 23] else { return nil }
            return end + gap + 1
        }
        private func foreignID(at i: Int) -> Int? {
            var number = Int(bytes[i] | 32) - Int(UInt8(ascii: "x")), j = i + 1
            if at(j) == 45 { j += 1 }
            let start = j
            while j < start + 7, isDigit(at(j)) { number = number * 10 + Int(bytes[j] - 48); j += 1 }
            return j == start + 7 && at(j) != 32 ? checkLetter(number, at: j) : nil
        }

        /// National numbers of Spain and North America, only in the shapes people write them.
        private func phone(_ digits: Digits, from start: Int) -> Int? {
            let v = digits.values, groups = digits.groups, dotted = digits.separators.contains(46)
            func shape(_ shapes: [[Int]]) -> Int? { shapes.first { groups.starts(with: $0) }.map { digits.ends[$0.reduce(0, +) - 1] } }
            var end: Int?, sure = false
            if v[0] >= 6, let stop = shape([[9], [3, 3, 3], [3, 2, 2, 2], [2, 3, 2, 2], [3, 6], [2, 7]]) { end = stop; sure = v[0] <= 7 ? !dotted : !dotted && groups[0] != 9 }
            if end == nil || !sure, v[0] >= 2, v.count >= 10, v[3] >= 2, let stop = shape([[3, 3, 4]]) { end = stop; sure = true }
            if end == nil, v[0] == 1, v.count >= 11, v[1] >= 2, let stop = shape([[1, 3, 3, 4]]) { end = stop; sure = true }
            if end == nil, v[0] == 0, v[1] == 0, v[2] != 0, (11...17).contains(v.count) { end = digits.ends.last; sure = true }
            guard let end, standsAlone(start, end), sure || announced(start) else { return nil }
            return end
        }
        /// "Tel.", "llámame al"… just before.
        private func announced(_ start: Int) -> Bool {
            (max(floor, start - 20)..<max(start, floor)).contains { i in SensitiveData.phoneWords.contains { word in i + word.count <= start && !word.indices.contains { lower(bytes[i + $0]) != word[$0] } } }
        }
        private mutating func international(at i: Int) -> Int? {
            guard i == 0 || !isWord(at(i - 1)), isDigit(at(i + 1)), at(i + 1) != 48 else { return nil }
            let digits = digits(from: i + 1, limit: 15), v = digits.values
            guard v.count >= 8 else { return nil }
            // Spain and North America have a fixed length; elsewhere take what is written.
            let fixed = v[0] == 1 || (v[0] == 3 && v[1] == 4)
            guard !fixed || v.count >= 11 else { return nil }
            let end = digits.ends[fixed ? 10 : v.count - 1]
            return standsAlone(i, end) ? hide(i..<end, .phone) : nil
        }
        /// "(415) 555-2671".
        private mutating func local(at i: Int) -> Int? {
            guard isDigit(at(i + 1)), isDigit(at(i + 3)), at(i + 4) == 41 else { return nil }
            let digits = digits(from: i + 1, limit: 10), v = digits.values
            guard digits.groups == [3, 3, 4], v[0] >= 2, v[3] >= 2, standsAlone(i, digits.ends[9]) else { return nil }
            return hide(i..<digits.ends[9], .phone)
        }
        private func iban(at i: Int) -> Int? {
            guard let length = SensitiveData.ibanLengths[UInt16(bytes[i] & 0xDF) << 8 | UInt16(bytes[i + 1] & 0xDF)] else { return nil }
            var values: [UInt8] = [], j = i
            values.reserveCapacity(length)
            while values.count < length {
                if values.count % 4 == 0, !values.isEmpty, at(j) == 32 || at(j) == 45 { j += 1 } else if values.count % 4 == 0, at(j) == 0xC2, at(j + 1) == 0xA0 { j += 2 }
                let byte = at(j)
                if isDigit(byte) { values.append(byte - 48) } else if isLetter(byte) { values.append((byte & 0xDF) - 55) } else { return nil }
                j += 1
            }
            guard !(isWord(at(j)) && at(j) < 0x80) else { return nil }
            let rest = (values[4...] + values[..<4]).reduce(0) { ($0 * ($1 > 9 ? 100 : 10) + Int($1)) % 97 }
            return rest == 1 ? j : nil
        }
    }
}

private extension UInt8 {
    var isNewline: Bool { self == 10 || self == 13 }
    var isSpace: Bool { self == 32 || (self >= 9 && self <= 13) }
}
