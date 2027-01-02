import Foundation

/// A sentence cut in words, each with its place in the original so the rest can be given back as written.
struct Words: Sendable {
    struct Token: Sendable { var plain: String; var text: Substring; var range: Range<String.Index>; var capital: Bool; var mark: Bool }
    let source: String
    let tokens: [Token]

    init(_ source: String) {
        self.source = source
        var tokens: [Token] = [], i = source.startIndex
        while i < source.endIndex {
            let c = source[i]
            if c.isLetter || c.isNumber || c == "@" {
                var j = source.index(after: i)
                // ":", "/", "-", "." and "'" stay inside a word (9:30, 15/3, ana@x.com) but not at its end.
                while j < source.endIndex {
                    let d = source[j], next = source.index(after: j)
                    if d.isLetter || d.isNumber || d == "@" || ("':/.-_+’".contains(d) && next < source.endIndex && (source[next].isLetter || source[next].isNumber)) { j = next } else { break }
                }
                tokens.append(Token(plain: String(source[i..<j]).plain.replacingOccurrences(of: "’", with: "'"), text: source[i..<j], range: i..<j, capital: c.isUppercase, mark: false)); i = j
            } else {
                let j = source.index(after: i)
                if !c.isWhitespace { tokens.append(Token(plain: String(c), text: source[i..<j], range: i..<j, capital: false, mark: true)) }
                i = j
            }
        }
        self.tokens = tokens
    }

    func plain(_ i: Int) -> String { tokens.indices.contains(i) ? tokens[i].plain : "" }

    /// Matches "todos|todas los|las dias": words in order, `|` for alternatives, a final `?` for optional ones.
    func match(_ pattern: String, at start: Int) -> Int? {
        var i = start
        for part in pattern.split(separator: " ") {
            let optional = part.last == "?", options = (optional ? part.dropLast() : part).split(separator: "|")
            if options.contains(where: { $0 == plain(i) }) { i += 1 } else if !optional { return nil }
        }
        return i > start ? i : nil
    }
    func match(any patterns: [String], at i: Int) -> Int? { patterns.lazy.compactMap { match($0, at: i) }.first }

    /// What is left after taking some words out, tidied.
    func rest(without used: Set<Int>) -> String {
        var text = ""
        for (i, token) in tokens.enumerated() where !used.contains(i) {
            let glued = i > 0 && tokens[i - 1].range.upperBound == token.range.lowerBound
            text += (text.isEmpty || glued && !used.contains(i - 1) || token.mark && ",;:.!?)»".contains(token.plain) ? "" : " ") + token.text
        }
        let edges = CharacterSet(charactersIn: " ,;:.-–—")
        var result = text.trimmingCharacters(in: edges)
        for joint in ["y ", "e ", "and ", "que ", "then ", "please ", "por favor "] where result.lowercased().hasPrefix(joint) { result = String(result.dropFirst(joint.count)).trimmingCharacters(in: edges) }
        for joint in [" y", " and", " a", " de", " el", " on", " at", " the"] where result.lowercased().hasSuffix(joint) { result = String(result.dropLast(joint.count)).trimmingCharacters(in: edges) }
        return result.replacingOccurrences(of: ", ,", with: ",")
    }
}

enum Vocabulary {
    static let weekdays: [String: Int] = [
        "domingo": 1, "domingos": 1, "lunes": 2, "martes": 3, "miercoles": 4, "jueves": 5, "viernes": 6, "sabado": 7, "sabados": 7,
        "sunday": 1, "sundays": 1, "monday": 2, "mondays": 2, "tuesday": 3, "tuesdays": 3, "wednesday": 4, "wednesdays": 4, "thursday": 5, "thursdays": 5, "friday": 6, "fridays": 6, "saturday": 7, "saturdays": 7,
    ]
    static let months: [String: Int] = [
        "enero": 1, "febrero": 2, "marzo": 3, "abril": 4, "mayo": 5, "junio": 6, "julio": 7, "agosto": 8, "septiembre": 9, "setiembre": 9, "octubre": 10, "noviembre": 11, "diciembre": 12,
        "january": 1, "february": 2, "march": 3, "april": 4, "may": 5, "june": 6, "july": 7, "august": 8, "september": 9, "october": 10, "november": 11, "december": 12,
    ]
    static let numbers: [String: Int] = [
        "un": 1, "una": 1, "uno": 1, "one": 1, "a": 1, "an": 1, "dos": 2, "two": 2, "tres": 3, "three": 3, "cuatro": 4, "four": 4, "cinco": 5, "five": 5, "seis": 6, "six": 6, "siete": 7, "seven": 7,
        "ocho": 8, "eight": 8, "nueve": 9, "nine": 9, "diez": 10, "ten": 10, "once": 11, "eleven": 11, "doce": 12, "twelve": 12, "quince": 15, "fifteen": 15, "veinte": 20, "twenty": 20, "treinta": 30, "thirty": 30,
    ]
    static let ordinals: [String: Int] = ["primer": 1, "primero": 1, "first": 1, "segundo": 2, "second": 2, "tercer": 3, "tercero": 3, "third": 3, "cuarto": 4, "fourth": 4, "ultimo": -1, "last": -1]
    /// Seconds.
    static let units: [String: Double] = [
        "minuto": 60, "minutos": 60, "min": 60, "mins": 60, "minute": 60, "minutes": 60, "hora": 3600, "horas": 3600, "h": 3600, "hour": 3600, "hours": 3600,
        "dia": 86_400, "dias": 86_400, "day": 86_400, "days": 86_400, "semana": 604_800, "semanas": 604_800, "week": 604_800, "weeks": 604_800,
    ]
    static let mail: Set<String> = ["correo", "correos", "email", "emails", "e-mail", "e-mails", "mail", "mails", "inbox", "gmail", "newsletter", "newsletters"]
    static let calendar: Set<String> = ["calendario", "agenda", "evento", "eventos", "reunion", "reuniones", "cita", "citas", "invitacion", "invitaciones", "calendar", "event", "events", "meeting", "meetings", "invitation", "invite"]
    static let tasks: Set<String> = ["tarea", "tareas", "task", "tasks", "pendientes", "todo", "todos"]
    static let reminders: Set<String> = ["recordatorio", "recordatorios", "reminder", "reminders"]
    static let files: Set<String> = ["archivo", "archivos", "fichero", "ficheros", "carpeta", "documento", "documentos", "descarga", "descargas", "file", "files", "folder", "document", "documents", "download", "downloads"]
    static let missions: Set<String> = ["mision", "misiones", "mission", "missions"]
    static let writesToMe: Set<String> = ["escriba", "escribe", "escriban", "writes", "write"]
}
