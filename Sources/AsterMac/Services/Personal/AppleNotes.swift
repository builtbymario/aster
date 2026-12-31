import AsterKit
import Foundation

struct Note: Sendable, Hashable {
    var id: String
    var title: String
    var modified: Date?
    var text = ""
}
protocol NoteService: Sendable {
    func search(_ text: String) async throws -> [Note]
    func read(_ id: String) async throws -> Note
    func create(title: String, body: String) async throws -> String
}

/// Apple Notes through AppleScript.
struct AppleNotes: NoteService {
    var scripts: any ScriptRunning = AppleScriptRunner()
    private static let app = "Notas"
    static let mostResults = 30, longestBody = 100_000

    func search(_ text: String) async throws -> [Note] {
        let rows = AppleScript.rows(try await scripts.run(Self.searchScript(text), app: Self.app, timeout: .seconds(90)), fields: 3)
        return rows.map { Note(id: $0[0], title: $0[1], modified: AppleScript.date($0[2])) }.sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
    }
    func read(_ id: String) async throws -> Note {
        guard let row = AppleScript.rows(try await scripts.run(Self.readScript(id), app: Self.app, timeout: .seconds(60)), fields: 4).first else { throw AsterError(.invalidResponse, L("Notas ha devuelto una nota que no se puede leer.")) }
        return Note(id: row[0], title: row[1], modified: AppleScript.date(row[2]), text: row[3])
    }
    func create(title: String, body: String) async throws -> String {
        guard body.count <= Self.longestBody else { throw AsterError(.invalidInput, L("La nota es demasiado larga.")) }
        return try await scripts.run(Self.createScript(title: title, body: body), app: Self.app, timeout: .seconds(60))
    }

    static func searchScript(_ text: String) -> String {
        let query = AppleScript.literal(text)
        return """
        set output to ""
        tell application "Notes"
            with timeout of 80 seconds
                set found to \(text.isEmpty ? "notes" : "(notes whose name contains \(query) or plaintext contains \(query))")
                set total to count of found
                if total > \(mostResults) then set total to \(mostResults)
                repeat with i from 1 to total
                    set n to item i of found
                    set output to output & \(AppleScript.row("(id of n)", "my clean(name of n)", "my stamp(modification date of n)"))
                end repeat
            end timeout
        end tell
        return output
        """
    }
    static func readScript(_ id: String) -> String {
        """
        tell application "Notes"
            set n to note id \(AppleScript.literal(id))
            return \(AppleScript.row("(id of n)", "my clean(name of n)", "my stamp(modification date of n)", "my clean(plaintext of n)"))
        end tell
        """
    }
    static func createScript(title: String, body: String) -> String {
        """
        tell application "Notes"
            set n to make new note at default folder of default account with properties {body:\(AppleScript.literal(html(title: title, body: body)))}
            return id of n
        end tell
        """
    }
    /// Notes takes HTML; the first line becomes the title of the note.
    static func html(title: String, body: String) -> String {
        "<h1>\(escaped(title.brief(200)))</h1>" + body.components(separatedBy: .newlines).map { $0.isEmpty ? "<div><br></div>" : "<div>\(escaped($0))</div>" }.joined()
    }
    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
}
