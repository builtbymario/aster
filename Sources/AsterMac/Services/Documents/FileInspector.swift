import AsterKit
import AsterPolicy
import CoreGraphics
import Foundation

/// Reads and covers pictures and PDFs with what macOS has, without sending them anywhere.
struct FileInspector: FileInspecting {
    func lines(in picture: Blob) async throws -> [PictureLine] {
        try await TextRecognizer.lines(in: TextRecognizer.image(from: picture.data), corrected: false).map {
            PictureLine(text: $0.text, x: $0.box.minX, y: $0.box.minY, width: $0.box.width, height: $0.box.height)
        }
    }

    func cover(_ lines: [PictureLine], in picture: Blob) async throws -> Blob {
        let image = try TextRecognizer.image(from: picture.data), width = Double(image.width), height = Double(image.height)
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw AsterError(.unsupported, L("Este Mac no puede guardar la imagen."))
        }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        for line in lines {
            // Core Graphics measures from the bottom. The margin hides what the box cuts of the letters.
            let box = CGRect(x: line.x * width, y: (1 - line.y - line.height) * height, width: line.width * width, height: line.height * height)
            context.fill(box.insetBy(dx: -box.height * 0.3, dy: -box.height * 0.15))
        }
        guard let covered = context.makeImage() else { throw AsterError(.unsupported, L("Este Mac no puede guardar la imagen.")) }
        return try ScreenCapture.encode(covered, .jpeg(quality: 0.85), name: picture.name)
    }

    func text(of pdf: Blob, scans: Bool) async throws -> String { try await PDFReader.text(pdf.data, scans: scans) }
}
