import AppKit
import AsterKit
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
    @Test func aBrokenFileSaysSo() async {
        await #expect { try await PDFReader.text(Data("no es un pdf".utf8)) } throws: { ($0 as? AsterError)?.code == .invalidInput }
        #expect(throws: AsterError.self) { try TextRecognizer.image(from: Data([1, 2, 3])) }
    }
    @Test func theAgentGetsBothDirections() async throws {
        let export = try #require(MacDocuments.exporters["pdf"]), read = try #require(MacDocuments.readers["pdf"])
        #expect(try await read(try await export("Hola mundo", "x")).contains("Hola mundo"))
    }
}
