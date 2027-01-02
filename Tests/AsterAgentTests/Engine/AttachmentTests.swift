import AsterKit
import AsterPolicy
import Foundation
import Testing
@testable import AsterAgent

@Suite struct AttachmentTests {
    private static let word = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
    private func sales(_ rows: Int) throws -> Blob {
        let sheet = XLSXWriter.Sheet(name: "Ventas", columns: [.init(title: "Comercial", format: "text"), .init(title: "Importe", format: "number")],
                                     rows: (1...rows).map { [.cell(.text("Persona \($0)")), .cell(.number(Decimal($0)))] })
        return Blob(name: "ventas.xlsx", mimeType: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", data: try XLSXWriter.write([sheet]))
    }
    /// What the model receives of a message with that file.
    private func sent(_ file: Blob, _ attachments: Attachments = Attachments(), capabilities: ModelCapabilities = [], gate: any PolicyGate = ScriptedPolicy()) async throws -> (part: ContentPart, test: ScriptedEngine) {
        let models = ScriptedModels(info: ModelInfo(ref: ScriptedModels.ref, name: "M", capabilities: capabilities)) { _, _ in .say("leído") }
        let test = ScriptedEngine(models, gate: gate, attachments: attachments)
        await test.run(AgentTurn(conversation: test.conversation, message: ChatMessage(role: .user, parts: [.file(file), .text("¿Qué dice?")])))
        return (try #require(models.requests.first?.messages.first?.parts.first), test)
    }

    @Test func aWordFileIsReadAndTreatedAsWrittenByOthers() async throws {
        let (part, test) = try await sent(Blob(name: "contrato.docx", mimeType: Self.word, data: DocumentWriter.docx("# Contrato\n\nLa renta es de 850 euros.", title: "x")))
        guard case .text(let text) = part else { Issue.record("\(part)"); return }
        #expect(text.hasPrefix("<external_data source=\"contrato.docx\">") && text.contains("La renta es de 850 euros."))
        #expect(await test.state()?.exposed == true, "Like the same file read with a tool")
        guard case .file = await test.history().first?.parts.first else { Issue.record("The conversation keeps the file itself"); return }
    }

    @Test func aSpreadsheetShowsItsStartAndLeavesTheSumsToTheTools() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aster-test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (part, _) = try await sent(try sales(500), Attachments(folder: folder))
        guard case .text(let text) = part else { Issue.record("\(part)"); return }
        #expect(text.contains("Ventas: 500 rows, the first 40") && text.contains("Persona 40") && !text.contains("Persona 41") && text.contains("query_table"))
        let path = try #require(text.firstMatch(of: /whole file is at (.+?) \(read only\)/)?.1)
        // The tools reach the copy, and nothing can change it.
        let files = FileAccess(ownFolder: folder.appendingPathComponent("own"), grants: { [FileGrant(folder: folder, writable: false)] })
        let table = try #require(SpreadsheetTools(access: files).tools.first { $0.spec.name == "query_table" })
        let total = try await table.run(["path": .string(String(path)), "aggregates": [["function": "sum", "column": "Importe"]]], context: ToolContext(conversation: UUID()))
        #expect(total.text.contains("125250"), "\(total.text)")
        await #expect(throws: AsterError.self) { try await files.write(Data(), to: String(path), overwrite: true) }
    }

    @Test func aPDFGoesWholeOnlyToAModelThatOpensIt() async throws {
        let pdf = Blob(name: "informe.pdf", mimeType: "application/pdf", data: Data("%PDF".utf8)), reads = Attachments(readers: ["pdf": { _ in "Página 1" }])
        #expect(try await sent(pdf, reads, capabilities: [.files, .vision]).part == .file(pdf))
        guard case .text(let text) = try await sent(pdf, reads).part else { Issue.record("Its text"); return }
        #expect(text.contains("Página 1"))
    }

    @Test func aSlowDocumentIsReadOnceHoweverLongTheConversation() async throws {
        let reads = Locked(0), attachments = Attachments(readers: ["pdf": { _ in reads.withLock { $0 += 1 }; return "Página escaneada" }])
        let test = ScriptedEngine(ScriptedModels { _, _ in .say("vale") }, attachments: attachments), pdf = Blob(name: "escaneo.pdf", mimeType: "application/pdf", data: Data("%PDF".utf8))
        await test.run(AgentTurn(conversation: test.conversation, message: ChatMessage(role: .user, parts: [.file(pdf)])))
        for _ in 0..<3 { await test.run(AgentTurn(conversation: test.conversation, message: ChatMessage(role: .user, text: "¿Y qué más?"))) }
        #expect(reads.current == 1)
    }

    @Test func longBrokenAndUnknownFiles() async throws {
        let long = Blob(name: "registro.log", mimeType: "text/plain", data: Data(String(repeating: "línea ñ\n", count: 20_000).utf8))
        let cut = try #require(await Attachments().text(of: long, opensPDF: false))
        #expect(cut.utf8.count < Attachments.limit + 500 && cut.contains("only the beginning") && !cut.contains("is at"), "Without a folder it does not promise a copy")
        #expect(await Attachments().text(of: Blob(name: "roto.docx", mimeType: Self.word, data: Data([1, 2, 3])), opensPDF: false)?.contains("could not be read") == true)
        #expect(await Attachments().text(of: Blob(name: "voz.m4a", mimeType: "audio/mp4", data: Data([0, 1])), opensPDF: false) == nil)
        var unicode = Data([0xff, 0xfe]); unicode.append(try #require("año;5".data(using: .utf16LittleEndian)))
        #expect(await Attachments().text(of: Blob(name: "datos.csv", mimeType: "text/csv", data: unicode), opensPDF: false)?.contains("año;5") == true)
    }

    @Test func nothingInAnAttachmentEscapesTheGate() async throws {
        let gate = ScriptedPolicy(hides: ["ana@empresa.com": "EMAIL"])
        // No extension says what it is: it travels as text, so it has to be searched as text.
        for file in [Blob(name: "config", mimeType: "application/octet-stream", data: Data("dueña=ana@empresa.com".utf8)),
                     Blob(name: "carta.docx", mimeType: Self.word, data: DocumentWriter.docx("Escribe a ana@empresa.com", title: "x"))] {
            let (part, _) = try await sent(file, gate: gate)
            #expect("\(part)".contains("[EMAIL_1]") && !"\(part)".contains("ana@empresa.com"), "\(part)")
        }
    }

    @Test func aSummaryKeepsWhatTheDocumentSaid() async throws {
        let models = ScriptedModels(quick: { request, _ in request.messages[0].text.contains("850 euros") ? "La renta es 850" : "nada" }) { _, _ in .say("vale") }
        let file = Blob(name: "contrato.docx", mimeType: Self.word, data: DocumentWriter.docx("La renta es de 850 euros.", title: "x"))
        let messages = [ChatMessage(role: .user, parts: [.file(file)], date: Date(timeIntervalSince1970: 1)), ChatMessage(role: .assistant, text: "Leído", date: Date(timeIntervalSince1970: 2)),
                        ChatMessage(role: .user, text: String(repeating: "y ahora otra cosa ", count: 200), date: Date(timeIntervalSince1970: 3))]
        let compactor = Compactor(quick: QuickModel(models: models, gate: ScriptedPolicy()), store: MemoryWorkspace())
        let done = try await compactor.compact(Transcript(messages: messages), of: UUID(), keep: 100, isExternal: { _ in true }, context: UsageContext(feature: "system"))
        #expect(done?.transcript.summary?.text.contains("850") == true)
    }
}
