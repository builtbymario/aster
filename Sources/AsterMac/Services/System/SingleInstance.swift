import AsterKit
import Foundation

/// Keeps two copies of Aster from writing to the same workspace. The lock belongs to the process:
/// macOS releases it even after a crash.
public final class SingleInstance: Sendable {
    private let descriptor: Int32
    private init(descriptor: Int32) { self.descriptor = descriptor }
    deinit { close(descriptor) }

    /// nil when another copy already has the folder. Keep the result for as long as the app runs.
    public static func claim(_ folder: URL) throws -> SingleInstance? {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Closed on exec, so a program Aster starts cannot keep the lock after Aster quits.
        let descriptor = open(folder.appending(path: ".lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw AsterError(.storage, LF("No puedo escribir en «%@». Comprueba los permisos de la carpeta.", folder.path)) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { close(descriptor); return nil }
        return SingleInstance(descriptor: descriptor)
    }
}
