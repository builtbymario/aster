import Foundation

/// Emphasis, code, links and formulas inside a paragraph, in time close to the length of the text.
nonisolated struct InlineParser {
    private enum Piece {
        case run(InlineRun)
        case delimiter(Character, count: Int, opens: Bool, closes: Bool)
    }
    private let text: [Character]
    private var position = 0
    private var pieces: [Piece] = []
    private var plain = ""
    /// Lengths of backtick runs known to have no pair further on.
    private var unpaired: Set<Int> = []
    private let link: String?
    private let depth: Int

    static func parse(_ text: String) -> [InlineRun] {
        // Most paragraphs have few marks or none.
        guard text.contains(where: { "*_`[<~$\\&!".contains($0) }) || text.contains("://") else { return text.isEmpty ? [] : [InlineRun(text: text)] }
        return parse(Array(text), link: nil, depth: 0)
    }
    private static func parse(_ text: [Character], link: String?, depth: Int) -> [InlineRun] {
        var parser = InlineParser(text: text, link: link, depth: depth)
        parser.scan()
        return parser.emphasize()
    }
    private init(text: [Character], link: String?, depth: Int) { self.text = text; self.link = link; self.depth = depth }

    private func at(_ index: Int) -> Character? { text.indices.contains(index) ? text[index] : nil }
    private mutating func flush() { if !plain.isEmpty { pieces.append(.run(.init(text: plain, link: link))); plain = "" } }
    private mutating func add(_ text: String, _ style: InlineRun.Style = [], link: String? = nil) { flush(); pieces.append(.run(.init(text: text, style: style, link: link ?? self.link))) }
    private mutating func take(_ character: Character) { plain.append(character); position += 1 }

    private mutating func scan() {
        while let character = at(position) {
            let known = switch character {
            case "\\": escape()
            case "`": code()
            case "*", "_", "~": delimiter(character)
            case "$": formula(open: 1, close: ["$"])
            case "!" where at(position + 1) == "[": picture()
            case "[": anchor()
            case "<": angle()
            case "&": entity()
            case "h" where link == nil: address()
            default: false
            }
            if !known { take(character) }
        }
        flush()
    }

    // MARK: Pieces

    private mutating func escape() -> Bool {
        guard let next = at(position + 1) else { return false }
        if next == "(", formula(open: 2, close: ["\\", ")"]) { return true }
        guard next == "\n" || (next.isASCII && (next.isPunctuation || next.isSymbol)) else { return false }
        plain.append(next); position += 2
        return true
    }
    private func run(of character: Character, from start: Int) -> Int { var end = start; while at(end) == character { end += 1 }; return end - start }
    private mutating func code() -> Bool {
        let ticks = run(of: "`", from: position)
        var index = position + ticks
        while !unpaired.contains(ticks), index < text.count {
            guard text[index] == "`" else { index += 1; continue }
            let closing = run(of: "`", from: index)
            if closing == ticks {
                var body = String(text[(position + ticks)..<index]).replacingOccurrences(of: "\n", with: " ")
                if body.count > 2, body.hasPrefix(" "), body.hasSuffix(" ") { body = String(body.dropFirst().dropLast()) }
                add(body, .code); position = index + closing
                return true
            }
            index += closing
        }
        unpaired.insert(ticks)
        plain.append(String(repeating: "`", count: ticks)); position += ticks
        return true
    }
    /// `$x$` and `\(x\)`. Prices ("$5 y $6") are not formulas.
    private mutating func formula(open: Int, close: [Character]) -> Bool {
        let start = position + open
        guard let first = at(start), open == 2 || !(first.isWhitespace || first == "$") else { return false }
        for index in start..<min(text.count, start + 400) {
            if text[index] == "\n", open == 1 { return false }
            guard text[index] == close[0], close.count == 1 || at(index + 1) == close[1] else { continue }
            if open == 1, text[index - 1].isWhitespace || at(index + 1)?.isNumber == true { return false }
            add(MathText.plain(String(text[start..<index])), .math); position = index + close.count
            return true
        }
        return false
    }
    /// A picture shows its description and leads to the image, which is never downloaded.
    private mutating func picture() -> Bool {
        position += 1
        if anchor() { return true }
        position -= 1
        return false
    }
    /// `[text](address)`
    private mutating func anchor() -> Bool {
        guard depth < 3 else { return false }
        let limit = min(text.count, position + 1200)
        var index = position + 1, level = 1
        while index < limit, level > 0 {
            switch text[index] { case "\\": index += 1; case "[": level += 1; case "]": level -= 1; default: break }
            index += 1
        }
        guard level == 0, at(index) == "(" else { return false }
        let label = Array(text[(position + 1)..<(index - 1)])
        var end = index + 1, open = 1
        while end < limit {
            switch text[end] { case "(": open += 1; case ")": open -= 1; case "\n": return false; default: break }
            if open == 0 { break }
            end += 1
        }
        guard open == 0 else { return false }
        // Whatever follows a space is the optional title.
        let inside = String(text[(index + 1)..<end]).trimmingCharacters(in: .whitespaces)
        let target = (inside.split(separator: " ").first.map(String.init) ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
        guard !target.isEmpty else { return false }
        flush()
        let inner = Self.parse(label, link: target, depth: depth + 1)
        for run in inner.isEmpty ? [InlineRun(text: target, link: target)] : inner { pieces.append(.run(run)) }
        position = end + 1
        return true
    }
    private mutating func angle() -> Bool {
        guard let end = text[position...].prefix(500).firstIndex(of: ">") else { return false }
        let body = String(text[(position + 1)..<end])
        if ["br", "br/", "br /"].contains(body.lowercased()) { plain.append("\n"); position = end + 1; return true }
        let isAddress = body.hasPrefix("http://") || body.hasPrefix("https://"), isMail = body.contains("@") && body.contains(".")
        guard isAddress || isMail, !body.contains(where: \.isWhitespace) else { return false }
        add(body, link: isAddress ? body : "mailto:" + body); position = end + 1
        return true
    }
    private mutating func address() -> Bool {
        if position > 0, text[position - 1].isLetter || text[position - 1].isNumber { return false }
        let head = String(text[position...].prefix(8)), scheme = head == "https://" ? 8 : head.hasPrefix("http://") ? 7 : 0
        guard scheme > 0 else { return false }
        var end = position, brackets = 0
        while let character = at(end), !character.isWhitespace, !"<>\"`*".contains(character) {
            if character == "(" { brackets += 1 } else if character == ")" { brackets -= 1 }
            end += 1
        }
        // The punctuation of the sentence, and a bracket the address did not open, are not part of it.
        while end > position + scheme, let last = at(end - 1), ".,;:!?]".contains(last) || (last == ")" && brackets < 0) { if last == ")" { brackets += 1 }; end -= 1 }
        guard end > position + scheme else { return false }
        let address = String(text[position..<end])
        add(address, link: address); position = end
        return true
    }
    private static let entities = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "nbsp": "\u{A0}", "#39": "'", "apos": "'"]
    private mutating func entity() -> Bool {
        guard let end = text[position...].prefix(8).firstIndex(of: ";"), let value = Self.entities[String(text[(position + 1)..<end])] else { return false }
        plain.append(value); position = end + 1
        return true
    }

    // MARK: Emphasis

    private mutating func delimiter(_ mark: Character) -> Bool {
        let count = run(of: mark, from: position), before = at(position - 1), after = at(position + count)
        if mark == "~", count != 2 { plain.append(String(repeating: mark, count: count)); position += count; return true }
        func isSpace(_ c: Character?) -> Bool { c?.isWhitespace ?? true }
        func isPunctuation(_ c: Character?) -> Bool { c.map { $0.isPunctuation || $0.isSymbol } ?? false }
        let left = !isSpace(after) && (!isPunctuation(after) || isSpace(before) || isPunctuation(before))
        let right = !isSpace(before) && (!isPunctuation(before) || isSpace(after) || isPunctuation(after))
        flush()
        // An underscore inside a word (snake_case) is a letter.
        let opens = mark == "_" ? left && (!right || isPunctuation(before)) : left
        let closes = mark == "_" ? right && (!left || isPunctuation(after)) : right
        pieces.append(.delimiter(mark, count: count, opens: opens, closes: closes)); position += count
        return true
    }
    private func emphasize() -> [InlineRun] {
        var left = [Int](repeating: 0, count: pieces.count), openers: [Int] = []
        var opening: [Int: [InlineRun.Style]] = [:], closing: [Int: [InlineRun.Style]] = [:]
        func mark(_ index: Int) -> Character? { if case .delimiter(let mark, _, _, _) = pieces[index] { return mark }; return nil }
        for (index, piece) in pieces.enumerated() {
            guard case .delimiter(let sign, let count, let opens, let closes) = piece else { continue }
            left[index] = count
            while closes, left[index] > 0, let found = openers.lastIndex(where: { mark($0) == sign }) {
                let opener = openers[found], use = min(2, left[index], left[opener])
                let style: InlineRun.Style = sign == "~" ? .strike : use == 2 ? .bold : .italic
                opening[opener, default: []].append(style); closing[index, default: []].append(style)
                left[index] -= use; left[opener] -= use
                openers.removeSubrange((left[opener] > 0 ? found + 1 : found)...)
            }
            // Thousands of unmatched marks are noise; forgetting the oldest keeps this linear.
            if opens, left[index] > 0 { openers.append(index); if openers.count > 64 { openers.removeFirst() } }
        }
        var active: [UInt8: Int] = [:], runs: [InlineRun] = []
        func append(_ run: InlineRun) {
            if let last = runs.last, last.style == run.style, last.link == run.link { runs[runs.count - 1].text += run.text } else if !run.text.isEmpty { runs.append(run) }
        }
        for (index, piece) in pieces.enumerated() {
            for style in closing[index] ?? [] { active[style.rawValue, default: 0] -= 1 }
            let style = active.reduce(into: InlineRun.Style()) { if $1.value > 0 { $0.insert(.init(rawValue: $1.key)) } }
            switch piece {
            case .run(var run): run.style.formUnion(style); append(run)
            case .delimiter(let mark, _, _, _): append(InlineRun(text: String(repeating: mark, count: left[index]), style: style, link: link))
            }
            for style in opening[index] ?? [] { active[style.rawValue, default: 0] += 1 }
        }
        return runs
    }
}

/// Formulas as readable text: "\frac{a}{b}" → "a/b", "x^2" → "x²".
nonisolated enum MathText {
    private static let names = ["times": "×", "cdot": "·", "div": "÷", "pm": "±", "le": "≤", "leq": "≤", "ge": "≥", "geq": "≥", "ne": "≠", "neq": "≠", "approx": "≈", "infty": "∞",
        "sum": "∑", "prod": "∏", "int": "∫", "partial": "∂", "nabla": "∇", "to": "→", "rightarrow": "→", "Rightarrow": "⇒", "in": "∈", "forall": "∀", "exists": "∃", "cup": "∪", "cap": "∩",
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "Delta": "Δ", "epsilon": "ε", "theta": "θ", "lambda": "λ", "mu": "μ", "pi": "π", "rho": "ρ", "sigma": "σ", "Sigma": "Σ", "tau": "τ", "phi": "φ",
        "omega": "ω", "Omega": "Ω", "ldots": "…", "dots": "…", "cdots": "⋯", "quad": " ", "left": "", "right": "", "text": "", "mathrm": "", "mathbf": "", "displaystyle": ""]
    private static let raised: [Character: Character] = ["0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹", "n": "ⁿ", "+": "⁺", "-": "⁻"]
    private static let lowered: [Character: Character] = ["0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄", "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉", "i": "ᵢ", "n": "ₙ", "+": "₊", "-": "₋"]

    static func plain(_ source: String) -> String {
        var reader = Reader(text: Array(source.trimmingCharacters(in: .whitespacesAndNewlines)))
        return reader.read(until: nil, depth: 0)
    }
    private struct Reader {
        let text: [Character]
        var position = 0
        init(text: [Character]) { self.text = text }
        private mutating func next() -> Character? { guard position < text.count else { return nil }; position += 1; return text[position - 1] }

        mutating func read(until end: Character?, depth: Int) -> String {
            var result = ""
            while let character = next(), character != end {
                switch character {
                case "\\": result += command(depth)
                case "^", "_":
                    let value = argument(depth), map = character == "^" ? raised : lowered, small = value.compactMap { map[$0] }
                    if !value.isEmpty, small.count == value.count { result += String(small) } else { result += String(character) + (value.count > 1 ? "(" + value + ")" : value) }
                case "{" where depth < 20: result += read(until: "}", depth: depth + 1)
                case "{", "}": break
                default: result.append(character)
                }
            }
            return result
        }
        private mutating func argument(_ depth: Int) -> String {
            guard depth < 20, let character = next() else { return "" }
            return character == "{" ? read(until: "}", depth: depth + 1) : character == "\\" ? command(depth + 1) : String(character)
        }
        private mutating func command(_ depth: Int) -> String {
            var name = ""
            while position < text.count, text[position].isLetter, text[position].isASCII { name.append(text[position]); position += 1 }
            guard !name.isEmpty else {
                guard let mark = next() else { return "" }
                return mark == "\\" ? "\n" : ",;: !".contains(mark) ? " " : String(mark)
            }
            func wrap(_ part: String) -> String { part.contains { "+-·×/ ".contains($0) } ? "(" + part + ")" : part }
            switch name {
            case "frac", "dfrac", "tfrac": let top = argument(depth), bottom = argument(depth); return wrap(top) + "/" + wrap(bottom)
            case "sqrt": let inner = argument(depth); return "√" + (inner.count > 1 ? "(" + inner + ")" : inner)
            default: return names[name] ?? name
            }
        }
    }
}
