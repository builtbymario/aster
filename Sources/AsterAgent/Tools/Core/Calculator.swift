import AsterKit
import Foundation

/// Evaluates arithmetic with decimal numbers: 0.1 + 0.2 is 0.3. It reads an expression, never runs code.
struct Calculator {
    private var characters: [Character]
    private var position = 0
    private var depth = 0
    private var variables: [String: Decimal] = [:]
    /// False once a step had to round.
    private(set) var exact = true

    static func evaluate(_ text: String) throws -> (value: Decimal, exact: Bool) {
        var calculator = Calculator(characters: Array(text))
        let value = try calculator.program()
        return (value, calculator.exact)
    }
    private init(characters: [Character]) { self.characters = characters }

    private func failure(_ message: String) -> AsterError { AsterError(.invalidInput, message) }
    private mutating func program() throws -> Decimal {
        var last: Decimal?
        while true {
            skipSpaces()
            if position == characters.count { break }
            let start = position
            if let name = word(), take("=") { let value = try sum(); variables[name] = value; last = value } else { position = start; last = try sum() }
            skipSpaces()
            guard position == characters.count || take(";") || take("\n") else { throw failure(LF("No entiendo «%@» en la posición %@.", String(characters[position]), "\(position + 1)")) }
        }
        guard let last else { throw failure(L("Falta la expresión.")) }
        return last
    }

    private mutating func sum() throws -> Decimal {
        depth += 1; defer { depth -= 1 }
        guard depth < 100 else { throw failure(L("La expresión está demasiado anidada.")) }
        var value = try product().value
        while true {
            let minus: Bool
            if take("+") { minus = false } else if take("-") || take("−") { minus = true } else { return value }
            let right = try product()
            // As on any calculator: 200 + 15% adds the 15% of 200.
            let amount = right.percent ? try multiply(value, right.value) : right.value
            value = try add(value, minus ? -amount : amount)
        }
    }
    private mutating func product() throws -> (value: Decimal, percent: Bool) {
        var (value, percent) = try signed()
        while true {
            if take("*") || take("×") || take("·") { value = try multiply(value, try signed().value) } else if take("/") || take("÷") { value = try divide(value, try signed().value) } else { return (value, percent) }
            percent = false
        }
    }
    private mutating func signed() throws -> (value: Decimal, percent: Bool) {
        var negative = false
        while true { if take("-") || take("−") { negative.toggle() } else if !take("+") { break } }
        var value = try atom()
        if take("^") { value = try power(value, try signed().value) }
        var percent = false
        if take("%") { value = try divide(value, 100); percent = true }
        return (negative ? -value : value, percent)
    }
    private mutating func atom() throws -> Decimal {
        skipSpaces()
        guard position < characters.count else { throw failure(L("La expresión está incompleta.")) }
        if take("(") { let value = try sum(); guard take(")") else { throw failure(L("Falta cerrar un paréntesis.")) }; return value }
        if let name = word() {
            if take("(") {
                var values: [Decimal] = []
                if !take(")") {
                    repeat { values.append(try sum()) } while take(",") || take(";")
                    guard take(")") else { throw failure(LF("Falta cerrar el paréntesis de %@.", name)) }
                }
                return try call(name, values)
            }
            if let value = variables[name] { return value }
            if name == "pi" || name == "π" { exact = false; return Decimal.pi }
            if name == "e" { exact = false; return try real(M_E) }
            throw failure(LF("No conozco «%@».", name))
        }
        return try number()
    }
    private mutating func number() throws -> Decimal {
        let start = position
        while position < characters.count, characters[position].isASCII, characters[position].isNumber || characters[position] == "." || characters[position] == "_" { position += 1 }
        if position > start, position + 1 < characters.count, characters[position] == "e" || characters[position] == "E" {
            var end = position + 1
            if characters[end] == "-" || characters[end] == "+" { end += 1 }
            if end < characters.count, characters[end].isNumber { while end < characters.count, characters[end].isNumber { end += 1 }; position = end }
        }
        let text = String(characters[start..<position].filter { $0 != "_" })
        guard let value = Decimal(plain: text) else { throw failure(text.isEmpty ? LF("No entiendo «%@» en la posición %@.", String(characters[start]), "\(start + 1)") : LF("«%@» no es un número válido. Usa el punto para los decimales y nada para los miles.", text)) }
        return value
    }

    private mutating func call(_ name: String, _ values: [Decimal]) throws -> Decimal {
        func need(_ range: ClosedRange<Int>) throws { guard range.contains(values.count) else { throw failure(LF("%@ no admite %@ valores.", name, "\(values.count)")) } }
        switch name {
        case "abs": try need(1...1); return abs(values[0])
        case "sqrt": try need(1...1); return try root(values[0])
        case "round", "floor", "ceil":
            try need(1...2)
            guard let places = values.count == 2 ? values[1].whole : 0, abs(places) <= 30 else { throw failure(L("El número de decimales debe ser entero.")) }
            return values[0].rounded(places, name == "round" ? .plain : name == "floor" ? .down : .up)
        case "min", "max": try need(1...10_000); return values.dropFirst().reduce(values[0]) { name == "min" ? Swift.min($0, $1) : Swift.max($0, $1) }
        case "sum": return try values.reduce(0) { try add($0, $1) }
        case "avg", "mean": try need(1...10_000); return try divide(try values.reduce(0) { try add($0, $1) }, Decimal(values.count))
        case "pow": try need(2...2); return try power(values[0], values[1])
        case "mod":
            try need(2...2)
            let quotient = try divide(values[0], values[1]).rounded(0, .down)
            return try add(values[0], -(try multiply(quotient, values[1])))
        case "fact":
            try need(1...1)
            guard let count = values[0].whole, (0...100).contains(count) else { throw failure(L("El factorial admite enteros de 0 a 100.")) }
            return try (0..<count).reduce(1) { try multiply($0, Decimal($1 + 1)) }
        case "ln", "log", "log10", "exp", "sin", "cos", "tan", "atan":
            try need(1...1)
            let x = values[0].double
            guard !name.hasPrefix("l") || x > 0 else { throw failure(L("El logaritmo necesita un número positivo.")) }
            exact = false
            let functions: [String: (Double) -> Double] = ["ln": Foundation.log, "log": Foundation.log10, "log10": Foundation.log10, "exp": Foundation.exp, "sin": Foundation.sin, "cos": Foundation.cos, "tan": Foundation.tan, "atan": Foundation.atan]
            return try real(functions[name]?(x) ?? .nan)
        case "pmt":
            // The usual loan payment: periodic rate, number of payments, amount borrowed.
            try need(3...3)
            guard let count = values[1].whole, (1...1_200).contains(count) else { throw failure(L("pmt necesita la tasa por periodo, el número de pagos y el importe.")) }
            if values[0] == 0 { return try divide(values[2], Decimal(count)) }
            let factor = try power(try add(1, values[0]), Decimal(count))
            return try divide(try multiply(values[2], try multiply(values[0], factor)), try add(factor, -1))
        default: throw failure(LF("No conozco la función «%@».", name))
        }
    }

    // MARK: Decimal arithmetic that reports rounding and overflow

    private mutating func settle(_ error: NSDecimalNumber.CalculationError, _ value: Decimal) throws -> Decimal {
        switch error {
        case .noError: return value
        case .lossOfPrecision, .underflow: exact = false; return error == .underflow ? 0 : value
        case .divideByZero: throw failure(L("No se puede dividir entre cero."))
        default: throw failure(L("El resultado es demasiado grande."))
        }
    }
    private mutating func add(_ a: Decimal, _ b: Decimal) throws -> Decimal { var a = a, b = b, result = Decimal(); return try settle(NSDecimalAdd(&result, &a, &b, .plain), result) }
    private mutating func multiply(_ a: Decimal, _ b: Decimal) throws -> Decimal { var a = a, b = b, result = Decimal(); return try settle(NSDecimalMultiply(&result, &a, &b, .plain), result) }
    private mutating func divide(_ a: Decimal, _ b: Decimal) throws -> Decimal {
        guard b != 0 else { throw failure(L("No se puede dividir entre cero.")) }
        var a = a, b = b, result = Decimal()
        let value = try settle(NSDecimalDivide(&result, &a, &b, .plain), result)
        if value * b != a { exact = false }
        return value
    }
    private mutating func power(_ base: Decimal, _ exponent: Decimal) throws -> Decimal {
        guard let whole = exponent.whole, abs(whole) <= 10_000 else {
            guard base >= 0 else { throw failure(L("Una potencia con decimales necesita una base positiva.")) }
            exact = false
            return try real(Foundation.pow(base.double, exponent.double))
        }
        var result: Decimal = 1, factor = base, left = abs(whole)
        while left > 0 { if left & 1 == 1 { result = try multiply(result, factor) }; left >>= 1; if left > 0 { factor = try multiply(factor, factor) } }
        return whole < 0 ? try divide(1, result) : result
    }
    private mutating func root(_ value: Decimal) throws -> Decimal {
        guard value >= 0 else { throw failure(L("No hay raíz real de un número negativo.")) }
        guard value > 0 else { return 0 }
        var guess = try real(value.double.squareRoot())
        for _ in 0..<4 { guess = try divide(try add(guess, try divide(value, guess)), 2) }
        let short = guess.rounded(20, .plain)
        exact = short * short == value
        return exact ? short : guess
    }
    private func real(_ value: Double) throws -> Decimal {
        guard value.isFinite, abs(value) < 1e120, let decimal = Decimal(plain: "\(value)") else { throw failure(L("El resultado es demasiado grande.")) }
        return decimal
    }

    private mutating func skipSpaces() { while position < characters.count, characters[position].isWhitespace, characters[position] != "\n" { position += 1 } }
    private mutating func take(_ character: Character) -> Bool { skipSpaces(); if position < characters.count, characters[position] == character { position += 1; return true }; return false }
    private mutating func word() -> String? {
        skipSpaces()
        let start = position
        while position < characters.count, characters[position].isLetter || characters[position] == "_" || (position > start && characters[position].isNumber) { position += 1 }
        return position > start ? String(characters[start..<position]).lowercased() : nil
    }
}

extension Decimal {
    /// A number written plainly ("-12.5", "3e4"), nothing before or after it.
    init?(plain text: String) {
        var digits = 0, points = 0, exponent = false, previous: Character = "e"
        for character in text {
            switch character {
            case "0"..."9": digits += 1
            case ".": points += 1; if points > 1 || exponent { return nil }
            case "+", "-": if previous != "e" && previous != "E" { return nil }
            case "e", "E": if exponent || digits == 0 { return nil }; exponent = true
            default: return nil
            }
            previous = character
        }
        guard digits > 0, previous.isNumber || previous == ".", let value = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")), !value.isNaN else { return nil }
        self = value
    }
    var double: Double { NSDecimalNumber(decimal: self).doubleValue }
    var whole: Int? { let value = rounded(0, .plain); return value == self && abs(value) < 1_000_000_000_000 ? NSDecimalNumber(decimal: value).intValue : nil }
    func rounded(_ places: Int, _ mode: NSDecimalNumber.RoundingMode) -> Decimal { var value = self, result = Decimal(); NSDecimalRound(&result, &value, places, mode); return result }
}
