import AsterKit
import Foundation

/// The text side of AppleScript: writing values into a script and reading them back.
enum AppleScript {
    /// Between fields and between records. Control characters that no real subject or name contains;
    /// `clean` removes them from what an app returns, so its contents cannot forge a field.
    static let field = "\u{1F}", record = "\u{1E}"

    static let prelude = """
    property fieldMark : character id 31
    property recordMark : character id 30
    on clean(t)
        if t is missing value then return ""
        set saved to AppleScript's text item delimiters
        set AppleScript's text item delimiters to {recordMark, fieldMark}
        set parts to text items of (t as text)
        set AppleScript's text item delimiters to " "
        set t to parts as text
        set AppleScript's text item delimiters to saved
        return t
    end clean
    on stamp(d)
        if d is missing value then return ""
        return (year of d as text) & "-" & ((month of d) as integer) & "-" & (day of d) & "-" & (time of d)
    end stamp
    on joined(l)
        if l is missing value then return ""
        set saved to AppleScript's text item delimiters
        set AppleScript's text item delimiters to ", "
        set t to (l as list) as text
        set AppleScript's text item delimiters to saved
        return clean(t)
    end joined

    """

    /// Any text as a string literal. Quotes and backslashes are escaped and line breaks written as
    /// `\\n`, so text from a mail or a model can never end the literal and become code.
    static func literal(_ text: String) -> String {
        var result = "\""
        var previous: Unicode.Scalar?
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": result += "\\\""
            case "\\": result += "\\\\"
            case "\n": if previous != "\r" { result += "\\n" }
            case "\r": result += "\\n"
            case "\t": result += "\\t"
            case _ where scalar.value < 32 || scalar.value == 127: break
            default: result.unicodeScalars.append(scalar)
            }
            previous = scalar
        }
        return result + "\""
    }
    /// Values already in text joined with the field separator, ending the record.
    static func row(_ values: String...) -> String { values.joined(separator: " & fieldMark & ") + " & recordMark" }
    static func list(_ texts: [String]) -> String { "{" + texts.map(literal).joined(separator: ", ") + "}" }

    /// Records with exactly `fields` fields; anything else is not an answer of ours.
    static func rows(_ output: String, fields: Int) -> [[String]] {
        output.components(separatedBy: record).compactMap { row in
            let values = row.components(separatedBy: field)
            return values.count == fields ? values : nil
        }
    }
    /// The date written by `stamp`: year, month, day and seconds since midnight, in local time.
    static func date(_ stamp: String, calendar: Calendar = .current) -> Date? {
        let parts = stamp.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 4 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: parts[3] / 3600, minute: parts[3] / 60 % 60, second: parts[3] % 60))
    }

    /// `osascript` ends its message with the error number in brackets.
    static func error(_ message: String, app: String) -> AsterError {
        let line = message.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).last ?? ""
        let number = line.hasSuffix(")") ? line.lastIndex(of: "(").flatMap { Int(line[line.index(after: $0)...].dropLast()) } : nil
        switch number {
        case -1743, -1744: return AsterError(.permissionMissing, LF("Aster no tiene permiso para usar %@. Actívalo en Ajustes del Sistema → Privacidad y seguridad → Automatización.", app))
        case -600, -609, -10810, -10827: return AsterError(.unsupported, LF("No se ha podido abrir %@.", app))
        case -1712: return AsterError(.timeout, LF("%@ no ha respondido a tiempo. Ábrela y vuelve a intentarlo.", app))
        case -1719, -1728: return AsterError(.notFound, LF("%@ no encuentra ese elemento. Puede haberse movido o borrado.", app))
        case -128: return AsterError(.denied, LF("La operación se ha cancelado en %@.", app))
        default: return AsterError(.internalError, LF("%@ ha devuelto un error: %@", app, line.isEmpty ? L("sin detalles") : String(line.suffix(200))))
        }
    }
}
