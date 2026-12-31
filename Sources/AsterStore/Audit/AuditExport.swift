import AsterKit
import Foundation

public enum AuditExportFormat: String, Sendable, CaseIterable { case jsonl, csv }

extension AuditDatabase {
    /// Writes the matching entries, oldest first, and returns how many. The file appears only when it
    /// is complete, and only its owner can read it.
    @discardableResult public func export(_ format: AuditExportFormat, to url: URL, filter: AuditFilter = AuditFilter()) async throws -> Int {
        let writer = try AuditFileWriter(url, format: format)
        do {
            try await each(filter) { try writer.write($0) }
            return try writer.finish()
        } catch { writer.discard(); throw error }
    }
}

private final class AuditFileWriter: @unchecked Sendable {
    // Used by one query at a time: created before it, called from its queue, finished after it.
    private let lock = NSLock()
    private let url: URL
    private let partial: URL
    private let file: FileHandle
    private let format: AuditExportFormat
    private let dates = ISO8601DateFormatter()
    private var buffer = Data()
    private var count = 0

    private struct Line: Encodable {
        var sequence: Int, id: UUID, date, action, actor, target, outcome: String, detail: [String: String], hash: String
    }

    init(_ url: URL, format: AuditExportFormat) throws {
        self.url = url; self.format = format
        partial = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: partial.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw AsterError(.storage, L("No se puede escribir en esa carpeta. Elige otra."))
        }
        file = try FileHandle(forWritingTo: partial)
        dates.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        // The mark makes Excel read the accents properly.
        if format == .csv { buffer = Data("\u{FEFF}sequence,id,date,action,actor,target,outcome,detail,hash\r\n".utf8) }
    }
    func write(_ entry: AuditEntry) throws {
        try lock.withLock {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            let e = entry.event, date = dates.string(from: e.date)
            switch format {
            case .jsonl:
                buffer += try encoder.encode(Line(sequence: entry.sequence, id: entry.id, date: date, action: e.action, actor: e.actor, target: e.target, outcome: e.outcome, detail: e.detail, hash: entry.hash.hexString))
                buffer.append(10)
            case .csv:
                let detail = e.detail.isEmpty ? "" : String(decoding: try encoder.encode(e.detail), as: UTF8.self)
                let cells = [String(entry.sequence), entry.id.uuidString, date, e.action, e.actor, e.target, e.outcome, detail, entry.hash.hexString]
                buffer += Data((cells.map(CSV.cell).joined(separator: ",") + "\r\n").utf8)
            }
            count += 1
            if buffer.count > 1 << 16 { try file.write(contentsOf: buffer); buffer.removeAll(keepingCapacity: true) }
        }
    }
    func finish() throws -> Int {
        try lock.withLock {
            try file.write(contentsOf: buffer)
            try file.close()
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            try FileManager.default.moveItem(at: partial, to: url)
            return count
        }
    }
    func discard() { lock.withLock { try? file.close(); try? FileManager.default.removeItem(at: partial) } }
}

enum CSV {
    /// A cell that a spreadsheet will never run as a formula, quoted when needed (RFC 4180).
    static func cell(_ text: String) -> String {
        let first = text.unicodeScalars.first { !$0.properties.isWhitespace } ?? " "
        let risky = "=+-@\u{FF1D}\u{FF0B}\u{FF0D}\u{FF20}".unicodeScalars.contains(first) || text.hasPrefix("\t") || text.hasPrefix("\r") || text.hasPrefix("\n")
        let safe = risky ? "'" + text : text
        return safe.unicodeScalars.contains { ",\"\r\n;\t".unicodeScalars.contains($0) } ? "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : safe
    }
}
