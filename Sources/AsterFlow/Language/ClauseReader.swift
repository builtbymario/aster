import AsterKit
import Foundation

/// Reads one command. Returns nil when any word of it stays unexplained.
struct ClauseReader {
    typealias Reading = (steps: [FlowStep], confidence: Double)
    let tokens: ReflexTokens
    let context: ReflexContext
    /// What the sentence already did: "abre Notas y crea una nota" needs no second `open`.
    let previous: [FlowStep]
    private(set) var needsScreen = false
    /// "Escribe hola en X" when nothing on screen is called X yet: read again when its turn comes.
    private(set) var doubtful = false

    init(tokens: ReflexTokens, context: ReflexContext, previous: [FlowStep]) { self.tokens = tokens; self.context = context; self.previous = previous }

    mutating func read(_ clause: Range<Int>) -> Reading? {
        if let path = menuPath(clause) { return ([.menu(path)], 0.95) }
        if let chord = KeyChord(parsing: tokens.text(clause)), !chord.modifiers.isEmpty { return ([.key(chord, times: 1)], 1) }
        if let reading = shortcut(clause) ?? scroll(clause) { return reading }
        var verb: String?, start = clause.lowerBound, certainty = 1.0
        if let length = tokens.longest(in: Lexicon.verbs, at: start, upTo: clause.upperBound) { verb = Lexicon.verbs[tokens.folded(start..<start + length)]; start += length }
        else if let guess = Clauses(tokens).typo(at: start) { verb = guess; start += 1; certainty = 0.85 }
        if let verb, let reading = read(verb, start..<clause.upperBound) {
            // A verb that was guessed needs an object that exists: "apaña esto" is not "apaga esto".
            if certainty < 1, let target = reading.steps.first?.target {
                guard let screen = context.screen else { needsScreen = true; return (reading.steps, certainty) }
                if case .missing = ElementMatcher.find(target.text, in: screen) { return nil }
            }
            return (reading.steps, min(certainty, reading.confidence))
        }
        return fieldFirst(clause) ?? named(clause)
    }

    private mutating func read(_ verb: String, _ object: Range<Int>) -> Reading? {
        switch verb {
        case "open": open(object, switching: false)
        case "switch": open(object, switching: true)
        case "close": close(object)
        case "quit": quit(object)
        case "press": press(object, .single)
        case "double": press(object, .double)
        case "secondary": press(object, .secondary)
        case "type": type(object)
        case "put": put(object)
        case "fill": assign(object, by: ["con", "with"], confidence: 0.95)
        case "change": assign(object, by: ["a", "to", "en", "por"], confidence: 0.85)
        case "check": check(object, on: true)
        case "uncheck": check(object, on: false)
        case "choose": choose(object)
        case "focus": object.isEmpty ? nil : ([.press(Target(tokens.text(object)), .single)], 0.9)
        case "search": search(object)
        case "create": create(object)
        case "wait": wait(object)
        case "menu": menu(object)
        case "send": send(object)
        default: nil
        }
    }

    // MARK: Words

    private func word(_ i: Int) -> String { tokens.tokens[i].folded }
    private func isWord(_ i: Int, _ options: Set<String>) -> Bool { tokens.tokens[i].kind == .word && options.contains(word(i)) }
    private func withoutArticles(_ range: Range<Int>) -> Range<Int> {
        var start = range.lowerBound
        while start < range.upperBound - 1, tokens.tokens[start].kind == .word, Lexicon.articles.contains(word(start)) { start += 1 }
        return start..<range.upperBound
    }
    /// The last of the given words that has something on both sides.
    private func last(_ options: Set<String>, in range: Range<Int>) -> Int? {
        range.dropFirst().dropLast().last { isWord($0, options) }
    }
    private func find(_ range: Range<Int>, _ purpose: ElementQuery.Purpose) -> MatchVerdict? {
        context.screen.map { ElementMatcher.find(tokens.text(range), purpose: purpose, in: $0) }
    }

    // MARK: Whole commands

    private func shortcut(_ clause: Range<Int>) -> Reading? {
        guard let length = tokens.longest(in: Lexicon.shortcuts, at: clause.lowerBound, upTo: clause.upperBound),
              let keys = Lexicon.shortcuts[tokens.folded(clause.lowerBound..<clause.lowerBound + length)], let chord = KeyChord(parsing: keys) else { return nil }
        let rest = clause.lowerBound + length..<clause.upperBound
        if keys == "cmd+f", !rest.isEmpty { return ([.key(chord, times: 1), .type(tokens.text(rest), enter: false)], 0.95) }
        guard rest.allSatisfy({ tokens.tokens[$0].kind == .word && (Lexicon.smallWords.contains(word($0)) || Lexicon.ownObjects.contains(word($0))) }) else { return nil }
        // With a dialog in front, "guarda" means its button.
        if keys == "cmd+s", let screen = context.screen, screen.modal != nil, case .found(let match) = ElementMatcher.find("Guardar", purpose: .press, in: screen), match.kind >= .synonym {
            return ([.press(Target(match.name), .single)], 1)
        }
        return ([.key(chord, times: 1)], 1)
    }

    private func scroll(_ clause: Range<Int>) -> Reading? {
        guard let length = tokens.longest(in: Lexicon.scroll, at: clause.lowerBound, upTo: clause.upperBound),
              let direction = Lexicon.scroll[tokens.folded(clause.lowerBound..<clause.lowerBound + length)].flatMap(ScrollDirection.init),
              let amount = Lexicon.scrollAmounts[tokens.folded(clause.lowerBound + length..<clause.upperBound)] else { return nil }
        return ([.scroll(nil, direction, amount: amount)], 1)
    }

    /// "Archivo > Exportar como PDF".
    private func menuPath(_ clause: Range<Int>) -> [String]? {
        guard clause.contains(where: { tokens.tokens[$0].kind == .arrow }) else { return nil }
        var start = clause.lowerBound
        while let length = tokens.longest(in: Lexicon.verbs, at: start, upTo: clause.upperBound), start + length < clause.upperBound { start += length }
        start = withoutArticles(start..<clause.upperBound).lowerBound
        if isWord(start, ["menu"]), start + 1 < clause.upperBound { start += 1 }
        let parts = (start..<clause.upperBound).split { tokens.tokens[$0].kind == .arrow }
        guard parts.count > 1 else { return nil }
        return parts.map { tokens.text($0.startIndex..<$0.endIndex) }
    }

    private func menu(_ object: Range<Int>) -> Reading? {
        guard !object.isEmpty else { return nil }
        // "archivo, exportar" or "archivo elige exportar".
        for i in object.dropFirst() {
            let verb = tokens.longest(in: Lexicon.verbs, at: i, upTo: object.upperBound)
            guard tokens.tokens[i].kind == .comma || verb != nil else { continue }
            let next = withoutArticles(i + (verb ?? 1)..<object.upperBound)
            guard !next.isEmpty else { return nil }
            return ([.menu([tokens.text(object.lowerBound..<i), tokens.text(next)])], 0.95)
        }
        return ([.menu([tokens.text(object)])], 0.9)
    }

    /// The name of a button said on its own: "siguiente", "cancela".
    private mutating func named(_ clause: Range<Int>) -> Reading? {
        guard clause.count <= 4 else { return nil }
        guard let screen = context.screen else { needsScreen = true; return nil }
        let said = tokens.text(clause)
        for name in [said, said + "r"] {
            if case .found(let match) = ElementMatcher.find(name, purpose: .press, in: screen), match.kind >= .synonym, match.node.role.isInteractive, !match.node.role.isEditable {
                return ([.press(Target(match.name), .single)], 0.85)
            }
        }
        return nil
    }

    // MARK: Opening and closing

    private mutating func open(_ object: Range<Int>, switching: Bool) -> Reading? {
        guard !object.isEmpty else { return nil }
        // "abre YouTube en Chrome".
        if let i = last(["en", "in", "with", "con"], in: object), let app = Places.app(tokens.text(withoutArticles(i + 1..<object.upperBound)), among: context.apps)?.app {
            guard Places.browsers.contains(app.bundleID), let url = address(object.lowerBound..<i) else { return nil }
            guard let bar = KeyChord(parsing: "cmd+l") else { return nil }
            return ([.openApp(app.name), .key(bar, times: 1), .type(url, enter: true)], 0.95)
        }
        if let single = openOne(object, switching: switching) { return single }
        // "abre Safari, Notas y Mail": every part has to be something known.
        let parts = object.split { tokens.tokens[$0].kind == .comma || isWord($0, ["y", "e", "and"]) }
        if parts.count > 1 {
            var steps: [FlowStep] = [], confidence = 1.0
            for part in parts {
                guard let one = openOne(part.startIndex..<part.endIndex, switching: switching), !one.steps.contains(where: { if case .press = $0 { true } else { false } }) else { return nil }
                steps += one.steps; confidence = min(confidence, one.confidence)
            }
            return (steps, confidence)
        }
        return nil
    }

    private mutating func openOne(_ object: Range<Int>, switching: Bool) -> Reading? {
        var name = withoutArticles(object), kind = ""
        if name.count > 1, isWord(name.lowerBound, ["app", "aplicacion", "programa", "application", "web", "pagina", "sitio", "website", "site", "page", "archivo", "fichero", "file", "carpeta", "folder", "menu"]) {
            kind = word(name.lowerBound); name = name.lowerBound + 1..<name.upperBound
            while name.count > 1, isWord(name.lowerBound, ["de", "del", "of", "la", "el"]) { name = name.lowerBound + 1..<name.upperBound }
        }
        let text = tokens.text(name)
        if kind == "menu" { return ([.menu([text])], 0.9) }
        if kind == "carpeta" || kind == "folder" { return Places.folder(text).map { ([.openFile($0)], 1) } }
        if text.hasPrefix("/") || text.hasPrefix("~/") { return ([.openFile(text)], 1) }
        let wantsSite = ["web", "pagina", "sitio", "website", "site", "page"].contains(kind)
        if !wantsSite {
            if let found = Places.app(text, among: context.apps) { return ([.openApp(found.app.name)], found.exact ? 1 : 0.85) }
            // "el correo", "la agenda": the article is part of how some apps are called.
            if let found = Places.app(tokens.text(object), among: context.apps), found.exact { return ([.openApp(found.app.name)], 1) }
        }
        if let url = address(object) ?? address(name) { return ([.openURL(url)], 1) }
        if let folder = Places.folder(text), !switching { return ([.openFile(folder)], 0.9) }
        guard !wantsSite, !["app", "aplicacion", "programa", "application"].contains(kind) else { return nil }
        // Otherwise it can only be something in the window: "abre el segundo", "ve al asunto".
        guard let verdict = find(object, .any) else { needsScreen = true; return nil }
        let step = FlowStep.press(Target(tokens.text(object)), switching ? .single : .open)
        switch verdict {
        case .found(let match): return match.score > 0.75 ? ([step], 0.85) : nil
        case .ambiguous: return ([step], 0.8)
        case .missing: return nil
        }
    }
    private func address(_ range: Range<Int>) -> String? { let text = tokens.text(range); return Places.webAddress(text) ?? Places.site(text) }

    private func close(_ object: Range<Int>) -> Reading? {
        let name = object.isEmpty ? object : withoutArticles(object)
        switch tokens.folded(name) {
        case "", "ventana", "window", "esto", "este", "this", "it": return ([.closeWindow], object.isEmpty ? 0.8 : 1)
        default: return quit(object)
        }
    }
    private func quit(_ object: Range<Int>) -> Reading? {
        var name = object.isEmpty ? object : withoutArticles(object)
        if name.count > 1, isWord(name.lowerBound, ["app", "aplicacion", "programa"]) { name = name.lowerBound + 1..<name.upperBound }
        if ["", "app", "aplicacion", "programa", "application"].contains(tokens.folded(name)) { return context.front.map { ([.quitApp($0.name)], 0.85) } }
        return Places.app(tokens.text(name), among: context.apps).map { ([.quitApp($0.app.name)], $0.exact ? 1 : 0.8) }
    }

    // MARK: Controls

    private mutating func press(_ object: Range<Int>, _ kind: ClickKind) -> Reading? {
        var object = object, times = 1
        // "dos veces", "3 times".
        if object.count > 2, isWord(object.upperBound - 1, ["veces", "times"]), let count = Int(word(object.upperBound - 2)) ?? Lexicon.numbers[word(object.upperBound - 2)], (1...10).contains(count) {
            times = count; object = object.lowerBound..<object.upperBound - 2
        }
        for phrase in [["donde", "pone"], ["donde", "dice"], ["que", "pone"], ["que", "dice"], ["that", "says"], ["where", "it", "says"]] where object.count > phrase.count {
            // "el botón que pone Enviar" → "Enviar"; the role adds nothing once the text is known.
            if let i = object.first(where: { i in i + phrase.count < object.upperBound && phrase.indices.allSatisfy { word(i + $0) == phrase[$0] } }) { object = i + phrase.count..<object.upperBound; break }
        }
        guard !object.isEmpty else { return nil }
        if kind == .single, let chord = key(object) { return ([.key(chord, times: times)], 1) }
        if kind == .single, let sequence = sequence(object) { return (sequence, 0.9) }
        if kind == .single, looksLikeKeys(object) {
            // Without the keys on screen it can only be read as one strange name: look, now or when its turn comes.
            if case .found? = find(object, .press) {} else { doubtful = true; needsScreen = needsScreen || context.screen == nil }
        }
        let name = tokens.text(object)
        return ([FlowStep](repeating: .press(Target(name), kind), count: times), 0.9)
    }

    /// Names that can only be keys. "borrar" or "inicio" may be a button, so they need the word "tecla".
    private func key(_ object: Range<Int>) -> KeyChord? {
        var name = withoutArticles(object), said = false
        if name.count > 1, isWord(name.lowerBound, ["tecla", "key"]) { name = withoutArticles(name.lowerBound + 1..<name.upperBound); said = true }
        if name.count > 1, isWord(name.upperBound - 1, ["key"]) { name = name.lowerBound..<name.upperBound - 1; said = true }
        guard let chord = KeyChord(parsing: tokens.text(name)), chord.key.count > 1 || !chord.modifiers.isEmpty else { return nil }
        let unmistakable: Set<String> = ["enter", "intro", "return", "retorno", "escape", "esc", "tab", "tabulador", "espacio", "space", "barra espaciadora"]
        let folded = tokens.folded(name)
        return said || !chord.modifiers.isEmpty || unmistakable.contains(folded) || folded.hasPrefix("flecha") || folded.hasSuffix("arrow") ? chord : nil
    }

    /// Only numbers and the names of signs: "7 por 8 igual".
    private func looksLikeKeys(_ object: Range<Int>) -> Bool {
        func isNumber(_ i: Int) -> Bool { word(i).allSatisfy(\.isNumber) && !word(i).isEmpty }
        guard object.contains(where: isNumber), object.count > 1 || word(object.lowerBound).count > 1 else { return false }
        return object.allSatisfy { isNumber($0) || tokens.tokens[$0].kind == .comma || Lexicon.signs[tokens.tokens[$0].text] != nil || Self.signNames.contains(word($0)) }
    }
    private static let signNames = Set(Lexicon.signs.values.joined())

    /// "pulsa 12 más 3 igual" on a calculator: each word is a button of its own.
    private func sequence(_ object: Range<Int>) -> [FlowStep]? {
        guard let screen = context.screen, object.count > 1 || word(object.lowerBound).allSatisfy(\.isNumber) && word(object.lowerBound).count > 1 else { return nil }
        if case .found(let match) = ElementMatcher.find(tokens.text(object), purpose: .press, in: screen), match.kind >= .synonym { return nil }
        var steps: [FlowStep] = []
        for i in object where tokens.tokens[i].kind != .comma && !isWord(i, ["y", "and"]) {
            let text = tokens.tokens[i].text
            for part in text.allSatisfy(\.isNumber) ? text.map(String.init) : [text] {
                guard case .found(let match) = ElementMatcher.find(part, purpose: .press, in: screen), match.kind >= .synonym, match.node.role == .button else { return nil }
                steps.append(.press(Target(match.name), .single))
            }
        }
        return steps.count > 1 ? steps : nil
    }

    private func check(_ object: Range<Int>, on: Bool) -> Reading? {
        guard !object.isEmpty else { return nil }
        let parts = object.split { tokens.tokens[$0].kind == .comma || isWord($0, ["y", "e", "and"]) }.map { $0.startIndex..<$0.endIndex }
        if parts.count > 1, parts.allSatisfy({ if case .found? = find($0, .toggle) { true } else { false } }) {
            return (parts.map { .check(Target(tokens.text($0)), on: on) }, 0.9)
        }
        return ([.check(Target(tokens.text(object)), on: on)], 0.9)
    }

    private mutating func choose(_ object: Range<Int>) -> Reading? {
        guard !object.isEmpty else { return nil }
        if let i = last(["en", "de", "del", "in", "from"], in: object) {
            let list = withoutArticles(i + 1..<object.upperBound)
            if case .found(let match)? = find(list, .choose), match.kind >= .synonym { return ([.select(option: tokens.text(withoutArticles(object.lowerBound..<i)), from: Target(tokens.text(list)))], 0.95) }
            doubtful = true; needsScreen = context.screen == nil
        }
        let name = tokens.text(object)
        if ElementQuery(name).ordinal != nil { return ([.press(Target(name), .single)], 0.9) }
        return ([.select(option: tokens.text(withoutArticles(object)), from: nil)], 0.85)
    }

    private func send(_ object: Range<Int>) -> Reading? {
        let own: Set<String> = ["", "correo", "mensaje", "email", "mail", "message", "esto", "formulario", "form", "ya", "it"]
        guard own.contains(object.isEmpty ? "" : tokens.folded(withoutArticles(object))) else { return nil }
        return ([.press(Target("Enviar"), .single)], 0.85)
    }

    // MARK: Text

    private static let fieldNames: Set<String> = ["asunto", "subject", "nombre", "name", "titulo", "title", "apellido", "apellidos", "correo", "email", "mensaje", "message", "cuerpo", "buscador", "barra de busqueda", "search bar", "search box", "barra de direcciones", "address bar", "telefono", "phone", "direccion", "address", "ciudad", "city", "comentario", "comment", "para", "destinatario"]
    private enum FieldTest { case yes, no, unknown }
    /// Whether the words name a place to type in, by the window when it is known.
    private func isField(_ range: Range<Int>) -> FieldTest {
        guard !range.isEmpty else { return .no }
        let name = withoutArticles(range)
        if case .found(let match)? = find(range, .edit), match.score > 0.75 { return .yes }
        if case .ambiguous? = find(range, .edit) { return .yes }
        if name.count > 1, let roles = Lexicon.roleWords[word(name.lowerBound)], roles.contains(.textField) { return .yes }
        if context.screen != nil { return .no }
        return Self.fieldNames.contains(tokens.folded(name)) ? .yes : name.count <= 5 ? .unknown : .no
    }

    private mutating func type(_ object: Range<Int>) -> Reading? {
        var object = object
        while let first = object.first, tokens.tokens[first].kind == .comma { object = first + 1..<object.upperBound }
        guard let first = object.first else { return nil }
        if tokens.tokens[first].kind != .quote, isComposition(object) { return nil }
        // "escribe en el asunto: hola".
        if isWord(first, ["en", "in", "into"]) {
            for end in stride(from: min(object.upperBound - 1, first + 6), to: first + 1, by: -1) where tokens.tokens[end - 1].kind == .word && isField(first + 1..<end) == .yes {
                var text = end..<object.upperBound
                while let next = text.first, tokens.tokens[next].kind == .comma { text = next + 1..<text.upperBound }
                if !text.isEmpty { return ([.set(Target(tokens.text(first + 1..<end)), tokens.text(text), enter: false)], 0.95) }
            }
        }
        // "escribe hola en el asunto": the last "en" that names a field.
        for i in object.dropFirst().dropLast().reversed() where isWord(i, ["en", "in", "into", "on"]) {
            switch isField(i + 1..<object.upperBound) {
            case .yes: return ([.set(Target(tokens.text(i + 1..<object.upperBound)), tokens.text(object.lowerBound..<i), enter: false)], 0.95)
            case .unknown: needsScreen = true; doubtful = true
            case .no: doubtful = doubtful || object.upperBound - i <= 6
            }
        }
        return ([.type(tokens.text(object), enter: false)], needsScreen ? 0.8 : 0.95)
    }
    /// "escribe un correo a Ana" asks for a text to be written, not for those words.
    private func isComposition(_ object: Range<Int>) -> Bool {
        let nouns: Set<String> = ["correo", "email", "mail", "mensaje", "carta", "texto", "resumen", "nota", "respuesta", "poema", "parrafo", "informe", "articulo", "lista", "algo", "historia", "ensayo", "message", "letter", "reply", "summary", "note", "paragraph", "poem", "report", "article", "list", "something", "story", "essay", "answer"]
        let name = withoutArticles(object)
        return isWord(name.lowerBound, nouns) && (name.lowerBound > object.lowerBound || ["algo", "something"].contains(word(name.lowerBound)))
    }

    /// "pon hola en el asunto" gives text to a field; "pon la apariencia en oscuro" gives a value to a control.
    private mutating func put(_ object: Range<Int>) -> Reading? {
        guard let i = last(["en", "in", "into", "a", "to"], in: object) else { return nil }
        let left = object.lowerBound..<i, right = i + 1..<object.upperBound
        let field = isField(right)
        if case .found(let match)? = find(left, .any), match.kind >= .synonym, match.node.role != .text, field != .yes || match.node.role == .popUp { return ([.set(Target(tokens.text(left)), tokens.text(right), enter: false)], 0.9) }
        if field == .yes { return ([.set(Target(tokens.text(right)), tokens.text(left), enter: false)], 0.95) }
        needsScreen = context.screen == nil
        return nil
    }

    private func assign(_ object: Range<Int>, by separators: Set<String>, confidence: Double) -> Reading? {
        guard let i = object.dropFirst().dropLast().first(where: { isWord($0, separators) }) else { return nil }
        return ([.set(Target(tokens.text(object.lowerBound..<i)), tokens.text(i + 1..<object.upperBound), enter: false)], confidence)
    }

    /// "en el asunto escribe hola", "in the subject type hello".
    private func fieldFirst(_ clause: Range<Int>) -> Reading? {
        guard clause.count > 3, isWord(clause.lowerBound, ["en", "in"]) else { return nil }
        for i in clause.dropFirst(2) {
            guard let length = tokens.longest(in: Lexicon.verbs, at: i, upTo: clause.upperBound), let verb = Lexicon.verbs[tokens.folded(i..<i + length)], verb == "type" || verb == "put", i + length < clause.upperBound else { continue }
            return ([.set(Target(tokens.text(clause.lowerBound + 1..<i)), tokens.text(i + length..<clause.upperBound), enter: false)], 0.95)
        }
        return nil
    }

    // MARK: Searching, creating and waiting

    private mutating func search(_ object: Range<Int>) -> Reading? {
        guard !object.isEmpty else { return nil }
        if let i = last(["en", "in", "on"], in: object) {
            let query = tokens.text(object.lowerBound..<i), place = i + 1..<object.upperBound, name = tokens.text(withoutArticles(place))
            if ["pagina", "page", "documento", "document"].contains(tokens.folded(withoutArticles(place))), let find = KeyChord(parsing: "cmd+f") { return ([.key(find, times: 1), .type(query, enter: false)], 0.95) }
            if let url = Places.search(query, on: tokens.text(place)) ?? Places.search(query, on: name), Places.app(name, among: context.apps) == nil || ["google", "youtube", "internet", "web"].contains(tokens.folded(withoutArticles(place))) { return ([.openURL(url)], 1) }
            if let app = Places.app(name, among: context.apps) { return (Places.browsers.contains(app.app.bundleID) ? web(query) : [.openApp(app.app.name), .search(query)], app.exact ? 0.95 : 0.8) }
        }
        let query = tokens.text(object)
        guard let front = context.front, !Places.browsers.contains(front.bundleID) else { return (web(query), context.front == nil ? 0.8 : 0.95) }
        // "busca el correo de Ana" describes something to find, not the words to look for.
        let name = withoutArticles(object)
        if name.lowerBound > object.lowerBound, Lexicon.roleWords[word(name.lowerBound)] != nil { return nil }
        return ([.search(query)], 0.9)
    }
    private func web(_ query: String) -> [FlowStep] { Places.search(query, on: "google").map { [.openURL($0)] } ?? [] }

    /// New things with their usual shortcut: "crea una nota que diga comprar pan".
    private func create(_ object: Range<Int>) -> Reading? {
        var words = object
        while words.count > 1, Lexicon.articles.contains(word(words.lowerBound)) || isWord(words.lowerBound, ["nuevo", "nueva", "new"]) { words = words.lowerBound + 1..<words.upperBound }
        guard let first = words.first, tokens.tokens[first].kind == .word else { return nil }
        let kinds: [String: (bundle: String, keys: String)] = ["nota": ("com.apple.Notes", "cmd+n"), "note": ("com.apple.Notes", "cmd+n"), "correo": ("com.apple.mail", "cmd+n"), "email": ("com.apple.mail", "cmd+n"), "mail": ("com.apple.mail", "cmd+n"),
                                                                "evento": ("com.apple.iCal", "cmd+n"), "event": ("com.apple.iCal", "cmd+n"), "recordatorio": ("com.apple.reminders", "cmd+n"), "reminder": ("com.apple.reminders", "cmd+n"),
                                                                "carpeta": ("com.apple.finder", "cmd+shift+n"), "folder": ("com.apple.finder", "cmd+shift+n"), "documento": ("", "cmd+n"), "document": ("", "cmd+n")]
        guard let kind = kinds[word(first)], let chord = KeyChord(parsing: kind.keys) else { return nil }
        var steps: [FlowStep] = [], rest = first + 1..<words.upperBound
        while let next = rest.first, isWord(next, ["nuevo", "nueva"]) { rest = next + 1..<rest.upperBound }
        if !kind.bundle.isEmpty, front != kind.bundle {
            guard let app = context.apps.first(where: { $0.bundleID == kind.bundle }) else { return nil }
            steps.append(.openApp(app.name))
        }
        steps.append(.key(chord, times: 1))
        if rest.isEmpty { return (steps, 0.95) }
        for phrase in [["que", "diga"], ["que", "ponga"], ["con", "el", "texto"], ["that", "says"], ["saying"], ["with", "the", "text"]] where rest.count > phrase.count && phrase.indices.allSatisfy({ word(rest.lowerBound + $0) == phrase[$0] }) {
            var text = rest.lowerBound + phrase.count..<rest.upperBound
            while text.count > 1, tokens.tokens[text.lowerBound].kind == .comma { text = text.lowerBound + 1..<text.upperBound }
            return ["nota", "note"].contains(word(first)) ? (steps + [.type(tokens.text(text), enter: false)], 0.95) : nil
        }
        return nil
    }
    /// The app in front once the previous steps have run.
    private var front: String? {
        for case .openApp(let name) in previous.reversed() { return Places.app(name, among: context.apps)?.app.bundleID }
        return context.front?.bundleID
    }

    private func wait(_ object: Range<Int>) -> Reading? {
        let text = tokens.folded(object)
        if ["", "que cargue", "a que cargue", "a que termine", "a que cargue la pagina", "a que termine de cargar", "until it loads", "for it to load", "for the page to load", "for the page"].contains(text) { return ([.wait(.settled)], 1) }
        if ["un momento", "un segundo", "un poco", "a second", "a moment"].contains(text) { return ([.wait(.time(milliseconds: 1000))], 1) }
        if object.count == 2 || object.count == 3 && isWord(object.lowerBound, ["for", "unos", "durante"]), let count = Int(word(object.upperBound - 2)) ?? Lexicon.numbers[word(object.upperBound - 2)] {
            let units = ["segundo": 1000, "segundos": 1000, "second": 1000, "seconds": 1000, "minuto": 60_000, "minutos": 60_000, "minute": 60_000, "minutes": 60_000]
            guard let unit = units[word(object.upperBound - 1)], (1...300_000).contains(count * unit) else { return nil }
            return ([.wait(.time(milliseconds: count * unit))], 1)
        }
        for (phrase, gone) in [(["a", "que", "aparezca"], false), (["a", "que", "salga"], false), (["hasta", "que", "aparezca"], false), (["a", "que", "desaparezca"], true), (["until"], false)] where object.count > phrase.count && phrase.indices.allSatisfy({ word(object.lowerBound + $0) == phrase[$0] }) {
            var name = object.lowerBound + phrase.count..<object.upperBound
            if phrase == ["until"] { guard isWord(name.upperBound - 1, ["appears"]), name.count > 1 else { return nil }; name = name.lowerBound..<name.upperBound - 1 }
            let said = tokens.text(withoutArticles(name))
            return ([.wait(gone ? .disappears(said) : .appears(said))], 0.95)
        }
        return nil
    }
}
