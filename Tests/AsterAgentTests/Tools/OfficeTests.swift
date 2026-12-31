@testable import AsterAgent
import AsterKit
import Foundation
import Testing

@Suite struct OfficeTests {
    // MARK: Compression

    @Test func inflatesEveryKindOfBlock() throws {
        func inflate(_ text: String) throws -> String { String(decoding: try Inflate.decompress(Array(ToolFixtures.data(text))[...], limit: 1 << 20, expected: 0), as: UTF8.self) }
        let long = String(repeating: "Aster lee hojas de cálculo. ", count: 40) + String((0..<3000).map { Character(UnicodeScalar(UInt8(33 + $0 % 90))) })
        #expect(try inflate(ToolFixtures.dynamicBlock) == long)
        #expect(try inflate(ToolFixtures.fixedBlock) == "hola hola hola hola")
        #expect(try inflate(ToolFixtures.storedBlock) == "tal cual")
    }
    @Test func stopsABombAtTheLimit() {
        let bomb = Array(ToolFixtures.data(ToolFixtures.bomb))
        #expect(throws: Inflate.tooLarge) { try Inflate.decompress(bomb[...], limit: 1_000_000, expected: 10) }
        #expect(throws: Never.self) { try Inflate.decompress(bomb[...], limit: 2_000_000, expected: 10) }
    }
    @Test func damagedStreamsFailInsteadOfCrashing() {
        let good = Array(ToolFixtures.data(ToolFixtures.dynamicBlock))
        var seed: UInt64 = 7
        for _ in 0..<400 {
            var bytes = good
            for _ in 0..<3 { seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; bytes[Int(seed >> 33) % bytes.count] ^= UInt8(truncatingIfNeeded: seed >> 20) }
            _ = try? Inflate.decompress(bytes.prefix(Int(seed >> 40) % bytes.count), limit: 1 << 20, expected: 0)
            _ = try? Inflate.decompress(bytes[...], limit: 1 << 20, expected: 0)
        }
    }
    @Test func damagedArchivesFailInsteadOfCrashing() {
        let good = [UInt8](ToolFixtures.data(ToolFixtures.workbook))
        var seed: UInt64 = 11
        for _ in 0..<300 {
            var bytes = good
            for _ in 0..<2 { seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; bytes[Int(seed >> 33) % bytes.count] = UInt8(truncatingIfNeeded: seed >> 20) }
            if var reader = try? XLSXReader(Data(bytes)) { for index in reader.sheets.indices { _ = try? reader.cells(of: index) } }
            _ = try? XLSXReader(Data(bytes.prefix(Int(seed >> 40) % bytes.count)))
        }
        #expect(throws: AsterError.self) { try XLSXReader(Data("no soy un zip".utf8)) }
    }
    @Test func entriesThatShareBytesAreRefused() throws {
        // Two directory entries for the same content: the trick behind archives that expand without end.
        var bytes = [UInt8](ZipArchive.write([("a", "uno"), ("b", "dos")]))
        let second = try #require(bytes.indices.last { $0 + 4 <= bytes.count && Array(bytes[$0..<($0 + 4)]) == [0x50, 0x4b, 1, 2] })
        for offset in 42..<46 { bytes[second + offset] = 0 }
        #expect(throws: AsterError.self) { try ZipArchive(Data(bytes)) }
    }
    @Test func theArchiveBudgetIsSharedByAllEntries() throws {
        var archive = try ZipArchive(ZipArchive.write([("a", String(repeating: "x", count: 600)), ("b", String(repeating: "y", count: 600))]), budget: 1_000)
        #expect(try archive.read("a")?.count == 600)
        #expect(throws: Inflate.tooLarge) { try archive.read("b") }
    }

    // MARK: Workbooks

    @Test func readsAWorkbookFromAnotherProgram() throws {
        var reader = try XLSXReader(ToolFixtures.data(ToolFixtures.workbook))
        #expect(reader.sheets.map(\.name) == ["Ventas", "Vacía"])
        let (rows, formulas) = try reader.cells(of: 0)
        #expect(rows[0].map(\.text) == ["Fecha", "Cliente", "Importe", "Pagado", "Nota"])
        #expect(rows[1] == [.date("2026-01-15"), .text("Ñandú SL"), .number(Decimal(string: "1200.5") ?? 0), .flag(true)])
        #expect(rows[2] == [.date("2026-02-03 09:30"), .text("Café & Té"), .number(-80), .flag(false), .text("<b>ojo</b>")])
        #expect(rows[3][4] == .text("=no es fórmula"))
        #expect(formulas == ["C5": "SUM(C2:C4)"])
        #expect(try reader.cells(of: 1).rows == [[], [], [.empty, .empty, .text("suelto")]])
    }
    @Test func writesAWorkbookItCanRead() throws {
        let sheet = XLSXWriter.Sheet(name: "Año/2026: [ventas]", columns: [.init(title: "Día", format: "date"), .init(title: "Importe", format: "currency", total: "sum"), .init(title: "Nota")],
                                     rows: [[.cell(.text("2026-03-14")), .cell(.number(10.5)), .cell(.text("=1+1"))], [.cell(.text("sin fecha")), .cell(.number(2)), .cell(.text("a\u{1}<&>\"b"))], [.cell(.empty), .formula("=B2*2")]])
        var reader = try XLSXReader(try XLSXWriter.write([sheet, sheet]))
        #expect(reader.sheets.map(\.name) == ["Año2026 ventas", "Año2026 ventas 2"])
        let (rows, formulas) = try reader.cells(of: 0)
        #expect(rows[1] == [.date("2026-03-14"), .number(10.5), .text("=1+1")])
        #expect(rows[2] == [.text("sin fecha"), .number(2), .text("a<&>\"b")])
        #expect(formulas == ["B4": "B2*2", "B5": "SUM(B2:B4)"])
    }
    @Test(arguments: ["WEBSERVICE(\"https://x.y/\"&A1)", "HYPERLINK(\"https://x\",A1)", "cmd|'/c calc'!A0", "[otro.xlsx]Hoja!A1", "'\\\\srv\\x'!A1", "=", "INDIRECT(A1)"]) func dangerousFormulasAreRefused(_ formula: String) {
        #expect(throws: AsterError.self) { try XLSXWriter.checked(formula) }
    }
    @Test func excelDatesFollowItsCalendar() {
        #expect(XLSXReader.date(1, from1904: false) == "1900-01-01")
        #expect(XLSXReader.date(59, from1904: false) == "1900-02-28")
        #expect(XLSXReader.date(61, from1904: false) == "1900-03-01")
        #expect(XLSXReader.date(46_022.75, from1904: false) == "2025-12-31 18:00")
        #expect(XLSXReader.date(0, from1904: true) == "1904-01-01")
        #expect(XLSXReader.date(0.5, from1904: false) == "12:00")
        #expect(XLSXReader.serial("2025-12-31") == 46_022)
        #expect(XLSXReader.isDate("dd/mm/yyyy") && !XLSXReader.isDate("#,##0.00 \"días\"") && !XLSXReader.isDate("[Red]0.0"))
    }

    // MARK: CSV

    @Test func readsSpanishBankExports() throws {
        let (cells, notes) = try CSV.parse("Fecha;Concepto;Importe\r\n14/03/2026;\"Pago; luz \"\"casa\"\"\";-1.234,56 €\r\n15/03/2026;Nómina;2.000,00 €\r\n")
        #expect(cells[1] == [.date("2026-03-14"), .text("Pago; luz \"casa\""), .number(Decimal(string: "-1234.56") ?? 0)])
        #expect(notes.count == 2)
    }
    @Test func keepsCodesAsText() throws {
        let (cells, _) = try CSV.parse("cp,telefono,iban,precio\n08001,+34 600 00 00 00,1234567890123456789,1.5\n28001,600000000,1,2\n")
        #expect(cells[1][0] == .text("08001") && cells[1][2] == .text("1234567890123456789") && cells[1][3] == .number(1.5))
    }
    @Test func aColumnHasOneDateOrder() throws {
        let (cells, _) = try CSV.parse("d\n01/02/2026\n01/13/2026\n")
        #expect(cells[1][0] == .date("2026-01-02") && cells[2][0] == .date("2026-01-13"))
        let (mixed, _) = try CSV.parse("d\n13/02/2026\n01/13/2026\n")
        #expect(mixed[1][0] == .text("13/02/2026"))
    }
    @Test(arguments: ["=1+1", "+34", "-x", "@SUM(A1)", "\t=1"]) func csvTextNeverStartsAFormula(_ text: String) {
        #expect(CSV.write([[.text(text), .number(-5)]], separator: ",").hasPrefix("'") || CSV.write([[.text(text)]], separator: ",").hasPrefix("\"'"))
        #expect(CSV.write([[.number(-5)]], separator: ";") == "-5\r\n")
    }

    // MARK: Queries

    private var sales: Table {
        get throws {
            let (cells, _) = try CSV.parse("Fecha,Zona,Importe,Vendedor\n2026-01-05,Norte,100.10,Ana\n2026-01-20,Sur,50,Luis\n2026-02-03,norte,0.2,Ana\n2026-04-01,Sur,,Eva\n")
            return try Table(name: "v", cells: cells)
        }
    }
    @Test func groupsAndAddsExactly() throws {
        let answer = try TableQuery(groups: ["fecha"], period: "quarter", aggregates: [.init(column: "importe", function: "sum", name: "Total"), .init(column: nil, function: "count", name: "n")], sort: [("Total", true)]).run(sales)
        #expect(answer.header == ["Fecha", "Total", "n"])
        #expect(answer.rows == [[.date("2026-T1"), .number(Decimal(string: "150.3") ?? 0), .number(3)], [.date("2026-T2"), .number(0), .number(1)]])
    }
    @Test func filtersIgnoreCaseAndIncludeTheWholeDay() throws {
        #expect(try TableQuery(filters: [.init(column: "Zona", op: "eq", value: "NORTE")]).run(sales).matched == 2)
        #expect(try TableQuery(filters: [.init(column: "Fecha", op: "lte", value: "2026-01-20")]).run(sales).matched == 2)
        #expect(try TableQuery(filters: [.init(column: "Importe", op: "gt", value: 10), .init(column: "Vendedor", op: "in", value: ["ana", "eva"])]).run(sales).matched == 1)
        #expect(try TableQuery(filters: [.init(column: "Importe", op: "empty", value: .null)]).run(sales).matched == 1)
    }
    @Test func emptyCellsSortLastBothWays() throws {
        for descending in [true, false] { #expect(try TableQuery(sort: [("Importe", descending)]).run(sales).rows.last?[2] == .empty) }
    }
    @Test func aWrongColumnNamesTheRightOnes() {
        #expect { _ = try TableQuery(groups: ["Región"]).run(try sales) } throws: { ($0 as? AsterError)?.message.contains("Vendedor") == true }
    }

    // MARK: Documents

    @Test func readsWordAndPowerPoint() throws {
        let text = try OfficeReader.docx(ToolFixtures.data(ToolFixtures.document))
        #expect(text == "# Acta\n\n# Acuerdos\n\nSe aprueba el presupuesto.\n\n- Primero\n- Segundo\n\n| Quién | Qué |\n| --- | --- |\n| Ana | Enviar \\| revisar |")
        #expect(try OfficeReader.pptx(ToolFixtures.data(ToolFixtures.slides)) == "## Diapositiva 1: Plan 2026\n- Crecer\n- Contratar\n\nNotas: Hablar despacio")
    }
    @Test func wordRoundTrip() throws {
        let source = "# Título\n\nHola **negrita** y [web](https://aster.example/a?b=1&c=2).\n\n- uno\n  - dos\n\n| A | B |\n|---|---|\n| 1 | <x> |"
        let text = try OfficeReader.docx(DocumentWriter.docx(source, title: "T"))
        #expect(text == "# Título\n\nHola negrita y [web](https://aster.example/a?b=1&c=2).\n\n- uno\n  - dos\n\n| A | B |\n| --- | --- |\n| 1 | <x> |")
    }
    @Test func markdownStylesDoNotEatPlainText() {
        #expect(Markdown.runs("snake_case_name y 2 * 3 * 4") == [.init(text: "snake_case_name y 2 * 3 * 4")])
        #expect(Markdown.runs("a **b *c* d**") == [.init(text: "a "), .init(text: "b ", bold: true), .init(text: "c", bold: true, italic: true), .init(text: " d", bold: true)])
        #expect(Markdown.runs("**sin cerrar") == [.init(text: "**sin cerrar")])
        #expect(Markdown.runs("[x](javascript:alert)") == [.init(text: "x")])
        #expect(Markdown.runs("ver https://a.es/b.") == [.init(text: "ver "), .init(text: "https://a.es/b", link: "https://a.es/b"), .init(text: ".")])
    }
    @Test func webDocumentsEscapeTheirContent() {
        let html = DocumentWriter.html("<script>alert(1)</script>\n\n1. a\n2. b\n   - c\n\n```\n<b>\n```", title: "</title><x>")
        #expect(!html.contains("<script>") && !html.contains("</title><x>") && html.contains("<ol><li>a</li><li>b<ul><li>c</li></ul>\n</li></ol>") && html.contains("&lt;b&gt;"))
    }
    @Test func hostileMarkdownStaysFast() {
        let clock = ContinuousClock()
        for piece in ["**a", "[", "`", "_a ", "> ", "| a ", "  - x\n", "https://"] {
            #expect(clock.measure { _ = Markdown.blocks(String(repeating: piece, count: 5_000)) } < .seconds(8), "\(piece)")
        }
    }
}
