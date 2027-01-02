import AsterKit
import Foundation

/// Arithmetic and dates, so the model never does them in its head.
struct BasicTools: Sendable {
    let now: @Sendable () -> Date
    let zone: TimeZone
    var tools: [any AgentTool] { [calculate, date] }

    private var calculate: LocalTool {
        LocalTool("calculate", """
            Calcula con decimales exactos. Úsala para cualquier cuenta. Punto para decimales, nada para miles. Operadores + - * / ^ % ( ); 200 + 15% es 230. \
            Funciones: round(x, n), floor, ceil, abs, sqrt, min, max, sum, avg, mod(a, b), pow, fact, ln, log10, exp, sin, cos, tan, pmt(tasa por periodo, pagos, importe). \
            Admite pasos: iva = 21%; base = 1200; base * (1 + iva)
            """, effect: .readLocal, [.text("expression", "La expresión", max: 4_000)], title: { LF("Calcular %@", $0.text("expression").oneLine.clipped(80)) }) { arguments, _ in
            let expression = try arguments.required("expression"), result = try Calculator.evaluate(expression)
            let text = result.exact ? "\(result.value)" : "≈ \(result.value.rounded(12, .plain))"
            return ToolOutput(text, summary: text)
        }
    }

    private var date: LocalTool {
        let units = ["years", "months", "weeks", "days", "business_days", "hours", "minutes"]
        let fields = [Field.choice("operation", "now: fecha y hora actuales. add: suma o resta a from. difference: tiempo de from a to. convert: from en otra zona horaria", ["now", "add", "difference", "convert"]),
                      Field.text("from", "Fecha AAAA-MM-DD o AAAA-MM-DDTHH:MM; por defecto, ahora", max: 40).optional, Field.text("to", "Fecha final para difference", max: 40).optional,
                      Field.integer("amount", "Cuánto sumar; negativo para restar", -100_000...100_000).optional, Field.choice("unit", "Unidad de amount. business_days cuenta de lunes a viernes, sin festivos", units).optional,
                      Field.text("time_zone", "Zona horaria como Europe/Madrid; por defecto, la del equipo", max: 60).optional, Field.text("to_time_zone", "Zona de destino para convert", max: 60).optional]
        return LocalTool("date", "Fechas: día y hora actuales, sumar o restar, días entre dos fechas, día de la semana y zonas horarias.", effect: .readLocal, fields, title: { _ in L("Calcular una fecha") }) { arguments, _ in
            let zone = try arguments.optional("time_zone").map(DateText.zone) ?? self.zone
            let from = try arguments.optional("from").map { try DateText.parse($0, in: zone) } ?? now(), calendar = DateText.calendar(zone)
            let result: String
            switch arguments.text("operation") {
            case "add":
                guard let amount = arguments["amount"]?.int, let unit = arguments.optional("unit") else { throw AsterError(.invalidInput, L("add necesita amount y unit.")) }
                guard let date = Self.add(amount, unit, to: from, calendar) else { throw AsterError(.invalidInput, L("Esa fecha queda fuera de rango.")) }
                result = Self.describe(date, zone)
            case "difference":
                let to = try DateText.parse(try arguments.required("to"), in: zone)
                result = Self.difference(from, to, calendar)
            case "convert": result = Self.describe(from, try DateText.zone(try arguments.required("to_time_zone")))
            default: result = Self.describe(from, zone)
            }
            return ToolOutput(result, summary: result.split(separator: "\n").first.map(String.init))
        }
    }
    private static func add(_ amount: Int, _ unit: String, to date: Date, _ calendar: Calendar) -> Date? {
        let units: [String: Calendar.Component] = ["years": .year, "months": .month, "weeks": .weekOfYear, "days": .day, "hours": .hour, "minutes": .minute]
        if let component = units[unit] { return calendar.date(byAdding: component, value: amount, to: date) }
        // Whole weeks first: five working days each.
        guard var result = calendar.date(byAdding: .day, value: amount / 5 * 7, to: date) else { return nil }
        var left = abs(amount % 5)
        while left > 0 || calendar.isDateInWeekend(result) {
            guard let next = calendar.date(byAdding: .day, value: amount < 0 ? -1 : 1, to: result) else { return nil }
            result = next
            if left > 0, !calendar.isDateInWeekend(next) { left -= 1 }
        }
        return result
    }
    static func difference(_ from: Date, _ to: Date, _ calendar: Calendar) -> String {
        let (start, end) = (min(from, to), max(from, to)), days = calendar.dateComponents([.day], from: calendar.startOfDay(for: start), to: calendar.startOfDay(for: end)).day ?? 0
        let first = calendar.component(.weekday, from: start)
        let working = days / 7 * 5 + (0..<(days % 7)).count { offset in let weekday = (first - 1 + offset) % 7; return weekday != 0 && weekday != 6 }
        let parts = calendar.dateComponents([.year, .month, .day], from: calendar.startOfDay(for: start), to: calendar.startOfDay(for: end)), seconds = Int(end.timeIntervalSince(start))
        return "\(to < from ? "-" : "")\(days) días naturales (\(parts.year ?? 0) años, \(parts.month ?? 0) meses y \(parts.day ?? 0) días)\nDías laborables, sin contar el final ni festivos: \(working)\nTiempo exacto: \(seconds / 3600) h \(seconds / 60 % 60) min"
    }
    private static func describe(_ date: Date, _ zone: TimeZone) -> String {
        let names = ["domingo", "lunes", "martes", "miércoles", "jueves", "viernes", "sábado"], calendar = DateText.calendar(zone)
        let week = Calendar(identifier: .iso8601).component(.weekOfYear, from: date)
        return "\(DateText.full(date, in: zone)) · \(names[calendar.component(.weekday, from: date) - 1]) · semana \(week) · \(zone.identifier)"
    }
}
