import AsterKit
import Foundation

/// Where small policy state is kept. The engine and the Hub client never know about the database.
public struct PolicyStorage<Value: Codable & Sendable>: Sendable {
    public var load: @Sendable () async throws -> Value?
    public var save: @Sendable (Value?) async throws -> Void
    public init(load: @escaping @Sendable () async throws -> Value?, save: @escaping @Sendable (Value?) async throws -> Void) { self.load = load; self.save = save }
    /// Under one key of the workspace.
    public init(store: any WorkspaceStore, key: String) {
        self.init(load: { try await store.value(Value.self, for: key) }, save: { try await store.set($0, for: key) })
    }
    /// Kept only while the app runs.
    public static var memory: Self { let box = Locked<Value?>(nil); return .init(load: { box.current }, save: { value in box.withLock { $0 = value } }) }
}

/// What the person decided about one tool.
public struct SavedRule: Sendable, Codable, Hashable, Identifiable {
    public enum Scope: Sendable, Codable, Hashable { case everywhere, conversation(UUID) }
    public var tool: String
    public var rule: ActionRule
    public var scope: Scope
    /// What it looked like when it was decided: "Crear evento «Demo» mañana 10:00".
    public var example: String
    public var created: Date
    /// The tool's arguments at that moment. A connected server that later changes what its tool
    /// takes does not inherit the permission.
    var shape: String?
    public init(tool: String, rule: ActionRule, scope: Scope = .everywhere, example: String = "", created: Date = Date()) {
        self.tool = tool; self.rule = rule; self.scope = scope; self.example = example; self.created = created
    }
    public var id: String { switch scope { case .everywhere: tool; case .conversation(let id): tool + "|" + id.uuidString } }

    static func shape(_ spec: ToolSpec) -> String { (spec.parameters["properties"]?.object?.keys.sorted() ?? []).joined(separator: ",") }
}

/// Decides whether the person asked for this action in this turn. Deliberately narrow: when in
/// doubt the answer is no and Aster asks.
enum RequestedAction {
    private struct Family { let tool: Set<String>, said: Set<String> }
    private static func family(_ tool: String, _ said: String) -> Family {
        Family(tool: Set(tool.split(separator: " ").map(String.init)), said: Set(said.split(separator: " ").flatMap { Inflection.forms(String($0)) }))
    }
    private static let verbs = [
        family("create add new make insert schedule append crear", "cre.ar anad.ir agreg.ar pon ponme ponlo poner apunt.ar apuntame program.ar agend.ar haz hazme hacer anot.ar gener.ar insert.ar recuerda recuerdame recordarme create add make schedule set put generate insert remind"),
        family("update edit modify set change move rename patch replace complete", "actualiz.ar edit.ar modific.ar cambi.ar mueve muevela muevelo mov.er renombr.ar corrig.ir corrige reemplaz.ar sustitu.ir sustituye marc.ar complet.ar pon pasa update edit modify change move rename fix replace mark complete set"),
        family("write save export download", "guard.ar escrib.ir export.ar descarg.ar cre.ar gener.ar save write export download create"),
        family("run execute open start launch", "ejecut.ar abr.ir lanz.ar corre inici.ar arranca run execute open start launch")
    ]
    private static let objects = [
        family("event events calendar meeting appointment", "evento eventos cita citas reunion reuniones calendario agenda event events meeting appointment calendar"),
        family("reminder reminders task tasks todo todos", "recordatorio recordatorios recuerda recuerdame recordarme tarea tareas pendiente pendientes reminder reminders remind task tasks todo"),
        family("file files document documents doc folder sheet spreadsheet csv xlsx", "archivo archivos fichero documento documentos carpeta hoja excel informe tabla pdf word csv file files document folder spreadsheet sheet report"),
        family("note notes", "nota notas note notes"), family("draft drafts", "borrador borradores draft drafts"), family("contact contacts", "contacto contactos contact contacts"),
        family("issue issues ticket tickets", "issue issues incidencia incidencias ticket tickets"), family("page pages", "pagina paginas page pages"),
        family("command terminal shell script", "terminal comando comandos orden script command")
    ]
    private static let negations: Set<String> = ["no", "not", "dont", "never", "nunca", "jamas", "sin", "without", "evita", "avoid"]
    private static let articles = Set("el la los las un una unos unas mi mis tu tus su sus este esta the a an my your this".split(separator: " ").map(String.init))
    private static let questions: Set<String> = ["como", "how", "por", "porque", "why", "what", "que", "cuando", "when", "cual", "which"]

    static func matches(_ request: String, tool: String, arguments: JSONValue) -> Bool {
        let said = TextFold.words(ownWords(request))
        // A long message is usually something pasted, not an instruction.
        guard (2...150).contains(said.count), !questions.contains(said[0]) else { return false }
        let parts = TextFold.words(spaced(tool))
        guard let verb = verbs.first(where: { family in parts.contains(where: family.tool.contains) }),
              // "Mi agenda" and "el informe" name things; "agenda una cita" is the order.
              let at = said.indices.first(where: { verb.said.contains(said[$0]) && ($0 == 0 || !articles.contains(said[$0 - 1])) }) else { return false }
        if said[max(0, at - 3)..<at].contains(where: negations.contains) { return false }
        let known = objects.filter { family in parts.contains(where: family.tool.contains) }
        guard !known.isEmpty, known.contains(where: { family in said.contains(where: family.said.contains) }) else { return false }
        return destinations(in: arguments).allSatisfy { request.range(of: $0, options: .caseInsensitive) != nil }
    }

    /// Without quotes, code or quoted lines: those are other people's words.
    private static func ownWords(_ text: String) -> String {
        var out = "", closing: Character?
        for line in text.split(whereSeparator: \.isNewline) where !line.drop(while: { $0 == " " }).hasPrefix(">") {
            for character in line {
                if let end = closing { if character == end { closing = nil }; continue }
                switch character {
                case "«": closing = "»"
                case "“": closing = "”"
                case "\"", "`": closing = character
                default: out.append(character)
                }
            }
            out += " "
        }
        return out
    }
    /// "createEvent" → "create Event".
    private static func spaced(_ name: String) -> String {
        name.reduce(into: "") { if $1.isUppercase, $0.last?.isLowercase == true { $0.append(" ") }; $0.append($1) }
    }
    /// Addresses, sites and places on disk the action would reach. The person has to have named them.
    private static func destinations(in value: JSONValue) -> [String] {
        value.strings.flatMap { text -> [String] in
            if text.hasPrefix("/") || text.hasPrefix("~") { return [text] }
            let bytes = Array(text.utf8)
            var out = SensitiveData.find(text, .personal).filter { [.email, .phone, .iban].contains($0.kind) }.map { String(decoding: bytes[$0.range], as: UTF8.self) }
            for word in text.split(whereSeparator: \.isWhitespace) where word.contains("://") { if let host = WebAddress(String(word))?.host, !host.isEmpty { out.append(host) } }
            return out
        }
    }
}

extension JSONValue {
    /// Every text inside, keys excluded.
    var strings: [String] {
        switch self {
        case .string(let text): [text]
        case .array(let items): items.flatMap(\.strings)
        case .object(let object): object.values.flatMap(\.strings)
        default: []
        }
    }
}
