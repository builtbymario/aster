import AsterKit
import CoreGraphics
import Foundation
import PDFKit

/// The text of a PDF, page by page. Scanned pages are read with text recognition.
enum PDFReader {
    static let mostPages = 1_000, mostScannedPages = 40

    /// `scans`: also recognise the pages that are only a picture.
    static func text(_ data: Data, scans: Bool = true) async throws -> String {
        let (written, count) = try written(data)
        var parts: [String] = [], scanned = 0, skipped = 0
        for (index, page) in written.enumerated() {
            try Task.checkCancellation()
            var text = page
            if scans, text.count(where: { !$0.isWhitespace }) < 12 {
                scanned += 1
                if scanned > mostScannedPages { skipped += 1 } else if let image = picture(index, of: data) { text = (try? await TextRecognizer.text(in: image)) ?? text }
            }
            parts.append("--- \(LF("Página %@ de %@", "\(index + 1)", "\(count)")) ---\n" + text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if count > written.count { parts.append(LF("[Solo se han leído las primeras %@ páginas.]", "\(written.count)")) }
        if skipped > 0 { parts.append(LF("[%@ páginas escaneadas sin leer: divide el documento.]", "\(skipped)")) }
        return parts.joined(separator: "\n\n")
    }
    /// The text each page carries, and how many pages there are. The document never leaves this function.
    private static func written(_ data: Data) throws -> (pages: [String], count: Int) {
        guard let document = PDFDocument(data: data) else { throw AsterError(.invalidInput, L("El archivo no es un PDF válido o está dañado.")) }
        guard !document.isLocked else { throw AsterError(.denied, L("El PDF tiene contraseña. Ábrelo en Vista Previa y guarda una copia sin ella.")) }
        let count = document.pageCount
        return ((0..<min(count, mostPages)).map { index in autoreleasepool { document.page(at: index)?.string ?? "" } }, count)
    }

    /// The page drawn at about 200 dots per inch. nil for a page with nothing on it to recognise.
    private static func picture(_ index: Int, of data: Data) -> CGImage? {
        guard let page = PDFDocument(data: data)?.page(at: index), let content = page.pageRef else { return nil }
        let bounds = page.bounds(for: .cropBox)
        guard bounds.width > 1, bounds.height > 1 else { return nil }
        let scale = min(200 / 72, 4_000 / max(bounds.width, bounds.height)), width = Int(bounds.width * scale), height = Int(bounds.height * scale)
        guard width > 0, height > 0, let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale); context.translateBy(x: -bounds.minX, y: -bounds.minY)
        context.drawPDFPage(content)
        return context.makeImage()
    }
}
