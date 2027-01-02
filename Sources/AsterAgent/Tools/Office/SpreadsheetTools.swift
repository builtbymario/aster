import AsterKit
import Foundation

struct SpreadsheetTools: Sendable {
    let access: FileAccess
    var tools: [any AgentTool] { [read, query, write] }

    private static let source = [Field.text("path", "Archivo .xlsx, .csv o .tsv"), Field.text("sheet", "Nombre de la hoja; por defecto, la primera", max: 100).optional, Field.integer("header_row", "Fila con los títulos, desde 1", 1...1_000).optional]

    private var read: LocalTool {
        LocalTool("read_table", "Lee una hoja de cálculo: hojas, columnas con su tipo, número de filas y las filas pedidas. Para sumas, filtros o resúmenes usa query_table.", effect: .readExternal,
                  Self.source + [Field.integer("start_row", "Primera fila de datos, desde 1", 1...1_000_000).optional, Field.integer("rows", "Cuántas filas (30 por defecto)", 0...300).optional, Field.flag("formulas", "Mostrar también las fórmulas").optional],
                  title: { LF("Leer la tabla %@", $0.text("path")) }) { arguments, _ in
            let (table, sheets, formulas) = try await load(arguments), start = arguments.int("start_row", 1), rows = table.rows.dropFirst(start - 1).prefix(arguments.int("rows", 30))
            var text = sheets.count > 1 ? LF("Hojas: %@", sheets.joined(separator: ", ")) + "\n" : ""
            text += LF("Hoja «%@»: %@ filas de datos.", table.name, "\(table.rows.count)") + "\nColumnas: " + table.header.indices.prefix(200).map { "\(table.header[$0]) (\(table.kind($0)))" }.joined(separator: ", ")
            text += table.notes.map { "\n" + $0 }.joined()
            if !rows.isEmpty { text += "\n\nFilas \(start) a \(start + rows.count - 1):\n" + Table.markdown(table.header, rows) }
            if arguments.flag("formulas") { text += "\n\nFórmulas:\n" + (formulas.isEmpty ? "ninguna" : formulas.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }.prefix(300).map { "\($0.key): =\($0.value)" }.joined(separator: "\n")) }
            return ToolOutput(text, summary: LF("%@ filas", "\(table.rows.count)"))
        }
    }
    private var query: LocalTool {
        let filter: JSONValue = ["type": "object", "properties": ["column": ["type": "string"], "op": ["type": "string", "enum": .array(TableQuery.operators.map(JSONValue.string))], "value": ["description": "Número, texto, fecha AAAA-MM-DD o lista para in"]], "required": ["column", "op"], "additionalProperties": false]
        let aggregate: JSONValue = ["type": "object", "properties": ["function": ["type": "string", "enum": .array(TableQuery.functions.map(JSONValue.string))], "column": ["type": "string"], "name": ["type": "string", "description": "Título del resultado"]], "required": ["function"], "additionalProperties": false]
        let order: JSONValue = ["type": "object", "properties": ["column": ["type": "string"], "descending": ["type": "boolean"]], "required": ["column"], "additionalProperties": false]
        return LocalTool("query_table", "Filtra, agrupa, suma y ordena una hoja de cálculo con resultados exactos. Úsala siempre en vez de sumar o contar filas tú.", effect: .readExternal,
                  Self.source + [Field.list("filters", "Condiciones; deben cumplirse todas", of: filter, max: 20).optional, Field.list("group_by", "Columnas por las que agrupar", of: ["type": "string"], max: 5).optional,
                                 Field.choice("period", "Cómo agrupar las fechas de group_by", ["day", "month", "quarter", "year"]).optional, Field.list("aggregates", "Cálculos por grupo o del total", of: aggregate, max: 20).optional,
                                 Field.list("columns", "Columnas a mostrar cuando no se agrupa", of: ["type": "string"], max: 50).optional, Field.list("sort", "Orden, por columnas del resultado", of: order, max: 5).optional,
                                 Field.integer("limit", "Filas a mostrar (50 por defecto)", 1...500).optional],
                  title: { LF("Consultar la tabla %@", $0.text("path")) }) { arguments, _ in
            let (table, _, _) = try await load(arguments)
            var query = TableQuery(groups: arguments.strings("group_by"), period: arguments.optional("period"), columns: arguments.strings("columns"))
            query.filters = arguments["filters"]?.array?.map { .init(column: $0["column"]?.string ?? "", op: $0["op"]?.string ?? "", value: $0["value"] ?? .null) } ?? []
            query.aggregates = arguments["aggregates"]?.array?.map { .init(column: $0["column"]?.string, function: $0["function"]?.string ?? "count", name: $0["name"]?.string) } ?? []
            query.sort = arguments["sort"]?.array?.map { ($0["column"]?.string ?? "", $0["descending"]?.bool ?? false) } ?? []
            let answer = try query.run(table), limit = arguments.int("limit", 50)
            var text = LF("%@ de %@ filas cumplen los filtros.", "\(answer.matched)", "\(table.rows.count)") + answer.notes.map { "\n" + $0 }.joined() + "\n\n" + Table.markdown(answer.header, answer.rows.prefix(limit))
            if answer.rows.count > limit { text += "\n… \(answer.rows.count - limit) filas más" }
            return ToolOutput(text, summary: LF("%@ resultados", "\(answer.rows.count)"))
        }
    }
    private var write: LocalTool {
        let column: JSONValue = ["type": "object", "properties": ["title": ["type": "string"], "format": ["type": "string", "enum": ["general", "text", "integer", "number", "currency", "percent", "date", "datetime"]],
                                 "symbol": ["type": "string", "description": "Moneda para currency; € por defecto"], "width": ["type": "number", "minimum": 2, "maximum": 120], "total": ["type": "string", "enum": ["sum", "average", "count", "min", "max"]]], "required": ["title"], "additionalProperties": false]
        let sheet: JSONValue = ["type": "object", "properties": ["name": ["type": "string"], "columns": ["type": "array", "items": column, "maxItems": 200],
                                "rows": ["type": "array", "maxItems": 20_000, "items": ["type": "array", "items": ["description": "Número, texto, true/false, null, fecha AAAA-MM-DD o {\"formula\": \"B2*C2\"}"]]]], "required": ["name", "columns", "rows"], "additionalProperties": false]
        return LocalTool("write_spreadsheet", "Crea un Excel (.xlsx) con títulos fijos, formatos, filtros y totales, o un .csv/.tsv. La fila 1 son los títulos y los datos empiezan en la 2. Un porcentaje se escribe 0.21. Las fórmulas van como {\"formula\": \"…\"}, con nombres de función en inglés.", effect: .writeLocal,
                  [.text("path", "Dónde guardarlo"), .list("sheets", "Hojas; una sola para CSV", of: sheet, max: 20), Field.choice("separator", "Solo CSV. Con punto y coma los decimales van con coma, como espera Excel en español", [",", ";"]).optional, Field.flag("overwrite", "Sustituir el archivo si existe").optional],
                  exactEffect: { access.isOwn($0.text("path")) ? .writeLocal : .writeExternal }, title: { LF("Crear la hoja de cálculo %@", $0.text("path")) }) { arguments, _ in
            let path = try arguments.required("path"), kind = (path as NSString).pathExtension.lowercased()
            let sheets = arguments["sheets"]?.array?.map(Self.sheet) ?? [], rows = sheets.reduce(0) { $0 + $1.rows.count }
            let data: Data
            switch kind {
            case "xlsx": data = try XLSXWriter.write(sheets)
            case "csv", "tsv":
                guard sheets.count == 1, let sheet = sheets.first else { throw AsterError(.invalidInput, L("Un CSV tiene una sola hoja. Usa .xlsx para varias.")) }
                let separator = kind == "tsv" ? "\t" : arguments.optional("separator") ?? ","
                let cells = try sheet.rows.map { try $0.map { value -> Cell in if case .cell(let cell) = value { return cell }; throw AsterError(.invalidInput, L("Un CSV no guarda fórmulas. Usa .xlsx.")) } }
                // Excel needs the mark to show accents when it opens the file with a double click.
                data = Data((separator == ";" ? "\u{feff}" : "").utf8) + Data(CSV.write([sheet.columns.map { .text($0.title) }] + cells, separator: separator).utf8)
            default: throw AsterError(.invalidInput, L("La ruta debe terminar en .xlsx, .csv o .tsv."))
            }
            let url = try await access.write(data, to: path, overwrite: arguments.flag("overwrite"))
            return ToolOutput(LF("Guardado en %@: %@ hojas y %@ filas.", FileAccess.display(url.path), "\(sheets.count)", "\(rows)"), summary: url.lastPathComponent)
        }
    }
    private static func sheet(_ value: JSONValue) -> XLSXWriter.Sheet {
        let columns = value["columns"]?.array?.map { XLSXWriter.Column(title: $0["title"]?.string ?? "", format: $0["format"]?.string ?? "general", symbol: $0["symbol"]?.string ?? "€", width: $0["width"]?.number, total: $0["total"]?.string) } ?? []
        return .init(name: value["name"]?.string ?? "", columns: columns, rows: value["rows"]?.array?.map { row in
            (row.array ?? []).map { item in
                switch item {
                case .null: .cell(.empty)
                case .bool(let flag): .cell(.flag(flag))
                case .int, .double: .cell(Decimal(plain: item.text()).map(Cell.number) ?? .text(item.text()))
                case .string(let text): .cell(text.isEmpty ? .empty : .text(text))
                default: item["formula"]?.string.map(XLSXWriter.Value.formula) ?? .cell(.text(item.text()))
                }
            }
        } ?? [])
    }

    private func load(_ arguments: Arguments) async throws -> (Table, sheets: [String], formulas: [String: String]) {
        let (url, data) = try await access.read(try arguments.required("path"), limit: 64 << 20), header = arguments["header_row"]?.int, kind = url.pathExtension.lowercased()
        if kind == "xlsx" || kind == "xlsm" {
            var reader = try XLSXReader(data)
            let names = reader.sheets.map(\.name), wanted = arguments.optional("sheet")
            guard let index = wanted.map({ name in names.firstIndex { $0.lowercased() == name.lowercased() } }) ?? 0 else { throw AsterError(.invalidInput, LF("No hay una hoja «%@». Hojas: %@.", wanted ?? "", names.joined(separator: ", "))) }
            let (cells, formulas) = try reader.cells(of: index)
            return (try Table(name: names[index], cells: cells, headerRow: header), names, formulas)
        }
        guard ["csv", "tsv", "txt", "tab"].contains(kind) else { throw AsterError(.unsupported, L("Leo .xlsx, .csv y .tsv. Guarda los .xls antiguos y los .numbers como .xlsx.")) }
        guard let text = TextFile.decode(data)?.text else { throw AsterError(.invalidInput, L("El archivo no es texto.")) }
        let (cells, notes) = try CSV.parse(text, tab: kind == "tsv" || kind == "tab")
        return (try Table(name: url.deletingPathExtension().lastPathComponent, cells: cells, headerRow: header, notes: notes), [], [:])
    }
}
