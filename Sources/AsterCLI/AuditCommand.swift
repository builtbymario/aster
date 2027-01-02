import AsterKit
import AsterStore
import Foundation

/// Checks an audit log somebody hands over.
struct AuditCommand {
    private let file: URL
    init(_ arguments: inout Arguments) throws {
        guard arguments.next() == "verify", case let path = try arguments.text(), !path.isEmpty else { throw AsterError(.invalidInput, L("Escribe: aster audit verify archivo")) }
        file = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: file.path) else { throw AsterError(.notFound, LF("No existe %@.", path)) }
    }

    func run() async throws -> Int32 {
        // Opening a database may write to it, and evidence must stay as it was handed over: a copy is read instead.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aster-audit-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = folder.appendingPathComponent("audit.db")
        try FileManager.default.copyItem(at: file, to: copy)
        let log = URL(fileURLWithPath: file.path + "-wal")
        if FileManager.default.fileExists(atPath: log.path) { try FileManager.default.copyItem(at: log, to: URL(fileURLWithPath: copy.path + "-wal")) }

        let audit = try await AuditDatabase.open(at: copy)
        guard audit.recovery == nil else { throw AsterError(.storage, L("El archivo está dañado o no es un registro de auditoría de Aster.")) }
        let result = try await audit.verify()
        await audit.close()
        if let broken = result.broken {
            Terminal.line(broken.message)
            return 1
        }
        Terminal.line(LF("Correcto: %@ entradas seguidas y sin cambios.", String(result.entries)))
        Terminal.note(L("Sin la clave de ese Mac no se puede descartar que alguien haya rehecho el archivo entero."))
        return 0
    }
}
