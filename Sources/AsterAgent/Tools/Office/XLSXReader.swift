import AsterKit
import Foundation

/// Reads the values of an Excel workbook: the last result of each formula, dates as dates.
struct XLSXReader {
    private var archive: ZipArchive
    private(set) var sheets: [(name: String, path: String)] = []
    private var strings: [String] = []
    private var dateStyles: Set<Int> = []
    private var from1904 = false
    private static let cellLimit = 5_000_000, rowLimit = 1_048_576

    init(_ data: Data) throws {
        archive = try ZipArchive(data)
        guard let workbook = try archive.text("xl/workbook.xml") else { throw AsterError(.invalidInput, L("No es un libro de Excel (.xlsx) válido.")) }
        let relations = try Self.relations(archive.text("xl/_rels/workbook.xml.rels") ?? "")
        var scanner = MarkupScanner(workbook, html: false)
        while let token = scanner.next() {
            guard case .open(let name, let attributes, _) = token else { continue }
            if name == "workbookPr" { from1904 = ["1", "true"].contains(attributes["date1904"] ?? "") }
            if name == "sheet", let title = attributes["name"], let target = relations[attributes["r:id"] ?? ""] { sheets.append((title, Self.path(target, in: "xl"))) }
        }
        guard !sheets.isEmpty else { throw AsterError(.invalidInput, L("El libro no tiene hojas con datos.")) }
        strings = Self.sharedStrings(try archive.text("xl/sharedStrings.xml") ?? "")
        dateStyles = Self.dateStyles(try archive.text("xl/styles.xml") ?? "")
    }

    static func relations(_ text: String) throws -> [String: String] {
        var result: [String: String] = [:], scanner = MarkupScanner(text, html: false)
        while let token = scanner.next() { if case .open("Relationship", let attributes, _) = token, let id = attributes["Id"], attributes["TargetMode"] != "External" { result[id] = attributes["Target"] } }
        return result
    }
    /// A part's name inside the archive, from a target relative to a folder.
    static func path(_ target: String, in folder: String) -> String {
        if target.hasPrefix("/") { return String(target.dropFirst()) }
        var parts = folder.split(separator: "/").map(String.init)
        for piece in target.split(separator: "/") { if piece == ".." { _ = parts.popLast() } else if piece != "." { parts.append(String(piece)) } }
        return parts.joined(separator: "/")
    }
    private static func sharedStrings(_ text: String) -> [String] {
        var result: [String] = [], current = "", inText = false, phonetic = false, scanner = MarkupScanner(text, html: false)
        while let token = scanner.next() {
            switch token {
            case .open("si", _, let empty): current = ""; if empty { result.append("") }
            case .open("rPh", _, let empty): phonetic = !empty
            case .open("t", _, let empty): inText = !empty && !phonetic
            case .close("rPh"): phonetic = false
            case .close("t"): inText = false
            case .close("si"): result.append(current)
            case .text(let piece) where inText: current += piece
            default: continue
            }
        }
        return result
    }
    private static func dateStyles(_ text: String) -> Set<Int> {
        var custom: Set<Int> = [], result: Set<Int> = [], index = 0, inCells = false, scanner = MarkupScanner(text, html: false)
        while let token = scanner.next() {
            switch token {
            case .open("numFmt", let attributes, _): if let id = Int(attributes["numFmtId"] ?? ""), isDate(attributes["formatCode"] ?? "") { custom.insert(id) }
            case .open("cellXfs", _, _): inCells = true
            case .close("cellXfs"): inCells = false
            case .open("xf", let attributes, _) where inCells:
                let id = Int(attributes["numFmtId"] ?? "") ?? 0
                if custom.contains(id) || (14...22).contains(id) || (45...47).contains(id) { result.insert(index) }
                index += 1
            default: continue
            }
        }
        return result
    }
    /// Whether a number format shows a date, ignoring quoted text and colour or currency brackets.
    static func isDate(_ format: String) -> Bool {
        var quoted = false, bracket = false, escaped = false
        for character in format.split(separator: ";").first ?? "" {
            if escaped { escaped = false; continue }
            switch character {
            case "\\", "_", "*": escaped = true
            case "\"": quoted.toggle()
            case "[" where !quoted: bracket = true
            case "]" where !quoted: bracket = false
            case "y", "Y", "d", "D", "h", "H", "m", "M", "s", "S": if !quoted && !bracket { return true }
            default: continue
            }
        }
        return false
    }

    mutating func cells(of index: Int) throws -> (rows: [[Cell]], formulas: [String: String]) {
        guard let text = try archive.text(sheets[index].path) else { throw AsterError(.invalidInput, LF("Falta la hoja «%@» dentro del libro.", sheets[index].name)) }
        var rows: [[Cell]] = [], row: [Cell] = [], number = 0, column = 0, total = 0, formulas: [String: String] = [:]
        var kind = "", style = 0, value = "", formula = "", target = 0, scanner = MarkupScanner(text, html: false) // target: 1 value, 2 formula
        func place(_ cell: Cell) throws {
            total += max(1, column + 1 - row.count)
            guard total <= Self.cellLimit, column < 16_384 else { throw AsterError(.invalidInput, L("La hoja es demasiado grande para leerla.")) }
            if row.count < column { row += [Cell](repeating: .empty, count: column - row.count) }
            if row.count == column { row.append(cell) } else { row[column] = cell }
        }
        while let token = scanner.next() {
            switch token {
            case .open("row", let attributes, let empty):
                let next = Int(attributes["r"] ?? "") ?? number + 1
                guard next > number, next <= Self.rowLimit else { throw AsterError(.invalidInput, L("La hoja tiene filas con un orden no válido.")) }
                while rows.count < next - 1 { rows.append([]) }
                number = next; column = -1; row = []
                if empty { rows.append([]) }
            case .close("row"): if rows.count < number { rows.append(row) }
            case .open("c", let attributes, _):
                column = attributes["r"].flatMap(Self.column) ?? column + 1
                kind = attributes["t"] ?? "n"; style = Int(attributes["s"] ?? "") ?? 0; value = ""; formula = ""
            case .open("v", _, let empty), .open("t", _, let empty): target = empty ? 0 : 1
            case .open("f", _, let empty): target = empty ? 0 : 2
            case .close("v"), .close("t"), .close("f"): target = 0
            case .text(let piece): if target == 1 { value += piece } else if target == 2 { formula += piece }
            case .close("c"):
                if !formula.isEmpty, formulas.count < 5_000 { formulas[Table.letters(column) + "\(number)"] = formula }
                let cell = cell(value, kind: kind, style: style)
                if !cell.isEmpty { try place(cell) }
            default: continue
            }
        }
        return (rows, formulas)
    }
    private func cell(_ value: String, kind: String, style: Int) -> Cell {
        guard !value.isEmpty else { return .empty }
        switch kind {
        case "s": return Int(value).flatMap { strings.indices.contains($0) ? strings[$0] : nil }.map { $0.isEmpty ? .empty : .text($0) } ?? .empty
        case "b": return .flag(value == "1")
        case "str", "inlineStr", "e": return .text(value)
        case "d": return .date(value.replacingOccurrences(of: "T", with: " "))
        default:
            guard let number = Decimal(plain: value) else { return .text(value) }
            return dateStyles.contains(style) ? Self.date(number.double, from1904: from1904).map(Cell.date) ?? .number(number) : .number(number)
        }
    }
    private static func column(_ reference: String) -> Int? {
        var value = 0
        for scalar in reference.unicodeScalars { guard (65...90).contains(scalar.value) else { break }; value = value * 26 + Int(scalar.value) - 64; if value > 16_384 { return 16_384 } }
        return value > 0 ? value - 1 : nil
    }
    /// Excel counts days from 1900 and believes that year had a 29 February.
    static func date(_ serial: Double, from1904: Bool) -> String? {
        guard serial >= 0, serial < 2_958_466 else { return nil }
        var days = Int(serial), minutes = Int(((serial - Double(days)) * 1_440).rounded())
        if minutes == 1_440 { days += 1; minutes = 0 }
        let clock = "\(DateText.pad(minutes / 60)):\(DateText.pad(minutes % 60))"
        if days == 0, !from1904 { return clock }
        let offset = from1904 ? days - 24_107 : days >= 60 ? days - 25_569 : days - 25_568
        return DateText.day(Date(timeIntervalSince1970: Double(offset) * 86_400), in: .gmt) + (minutes == 0 ? "" : " " + clock)
    }
    static func serial(_ date: String) -> Double? {
        guard let value = try? DateText.parse(date, in: .gmt) else { return nil }
        let days = value.timeIntervalSince1970 / 86_400 + 25_569
        return days >= 61 ? days : nil
    }
}
