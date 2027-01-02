import AsterKit
import CoreGraphics
import Foundation
import ImageIO
import Vision

/// A line of text found in a picture.
struct RecognizedLine: Sendable, Hashable {
    var text: String
    /// Fractions of the picture, from its top left corner.
    var box: CGRect
}

/// Reads the text of a picture on this Mac, without sending it anywhere.
enum TextRecognizer {
    /// `corrected`: mend words as prose. Not for keys and addresses, which it would change.
    static func lines(in image: CGImage, corrected: Bool = true) async throws -> [RecognizedLine] {
        try await withCheckedThrowingContinuation { reply in
            // It takes from a tenth of a second to several: not on the shared pool.
            DispatchQueue.global(qos: .userInitiated).async { reply.resume(with: Result { try recognize(image, corrected) }) }
        }
    }
    static func text(in image: CGImage) async throws -> String { try await lines(in: image).map(\.text).joined(separator: "\n") }

    /// PNG, JPEG, HEIC, TIFF… reduced to a size that keeps small print readable.
    static func image(from data: Data, longestSide: Int = 4_000) throws -> CGImage {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: longestSide] as [CFString: Any]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw AsterError(.invalidInput, L("No se puede abrir la imagen. Usa PNG, JPEG, HEIC o TIFF.")) }
        return image
    }

    private static func recognize(_ image: CGImage, _ corrected: Bool) throws -> [RecognizedLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = corrected
        let supported = (try? request.supportedRecognitionLanguages()) ?? []
        let wanted = (Locale.preferredLanguages + ["es-ES", "en-US"]).compactMap { language in supported.first { $0 == language } ?? supported.first { $0.prefix(2) == language.prefix(2) } }
        request.recognitionLanguages = wanted.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        do { try VNImageRequestHandler(cgImage: image).perform([request]) } catch { throw AsterError(.internalError, LF("No se ha podido leer el texto de la imagen: %@", error.localizedDescription)) }
        return (request.results ?? []).compactMap { found in
            guard let best = found.topCandidates(1).first else { return nil }
            // Vision measures from the bottom left.
            let box = found.boundingBox
            return RecognizedLine(text: best.string, box: CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height))
        }
    }
}
