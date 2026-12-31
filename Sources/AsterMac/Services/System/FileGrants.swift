import AsterAgent
import AsterKit
import Foundation

/// The folders the person lets Aster use. Each one is kept as a bookmark, which still finds the
/// folder after it is renamed or moved.
public actor FileGrants {
    public struct Folder: Sendable, Hashable, Identifiable {
        public var id: UUID
        /// Where it was last seen.
        public var url: URL
        public var writable: Bool
        /// Its disk is not connected or it was deleted.
        public var missing: Bool
    }
    struct Record: Codable, Hashable, Sendable { var id = UUID(); var bookmark: Data; var path: String; var writable: Bool }
    static let key = "files.grants"

    private let store: any WorkspaceStore
    private let home: URL
    private var records: [Record]?

    public init(store: any WorkspaceStore) { self.init(store: store, home: URL.homeDirectory) }
    init(store: any WorkspaceStore, home: URL) { self.store = store; self.home = home }

    /// For `FileAccess(grants:)`.
    public func grants() async -> [FileGrant] {
        await folders().filter { !$0.missing }.map { FileGrant(folder: $0.url, writable: $0.writable) }
    }
    public func folders() async -> [Folder] {
        guard var saved = try? await load() else { return [] }
        var changed = false
        let result = saved.indices.map { index in
            let record = saved[index]
            var stale = false
            // The folder may have been moved to a place that cannot be granted, the Trash included.
            guard let url = try? URL(resolvingBookmarkData: record.bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale), Self.refusal(url, home: home) == nil, Self.isFolder(url) else {
                return Folder(id: record.id, url: URL(fileURLWithPath: record.path, isDirectory: true), writable: record.writable, missing: true)
            }
            if stale || url.path != record.path {
                if let fresh = try? url.bookmarkData() { saved[index].bookmark = fresh }
                saved[index].path = url.path; changed = true
            }
            return Folder(id: record.id, url: url, writable: record.writable, missing: false)
        }
        if changed { try? await save(saved) }
        return result
    }
    /// Adds a folder the person has just chosen, or changes what may be done in it.
    @discardableResult public func add(_ folder: URL, writable: Bool) async throws -> Folder {
        let url = folder.standardizedFileURL.resolvingSymlinksInPath()
        if let refusal = Self.refusal(url, home: home) { throw refusal }
        guard Self.isFolder(url) else { throw AsterError(.notFound, L("Esa carpeta ya no existe. Elige otra.")) }
        guard let bookmark = try? url.bookmarkData() else { throw AsterError(.permissionMissing, LF("macOS no deja a Aster abrir «%@». Elige otra carpeta.", url.lastPathComponent)) }
        var saved = try await load()
        var record = saved.first { $0.path == url.path } ?? Record(bookmark: bookmark, path: url.path, writable: writable)
        record.bookmark = bookmark; record.writable = writable
        saved.removeAll { $0.id == record.id }; saved.append(record)
        try await save(saved)
        return Folder(id: record.id, url: url, writable: writable, missing: false)
    }
    public func remove(_ id: UUID) async throws { try await save(load().filter { $0.id != id }) }

    private func load() async throws -> [Record] {
        if let records { return records }
        let saved = try await store.value([Record].self, for: Self.key) ?? []
        // Another call may have loaded and changed them while this one waited.
        if let records { return records }
        records = saved
        return saved
    }
    private func save(_ value: [Record]) async throws {
        let previous = records
        records = value
        do { try await store.set(value, for: Self.key) } catch { records = previous; throw error }
    }

    private static func isFolder(_ url: URL) -> Bool { (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    /// Places too broad or too sensitive to hand over, whoever asks.
    static func refusal(_ url: URL, home: URL) -> AsterError? {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path.lowercased(), home = home.standardizedFileURL.resolvingSymlinksInPath().path.lowercased()
        func contains(_ outer: String, _ inner: String) -> Bool { inner == outer || inner.hasPrefix(outer == "/" ? "/" : outer + "/") }
        if contains(path, home) { return AsterError(.invalidInput, L("Esa carpeta contiene toda tu cuenta. Elige una más concreta, como Documentos.")) }
        let system = ["/system", "/library", "/private/etc", "/etc", "/usr", "/bin", "/sbin", "/private/var/db", "/applications"]
        let personal = ["/library", "/.ssh", "/.gnupg", "/.aws", "/.trash"].map { home + $0 }
        // iCloud Drive lives in the Library, and is a normal place for documents.
        let cloud = home + "/library/mobile documents"
        if path == "/volumes" || (system + personal).contains(where: { contains($0, path) }) && !(contains(cloud, path) && path != cloud) {
            return AsterError(.invalidInput, L("Esa carpeta es del sistema. Elige una con tus documentos."))
        }
        return nil
    }
}
