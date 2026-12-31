import Foundation

/// The Markdown models write, as blocks a document writer can use.
public enum Markdown {
    public struct Run: Sendable, Hashable {
        public var text: String
        public var bold = false, italic = false, strike = false, code = false
        /// Only http, https and mailto targets.
        public var link: String?
    }
    public enum Block: Sendable, Hashable {
        case heading(Int, [Run]), paragraph([Run]), quote([Run]), code(String), rule
        /// `list` tells one numbered list from the next; `start` is its first number.
        case item(level: Int, ordered: Bool, list: Int, start: Int, [Run])
        case table([[Run]], [[[Run]]])
    }

    public static func blocks(_ text: String) -> [Block] {
        var result: [Block] = [], paragraph: [String] = [], indents: [Int] = [], list = 0, item: (level: Int, ordered: Bool, start: Int, text: [String])?, inList = false
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map { $0.replacingOccurrences(of: "\t", with: "    ") }
        func trim(_ line: String) -> String { line.trimmingCharacters(in: .whitespaces) }
        func flush() {
            if !paragraph.isEmpty { result.append(.paragraph(runs(paragraph.joined(separator: "\n")))); paragraph = [] }
            if let done = item { result.append(.item(level: done.level, ordered: done.ordered, list: list, start: done.start, runs(done.text.joined(separator: " ")))); item = nil }
        }
        func endList() { flush(); indents = []; inList = false }
        var index = 0
        while index < lines.count {
            let line = lines[index], trimmed = trim(line), indent = line.prefix { $0 == " " }.count
            index += 1
            if trimmed.isEmpty { flush(); continue }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                endList()
                let fence = String(trimmed.prefix(3))
                var code: [String] = []
                while index < lines.count, !trim(lines[index]).hasPrefix(fence) { code.append(lines[index]); index += 1 }
                index += 1
                result.append(.code(code.joined(separator: "\n"))); continue
            }
            let hashes = trimmed.prefix { $0 == "#" }.count
            if (1...6).contains(hashes), trimmed.dropFirst(hashes).first == " " {
                endList(); result.append(.heading(hashes, runs(trimmed.dropFirst(hashes).trimmingCharacters(in: CharacterSet(charactersIn: "# "))))); continue
            }
            if trimmed.count >= 3, let first = trimmed.first, "-*_".contains(first), trimmed.allSatisfy({ $0 == first || $0 == " " }) { endList(); result.append(.rule); continue }
            if let marker = marker(trimmed) {
                flush()
                if !inList { list += 1; inList = true }
                while let last = indents.last, indent < last { indents.removeLast() }
                if indents.isEmpty || indent > (indents.last ?? 0) + 1 { indents.append(indent) }
                item = (min(indents.count - 1, 8), marker.ordered, marker.start, [marker.text]); continue
            }
            if trimmed.hasPrefix(">") {
                endList()
                var quote = [trim(String(trimmed.dropFirst()))]
                while index < lines.count, trim(lines[index]).hasPrefix(">") { quote.append(trim(String(trim(lines[index]).dropFirst()))); index += 1 }
                result.append(.quote(runs(quote.joined(separator: "\n")))); continue
            }
            if trimmed.contains("|"), index < lines.count, isDivider(lines[index]) {
                endList()
                let header = cells(trimmed)
                index += 1
                var rows: [[[Run]]] = []
                while index < lines.count, lines[index].contains("|") {
                    let row = cells(trim(lines[index]))
                    rows.append((0..<header.count).map { $0 < row.count ? row[$0] : [] }); index += 1
                }
                result.append(.table(header, rows)); continue
            }
            if item != nil { item?.text.append(trimmed) } else if inList, indent >= 2 { result.append(.paragraph(runs(trimmed))) } else { if inList { endList() }; paragraph.append(trimmed) }
        }
        flush()
        return result
    }
    private static func marker(_ line: String) -> (ordered: Bool, start: Int, text: String)? {
        func body(_ text: Substring) -> String {
            let text = text.trimmingCharacters(in: .whitespaces)
            return text.hasPrefix("[ ] ") ? "☐ " + text.dropFirst(4) : text.lowercased().hasPrefix("[x] ") ? "☑ " + text.dropFirst(4) : text
        }
        if let first = line.first, "-*+•".contains(first), line.dropFirst().first == " " { return (false, 1, body(line.dropFirst(2))) }
        let digits = line.prefix { $0.isASCII && $0.isNumber }, rest = line.dropFirst(digits.count)
        guard (1...6).contains(digits.count), rest.hasPrefix(". ") || rest.hasPrefix(") "), let start = Int(digits) else { return nil }
        return (true, start, body(rest.dropFirst(2)))
    }
    private static func isDivider(_ line: String) -> Bool { line.contains("-") && line.contains("|") && line.allSatisfy { "|-: ".contains($0) } }
    private static func cells(_ line: String) -> [[Run]] {
        var cells: [String] = [], cell = "", escaped = false, code = false
        for character in line {
            if escaped { cell += character == "|" ? "|" : "\\\(character)"; escaped = false; continue }
            if character == "\\" { escaped = true; continue }
            if character == "`" { code.toggle() }
            if character == "|", !code { cells.append(cell); cell = "" } else { cell.append(character) }
        }
        cells.append(cell)
        if line.hasPrefix("|") { cells.removeFirst() }
        if cells.count > 1, cells.last?.allSatisfy({ $0 == " " }) == true { cells.removeLast() }
        return cells.map { runs($0.trimmingCharacters(in: .whitespaces)) }
    }

    /// Inline styles in one pass. A mark that is never closed stays as the character that was typed.
    static func runs(_ text: String) -> [Run] {
        let characters = Array(text)
        var runs: [Run] = [], current = Run(text: ""), opened: [(mark: String, run: Int)] = [], index = 0
        func push() { if !current.text.isEmpty { runs.append(current); current.text = "" } }
        func character(_ at: Int) -> Character? { characters.indices.contains(at) ? characters[at] : nil }
        func isWord(_ character: Character?) -> Bool { character.map { $0.isLetter || $0.isNumber } ?? false }
        func set(_ mark: String, _ on: Bool, _ run: inout Run) { switch mark { case "**", "__": run.bold = on; case "~~": run.strike = on; default: run.italic = on } }
        while index < characters.count {
            let now = characters[index]
            if now == "\\", let next = character(index + 1), next.isPunctuation || next.isSymbol { current.text.append(next); index += 2; continue }
            if now == "`", let end = characters[(index + 1)...].prefix(2_000).firstIndex(of: "`") {
                push(); runs.append(Run(text: String(characters[(index + 1)..<end]), bold: current.bold, italic: current.italic, code: true)); index = end + 1; continue
            }
            if now == "[" || (now == "!" && character(index + 1) == "["), let link = link(characters, now == "!" ? index + 1 : index) {
                push()
                for var run in link.label.contains("[") ? [Run(text: link.label)] : Self.runs(link.label) {
                    run.bold = run.bold || current.bold; run.italic = run.italic || current.italic; run.link = link.target; runs.append(run)
                }
                index = link.end; continue
            }
            if now == "h", !isWord(character(index - 1)), characters[index...].starts(with: "https://") || characters[index...].starts(with: "http://") {
                var end = index
                while end < characters.count, !characters[end].isWhitespace, !"<>\"|".contains(characters[end]) { end += 1 }
                while end > index, ".,;:!?)*".contains(characters[end - 1]) { end -= 1 }
                push(); var run = current; run.text = String(characters[index..<end]); run.link = run.text; runs.append(run); index = end; continue
            }
            if "*_~".contains(now) {
                let double = character(index + 1) == now, mark = String(repeating: now, count: double ? 2 : 1), before = character(index - 1), after = character(index + mark.count)
                if now != "~" || double {
                    if let place = opened.lastIndex(where: { $0.mark == mark }), before?.isWhitespace == false, now != "_" || !isWord(after) {
                        push(); opened.remove(at: place); set(mark, false, &current); index += mark.count; continue
                    }
                    if after?.isWhitespace == false, now != "_" || !isWord(before), !opened.contains(where: { $0.mark == mark }) {
                        push(); opened.append((mark, runs.count)); set(mark, true, &current); index += mark.count; continue
                    }
                }
                current.text += mark; index += mark.count; continue
            }
            current.text.append(now); index += 1
        }
        push()
        for (mark, place) in opened.reversed() {
            for index in place..<max(place, runs.count) { set(mark, false, &runs[index]) }
            if place < runs.count { runs[place].text = mark + runs[place].text } else { runs.append(Run(text: mark)) }
        }
        return runs
    }
    /// `[label](target)` starting at `start`, looking a bounded distance ahead.
    private static func link(_ characters: [Character], _ start: Int) -> (label: String, target: String?, end: Int)? {
        guard let close = characters[(start + 1)...].prefix(2_000).firstIndex(of: "]"), close + 2 < characters.count, characters[close + 1] == "(",
              let end = characters[(close + 2)...].prefix(2_000).firstIndex(of: ")") else { return nil }
        let target = String(characters[(close + 2)..<end]).split(separator: " ").first.map(String.init) ?? ""
        let allowed = ["https://", "http://", "mailto:"].contains { target.lowercased().hasPrefix($0) }
        return (String(characters[(start + 1)..<close]), allowed ? target : nil, end + 1)
    }
}
