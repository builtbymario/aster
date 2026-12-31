import AsterKit
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// A folder the person let Aster use.
public struct FileGrant: Sendable, Codable, Hashable {
    public var folder: URL
    public var writable: Bool
    public init(folder: URL, writable: Bool) { self.folder = folder; self.writable = writable }
}

/// Every file a tool touches goes through here. A path is resolved to its real place on disk before it
/// is compared with the granted folders, so neither `..` nor a symbolic link leads outside them.
public struct FileAccess: Sendable {
    /// Aster's own Files folder: always readable and writable.
    public let ownFolder: URL
    private let protected: [URL]
    private let grants: @Sendable () async -> [FileGrant]
    /// Places that hold keys and passwords, refused even inside a granted folder.
    private static let secretNames: Set<String> = [".ssh", ".gnupg", ".aws", ".azure", ".kube", ".docker", ".netrc", ".npmrc", ".pypirc", ".git-credentials", "keychains", ".aster-signing"]
    public static let readLimit = 32 << 20

    /// `protected` are folders no grant can open, such as the one with Aster's databases. `ownFolder` may be inside.
    public init(ownFolder: URL, protected: [URL] = [], grants: @escaping @Sendable () async -> [FileGrant] = { [] }) {
        self.ownFolder = ownFolder; self.protected = protected; self.grants = grants
    }

    public enum Use: Sendable { case read, write }
    struct Root: Sendable { var path: String; var writable: Bool }

    func roots() async -> [Root] {
        try? FileManager.default.createDirectory(at: ownFolder, withIntermediateDirectories: true)
        let own = Self.real(ownFolder.path).map { [Root(path: $0, writable: true)] } ?? []
        return own + (await grants()).compactMap { grant in Self.real(grant.folder.path).map { Root(path: $0, writable: grant.writable) } }
    }

    /// The folders in use now with their real paths, Aster's own first: what a sandbox may open.
    public func grantedFolders() async -> [FileGrant] {
        await roots().map { FileGrant(folder: URL(fileURLWithPath: $0.path, isDirectory: true), writable: $0.writable) }
    }

    /// The real location of a path the model wrote, when the person allowed that use of it.
    public func resolve(_ path: String, for use: Use) async throws -> URL {
        let real = try locate(path), roots = await roots()
        guard let first = roots.first else { throw AsterError(.storage, L("No puedo abrir la carpeta de archivos de Aster.")) }
        let inOwn = Self.inside(real, first.path)
        let matching = roots.filter { Self.inside(real, $0.path) }
        guard !matching.isEmpty, inOwn || !isProtected(real) else {
            throw AsterError(.permissionMissing, LF("No tengo permiso para «%@». Añade su carpeta en Ajustes › Privacidad y permisos o usa la carpeta de Aster.", Self.display(real)))
        }
        guard use == .read || matching.contains(where: \.writable) else {
            throw AsterError(.permissionMissing, LF("Solo puedo leer en «%@». Permite cambios en Ajustes › Privacidad y permisos.", Self.display(real)))
        }
        return URL(fileURLWithPath: real)
    }
    /// Whether a path is in Aster's own folder. Synchronous: it decides the effect shown to the gate.
    func isOwn(_ path: String) -> Bool {
        guard let real = try? locate(path), let own = Self.real(ownFolder.path) else { return false }
        return Self.inside(real, own)
    }

    private func locate(_ path: String) throws -> String {
        let path = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty, !path.utf8.contains(0), path.utf8.count < 4_096 else { throw AsterError(.invalidInput, L("Falta la ruta del archivo.")) }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).filter { $0 != "." }.map(String.init)
        guard !parts.contains("..") else { throw AsterError(.invalidInput, L("Escribe la ruta completa, sin «..».")) }
        var base = ownFolder.path, rest = parts
        if path.hasPrefix("/") { base = "/" } else if parts.first == "~" { base = FileManager.default.homeDirectoryForCurrentUser.path; rest.removeFirst() }
        if !path.hasPrefix("/"), parts.first != "~" { try? FileManager.default.createDirectory(at: ownFolder, withIntermediateDirectories: true) }
        // The deepest part that exists gives the real location; what follows is still to be created.
        var existing = rest.count
        while true {
            let candidate = ([base == "/" ? "" : base] + rest[..<existing]).joined(separator: "/")
            if let real = Self.real(candidate.isEmpty ? "/" : candidate) {
                let full = ([real == "/" ? "" : real] + rest[existing...]).joined(separator: "/")
                let refused = full.lowercased().split(separator: "/").contains { Self.secretNames.contains(String($0)) || $0 == ".env" || $0.hasPrefix(".env.") }
                guard !refused else { throw AsterError(.permissionMissing, L("Ese archivo guarda claves. Aster no lo abre.")) }
                return full.isEmpty ? "/" : full
            }
            // A link that points nowhere would let a write create its target, wherever that is.
            guard !Self.linkExists(candidate), existing > 0 else { throw AsterError(.invalidInput, LF("«%@» es un enlace roto.", path)) }
            existing -= 1
        }
    }
    private func isProtected(_ path: String) -> Bool { protected.contains { folder in Self.real(folder.path).map { Self.inside(path, $0) } ?? false } }

    static func inside(_ path: String, _ root: String) -> Bool { path == root || path.hasPrefix(root == "/" ? "/" : root + "/") }
    private static func real(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
    private static func linkExists(_ path: String) -> Bool { var info = stat(); return lstat(path, &info) == 0 }
    static func display(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return home.count > 1 && inside(path, home) ? "~" + path.dropFirst(home.count) : path
    }

    // MARK: Reading and writing

    /// A regular file's bytes, refused when it is larger than `limit`.
    public func read(_ path: String, limit: Int = readLimit) async throws -> (url: URL, data: Data) {
        let url = try await resolve(path, for: .read)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { throw AsterError(.notFound, LF("No encuentro «%@».", Self.display(url.path))) }
        // Reading a pipe or a device could wait forever.
        guard attributes[.type] as? FileAttributeType == .typeRegular else { throw AsterError(.invalidInput, LF("«%@» no es un archivo. Usa list_files para ver una carpeta.", Self.display(url.path))) }
        guard let size = attributes[.size] as? NSNumber, size.intValue <= limit else { throw AsterError(.invalidInput, LF("«%@» es demasiado grande para leerlo entero.", Self.display(url.path))) }
        do { return (url, try Data(contentsOf: url)) } catch { throw AsterError(.storage, LF("No he podido leer «%@».", Self.display(url.path))) }
    }

    /// Saves a file whole. Replacing one keeps a copy of what was there, so the change can be undone.
    @discardableResult public func write(_ data: Data, to path: String, overwrite: Bool) async throws -> URL {
        let url = try await resolve(path, for: .write), manager = FileManager.default
        var isFolder: ObjCBool = false
        let exists = manager.fileExists(atPath: url.path, isDirectory: &isFolder)
        guard !isFolder.boolValue else { throw AsterError(.invalidInput, LF("«%@» es una carpeta. Añade el nombre del archivo.", Self.display(url.path))) }
        guard !exists || overwrite else { throw AsterError(.invalidInput, LF("«%@» ya existe. Usa otro nombre o indica overwrite: true.", Self.display(url.path))) }
        do {
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if exists { try keepVersion(of: url); try data.write(to: url, options: .atomic) } else { try data.write(to: url, options: .withoutOverwriting) }
        } catch { throw AsterError(.storage, LF("No he podido guardar «%@».", Self.display(url.path))) }
        return url
    }

    func move(_ source: String, to target: String) async throws -> (from: URL, to: URL) {
        let from = try await resolve(source, for: .write), manager = FileManager.default
        var to = try await resolve(target, for: .write), isFolder: ObjCBool = false
        guard manager.fileExists(atPath: from.path) else { throw AsterError(.notFound, LF("No encuentro «%@».", Self.display(from.path))) }
        guard !(await roots()).contains(where: { $0.path == from.path }) else { throw AsterError(.invalidInput, L("No puedo mover la carpeta entera a la que me diste acceso.")) }
        if manager.fileExists(atPath: to.path, isDirectory: &isFolder), isFolder.boolValue { to = to.appendingPathComponent(from.lastPathComponent) }
        guard !manager.fileExists(atPath: to.path) else { throw AsterError(.invalidInput, LF("Ya hay algo en «%@». Usa otro nombre.", Self.display(to.path))) }
        do {
            try manager.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try manager.moveItem(at: from, to: to)
        } catch { throw AsterError(.storage, LF("No he podido mover «%@».", Self.display(from.path))) }
        return (from, to)
    }

    private static let versionsKept = 10
    var versionsFolder: URL { ownFolder.appendingPathComponent(".versions", isDirectory: true) }
    private func keepVersion(of url: URL) throws {
        let folder = versionsFolder.appendingPathComponent(String(SHA256.hex(Array(url.path.utf8)).prefix(16)), isDirectory: true), manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = Int(Date().timeIntervalSince1970 * 1_000)
        try manager.copyItem(at: url, to: folder.appendingPathComponent("\(stamp)-\(UUID().uuidString.prefix(4))-\(url.lastPathComponent)"))
        let versions = try manager.contentsOfDirectory(atPath: folder.path).sorted()
        for old in versions.dropLast(Self.versionsKept) { try? manager.removeItem(at: folder.appendingPathComponent(old)) }
    }
}
