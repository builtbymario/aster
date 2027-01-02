import AsterKit
import Foundation

/// The ledger of one pairing on disk. Every change is saved before it counts.
struct RemoteLedgerFile: Sendable {
    let url: URL
    private(set) var ledger: RemoteLedger

    /// Throws when the file exists and cannot be read: without it, an old command could run again.
    init(room: String, in folder: URL) throws {
        url = folder.appending(path: room + ".json")
        guard FileManager.default.fileExists(atPath: url.path) else { ledger = RemoteLedger(); return }
        do { ledger = try JSONDecoder().decode(RemoteLedger.self, from: Data(contentsOf: url)) } catch {
            throw AsterError(.storage, L("No se puede leer el registro de órdenes del iPhone. Vuelve a enlazarlo en Ajustes › iPhone."))
        }
    }
    mutating func claim(_ command: RemoteCommand) throws -> RemoteReceipt? {
        if let earlier = try ledger.claim(command, note: L("Recibida. Si la conexión se interrumpe, comprueba su resultado antes de repetirla.")) { return earlier }
        do { try save() } catch { ledger.release(command.id); throw error }
        return nil
    }
    mutating func finish(_ receipt: RemoteReceipt) throws { ledger.finish(receipt); try save() }

    private func save() throws {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(ledger).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch { throw AsterError(.storage, L("No se ha podido guardar la orden del iPhone. Comprueba el espacio libre del Mac.")) }
    }
    static func delete(room: String, in folder: URL) { try? FileManager.default.removeItem(at: folder.appending(path: room + ".json")) }
}
