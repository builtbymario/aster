import AsterKit
import Foundation

/// A line of text in a picture and where it is, in fractions of the picture from its top left corner.
public struct PictureLine: Sendable, Hashable {
    public var text: String
    public var x: Double, y: Double, width: Double, height: Double
    public init(text: String, x: Double, y: Double, width: Double, height: Double) { self.text = text; self.x = x; self.y = y; self.width = width; self.height = height }

    /// The next piece of the same row, as in a label and its value.
    func isBeside(_ other: PictureLine) -> Bool { abs((y + height / 2) - (other.y + other.height / 2)) < min(height, other.height) / 2 }
}

/// Looks inside pictures and PDFs without sending them anywhere. AsterMac has the one that uses macOS.
public protocol FileInspecting: Sendable {
    func lines(in picture: Blob) async throws -> [PictureLine]
    /// The same picture with those lines painted over.
    func cover(_ lines: [PictureLine], in picture: Blob) async throws -> Blob
    /// `scans`: also read the pages that are only a picture, which takes much longer.
    func text(of pdf: Blob, scans: Bool) async throws -> String
}

/// Hides secrets and personal data in files. A file is read once however many times it is sent.
struct FileRedactor: Sendable {
    let inspector: any FileInspecting
    private let lines = Recent<[PictureLine]>()
    private let pages = Recent<String>()
    init(_ inspector: any FileInspecting) { self.inspector = inspector }

    func redact(picture: Blob, _ scope: SensitiveScope) async throws -> Blob {
        let found = try await lines.value(for: SHA256.hex(picture.data)) { try await inspector.lines(in: picture) }
        // Searched as one text, so that a value that goes on in the next line is still found.
        var text = "", places: [Range<Int>] = []
        for (index, line) in found.enumerated() {
            if index > 0 { text += line.isBeside(found[index - 1]) ? " " : "\n" }
            let start = text.utf8.count
            text += line.text
            places.append(start..<text.utf8.count)
        }
        let sensitive = SensitiveData.find(text, scope)
        let covered = found.indices.filter { index in sensitive.contains { $0.range.overlaps(places[index]) } }.map { found[$0] }
        return covered.isEmpty ? picture : try await inspector.cover(covered, in: picture)
    }

    /// The PDF itself when there is nothing to hide in it; otherwise its text.
    func redact(pdf: Blob, _ scope: SensitiveScope, with redactor: Redactor) async throws -> FileRedaction {
        // Nobody prints an API key to scan it, and a long scan takes a while to read.
        let scans = scope.contains(.personal)
        let text = try await pages.value(for: SHA256.hex(pdf.data) + (scans ? "+" : "")) { try await inspector.text(of: pdf, scans: scans) }
        return FileRedaction(pdf, type: "text/plain", hidden: redactor.redact(text, scope))
    }
}

/// The last things read, by the digest of their file.
private final class Recent<Value: Sendable>: Sendable {
    private static var most: Int { 40 }
    private let values = Locked<[(key: String, value: Value)]>([])

    func value(for key: String, _ read: () async throws -> Value) async throws -> Value {
        if let known = values.withLock({ $0.first { $0.key == key }?.value }) { return known }
        let value = try await read()
        values.withLock { values in
            values.append((key, value))
            if values.count > Self.most { values.removeFirst() }
        }
        return value
    }
}
