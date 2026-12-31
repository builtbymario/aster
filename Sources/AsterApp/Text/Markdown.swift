import Foundation

/// A stretch of text with one look.
nonisolated struct InlineRun: Hashable, Sendable {
    struct Style: OptionSet, Hashable, Sendable {
        let rawValue: UInt8
        static let bold = Self(rawValue: 1), italic = Self(rawValue: 2), strike = Self(rawValue: 4), code = Self(rawValue: 8), math = Self(rawValue: 16)
    }
    var text: String
    var style: Style = []
    /// Where it leads, exactly as written.
    var link: String?
}

nonisolated enum MarkdownBlock: Hashable, Sendable {
    case paragraph([InlineRun])
    case heading(Int, [InlineRun])
    case code(language: String, text: String)
    case list([MarkdownItem])
    case quote([MarkdownBlock])
    case table(MarkdownTable)
    case math(String)
    case rule
}
nonisolated struct MarkdownItem: Hashable, Sendable {
    enum Marker: Hashable, Sendable { case bullet, number(Int), task(done: Bool) }
    var marker: Marker
    var blocks: [MarkdownBlock]
}
nonisolated struct MarkdownTable: Hashable, Sendable {
    enum Alignment: Sendable { case leading, center, trailing }
    var alignments: [Alignment]
    var header: [[InlineRun]]
    var rows: [[[InlineRun]]]
    /// Tab-separated, ready for a spreadsheet.
    var plain: String { ([header] + rows).map { $0.map { $0.map(\.text).joined() }.joined(separator: "\t") }.joined(separator: "\n") }
}

/// An answer that can grow. Appending parses again only from the last block that could still change,
/// so the cost of a new word does not depend on how long the answer already is.
nonisolated struct MarkdownDocument: Sendable {
    private(set) var blocks: [MarkdownBlock] = []
    /// After an append, the first block that may be different.
    private(set) var changedFrom = 0
    private var final = 0
    private var tail = ""

    init(_ text: String = "") { if !text.isEmpty { append(text) } }

    mutating func append(_ piece: String) {
        tail += piece.contains("\r") ? piece.replacingOccurrences(of: "\r", with: "") : piece
        let lines = tail.split(separator: "\n", omittingEmptySubsequences: false)
        let parsed = BlockParser.parse(lines)
        changedFrom = final
        blocks.replaceSubrange(final..., with: parsed.map(\.block))
        // The block that starts on the unfinished last line may turn out to belong to the one before ("3" → "3. …").
        guard let open = parsed.lastIndex(where: { $0.line < lines.count - 1 }), open > 0 else { return }
        final += open
        tail = String(tail[lines[parsed[open].line].startIndex...])
    }
}

/// Splits lines into blocks: CommonMark and GitHub tables, a little more forgiving with the
/// indentation that models write.
nonisolated enum BlockParser {
    typealias Line = Substring
    static func parse(_ text: String) -> [MarkdownBlock] { parse(text.split(separator: "\n", omittingEmptySubsequences: false)).map(\.block) }

    static func parse(_ lines: [Line], depth: Int = 0) -> [(block: MarkdownBlock, line: Int)] {
        var blocks: [(block: MarkdownBlock, line: Int)] = [], index = 0
        while index < lines.count {
            let start = index, line = lines[index]
            if line.isBlank { index += 1; continue }
            if let fence = Fence(line) { blocks.append((code(lines, &index, fence), start)); continue }
            if let math = math(lines, &index) { blocks.append((.math(MathText.plain(math)), start)); continue }
            if let (level, title) = heading(line) { blocks.append((.heading(level, InlineParser.parse(title)), start)); index += 1; continue }
            if isRule(line) { blocks.append((.rule, start)); index += 1; continue }
            // Deep nesting is only ever an attack or a mistake; from there on it is plain text.
            if depth < 8, line.unindented.first == ">" { blocks.append((quote(lines, &index, depth), start)); continue }
            if depth < 8, ItemStart(line) != nil { blocks.append((list(lines, &index, depth), start)); continue }
            if let table = table(lines, &index) { blocks.append((.table(table), start)); continue }
            blocks.append((paragraph(lines, &index), start))
        }
        return blocks
    }

    // MARK: Leaves

    private struct Fence {
        var mark: Character, count: Int, indent: Int, language: String
        init?(_ line: Line) {
            let body = line.unindented
            guard let first = body.first, first == "`" || first == "~" else { return nil }
            count = body.prefix { $0 == first }.count
            let info = body.dropFirst(count).trimmingCharacters(in: .whitespaces)
            guard count >= 3, first == "~" || !info.contains("`") else { return nil }
            mark = first; indent = line.indent
            language = info.split(separator: " ").first.map { $0.lowercased() } ?? ""
        }
        func closes(_ line: Line) -> Bool {
            let body = line.unindented
            return body.first == mark && body.prefix { $0 == mark }.count >= count && body.allSatisfy { $0 == mark || $0 == " " }
        }
    }
    private static func code(_ lines: [Line], _ index: inout Int, _ fence: Fence) -> MarkdownBlock {
        var body: [Line] = []
        index += 1
        while index < lines.count {
            if fence.closes(lines[index]) { index += 1; break }
            body.append(lines[index].dropIndent(fence.indent)); index += 1
        }
        return .code(language: fence.language, text: body.joined(separator: "\n"))
    }
    private static func math(_ lines: [Line], _ index: inout Int) -> String? {
        let first = lines[index].trimmingCharacters(in: .whitespaces)
        for (open, close) in [("$$", "$$"), ("\\[", "\\]")] where first.hasPrefix(open) {
            var body = String(first.dropFirst(open.count))
            if body.hasSuffix(close) { index += 1; return String(body.dropLast(close.count)) }
            guard !body.contains(close) else { return nil }
            var next = index + 1
            while next < lines.count {
                let line = lines[next].trimmingCharacters(in: .whitespaces)
                next += 1
                if line.hasSuffix(close) { body += "\n" + line.dropLast(close.count); break }
                body += "\n" + line
            }
            index = next
            return body
        }
        return nil
    }
    private static func heading(_ line: Line) -> (Int, String)? {
        guard line.indent <= 3 else { return nil }
        let body = line.unindented, level = body.prefix { $0 == "#" }.count
        guard (1...6).contains(level) else { return nil }
        let rest = body.dropFirst(level)
        guard rest.isEmpty || rest.first == " " else { return nil }
        let title = rest.trimmingCharacters(in: .whitespaces)
        let open = title.reversed().drop { $0 == "#" }
        // "## Título ##": the closing marks are not part of the title, "C#" is.
        if title.hasSuffix("#"), open.isEmpty || open.first == " " { return (level, String(open.reversed()).trimmingCharacters(in: .whitespaces)) }
        return (level, title)
    }
    private static func isRule(_ line: Line) -> Bool {
        guard line.indent <= 3 else { return false }
        let marks = line.filter { $0 != " " && $0 != "\t" }
        guard marks.count >= 3, let first = marks.first, "-*_".contains(first) else { return false }
        return marks.allSatisfy { $0 == first }
    }

    // MARK: Containers

    private static func quote(_ lines: [Line], _ index: inout Int, _ depth: Int) -> MarkdownBlock {
        var body: [Line] = []
        while index < lines.count {
            let line = lines[index], content = line.unindented
            if content.first == ">" {
                let rest = content.dropFirst()
                body.append(rest.first == " " ? rest.dropFirst() : rest)
            } else if !line.isBlank, let last = body.last, !last.isBlank, !startsBlock(lines, index) { body.append(line) } else { break }
            index += 1
        }
        return .quote(parse(body, depth: depth + 1).map(\.block))
    }

    /// "- ", "* ", "+ ", "1. " or "1) ".
    private struct ItemStart {
        var indent: Int, width: Int, number: Int?, content: Line
        init?(_ line: Line) {
            indent = line.indent
            let body = line.unindented
            guard let first = body.first else { return nil }
            let marker: Int
            if "-*+•".contains(first) { marker = 1; number = nil }
            else {
                let digits = body.prefix { $0.isASCII && $0.isNumber }
                guard (1...9).contains(digits.count), let sign = body.dropFirst(digits.count).first, sign == "." || sign == ")" else { return nil }
                marker = digits.count + 1; number = Int(digits)
            }
            let rest = body.dropFirst(marker)
            guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { return nil }
            content = rest.isEmpty ? rest : rest.dropFirst()
            width = indent + marker + 1
        }
    }
    private static func list(_ lines: [Line], _ index: inout Int, _ depth: Int) -> MarkdownBlock {
        guard let first = ItemStart(lines[index]) else { return .paragraph([]) }
        let ordered = first.number != nil
        var items: [MarkdownItem] = [], body: [Line] = [first.content], current = first
        func close() {
            var content = body, marker: MarkdownItem.Marker = current.number.map { .number($0) } ?? .bullet
            let text = content[0].unindented
            for (box, done) in [("[ ] ", false), ("[x] ", true), ("[X] ", true)] where text.hasPrefix(box) { marker = .task(done: done); content[0] = text.dropFirst(4) }
            items.append(.init(marker: marker, blocks: parse(content, depth: depth + 1).map(\.block)))
        }
        index += 1
        while index < lines.count {
            let line = lines[index]
            if line.isBlank { body.append(line); index += 1; continue }
            let afterBlank = body.last?.isBlank ?? false
            if let next = ItemStart(line), !isRule(line), next.indent < current.indent + 2 {
                guard (next.number != nil) == ordered, next.indent + 2 > first.indent else { break }
                close(); current = next; body = [next.content]; index += 1; continue
            }
            // Two spaces are enough to belong to the item, whatever the width of its marker.
            if line.indent >= current.indent + 2 { body.append(line.dropIndent(current.width)); index += 1; continue }
            if afterBlank || startsBlock(lines, index) { break }
            body.append(line); index += 1
        }
        close()
        return .list(items)
    }

    private static func paragraph(_ lines: [Line], _ index: inout Int) -> MarkdownBlock {
        var body = [lines[index].trimmingCharacters(in: .whitespaces)]
        index += 1
        while index < lines.count, !lines[index].isBlank, !startsBlock(lines, index) { body.append(lines[index].trimmingCharacters(in: .whitespaces)); index += 1 }
        return .paragraph(InlineParser.parse(body.joined(separator: "\n")))
    }
    /// Whether a line ends the paragraph above it without a blank line between them.
    private static func startsBlock(_ lines: [Line], _ index: Int) -> Bool {
        let line = lines[index], body = line.unindented
        guard let first = body.first else { return true }
        switch first {
        case "#": return heading(line) != nil
        case "`", "~": return Fence(line) != nil
        case ">": return true
        case "$": return body.hasPrefix("$$")
        case "\\": return body.hasPrefix("\\[")
        case "-", "*", "+", "_", "•": return isRule(line) || (ItemStart(line).map { !$0.content.isBlank } ?? false)
        case "1": return ItemStart(line).map { $0.number == 1 && !$0.content.isBlank } ?? isTable(lines, index)
        default: return isTable(lines, index)
        }
    }

    // MARK: Tables

    private static func isTable(_ lines: [Line], _ index: Int) -> Bool {
        guard index + 1 < lines.count, lines[index].contains("|"), let marks = alignments(lines[index + 1]) else { return false }
        return marks.count == cells(lines[index]).count
    }
    private static func alignments(_ line: Line) -> [MarkdownTable.Alignment]? {
        guard line.contains("-"), line.allSatisfy({ "|:- \t".contains($0) }) else { return nil }
        let marks = cells(line)
        guard !marks.isEmpty, marks.allSatisfy({ $0.contains("-") }) else { return nil }
        return marks.map { $0.hasSuffix(":") ? ($0.hasPrefix(":") ? .center : .trailing) : .leading }
    }
    private static func table(_ lines: [Line], _ index: inout Int) -> MarkdownTable? {
        guard isTable(lines, index), let marks = alignments(lines[index + 1]) else { return nil }
        let header = cells(lines[index]).map(InlineParser.parse)
        index += 2
        var rows: [[[InlineRun]]] = []
        while index < lines.count, !lines[index].isBlank, lines[index].contains("|") {
            let row = cells(lines[index]).prefix(marks.count).map(InlineParser.parse)
            rows.append(row + Array(repeating: [], count: marks.count - row.count)); index += 1
        }
        return MarkdownTable(alignments: marks, header: header, rows: rows)
    }
    /// Splits on "|" outside code and without a backslash.
    private static func cells(_ line: Line) -> [String] {
        var cells: [String] = [], current = "", escaped = false, code = false
        for character in line.trimmingCharacters(in: .whitespaces) {
            if escaped { if character != "|" { current.append("\\") }; current.append(character); escaped = false; continue }
            switch character {
            case "\\": escaped = true
            case "`": code.toggle(); current.append(character)
            case "|" where !code: cells.append(current); current = ""
            default: current.append(character)
            }
        }
        if escaped { current.append("\\") }
        cells.append(current)
        if cells.first?.allSatisfy(\.isWhitespace) == true { cells.removeFirst() }
        if cells.last?.allSatisfy(\.isWhitespace) == true { cells.removeLast() }
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }
    }
}

nonisolated private extension Substring {
    var isBlank: Bool { allSatisfy { $0 == " " || $0 == "\t" } }
    var indent: Int { var width = 0; for character in self { if character == " " { width += 1 } else if character == "\t" { width += 4 } else { break } }; return width }
    var unindented: Substring { drop { $0 == " " || $0 == "\t" } }
    /// Removes up to `width` columns of indentation.
    func dropIndent(_ width: Int) -> Substring {
        var left = width, rest = self
        while left > 0, let first = rest.first, first == " " || first == "\t" { left -= first == " " ? 1 : 4; rest = rest.dropFirst() }
        return rest
    }
}
