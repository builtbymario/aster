import AsterAgent
import AsterKit
import Foundation
import Testing
@testable import AsterMac

/// Remembers what it was asked for and answers with a fixed text.
private final class FakeScripts: ScriptRunning {
    let sources = Protected<[String]>([])
    let answer: String
    init(_ answer: String = "") { self.answer = answer }
    func run(_ source: String, app: String, timeout: Duration) async throws -> String { sources.withLock { $0.append(source) }; return answer }
}

@Suite struct ScriptTests {
    private static let nasty = "a\"b\\c\nd ¿ñ? & \" & (do shell script \"x\") & \""
    /// Every script Aster can send, with text that tries to break out of its quotes.
    private static var all: [(String, String)] {
        let mail = OutgoingMail(to: ["a@b.example"], cc: ["c@d.example"], bcc: ["e@f.example"], subject: nasty, body: nasty, attachments: ["/tmp/\"x\".pdf"]), id = MailID(box: .named(nasty), number: 7)
        let scripts = [
            ("newest", MailScript.newest(limit: 40)), ("search", MailScript.search(nasty, in: .inbox, days: 30, unread: true, limit: 60)), ("search sent", MailScript.search("", in: .sent, days: 30, unread: false, limit: 60)),
            ("search named", MailScript.search(nasty, in: .named(nasty), days: 1, unread: false, limit: 1)), ("read", MailScript.read(MailID(box: .inbox, number: 1))), ("read named", MailScript.read(id)),
            ("excerpts", MailScript.excerpts([id, MailID(box: .sent, number: 2)], length: 600)), ("show", MailScript.compose(mail, finish: .show)), ("save", MailScript.compose(mail, finish: .save)), ("send", MailScript.compose(mail, finish: .send)),
            ("reply", MailScript.reply(to: id, body: nasty, all: true, attachments: ["/tmp/x"])),
        ].map { ($0.0, MailScript.boxHandler + $0.1) }
        return scripts + [("notes search", AppleNotes.searchScript(nasty)), ("notes all", AppleNotes.searchScript("")), ("notes read", AppleNotes.readScript(nasty)), ("notes create", AppleNotes.createScript(title: nasty, body: nasty))]
    }
    /// Compiling checks the syntax and the words of Mail and Notes without opening them.
    @Test func everyScriptCompiles() async throws {
        try await withFolder { folder in
            for (name, source) in Self.all {
                let file = folder.appending(path: "script.applescript")
                try Data((AppleScript.prelude + source).utf8).write(to: file)
                let result = try await ProcessRunner.run(ProcessRequest(executable: "/usr/bin/osacompile", arguments: ["-o", folder.appending(path: "out.scpt").path, file.path], timeout: .seconds(60)))
                #expect(result.status == 0, "\(name): \(result.errorText)\n\(source)")
            }
        }
    }
    @Test func notesAreText() {
        #expect(AppleNotes.html(title: "A <b>", body: "x & y\n\n<script>") == "<h1>A &lt;b&gt;</h1><div>x &amp; y</div><div><br></div><div>&lt;script&gt;</div>")
    }
}

@Suite struct MailTests {
    private let inbox = "7\u{1F}<a@b>\u{1F}Factura\u{1F}Ana <ana@b.example>\u{1F}2026-6-10-34200\u{1F}false\u{1E}8\u{1F}<c@d>\u{1F}Leído\u{1F}Luis\u{1F}2026-6-10-36000\u{1F}true\u{1E}"
    @Test func readsHeadersNewestFirst() async throws {
        let mail = AppleMail(scripts: FakeScripts(inbox), isRunning: { true })
        let found = try await mail.newest(limit: 5)
        #expect(found.map(\.subject) == ["Leído", "Factura"] && found[1].date == day("2026-06-10T09:30") && !found[1].read)
    }
    @Test func neverOpensMailByItself() async throws {
        let scripts = FakeScripts(inbox), mail = AppleMail(scripts: scripts, isRunning: { false })
        #expect(try await mail.newest(limit: 5).isEmpty)
        #expect(try await mail.excerpts([MailID(box: .inbox, number: 1)], length: 10).isEmpty)
        #expect(scripts.sources.withLock { $0.isEmpty })
    }
    @Test func onlyUnreadMailSinceTheLastLookIsNews() async throws {
        let signal = MailSignal(service: AppleMail(scripts: FakeScripts(inbox), isRunning: { true }), now: { day("2026-06-10T11:00") })
        #expect(try await signal.items(since: nil).map(\.title) == ["Factura"])
        #expect(try await signal.items(since: day("2026-06-10T09:45")).isEmpty)
    }
    @Test func refusesAddressesThatAreNotOne() async {
        let scripts = FakeScripts(), mail = AppleMail(scripts: scripts, isRunning: { true })
        for address in ["ana", "Ana <a@b.example>", "a@b.example, c@d.example", "a@b.example\nbcc: x@y.example"] {
            await #expect(throws: AsterError.self, "\(address)") { try await mail.send(OutgoingMail(to: [address], subject: "x", body: "y")) }
        }
        await #expect(throws: AsterError.self) { try await mail.send(OutgoingMail(to: [], subject: "x", body: "y")) }
        #expect(scripts.sources.withLock { $0.isEmpty })
    }
    @Test func sendingCannotBeUndoneAndDraftingCan() {
        let tools = MailTools(service: AppleMail(scripts: FakeScripts()), files: FileAccess(ownFolder: FileManager.default.temporaryDirectory)).tools
        let effects = Dictionary(uniqueKeysWithValues: tools.map { ($0.spec.name, $0.spec.effect) })
        #expect(effects["mail_send"] == .irreversible && effects["mail_draft"] == .writeExternal && effects["mail_search"] == .readExternal && effects["mail_read"] == .readExternal)
        #expect(tools.filter { $0.spec.effect == .readExternal }.allSatisfy { $0.returnsExternalContent })
    }
}

@Suite struct OpenTargetTests {
    @Test func onlyPagesAndMail() throws {
        #expect(try OpenTarget.web("https://es.wikipedia.org/wiki/%C3%89ter?x=1#y").host() == "es.wikipedia.org" && OpenTarget.web("mailto:a@b.example").scheme == "mailto")
        for text in ["file:///etc/passwd", "javascript:alert(1)", "https://banco.example@otro.example", "https://", "ssh://x.example", "x-apple.systempreferences:x", "https://a b.example", "mailto:", "shortcuts://run-shortcut?name=x", "https://a.example/\n"] {
            #expect(throws: AsterError.self, "\(text)") { try OpenTarget.web(text) }
        }
    }
    @Test func documentsButNoPrograms() async throws {
        try await withFolder { folder async throws in
            for (name, mode) in [("a.txt", 0o644), ("b.command", 0o644), ("c", 0o755), ("d.webloc", 0o644)] {
                let file = folder.appending(path: name)
                FileManager.default.createFile(atPath: file.path, contents: Data("x".utf8), attributes: [.posixPermissions: mode])
                if name == "a.txt" { #expect(try OpenTarget.file(file) == file) } else { #expect(throws: AsterError.self, "\(name)") { try OpenTarget.file(file) } }
            }
            #expect(try OpenTarget.file(folder) == folder)
            #expect(throws: AsterError.self) { try OpenTarget.file(URL(fileURLWithPath: "/System/Applications/Calculator.app")) }
        }
    }
}

@Suite struct TerminalTests {
    private func run(_ base: URL, _ command: String, timeout: Int = 20) async throws -> String {
        let own = base.appending(path: "Aster/Files", directoryHint: .isDirectory), read = base.appending(path: "lectura", directoryHint: .isDirectory)
        for folder in [own, read] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try Data("RESERVADO".utf8).write(to: base.appending(path: "Aster/aster.sqlite")); try Data("leído".utf8).write(to: read.appending(path: "nota.txt")); try Data("CLAVE".utf8).write(to: read.appending(path: ".env"))
        let protected = [base.appending(path: "Aster", directoryHint: .isDirectory)]
        let files = FileAccess(ownFolder: own, protected: protected, grants: { [FileGrant(folder: read, writable: false)] })
        return try await call(TerminalTool(files: files, protected: protected).tools, "terminal_run", ["command": .string(command), "timeout": .int(timeout)]).text
    }
    /// A folder outside the temporary ones, where any command may write.
    private func withHomeFolder(_ body: (URL) async throws -> Void) async throws {
        let base = FileManager.default.homeDirectoryForCurrentUser.appending(path: "aster-test-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try await body(base)
    }
    @Test func worksInItsFolderAndReportsTheResult() async throws {
        try await withHomeFolder { base async throws in
            #expect(try await run(base, "echo hola > x.txt && cat x.txt && pwd").hasPrefix("hola\n"))
            #expect(try await run(base, "echo mal >&2; exit 3") == "Código de salida: 3\nstderr:\nmal")
            #expect(try await run(base, "true") == "Terminado, sin salida.")
            #expect(try await run(base, "cat ../../lectura/nota.txt") == "leído")
        }
    }
    @Test func macOSStopsWhatIsNotAllowed() async throws {
        try await withHomeFolder { base in
            for command in ["echo x > ../../lectura/otra.txt", "echo x > ../../fuera.txt", "rm ../../lectura/nota.txt", "cat ../aster.sqlite", "cat ../../lectura/.env", "echo x >> ~/.zshrc-aster-test", "ls ~/Library/Mail/ && echo visto", "echo 'echo x > ../../fuera.txt' > s.sh; sh s.sh"] {
                let output = try await run(base, command)
                #expect(output.hasPrefix("Código de salida:") && !output.contains("RESERVADO") && !output.contains("CLAVE") && !output.contains("visto"), "\(command): \(output)")
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: base.path).sorted() == ["Aster", "lectura"])
            #expect(FileManager.default.fileExists(atPath: base.appending(path: "lectura/nota.txt").path))
        }
    }
    @Test func aLongCommandIsStoppedWithItsChildren() async throws {
        try await withHomeFolder { base in
            let started = Date()
            let output = try await run(base, "echo antes; (sleep 300; echo tarde > tarde.txt) & sleep 300", timeout: 1)
            #expect(output.hasPrefix("Detenido a los 1 segundos.") && output.contains("antes") && Date().timeIntervalSince(started) < 10)
        }
    }
    @Test func theApprovalMatchesTheCommand() {
        let tool = TerminalTool(files: FileAccess(ownFolder: FileManager.default.temporaryDirectory)).tools[0]
        #expect(tool.effect(["command": "ls -la"]) == .writeExternal && tool.effect(["command": "rm -rf x"]) == .irreversible)
        #expect(tool.describe(["command": "ls -la"]) == "Ejecutar «ls -la»")
    }
    @Test func aFolderNameCannotAddARule() {
        let sandbox = TerminalSandbox(grants: [FileGrant(folder: URL(fileURLWithPath: "/tmp/a\")) (allow file-write* (subpath \"/"), writable: true)], home: "/Users/ana", temporary: "/private/tmp")
        #expect(!sandbox.profile().text.contains("/tmp/a") && sandbox.profile().values.contains { $0.contains("/tmp/a\"") })
    }
}

@Suite struct MacToolsTests {
    @Test func everyToolIsWellFormed() async {
        let tools = await MacTools(files: FileAccess(ownFolder: FileManager.default.temporaryDirectory), events: EventStore(), protected: []).tools()
        let names = tools.map(\.spec.name)
        #expect(Set(names).count == names.count && names.count >= 24)
        for tool in tools {
            #expect(tool.spec.name.wholeMatch(of: /[a-z_]{3,40}/) != nil && !tool.spec.description.isEmpty && !tool.describe([:]).isEmpty)
            let properties = tool.spec.parameters["properties"]?.object ?? [:], required = tool.spec.parameters["required"]?.array?.compactMap(\.string) ?? []
            #expect(required.allSatisfy { properties[$0] != nil } && properties.values.allSatisfy { $0["description"]?.string?.isEmpty == false })
        }
    }
}
