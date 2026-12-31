import AsterKit
import Foundation

public struct ExportSummary: Sendable, Hashable, Codable {
    public var conversations = 0
    public var messages = 0
    public var files = 0
}

extension WorkspaceDatabase {
    /// Writes everything Aster keeps to a new folder: readable JSON, one file per conversation, and the
    /// attachments as files. `folder` must not exist yet; it appears only when it is complete.
    public func exportEverything(to folder: URL) async throws -> ExportSummary {
        guard !FileManager.default.fileExists(atPath: folder.path) else { throw AsterError(.invalidInput, L("Ya existe una carpeta con ese nombre. Elige otro.")) }
        let partial = folder.deletingLastPathComponent().appendingPathComponent(".\(folder.lastPathComponent).\(UUID().uuidString)")
        return try await read { [now] queries in
            do {
                var exporter = try WorkspaceExporter(queries, folder: partial)
                let summary = try exporter.run(date: now())
                try FileManager.default.moveItem(at: partial, to: folder)
                return summary
            } catch {
                try? FileManager.default.removeItem(at: partial)
                guard error is CocoaError || error is POSIXError else { throw error }
                throw AsterError(.storage, L("No se ha podido escribir la copia. Comprueba el espacio y los permisos de la carpeta."))
            }
        }
    }
}

private struct WorkspaceExporter {
    private struct Manifest: Encodable { var format = "aster-export", version = 1, date: Date, summary: ExportSummary }
    private struct ConversationFile: Encodable { var conversation: Conversation, messages: [JSONValue] }
    private let queries: WorkspaceQueries
    private let folder: URL
    private let encoder = JSONEncoder()
    private let dates = ISO8601DateFormatter()
    private var summary = ExportSummary()
    private var written: Set<String> = []

    init(_ queries: WorkspaceQueries, folder: URL) throws {
        self.queries = queries; self.folder = folder
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        dates.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for name in ["conversations", "files"] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
    }

    mutating func run(date: Date) throws -> ExportSummary {
        for id in try queries.db.all("SELECT id FROM conversations ORDER BY created", read: { $0.uuid(0) }).compactMap({ $0 }) {
            guard let conversation = try queries.conversation(id) else { continue }
            let messages = try queries.messages(in: id, limit: .max, before: nil).map { try export($0) }
            try write(ConversationFile(conversation: conversation, messages: messages), "conversations/\(id.uuidString).json")
            summary.conversations += 1; summary.messages += messages.count
        }
        try write(try queries.projects(archived: false) + queries.projects(archived: true), "projects.json")
        try write(try queries.allMemories(), "memories.json")
        try write(try queries.tasks(project: nil, includeDone: true), "tasks.json")
        try write(try queries.responsibilities(), "responsibilities.json")
        try write(try queries.feed(state: nil, limit: .max), "feed.json")
        try write(try queries.runs(feature: nil, limit: .max, before: nil), "runs.json")
        try write(try queries.allUsage(), "usage.json")
        try write(try queries.allSettings(), "settings.json")
        try write(Manifest(date: date, summary: summary), "manifest.json")
        return summary
    }
    private func write(_ value: some Encodable, _ path: String) throws { try write(encoder.encode(value), path) }
    private func write(_ data: Data, _ path: String) throws {
        guard FileManager.default.createFile(atPath: folder.appendingPathComponent(path).path, contents: data, attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
    }

    private mutating func export(_ message: ChatMessage) throws -> JSONValue {
        var object: [String: JSONValue] = ["id": .string(message.id.uuidString), "role": .string(message.role.rawValue), "date": .string(dates.string(from: message.date))]
        object["model"] = message.model.map { .string($0.description) }
        object["content"] = .array(try message.parts.map { try export($0) })
        return .object(object)
    }
    private mutating func export(_ part: ContentPart) throws -> JSONValue {
        switch part {
        case .text(let text): ["type": "text", "text": .string(text)]
        case .reasoning(let text): ["type": "reasoning", "text": .string(text)]
        case .image(let blob): try export(blob, type: "image")
        case .file(let blob): try export(blob, type: "file")
        case .toolCall(let call): ["type": "tool_call", "id": .string(call.id), "name": .string(call.name), "arguments": call.arguments]
        case .toolResult(let r):
            ["type": "tool_result", "id": .string(r.callID), "name": .string(r.name), "output": .string(r.output), "error": .bool(r.isError), "images": .array(try r.images.map { try export($0, type: "image") })]
        case .citation(let citation): ["type": "citation", "title": .string(citation.title), "url": .string(citation.url)]
        case .opaque(let provider, let value): ["type": "provider_data", "provider": .string(provider), "data": value]
        }
    }
    private mutating func export(_ blob: Blob, type: String) throws -> JSONValue {
        let path = "files/" + SHA256.hash(blob.data).prefix(8).hexString + "-" + Self.safeName(blob.name)
        if written.insert(path).inserted { try write(blob.data, path); summary.files += 1 }
        return ["type": .string(type), "name": .string(blob.name), "mime": .string(blob.mimeType), "file": .string(path)]
    }
    /// Attachment names come from outside: no separators, no hidden files, no endless names.
    private static func safeName(_ name: String) -> String {
        let kept = String(name.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || "._- ".unicodeScalars.contains($0) ? Character($0) : "_" }.suffix(80))
        let trimmed = kept.replacingOccurrences(of: "..", with: "_").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return trimmed.isEmpty ? "file" : trimmed
    }
}

extension WorkspaceQueries {
    fileprivate func allMemories() throws -> [Memory] { try db.all(Self.memory + " ORDER BY m.updated DESC", read: Self.readMemory).compactMap { $0 } }
    fileprivate func allUsage() throws -> [UsageRecord] {
        try db.all("""
            SELECT u.id, u.date, d.provider, d.model, u.feature, u.conversation, u.project, u.input, u.output, u.cached, u.cache_write, u.cost, u.first_token, u.total
            FROM usage u JOIN models d ON d.n = u.model ORDER BY u.date
            """) { r -> UsageRecord? in
            r.uuid(0).map {
                UsageRecord(id: $0, date: r.date(1), ref: ModelRef(provider: r.text(2), model: r.text(3)), context: UsageContext(feature: r.text(4), conversation: r.uuid(5), project: r.uuid(6)),
                            usage: TokenUsage(input: r.int(7), output: r.int(8), cachedInput: r.int(9), cacheWrite: r.int(10)), cost: r.optional(11, r.double), firstTokenMS: r.optional(12, r.double), totalMS: r.double(13))
            }
        }.compactMap { $0 }
    }
    fileprivate func allSettings() throws -> [String: JSONValue] {
        Dictionary(try db.all("SELECT key, value FROM settings") { ($0.text(0), (try? JSONValue(parsing: $0.data(1))) ?? .null) }, uniquingKeysWith: { $1 })
    }
}
