import AsterKit
import Foundation
import Testing
@testable import AsterPolicy

@Suite struct FileRedactionTests {
    /// A picture is its lines of text; a covered one says which.
    private final class Inspector: FileInspecting {
        let looks = Locked(0), scans = Locked<[Bool]>([])
        func lines(in picture: Blob) async throws -> [PictureLine] {
            looks.withLock { $0 += 1 }
            guard let text = String(data: picture.data, encoding: .utf8) else { throw AsterError(.invalidInput, "") }
            return text.split(separator: "\n").enumerated().flatMap { row, line in
                line.split(separator: "|").enumerated().map { PictureLine(text: String($1), x: Double($0) / 4, y: Double(row) / 10, width: 0.2, height: 0.05) }
            }
        }
        func cover(_ lines: [PictureLine], in picture: Blob) async throws -> Blob { Blob(name: picture.name, mimeType: "image/png", data: Data(("covered " + lines.map(\.text).joined(separator: "+")).utf8)) }
        func text(of pdf: Blob, scans: Bool) async throws -> String { self.scans.withLock { $0.append(scans) }; return String(decoding: pdf.data, as: UTF8.self) }
    }
    private func picture(_ text: String) -> Blob { Blob(name: "captura.png", mimeType: "image/png", data: Data(text.utf8)) }
    private func says(_ blob: Blob) -> String { String(decoding: blob.data, as: UTF8.self) }
    private let hidesAll = PersonalSettings(hideSecrets: true, hidePersonalData: true)

    @Test func onlyTheLinesWithDataAreCovered() async {
        let engine = PolicyEngine(settings: hidesAll, inspector: Inspector())
        #expect(says(await engine.redact(picture("Hola\nana@empresa.com\nAdiós")).file) == "covered ana@empresa.com")
        let clean = picture("Hola\nAdiós")
        #expect(await engine.redact(clean).file == clean)
        // The label and its value are two pieces of the same row.
        #expect(says(await engine.redact(picture("Usuario: ana\nContraseña:|hunter2x")).file) == "covered hunter2x")
    }

    @Test func aPictureIsReadOnce() async {
        let inspector = Inspector(), engine = PolicyEngine(settings: hidesAll, inspector: inspector)
        for _ in 0..<5 { _ = await engine.redact(picture("ana@empresa.com")) }
        #expect(inspector.looks.current == 1)
        engine.update(settings: PersonalSettings(hideSecrets: true))
        #expect(says(await engine.redact(picture("ana@empresa.com")).file) == "ana@empresa.com", "What is hidden follows the settings, not the first reading")
    }

    @Test func aPDFWithDataBecomesItsText() async {
        let inspector = Inspector(), engine = PolicyEngine(settings: hidesAll, inspector: inspector)
        let clean = Blob(name: "a.pdf", mimeType: "application/pdf", data: Data("nada".utf8)), contract = Blob(name: "b.pdf", mimeType: "application/pdf", data: Data("Firma: ana@empresa.com".utf8))
        #expect(await engine.redact(clean).file == clean)
        let hidden = await engine.redact(contract)
        #expect(hidden.file.text == "Firma: [EMAIL_1]" && hidden.replacements == ["[EMAIL_1]": "ana@empresa.com"] && hidden.file.name == "b.pdf")
        engine.update(settings: PersonalSettings(hideSecrets: true))
        #expect(await engine.redact(contract).file == contract)
        #expect(inspector.scans.current == [true, true, false], "Scanned pages are read only for personal data")
    }

    @Test func whatCannotBeCheckedIsNotSent() async {
        let broken = Blob(name: "rota.png", mimeType: "image/png", data: Data([0xff, 0xfe, 0xfd])), zip = Blob(name: "a.zip", mimeType: "application/zip", data: Data([0, 1]))
        let strict = PolicyEngine(settings: hidesAll, inspector: Inspector())
        for file in [broken, zip] { #expect(await strict.redact(file).file.text?.contains("was not sent") == true) }
        #expect(await PolicyEngine(settings: hidesAll).redact(picture("x")).file.text?.contains("was not sent") == true, "Nothing here can look inside a picture")
        var company = ManagedPolicy(); company.redactPersonalData = true
        #expect(await PolicyEngine(mdm: company).redact(zip).file.text != nil)
        #expect(await PolicyEngine().redact(broken).file == broken, "Nothing to hide, nothing to check")
        #expect(await PolicyEngine(settings: PersonalSettings(hideSecrets: true), inspector: Inspector()).redact(zip).file == zip)
    }

    @Test func textFilesAreSearchedWhateverTheirKind() async {
        let engine = PolicyEngine(settings: hidesAll)
        for type in ["text/plain", "application/octet-stream", "", "application/x-sh", "image/svg+xml", "application/yaml"] {
            #expect(says(await engine.redact(Blob(name: "x", mimeType: type, data: Data("a: ana@empresa.com".utf8))).file) == "a: [EMAIL_1]", "\(type)")
        }
    }
}
