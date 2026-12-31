import AsterFlow
import Foundation
import Vision

/// Text in a picture of the screen, recognised on this Mac.
enum ScreenText {
    static func lines(in picture: ScreenCapture.Picture) async throws -> [UINode] {
        try await withCheckedThrowingContinuation { continuation in
            // Recognition takes a tenth of a second of processor: not on the shared pool.
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(with: Result { try recognize(picture) }) }
        }
    }
    private static func recognize(_ picture: ScreenCapture.Picture) throws -> [UINode] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        // Labels are not prose: correcting them invents words and costs time.
        request.usesLanguageCorrection = false
        let supported = try request.supportedRecognitionLanguages()
        let wanted = (Locale.preferredLanguages + ["es-ES", "en-US"]).compactMap { language in
            supported.first { $0 == language } ?? supported.first { $0.prefix(2) == language.prefix(2) }
        }
        request.recognitionLanguages = wanted.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        try VNImageRequestHandler(cgImage: picture.image).perform([request])
        let width = Double(picture.image.width), height = Double(picture.image.height)
        let nodes = (request.results ?? []).compactMap { found -> UINode? in
            guard let text = found.topCandidates(1).first, text.confidence > 0.3 else { return nil }
            // Vision measures from the bottom left, in fractions of the picture.
            let box = found.boundingBox
            let start = picture.point(box.minX * width, (1 - box.maxY) * height), end = picture.point(box.maxX * width, (1 - box.minY) * height)
            return UINode(id: NodeID(0), role: .text, label: AXText.clean(text.string), frame: UIRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y), abilities: [.press, .showMenu])
        }
        return ReadingOrder.sorted(nodes.map(\.frame)).map { nodes[$0] }
    }
}
