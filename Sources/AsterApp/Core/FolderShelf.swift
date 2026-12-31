import AsterKit
import Foundation

/// Files of each project in their own folder, where the Finder and the agents see them too.
actor FolderShelf: FileShelf {
    private let root: URL
    init(root: URL) { self.root = root }

    private func folder(_ project: UUID) -> URL { root.appending(path: project.uuidString, directoryHint: .isDirectory) }

    func files(project: UUID) -> [FileEntry] { Self.entries(in: folder(project)) }
    static func entries(in folder: URL) -> [FileEntry] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { return nil }
            return FileEntry(url: url, bytes: values.fileSize ?? 0, modified: values.contentModificationDate ?? .distantPast)
        }.sorted { $0.modified > $1.modified }
    }
    /// Copies the files; a name already taken gets a number, nothing is overwritten.
    func add(_ urls: [URL], project: UUID) throws {
        let folder = folder(project)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for url in urls {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            try FileManager.default.copyItem(at: url, to: Self.free(url.lastPathComponent, in: folder))
        }
    }
    func remove(_ file: FileEntry, project: UUID) throws {
        guard file.url.deletingLastPathComponent().standardizedFileURL.path == folder(project).standardizedFileURL.path else {
            throw AsterError(.invalidInput, L("Ese archivo no es de este proyecto."))
        }
        #if os(macOS)
        try FileManager.default.trashItem(at: file.url, resultingItemURL: nil)
        #else
        try FileManager.default.removeItem(at: file.url)
        #endif
    }
    static func free(_ name: String, in folder: URL) -> URL {
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var candidate = folder.appending(path: name), number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appending(path: ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)")
            number += 1
        }
        return candidate
    }
}
