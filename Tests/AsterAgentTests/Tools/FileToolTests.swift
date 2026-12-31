@testable import AsterAgent
import AsterKit
import Foundation
import Testing

@Suite struct FileToolTests {
    private func code(_ body: () async throws -> Void) async -> AsterError.Code? {
        do { try await body(); return nil } catch { return (error as? AsterError)?.code }
    }

    @Test func pathsCannotLeaveTheGrantedFolders() async throws {
        let box = try ToolSandbox(); defer { box.remove() }
        let access = box.access(), manager = FileManager.default
        try box.put("secreto", "fuera.txt"); try box.put("base", "Aster/aster.sqlite"); try box.put("clave", "Documentos/.ssh/id_rsa"); try box.put("X=1", "Documentos/.env")
        try manager.createSymbolicLink(at: box.granted.appendingPathComponent("enlace"), withDestinationURL: box.root)
        try manager.createSymbolicLink(at: box.granted.appendingPathComponent("roto"), withDestinationURL: box.root.appendingPathComponent("nuevo.txt"))
        let base = box.granted.path
        #expect(await code { _ = try await access.read(base + "/../fuera.txt") } == .invalidInput)
        #expect(await code { _ = try await access.read("../../fuera.txt") } == .invalidInput)
        #expect(await code { _ = try await access.read(base + "/enlace/fuera.txt") } == .permissionMissing)
        #expect(await code { _ = try await access.write(Data(), to: base + "/enlace/x.txt", overwrite: true) } == .permissionMissing)
        #expect(await code { _ = try await access.write(Data(), to: base + "/roto", overwrite: true) } == .invalidInput)
        #expect(await code { _ = try await access.read(base + "/.ssh/id_rsa") } == .permissionMissing)
        #expect(await code { _ = try await access.read(base + "/.env") } == .permissionMissing)
        #expect(await code { _ = try await access.read(box.root.path + "/Aster/aster.sqlite") } == .permissionMissing)
        #expect(await code { _ = try await access.read("/etc/passwd") } == .permissionMissing)
        // A folder whose name starts like a granted one is another folder.
        #expect(await code { _ = try await access.read(base + "2/a.txt") } == .permissionMissing)
        #expect(!manager.fileExists(atPath: box.root.appendingPathComponent("nuevo.txt").path))
    }
    @Test func aGrantOverAsterDataDoesNotOpenIt() async throws {
        let box = try ToolSandbox(); defer { box.remove() }
        try box.put("base", "Aster/aster.sqlite")
        let root = box.root
        let access = FileAccess(ownFolder: box.own, protected: [root.appendingPathComponent("Aster")]) { [FileGrant(folder: root, writable: true)] }
        #expect(await code { _ = try await access.read(root.path + "/Aster/aster.sqlite") } == .permissionMissing)
        #expect(await code { _ = try await access.write(Data("a".utf8), to: "nota.txt", overwrite: false) } == nil)
    }
    @Test func writingIsLimitedToWritableFolders() async throws {
        let box = try ToolSandbox(); defer { box.remove() }
        let access = box.access(writable: false)
        try box.put("a", "Documentos/a.txt")
        #expect(try await access.read(box.granted.path + "/a.txt").data == Data("a".utf8))
        #expect(await code { _ = try await access.write(Data(), to: box.granted.path + "/b.txt", overwrite: false) } == .permissionMissing)
        #expect(await code { _ = try await access.move(box.granted.path + "/a.txt", to: "a.txt") } == .permissionMissing)
        #expect(await access.grantedFolders().map(\.writable) == [true, false])
    }
    @Test func replacingAFileKeepsTheOldVersion() async throws {
        let box = try ToolSandbox(); defer { box.remove() }
        let tools = FileTools(access: box.access()).tools
        _ = try await tools.run("write_file", ["path": "notas/a.md", "content": "uno"])
        #expect(await code { _ = try await tools.run("write_file", ["path": "notas/a.md", "content": "dos"]) } == .invalidInput)
        for index in 0..<13 { _ = try await tools.run("write_file", ["path": "notas/a.md", "content": .string("v\(index)"), "overwrite": true]) }
        #expect(box.text("Aster/Files/notas/a.md") == "v12")
        let folder = box.own.appendingPathComponent(".versions"), kept = try FileManager.default.subpathsOfDirectory(atPath: folder.path).filter { $0.hasSuffix("a.md") }
        #expect(kept.count == 10)
    }
    @Test func editsNeedOneExactPlace() async throws {
        let box = try ToolSandbox(); defer { box.remove() }
        let tools = FileTools(access: box.access()).tools
        try box.put("a\nb\na\n", "Aster/Files/x.txt")
        #expect(await code { _ = try await tools.run("edit_file", ["path": "x.txt", "old_text": "a", "new_text": "c"]) } == .invalidInput)
        #expect(await code { _ = try await tools.run("edit_file", ["path": "x.txt", "old_text": "z", "new_text": "c"]) } == .invalidInput)
        _ = try await tools.run("edit_file", ["path": "x.txt", "old_text": "b\na", "new_text": "$1"])
        #expect(box.text("Aster/Files/x.txt") == "a\n$1\n")
        _ = try await tools.run("edit_file", ["path": "x.txt", "old_text": "\n", "new_text": "", "all": true])
        #expect(box.text("Aster/Files/x.txt") == "a$1")
    }
    @Test func movingNeverReplaces() async throws {
        let box = try ToolSandbox(); defer { box.remove() }
        let tools = FileTools(access: box.access()).tools, base = box.granted.path
        try box.put("a", "Documentos/a.txt"); try box.put("b", "Documentos/otra/a.txt")
        #expect(await code { _ = try await tools.run("move_file", ["from": .string(base + "/a.txt"), "to": .string(base + "/otra")]) } == .invalidInput)
        #expect(await code { _ = try await tools.run("move_file", ["from": .string(base), "to": "x"]) } == .invalidInput)
        _ = try await tools.run("move_file", ["from": .string(base + "/a.txt"), "to": .string(base + "/nueva/c.txt")])
        #expect(box.text("Documentos/nueva/c.txt") == "a" && box.text("Documentos/otra/a.txt") == "b")
    }
    @Test func effectsSayWhereAWriteLands() async throws {
        let box = try ToolSandbox(); defer { box.remove() }
        let write = try #require(FileTools(access: box.access()).tools.first { $0.spec.name == "write_file" })
        #expect(write.effect(["path": "a.md"]) == .writeLocal)
        #expect(write.effect(["path": .string(box.granted.path + "/a.md")]) == .writeExternal)
        #expect(write.effect(["path": "../x"]) == .writeExternal)
    }
    @Test func findsAndSearches() async throws {
        let box = try ToolSandbox(); defer { box.remove() }
        let tools = FileTools(access: box.access()).tools
        try box.put("línea uno\nel PRESUPUESTO sube\n", "Documentos/informe.md"); try box.put(Data([0, 1, 2]), "Documentos/bin.dat"); try box.put("presupuesto", "Documentos/node_modules/x.js")
        #expect(try await tools.run("find_files", ["name": "*.MD"]).text.contains("informe.md"))
        #expect(try await tools.run("find_files", ["name": "inform*x"]).text == L("No hay archivos con ese nombre."))
        let found = try await tools.run("search_files", ["text": "presupuesto"]).text
        #expect(found.contains("2: el PRESUPUESTO sube") && !found.contains("node_modules"))
        #expect(try await tools.run("list_files", [:]).text.contains(L(" (carpeta de Aster)")))
    }
    @Test func readsByParts() async throws {
        let box = try ToolSandbox(); defer { box.remove() }
        let tools = FileTools(access: box.access(), readers: ["pdf": { _ in "texto del pdf" }]).tools
        try box.put((1...50).map { "l\($0)" }.joined(separator: "\n"), "Aster/Files/l.txt")
        try box.put(Data("ma\u{f1}ana".unicodeScalars.map { UInt8($0.value) }), "Aster/Files/latin.txt"); try box.put("%PDF", "Aster/Files/a.pdf"); try box.put(ToolFixtures.data(ToolFixtures.document), "Aster/Files/a.docx")
        let page = try await tools.run("read_file", ["path": "l.txt", "start_line": 49, "lines": 1]).text
        #expect(page.hasPrefix("l49\n\n[") && page.contains("start_line: 50"))
        #expect(try await tools.run("read_file", ["path": "latin.txt"]).text == "mañana")
        #expect(try await tools.run("read_file", ["path": "a.pdf"]).text == "texto del pdf")
        #expect(try await tools.run("read_file", ["path": "a.docx"]).text.contains("Se aprueba"))
        #expect(await code { _ = try await tools.run("read_file", ["path": "."]) } == .invalidInput)
    }
    @Test func spreadsheetToolsWorkTogether() async throws {
        let box = try ToolSandbox(); defer { box.remove() }
        let tools = SpreadsheetTools(access: box.access()).tools
        let sheet: JSONValue = ["name": "Ventas", "columns": [["title": "Zona"], ["title": "Importe", "format": "currency", "total": "sum"]], "rows": [["Norte", 1.1], ["Sur", 2.2], ["Norte", 3]]]
        _ = try await tools.run("write_spreadsheet", ["path": "v.xlsx", "sheets": [sheet]])
        let read = try await tools.run("read_table", ["path": "v.xlsx", "formulas": true]).text
        #expect(read.contains("Importe (número)") && read.contains("B5: =SUM(B2:B4)"))
        let answer = try await tools.run("query_table", ["path": "v.xlsx", "filters": [["column": "Zona", "op": "eq", "value": "norte"]], "aggregates": [["function": "sum", "column": "Importe", "name": "Total"]]]).text
        #expect(answer.contains("| 4.1 |"))
        _ = try await tools.run("write_spreadsheet", ["path": "v.csv", "separator": ";", "sheets": [["name": "x", "columns": [["title": "A"]], "rows": [[1.5], ["=2"]]]]])
        #expect(try box.own.appendingPathComponent("v.csv").withData { Array($0.prefix(3)) } == [0xef, 0xbb, 0xbf])
        #expect(await code { _ = try await tools.run("write_spreadsheet", ["path": "v.pdf", "sheets": [sheet]]) } == .invalidInput)
        #expect(await code { _ = try await tools.run("query_table", ["path": "v.xlsx", "sheet": "Otra"]) } == .invalidInput)
    }
    @Test func documentsUseTheExportersOfThePlatform() async throws {
        let box = try ToolSandbox(); defer { box.remove() }
        let tools = DocumentTools(access: box.access(), exporters: ["pdf": { markdown, title in Data("\(title)|\(markdown)".utf8) }]).tools
        _ = try await tools.run("write_document", ["path": "informe.pdf", "markdown": "# Hola"])
        #expect(box.text("Aster/Files/informe.pdf") == "informe|# Hola")
        #expect(await code { _ = try await tools.run("write_document", ["path": "a.odt", "markdown": "x"]) } == .invalidInput)
    }
}

extension URL { fileprivate func withData<T>(_ body: (Data) -> T) throws -> T { body(try Data(contentsOf: self)) } }
