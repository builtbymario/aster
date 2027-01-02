import AsterKit
import Foundation

/// How the documents the person attaches reach a model. Few models open a Word or Excel file, and
/// some open no PDF: what they get is the text. Tables and long documents also get a copy on disk,
/// for the file and table tools to read the rest and to calculate with every row.
public struct Attachments: Sendable {
    /// What a document takes of each request, in UTF-8 bytes.
    static let limit = 60_000
    private static let sheets: Set<String> = ["xlsx", "xlsm", "csv", "tsv"]
    let readers: [String: DocumentReader]
    let folder: URL?
    /// Recognising a scan takes seconds, and every turn sends the whole conversation again.
    private let known = Recent<String?>()

    /// - Parameters:
    ///   - readers: more formats by lowercase extension, such as "pdf" on the Mac.
    ///   - folder: where the copies go. `FileAccess` has to let the tools read it, and its owner empties it.
    public init(readers: [String: DocumentReader] = [:], folder: URL? = nil) { self.readers = readers; self.folder = folder }

    /// The document as text, marked as written by others; nil when the model gets it as it is.
    func text(of file: Blob, opensPDF: Bool, limit: Int = limit) async -> String? {
        await known.value(for: "\(SHA256.hex(file.data)) \(opensPDF) \(limit) \(file.name)") { await read(file, opensPDF: opensPDF, limit: limit) }
    }
    private func read(_ file: Blob, opensPDF: Bool, limit: Int) async -> String? {
        let kind = (file.name as NSString).pathExtension.lowercased(), isPDF = kind == "pdf" || file.mimeType == "application/pdf"
        if isPDF, opensPDF || readers["pdf"] == nil { return nil }
        let text: String
        do {
            guard let found = try await read(file, isPDF ? "pdf" : kind) else { return nil }
            text = found
        } catch { return "[The attached file \"\(file.name)\" could not be read: \(asterError(error).message)]" }
        var head = "Attached file: " + file.name, shown = text
        if text.utf8.count > limit { shown = text.shortened(to: limit); head += " (only the beginning: it has \(text.utf8.count) bytes of text)" }
        if Self.sheets.contains(kind) || shown != text, let copy = copy(file) {
            head += "\nThe whole file is at \(copy.path) (read only). Open it with " + (Self.sheets.contains(kind) ? "read_table, and use query_table for every sum, count or filter." : "read_file to see the rest.")
        }
        return Prompts.external(head + "\n\n" + shown, source: file.name)
    }

    private func read(_ file: Blob, _ kind: String) async throws -> String? {
        switch kind {
        case "docx", "docm": return try OfficeReader.docx(file.data)
        case "pptx": return try OfficeReader.pptx(file.data)
        case "xlsx", "xlsm": return try Self.sheets(file.data)
        default:
            if let reader = readers[kind] { return try await reader(file.data) }
            // The bytes may say more about the encoding than the kind of file does.
            return file.text.map { TextFile.decode(file.data)?.text ?? $0 }
        }
    }
    /// The first rows of each sheet: enough to understand it. The sums are for the tools.
    private static func sheets(_ data: Data) throws -> String {
        var book = try XLSXReader(data), parts: [String] = []
        for (index, sheet) in book.sheets.enumerated().prefix(20) {
            guard let table = try? Table(name: sheet.name, cells: try book.cells(of: index).rows) else { parts.append("## \(sheet.name)\n(empty)"); continue }
            let rows = table.rows.prefix(40)
            parts.append("## \(sheet.name): \(table.rows.count) rows" + (rows.count < table.rows.count ? ", the first \(rows.count)" : "") + "\n" + Table.markdown(table.header, rows))
        }
        return parts.joined(separator: "\n\n")
    }

    private func copy(_ file: Blob) -> URL? {
        guard let folder else { return nil }
        let name = file.name.replacingOccurrences(of: "/", with: "-"), place = folder.appendingPathComponent(String(SHA256.hex(file.data).prefix(16)), isDirectory: true)
        let url = place.appendingPathComponent(["", ".", ".."].contains(name) ? "file" : name)
        let manager = FileManager.default
        if manager.fileExists(atPath: url.path) { return url }
        do {
            try manager.createDirectory(at: place, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try file.data.write(to: url, options: .atomic)
            return url
        } catch { return nil }
    }
}

/// The attachments of one run, read once each however many steps it takes.
actor AttachmentTexts {
    private struct Place: Hashable { var message: UUID, part: Int, opensPDF: Bool }
    private let attachments: Attachments, limit: Int
    private var known: [Place: String?] = [:]
    init(_ attachments: Attachments, limit: Int = Attachments.limit) { self.attachments = attachments; self.limit = limit }

    func readable(_ messages: [ChatMessage], opensPDF: Bool) async -> [ChatMessage] {
        var messages = messages
        for index in messages.indices {
            for part in messages[index].parts.indices {
                guard case .file(let file) = messages[index].parts[part] else { continue }
                let place = Place(message: messages[index].id, part: part, opensPDF: opensPDF)
                let text: String?
                if let done = known[place] { text = done } else { text = await attachments.text(of: file, opensPDF: opensPDF, limit: limit); known[place] = .some(text) }
                if let text { messages[index].parts[part] = .text(text) }
            }
        }
        return messages
    }
}
