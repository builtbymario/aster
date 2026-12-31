import AsterKit
import Foundation

enum Cell: Sendable, Hashable {
    case empty, text(String), number(Decimal), flag(Bool)
    /// ISO text, so order by date is order by text: "2026-03-14" or "2026-03-14 09:30".
    case date(String)
    var isEmpty: Bool { self == .empty }
    var text: String {
        switch self {
        case .empty: ""
        case .text(let text), .date(let text): text
        case .number(let value): "\(value)"
        case .flag(let value): value ? "true" : "false"
        }
    }
    var number: Decimal? { if case .number(let value) = self { return value }; return nil }
}

/// A sheet with named columns.
struct Table: Sendable {
    var name: String
    var header: [String]
    var rows: [[Cell]]
    /// What was assumed while reading, for the model to know.
    var notes: [String] = []

    /// `headerRow` counts from 1; by default the first row with something in it.
    init(name: String, cells: [[Cell]], headerRow: Int? = nil, notes: [String] = []) throws {
        self.name = name; self.notes = notes
        guard let index = headerRow.map({ $0 - 1 }) ?? cells.firstIndex(where: { $0.contains { !$0.isEmpty } }), cells.indices.contains(index) else { throw AsterError(.invalidInput, LF("La hoja «%@» está vacía.", name)) }
        let body = cells[(index + 1)...].filter { $0.contains { !$0.isEmpty } }
        let width = max(cells[index].count, body.map(\.count).max() ?? 0)
        var used: [String: Int] = [:]
        header = (0..<width).map { column in
            let text = column < cells[index].count ? cells[index][column].text.oneLine : "", base = text.isEmpty ? "Columna \(Self.letters(column))" : text
            let count = (used[base] ?? 0) + 1; used[base] = count
            return count == 1 ? base : "\(base) (\(count))"
        }
        rows = body.map { $0.count == width ? $0 : $0 + [Cell](repeating: .empty, count: width - $0.count) }
    }

    static func letters(_ column: Int) -> String {
        var value = column + 1, text = ""
        while value > 0 { let digit = (value - 1) % 26; text = String(UnicodeScalar(UInt8(65 + digit))) + text; value = (value - 1) / 26 }
        return text
    }
    func column(_ name: String) throws -> Int {
        func fold(_ text: String) -> String { text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).oneLine }
        if let exact = header.firstIndex(of: name) ?? header.firstIndex(where: { fold($0) == fold(name) }) { return exact }
        throw AsterError(.invalidInput, LF("No hay una columna «%@». Columnas: %@.", name, header.joined(separator: ", ").clipped(1_000)))
    }
    func kind(_ column: Int) -> String {
        var kinds: Set<String> = []
        for row in rows { switch row[column] { case .empty: continue; case .text: kinds.insert("texto"); case .number: kinds.insert("número"); case .flag: kinds.insert("sí/no"); case .date: kinds.insert("fecha") } }
        return kinds.isEmpty ? "vacía" : kinds.sorted().joined(separator: " y ")
    }

    static func markdown(_ header: [String], _ rows: some Sequence<[Cell]>) -> String {
        func line(_ cells: [String]) -> String {
            let clean = cells.map { $0.replacingOccurrences(of: "|", with: "\\|").oneLine.clipped(200) }
            return "| " + clean.joined(separator: " | ") + " |"
        }
        var lines = [line(header), "|" + String(repeating: " --- |", count: header.count)]
        for row in rows { lines.append(line(row.map(\.text))) }
        return lines.joined(separator: "\n")
    }
}

/// Comma, semicolon or tab separated files, as spreadsheets and banks export them.
enum CSV {
    static func parse(_ text: String, tab: Bool = false) throws -> (cells: [[Cell]], notes: [String]) {
        let separator = tab ? "\t" : guessSeparator(text)
        var rows: [[String]] = [], row: [String] = [], field: [UInt8] = [], quoted = false, count = 0
        let bytes = Array(text.utf8), mark = separator.utf8.first ?? 44
        var index = 0
        func close() { row.append(String(decoding: field, as: UTF8.self)); field.removeAll(keepingCapacity: true); count += 1 }
        while index < bytes.count {
            let byte = bytes[index]
            if quoted {
                if byte == 34 { if index + 1 < bytes.count, bytes[index + 1] == 34 { field.append(34); index += 1 } else { quoted = false } } else { field.append(byte) }
            } else if byte == 34, field.isEmpty { quoted = true }
            else if byte == mark { close() }
            else if byte == 10 || byte == 13 {
                if byte == 13, index + 1 < bytes.count, bytes[index + 1] == 10 { index += 1 }
                close(); rows.append(row); row = []
                guard count < 5_000_000 else { throw AsterError(.invalidInput, L("La tabla es demasiado grande.")) }
            } else { field.append(byte) }
            index += 1
        }
        if !field.isEmpty || !row.isEmpty { close(); rows.append(row) }
        return typed(rows, commaDecimals: separator == ";")
    }
    /// The separator that splits the first lines most evenly, outside quotes.
    private static func guessSeparator(_ text: String) -> String {
        let lines = text.prefix(20_000).split(whereSeparator: \.isNewline).prefix(10).map { line in line.split(separator: "\"", omittingEmptySubsequences: false).enumerated().filter { $0.offset % 2 == 0 }.map(\.element).joined() }
        func score(_ mark: Character) -> Int { let counts = lines.map { line in line.count { $0 == mark } }; return (counts.min() ?? 0) * 1_000 + (counts.first ?? 0) }
        let best = [";", ",", "\t", "|"].max { score(Character($0)) < score(Character($1)) } ?? ","
        return score(Character(best)) == 0 ? "," : best
    }

    /// Gives each column one type, judged by all its values: a column of codes such as 00123 stays text.
    private static func typed(_ rows: [[String]], commaDecimals: Bool) -> (cells: [[Cell]], notes: [String]) {
        guard rows.count > 1, let width = rows.map(\.count).max() else { return (rows.map { $0.map { $0.isEmpty ? .empty : .text($0) } }, []) }
        var cells = rows.map { $0.map { $0.trimmingCharacters(in: .whitespaces).isEmpty ? Cell.empty : .text($0) } }, notes: [String] = []
        for column in 0..<width {
            let values = rows.dropFirst().compactMap { column < $0.count ? $0[column].trimmingCharacters(in: .whitespaces) : nil }.filter { !$0.isEmpty }
            guard !values.isEmpty else { continue }
            let title = column < rows[0].count ? rows[0][column] : Table.letters(column)
            let orders = commaDecimals ? [true, false] : [false, true]
            let convert: (String) -> Cell?
            if let comma = orders.first(where: { comma in values.allSatisfy { NumberText.parse($0, comma: comma) != nil } }) {
                if comma { notes.append(LF("«%@»: la coma son decimales y el punto, miles.", title)) }
                convert = { NumberText.parse($0, comma: comma).map(Cell.number) }
            } else if let order = DayOrder.allCases.first(where: { order in values.allSatisfy { order.parse($0) != nil } }) {
                if order != .iso { notes.append(LF("«%@»: fechas leídas como %@.", title, order == .dayFirst ? "día/mes/año" : "mes/día/año")) }
                convert = { order.parse($0).map(Cell.date) }
            } else { continue }
            for row in 1..<cells.count where column < cells[row].count { if case .text(let text) = cells[row][column], let value = convert(text.trimmingCharacters(in: .whitespaces)) { cells[row][column] = value } }
        }
        return (cells, notes)
    }

    static func write(_ rows: [[Cell]], separator: String) -> String {
        rows.map { row in row.map { field($0, separator) }.joined(separator: separator) }.joined(separator: "\r\n") + "\r\n"
    }
    private static func field(_ cell: Cell, _ separator: String) -> String {
        if case .number(let value) = cell { return separator == ";" ? "\(value)".replacingOccurrences(of: ".", with: ",") : "\(value)" }
        var text = cell.text
        // A spreadsheet runs text that starts like a formula, and this text may come from anywhere.
        if case .text = cell, let first = text.first, "=+-@\t\r\n".contains(first) || "＝＋－＠".contains(first) { text = "'" + text }
        return text.contains(where: { "\"\n\r".contains($0) }) || text.contains(separator) ? "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : text
    }
}

enum NumberText {
    /// "1234.5", "1.234,50 €", "12 %", "(300)". Codes with leading zeros and very long digits are not numbers.
    static func parse(_ text: String, comma: Bool) -> Decimal? {
        var body = text.filter { !"€$£ \u{a0}\u{202f}'".contains($0) }, negative = false, percent = false
        guard body.utf8.count <= 40, !body.isEmpty else { return nil }
        if body.hasPrefix("("), body.hasSuffix(")") { body = String(body.dropFirst().dropLast()); negative = true }
        if body.hasSuffix("%") { body.removeLast(); percent = true }
        if body.hasPrefix("-") || body.hasPrefix("−") { body.removeFirst(); negative.toggle() } else if body.hasPrefix("+") { body.removeFirst() }
        let group: Character = comma ? "." : ",", point: Character = comma ? "," : "."
        let halves = body.split(separator: point, omittingEmptySubsequences: false)
        guard (1...2).contains(halves.count), halves.count == 1 || halves[1].allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        let groups = halves[0].split(separator: group, omittingEmptySubsequences: false)
        guard groups.count == 1 || ((1...3).contains(groups[0].count) && groups.dropFirst().allSatisfy { $0.count == 3 }) else { return nil }
        let whole = groups.joined()
        guard !whole.isEmpty, whole.count <= 15, whole.allSatisfy({ $0.isASCII && $0.isNumber }), whole.count == 1 || whole.first != "0" else { return nil }
        guard let value = Decimal(plain: whole + (halves.count == 2 && !halves[1].isEmpty ? "." + halves[1] : "")) else { return nil }
        return (negative ? -value : value) / (percent ? 100 : 1)
    }
}

/// How a column writes its dates. Judged on the whole column; when both fit, day first.
enum DayOrder: CaseIterable {
    case iso, dayFirst, monthFirst
    func parse(_ text: String) -> String? {
        let pieces = text.split(separator: " ", maxSplits: 1), parts = (pieces.first ?? "").split(whereSeparator: { "/-.".contains($0) }).map(String.init)
        guard parts.count == 3, parts.allSatisfy({ $0.count <= 4 && $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
        let numbers = parts.compactMap { Int($0) }
        let (year, month, day) = switch self {
        case .iso: (numbers[0], numbers[1], numbers[2])
        case .dayFirst: (numbers[2], numbers[1], numbers[0])
        case .monthFirst: (numbers[2], numbers[0], numbers[1])
        }
        let full = year < 100 && parts[self == .iso ? 0 : 2].count == 2 ? 2000 + year : year
        guard (1000...9999).contains(full), (1...12).contains(month), (1...31).contains(day), parts[self == .iso ? 0 : 2].count != 3 else { return nil }
        var clock = ""
        if pieces.count == 2 {
            let time = pieces[1].split(separator: ":")
            guard (2...3).contains(time.count), let hour = Int(time[0]), let minute = Int(time[1]), hour < 24, minute < 60 else { return nil }
            clock = " \(DateText.pad(hour)):\(DateText.pad(minute))"
        }
        return "\(full)-\(DateText.pad(month))-\(DateText.pad(day))" + clock
    }
}
