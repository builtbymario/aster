import AppKit
import AsterKit
import AsterPolicy
import Foundation
import PDFKit
import Testing
@testable import AsterMac

@Suite struct DocumentTests {
    private let markdown = """
    # Informe de prueba
    Un párrafo con **negrita**, `código` y [un enlace](https://example.com/x).

    1. Primero
    2. Segundo
       - Dentro

    | Producto | Precio |
    |---|---|
    | Café | 3,50 |

    > Una cita
    """
    @Test func aPDFKeepsItsTextAndLinks() async throws {
        let data = try PDFWriter.data(markdown: markdown, title: "Informe", paper: .a4)
        let text = try await PDFReader.text(data)
        for part in ["Informe de prueba", "negrita", "código", "un enlace", "2.", "Dentro", "Precio", "3,50", "Una cita", "Página 1 de 1"] { #expect(text.contains(part), "\(part)") }
        let document = try #require(PDFDocument(data: data))
        #expect(document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String == "Informe")
        #expect(document.page(at: 0)?.annotations.contains { $0.url?.absoluteString == "https://example.com/x" } == true)
    }
    @Test func longTextsContinueOnTheNextPage() async throws {
        let paragraphs = (1...300).map { "Párrafo número \($0) con algo de texto para ocupar la línea entera y alguna más." }
        let table = "| N | Texto |\n|---|---|\n" + (1...120).map { "| \($0) | fila\($0)fin |" }.joined(separator: "\n")
        let data = try PDFWriter.data(markdown: paragraphs.joined(separator: "\n\n") + "\n\n" + table + "\n\n```\n" + (1...200).map { "codigo\($0)fin" }.joined(separator: "\n") + "\n```", title: "Largo", paper: .letter)
        let document = try #require(PDFDocument(data: data)), text = document.string ?? ""
        #expect(document.pageCount > 5)
        #expect((1...300).allSatisfy { text.contains("Párrafo número \($0) con") } && (1...120).allSatisfy { text.contains("fila\($0)fin") } && (1...200).allSatisfy { text.contains("codigo\($0)fin") }, "Nothing is lost between pages")
    }
    @Test func aScannedPageIsRecognised() async throws {
        let written = try PDFWriter.data(markdown: "# Contrato de alquiler\n\nLa renta mensual es de 850 euros.", title: "x", paper: .a4)
        let page = try #require(PDFDocument(data: written)?.page(at: 0)), picture = page.thumbnail(of: CGSize(width: 1_653, height: 2_339), for: .mediaBox)
        let scan = PDFDocument(); scan.insert(try #require(PDFPage(image: picture)), at: 0)
        #expect(scan.string?.contains("renta") != true)
        let text = try await PDFReader.text(try #require(scan.dataRepresentation()))
        #expect(text.contains("renta mensual") && text.contains("850"), "\(text)")
    }
    /// Lines of text drawn as a screenshot would have them.
    private func picture(_ lines: [String], width: Int = 900) throws -> CGImage {
        let height = 60 * lines.count + 40
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for (index, text) in lines.enumerated() {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 28), .foregroundColor: NSColor.black]))
            context.textPosition = CGPoint(x: 30, y: height - 60 * (index + 1)); CTLineDraw(line, context)
        }
        return try #require(context.makeImage())
    }
    @Test func aPictureLosesOnlyTheLinesWithPersonalData() async throws {
        let shot = try ScreenCapture.encode(picture(["Reserva del restaurante", "Correo: ana.lopez@empresa.com", "Mesa para cuatro personas"]), .jpeg(quality: 0.95), name: "captura.png")
        let gate = PolicyEngine(settings: PersonalSettings(hidePersonalData: true), inspector: MacDocuments.inspector)
        let hidden = await gate.redact(shot).file
        #expect(hidden != shot && hidden.mimeType == "image/jpeg")
        let text = try await TextRecognizer.text(in: TextRecognizer.image(from: hidden.data))
        #expect(text.contains("restaurante") && text.contains("cuatro") && !text.contains("empresa") && !text.contains("lopez"), "\(text)")
        let clean = try ScreenCapture.encode(picture(["Reserva del restaurante"]))
        #expect(await gate.redact(clean).file == clean)
    }
    @Test func aPDFIsCheckedBeforeItLeaves() async throws {
        let pdf = Blob(name: "ficha.pdf", mimeType: "application/pdf", data: try PDFWriter.data(markdown: "# Ficha\n\nCorreo: ana.lopez@empresa.com", title: "Ficha"))
        let hidden = await PolicyEngine(settings: PersonalSettings(hidePersonalData: true), inspector: MacDocuments.inspector).redact(pdf)
        #expect(hidden.file.text?.contains("Correo: [EMAIL_1]") == true && hidden.replacements.values.contains("ana.lopez@empresa.com"), "\(hidden.file.text ?? "nil")")
    }
    @Test func picturesAreMadeAcceptable() throws {
        let photo = try #require(NSBitmapImageRep(cgImage: picture(["Foto"], width: 4_000)).tiffRepresentation)
        let ready = try MacDocuments.picture(Blob(name: "IMG_1.tiff", mimeType: "image/tiff", data: photo)), size = try TextRecognizer.image(from: ready.data).width
        #expect(ready.mimeType == "image/jpeg" && ready.name.hasPrefix("IMG_1.") && size == 2_576)
        #expect(try MacDocuments.picture(ready) == ready, "Nothing to change")
        #expect(throws: AsterError.self) { try MacDocuments.picture(Blob(name: "x.heic", mimeType: "image/heic", data: Data([1, 2]))) }
    }
    @Test func aBrokenFileSaysSo() async {
        await #expect { try await PDFReader.text(Data("no es un pdf".utf8)) } throws: { ($0 as? AsterError)?.code == .invalidInput }
        #expect(throws: AsterError.self) { try TextRecognizer.image(from: Data([1, 2, 3])) }
    }
    @Test func theAgentGetsBothDirections() async throws {
        let export = try #require(MacDocuments.exporters["pdf"]), read = try #require(MacDocuments.readers["pdf"])
        #expect(try await read(try await export("Hola mundo", "x")).contains("Hola mundo"))
    }
}
