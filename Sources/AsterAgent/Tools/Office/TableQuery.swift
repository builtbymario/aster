import AsterKit
import Foundation

/// Filters, groups, adds up and sorts a table, so the model never does it row by row.
struct TableQuery {
    struct Filter { var column: String; var op: String; var value: JSONValue }
    struct Aggregate { var column: String?; var function: String; var name: String? }
    var filters: [Filter] = []
    var groups: [String] = []
    /// "year", "quarter", "month" or "day": how grouped dates are cut.
    var period: String?
    var aggregates: [Aggregate] = []
    var columns: [String] = []
    var sort: [(column: String, descending: Bool)] = []
    static let operators = ["eq", "ne", "gt", "gte", "lt", "lte", "contains", "starts_with", "in", "empty", "not_empty"]
    static let functions = ["sum", "avg", "min", "max", "median", "count", "count_distinct"]

    struct Answer { var header: [String]; var rows: [[Cell]]; var matched: Int; var notes: [String] }

    func run(_ table: Table) throws -> Answer {
        let tests = try filters.map { filter in (try table.column(filter.column), try Self.test(filter)) }
        let rows = tests.isEmpty ? table.rows : table.rows.filter { row in tests.allSatisfy { $1(row[$0]) } }
        var answer = aggregates.isEmpty && groups.isEmpty ? try select(table, rows) : try group(table, rows)
        let order = try sort.map { item in
            guard let index = answer.header.firstIndex(where: { $0.lowercased() == item.column.lowercased() }) else { throw AsterError(.invalidInput, LF("Para ordenar usa una de estas columnas: %@.", answer.header.joined(separator: ", "))) }
            return (index, item.descending)
        }
        if !order.isEmpty {
            answer.rows.sort { a, b in
                for (index, descending) in order where a[index] != b[index] {
                    // Empty cells go last in both directions.
                    if a[index].isEmpty || b[index].isEmpty { return b[index].isEmpty }
                    return Self.less(a[index], b[index]) != descending
                }
                return false
            }
        }
        return answer
    }
    private func select(_ table: Table, _ rows: [[Cell]]) throws -> Answer {
        guard !columns.isEmpty else { return Answer(header: table.header, rows: rows, matched: rows.count, notes: table.notes) }
        let indexes = try columns.map(table.column)
        return Answer(header: indexes.map { table.header[$0] }, rows: rows.map { row in indexes.map { row[$0] } }, matched: rows.count, notes: table.notes)
    }
    private func group(_ table: Table, _ rows: [[Cell]]) throws -> Answer {
        let keys = try groups.map(table.column)
        let measures = try (aggregates.isEmpty ? [Aggregate(column: nil, function: "count", name: nil)] : aggregates).map { item in
            guard item.column != nil || item.function == "count" else { throw AsterError(.invalidInput, LF("«%@» necesita una columna.", item.function)) }
            return (try item.column.map(table.column), item.function, item.name ?? item.function + (item.column.map { "(\($0))" } ?? ""))
        }
        var order: [[Cell]] = [], places: [[Cell]: Int] = [:], members: [[Int]] = []
        for (index, row) in rows.enumerated() {
            let key = keys.map { cut(row[$0]) }
            if let place = places[key] { members[place].append(index) } else { places[key] = order.count; order.append(key); members.append([index]) }
        }
        // Without groups there is always one row, even when nothing matched.
        if keys.isEmpty, order.isEmpty { order = [[]]; members = [[]] }
        var notes = table.notes
        let result = zip(order, members).map { key, indexes in key + measures.map { column, function, _ in Self.aggregate(function, column.map { column in indexes.map { rows[$0][column] } }, count: indexes.count) } }
        for (column, function, _) in measures where !function.hasPrefix("count") {
            if let column, case let ignored = rows.count(where: { !$0[column].isEmpty && $0[column].number == nil }), ignored > 0, table.kind(column) != "fecha" { notes.append(LF("«%@»: %@ valores no son números y no se han contado.", table.header[column], "\(ignored)")) }
        }
        return Answer(header: keys.map { table.header[$0] } + measures.map(\.2), rows: result, matched: rows.count, notes: notes)
    }
    private func cut(_ cell: Cell) -> Cell {
        guard let period, case .date(let text) = cell, text.count >= 10 else { return cell }
        switch period {
        case "year": return .date(String(text.prefix(4)))
        case "month": return .date(String(text.prefix(7)))
        case "quarter": return .date(text.prefix(4) + "-T\(((Int(text.dropFirst(5).prefix(2)) ?? 1) - 1) / 3 + 1)")
        default: return .date(String(text.prefix(10)))
        }
    }
    static func aggregate(_ function: String, _ cells: [Cell]?, count: Int) -> Cell {
        guard let cells else { return .number(Decimal(count)) }
        let filled = cells.filter { !$0.isEmpty }, numbers = filled.compactMap(\.number)
        switch function {
        case "count": return .number(Decimal(filled.count))
        case "count_distinct": return .number(Decimal(Set(filled).count))
        case "sum": return .number(numbers.reduce(0, +))
        case "avg": return numbers.isEmpty ? .empty : .number((numbers.reduce(0, +) / Decimal(numbers.count)).rounded(6, .plain))
        case "median":
            guard !numbers.isEmpty else { return .empty }
            let sorted = numbers.sorted(), middle = sorted.count / 2
            return .number(sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2)
        case "min": return (numbers.isEmpty ? filled : filled.filter { $0.number != nil }).min(by: less) ?? .empty
        default: return (numbers.isEmpty ? filled : filled.filter { $0.number != nil }).max(by: less) ?? .empty
        }
    }
    static func less(_ a: Cell, _ b: Cell) -> Bool {
        if let a = a.number, let b = b.number { return a < b }
        if a.number != nil || b.number != nil { return a.number != nil }
        if case .date(let a) = a, case .date(let b) = b { return a < b }
        return a.text.localizedStandardCompare(b.text) == .orderedAscending
    }
    private static func fold(_ text: String) -> String { text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
    private static func test(_ filter: Filter) throws -> @Sendable (Cell) -> Bool {
        func text(_ value: JSONValue) -> String { value.string ?? value.text() }
        func equal(_ value: JSONValue) -> @Sendable (Cell) -> Bool {
            let wanted = fold(text(value)), number = Decimal(plain: text(value))
            return { cell in cell.number.map { $0 == number } ?? (fold(cell.text) == wanted) }
        }
        switch filter.op {
        case "empty": return { $0.isEmpty }
        case "not_empty": return { !$0.isEmpty }
        case "eq": return equal(filter.value)
        case "ne": let same = equal(filter.value); return { !same($0) }
        case "in":
            guard let options = filter.value.array else { throw AsterError(.invalidInput, L("El filtro «in» necesita una lista de valores.")) }
            let tests = options.map(equal); return { cell in tests.contains { $0(cell) } }
        case "contains": let wanted = fold(text(filter.value)); return { fold($0.text).contains(wanted) }
        case "starts_with": let wanted = fold(text(filter.value)); return { fold($0.text).hasPrefix(wanted) }
        default:
            let wanted = text(filter.value), number = Decimal(plain: wanted), op = filter.op
            return { cell in
                guard !cell.isEmpty else { return false }
                let order: ComparisonResult
                if let left = cell.number { guard let number else { return false }; order = left < number ? .orderedAscending : left == number ? .orderedSame : .orderedDescending }
                // A day compares with a moment by its day: "<= 2026-03-31" includes that afternoon.
                else if case .date(let date) = cell { let left = String(date.prefix(wanted.count)); order = left < wanted ? .orderedAscending : left == wanted ? .orderedSame : .orderedDescending }
                else { order = cell.text.localizedStandardCompare(wanted) }
                switch op { case "gt": return order == .orderedDescending; case "gte": return order != .orderedAscending; case "lt": return order == .orderedAscending; default: return order != .orderedDescending }
            }
        }
    }
}
