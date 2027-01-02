import AsterKit
import Foundation

/// Where Aster keeps things on this Mac.
public struct AsterFolders: Sendable, Hashable {
    /// Databases, recipes and state. No tool reaches it, except `files`.
    public let root: URL
    public init(root: URL = URL.applicationSupportDirectory.appending(path: "Aster", directoryHint: .isDirectory)) { self.root = root }

    public var workspace: URL { root.appending(path: "aster.sqlite") }
    public var audit: URL { root.appending(path: "audit.sqlite") }
    public var recipes: URL { root.appending(path: "recipes", directoryHint: .isDirectory) }
    public var skills: URL { root.appending(path: "skills", directoryHint: .isDirectory) }
    /// The documents Aster writes; the one folder tools may always use.
    public var files: URL { root.appending(path: "Files", directoryHint: .isDirectory) }
    /// What the iPhone asked for, so nothing runs twice.
    public var remote: URL { root.appending(path: "remote", directoryHint: .isDirectory) }

    /// Copies of what the person attached, for the tools to read. Emptied at every launch: the
    /// originals are in the workspace, and go when their conversation goes.
    public var attachments: URL { URL.temporaryDirectory.appending(path: "aster-" + String(SHA256.hex(root.path.utf8).prefix(12)), directoryHint: .isDirectory) }

    /// Creates the folders, readable only by this account.
    public func prepare() throws {
        do {
            for folder in [root, recipes, skills, files, remote] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        } catch { throw AsterError(.storage, LF("No puedo escribir en «%@». Comprueba los permisos de la carpeta.", root.path)) }
    }
}
