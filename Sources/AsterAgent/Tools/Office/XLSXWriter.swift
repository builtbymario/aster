import AsterKit
import Foundation

/// Writes an Excel workbook: a header that stays in view, number formats, widths, filters and totals.
struct XLSXWriter {
    enum Value { case cell(Cell), formula(String) }
    struct Column { var title: String; var format: String = "general"; var symbol = "€"; var width: Double?; var total: String? }
    struct Sheet { var name: String; var columns: [Column]; var rows: [[Value]] }

    /// Functions that reach the network or other programs, and links to other workbooks.
    private static let forbidden = ["WEBSERVICE", "HYPERLINK", "IMPORT", "IMAGE", "DDE", "RTD", "CALL", "REGISTER", "EXEC", "FILTERXML", "SQL.REQUEST", "INDIRECT", "STOCKHISTORY", "CUBE", "COPILOT"]
    static func checked(_ formula: String) throws -> String {
        let text = formula.trimmingCharacters(in: .whitespaces), body = text.hasPrefix("=") ? String(text.dropFirst()) : text, upper = body.uppercased()
        guard !body.isEmpty, body.count <= 1_000, !body.contains(where: { "|[]\\\n".contains($0) }), !forbidden.contains(where: { upper.contains($0) && upper.contains("(") }) else {
            throw AsterError(.invalidInput, LF("La fórmula «%@» no está permitida: solo cálculos dentro del propio libro.", body.clipped(80)))
        }
        return body
    }

    private var formats: [String] = []
    /// Cell styles: 0 general, 1 header, then one per format and its bold version for totals.
    private mutating func style(_ code: String, bold: Bool) -> Int {
        let index = formats.firstIndex(of: code) ?? { formats.append(code); return formats.count - 1 }()
        return 2 + index * 2 + (bold ? 1 : 0)
    }
    private static func code(_ column: Column) -> String {
        switch column.format {
        case "integer": "#,##0"
        case "number": "#,##0.00"
        case "percent": "0.0%"
        case "currency": "#,##0.00\\ \"" + column.symbol.filter { $0 != "\"" && $0 != "\\" }.prefix(4) + "\""
        case "date": "yyyy\\-mm\\-dd"
        case "datetime": "yyyy\\-mm\\-dd\\ hh:mm"
        case "text": "@"
        default: "General"
        }
    }

    static func write(_ sheets: [Sheet]) throws -> Data {
        guard !sheets.isEmpty else { throw AsterError(.invalidInput, L("Falta al menos una hoja.")) }
        var writer = XLSXWriter(), names: [String] = []
        for sheet in sheets { names.append(uniqueName(sheet.name, names)) }
        let bodies = try sheets.map { try writer.sheet($0) }
        let head = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n", main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main", office = "http://schemas.openxmlformats.org/officeDocument/2006/relationships", package = "http://schemas.openxmlformats.org/package/2006"
        let type = "application/vnd.openxmlformats-officedocument.spreadsheetml", count = sheets.count
        var files: [(name: String, text: String)] = [
            ("[Content_Types].xml", head + "<Types xmlns=\"\(package)/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/xl/workbook.xml\" ContentType=\"\(type).sheet.main+xml\"/><Override PartName=\"/xl/styles.xml\" ContentType=\"\(type).styles+xml\"/>" + (1...count).map { "<Override PartName=\"/xl/worksheets/sheet\($0).xml\" ContentType=\"\(type).worksheet+xml\"/>" }.joined() + "</Types>"),
            ("_rels/.rels", head + "<Relationships xmlns=\"\(package)/relationships\"><Relationship Id=\"rId1\" Type=\"\(office)/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>"),
            ("xl/workbook.xml", head + "<workbook xmlns=\"\(main)\" xmlns:r=\"\(office)\"><sheets>" + names.enumerated().map { "<sheet name=\"\(Entities.escape($1))\" sheetId=\"\($0 + 1)\" r:id=\"rId\($0 + 1)\"/>" }.joined() + "</sheets><calcPr calcId=\"191029\" fullCalcOnLoad=\"1\"/></workbook>"),
            ("xl/_rels/workbook.xml.rels", head + "<Relationships xmlns=\"\(package)/relationships\">" + (1...count).map { "<Relationship Id=\"rId\($0)\" Type=\"\(office)/worksheet\" Target=\"worksheets/sheet\($0).xml\"/>" }.joined() + "<Relationship Id=\"rId\(count + 1)\" Type=\"\(office)/styles\" Target=\"styles.xml\"/></Relationships>"),
            ("xl/styles.xml", head + writer.styles(main))]
        for (index, body) in bodies.enumerated() { files.append(("xl/worksheets/sheet\(index + 1).xml", head + "<worksheet xmlns=\"\(main)\">" + body + "</worksheet>")) }
        return ZipArchive.write(files)
    }
    private static func uniqueName(_ name: String, _ used: [String]) -> String {
        let clean = String(name.filter { !"[]:*?/\\".contains($0) }.oneLine.trimmingCharacters(in: CharacterSet(charactersIn: "' ")).prefix(28)), base = clean.isEmpty ? "Hoja\(used.count + 1)" : clean
        var candidate = base, number = 2
        while used.contains(where: { $0.lowercased() == candidate.lowercased() }) { candidate = "\(base) \(number)"; number += 1 }
        return candidate
    }

    private func styles(_ main: String) -> String {
        let custom = formats.enumerated().map { "<numFmt numFmtId=\"\(164 + $0)\" formatCode=\"\(Entities.escape($1))\"/>" }.joined()
        let cells = formats.indices.map { index in ["0", "1"].map { "<xf numFmtId=\"\(164 + index)\" fontId=\"\($0)\" fillId=\"0\" borderId=\"\($0 == "1" ? 2 : 0)\" xfId=\"0\" applyNumberFormat=\"1\" applyFont=\"1\" applyBorder=\"1\"/>" }.joined() }.joined()
        return "<styleSheet xmlns=\"\(main)\">" + (formats.isEmpty ? "" : "<numFmts count=\"\(formats.count)\">\(custom)</numFmts>")
            + "<fonts count=\"2\"><font><sz val=\"11\"/><name val=\"Calibri\"/></font><font><b/><sz val=\"11\"/><name val=\"Calibri\"/></font></fonts>"
            + "<fills count=\"3\"><fill><patternFill patternType=\"none\"/></fill><fill><patternFill patternType=\"gray125\"/></fill><fill><patternFill patternType=\"solid\"><fgColor rgb=\"FFEDEFF3\"/><bgColor indexed=\"64\"/></patternFill></fill></fills>"
            + "<borders count=\"3\"><border><left/><right/><top/><bottom/><diagonal/></border><border><left/><right/><top/><bottom style=\"thin\"><color rgb=\"FF9AA3B2\"/></bottom><diagonal/></border><border><left/><right/><top style=\"thin\"><color rgb=\"FF9AA3B2\"/></top><bottom/><diagonal/></border></borders>"
            + "<cellStyleXfs count=\"1\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\"/></cellStyleXfs>"
            + "<cellXfs count=\"\(2 + formats.count * 2)\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\" xfId=\"0\"/><xf numFmtId=\"0\" fontId=\"1\" fillId=\"2\" borderId=\"1\" xfId=\"0\" applyFont=\"1\" applyFill=\"1\" applyBorder=\"1\" applyAlignment=\"1\"><alignment vertical=\"center\" wrapText=\"1\"/></xf>\(cells)</cellXfs>"
            + "<cellStyles count=\"1\"><cellStyle name=\"Normal\" xfId=\"0\" builtinId=\"0\"/></cellStyles></styleSheet>"
    }

    private mutating func sheet(_ sheet: Sheet) throws -> String {
        let columns = sheet.columns, last = Table.letters(max(columns.count, 1) - 1), end = sheet.rows.count + 1
        guard !columns.isEmpty, columns.count <= 1_000, sheet.rows.count <= 200_000 else { throw AsterError(.invalidInput, L("Cada hoja necesita columnas (1.000 como máximo) y hasta 200.000 filas.")) }
        let codes = columns.map(Self.code), plain = codes.map { $0 == "General" ? 0 : style($0, bold: false) }, bold = codes.map { style($0, bold: true) }
        var widths = columns.map { min(60, max(9, Double($0.title.count) * 1.15 + 3)) }, data = "<row r=\"1\">"
        for (index, column) in columns.enumerated() { data += "<c r=\"\(Table.letters(index))1\" s=\"1\" t=\"inlineStr\"><is><t xml:space=\"preserve\">\(Entities.escape(column.title))</t></is></c>" }
        data += "</row>"
        for (row, values) in sheet.rows.enumerated() {
            guard values.count <= columns.count else { throw AsterError(.invalidInput, LF("La fila %@ de «%@» tiene más valores que columnas.", "\(row + 1)", sheet.name)) }
            data += "<row r=\"\(row + 2)\">"
            for (index, value) in values.enumerated() {
                data += try Self.cell(value, at: Table.letters(index) + "\(row + 2)", style: plain[index], format: columns[index].format)
                if row < 500, case .cell(let cell) = value { widths[index] = min(60, max(widths[index], Double(cell.text.oneLine.count) * 1.1 + 2)) }
            }
            data += "</row>"
        }
        if columns.contains(where: { $0.total != nil }), !sheet.rows.isEmpty {
            data += "<row r=\"\(end + 1)\">"
            for (index, column) in columns.enumerated() {
                let letter = Table.letters(index), place = letter + "\(end + 1)"
                if let total = column.total {
                    let function = ["sum": "SUM", "average": "AVERAGE", "count": "COUNTA", "min": "MIN", "max": "MAX"][total] ?? "SUM"
                    data += "<c r=\"\(place)\" s=\"\(bold[index])\"><f>\(function)(\(letter)2:\(letter)\(end))</f>" + (Self.total(total, sheet.rows, index).map { "<v>\($0)</v>" } ?? "") + "</c>"
                } else if index == 0 { data += "<c r=\"\(place)\" s=\"\(bold[index])\" t=\"inlineStr\"><is><t>Total</t></is></c>" }
            }
            data += "</row>"
        }
        let cols = columns.enumerated().map { "<col min=\"\($0 + 1)\" max=\"\($0 + 1)\" width=\"\($1.width ?? widths[$0])\" customWidth=\"1\"/>" }.joined()
        return "<sheetViews><sheetView workbookViewId=\"0\"><pane ySplit=\"1\" topLeftCell=\"A2\" activePane=\"bottomLeft\" state=\"frozen\"/><selection pane=\"bottomLeft\" activeCell=\"A2\" sqref=\"A2\"/></sheetView></sheetViews><sheetFormatPr defaultRowHeight=\"15\"/><cols>\(cols)</cols><sheetData>\(data)</sheetData>"
            + (sheet.rows.isEmpty ? "" : "<autoFilter ref=\"A1:\(last)\(end)\"/>")
    }
    /// The total's value now, so previews that do not calculate show it; unknown when a cell is a formula.
    private static func total(_ kind: String, _ rows: [[Value]], _ column: Int) -> Decimal? {
        var numbers: [Decimal] = [], filled = 0
        for row in rows where column < row.count {
            guard case .cell(let cell) = row[column] else { return nil }
            if !cell.isEmpty { filled += 1 }
            if let number = cell.number { numbers.append(number) }
        }
        switch kind {
        case "count": return Decimal(filled)
        case "average": return numbers.isEmpty ? nil : numbers.reduce(0, +) / Decimal(numbers.count)
        case "min": return numbers.min()
        case "max": return numbers.max()
        default: return numbers.reduce(0, +)
        }
    }
    private static func cell(_ value: Value, at place: String, style: Int, format: String) throws -> String {
        let open = "<c r=\"\(place)\"" + (style == 0 ? "" : " s=\"\(style)\"")
        switch value {
        case .formula(let text): return open + "><f>\(Entities.escape(try checked(text)))</f></c>"
        case .cell(.empty): return style == 0 ? "" : open + "/>"
        case .cell(.number(let number)): return open + "><v>\(number)</v></c>"
        case .cell(.flag(let flag)): return open + " t=\"b\"><v>\(flag ? 1 : 0)</v></c>"
        case .cell(.date(let text)), .cell(.text(let text)):
            if format == "date" || format == "datetime", let serial = XLSXReader.serial(text) { return open + "><v>\(serial)</v></c>" }
            guard text.utf16.count <= 32_767 else { throw AsterError(.invalidInput, LF("El texto de la celda %@ supera el máximo de Excel.", place)) }
            // Text is stored as text whatever it starts with, so "=…" from outside never becomes a formula.
            return open + " t=\"inlineStr\"><is><t xml:space=\"preserve\">\(Entities.escape(text))</t></is></c>"
        }
    }
}
