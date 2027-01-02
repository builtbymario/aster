import AsterKit
import AsterPulse
import Foundation

/// Files that appeared or changed in the folders the person chose.
struct FileSignal: SignalSource {
    let kind = SignalKind.files
    private let folders: @Sendable () -> [URL]
    private let watcher: FileWatcher
    static let most = 40, visited = 20_000
    static let oldest: TimeInterval = 3 * 86_400

    init(folders: @escaping @Sendable () -> [URL]) {
        self.folders = folders
        // Several seconds, so a download or a copy of many files is one change.
        watcher = FileWatcher(paths: { folders().map(\.path) }, latency: 5)
    }
    func changes() -> AsyncStream<Void> {
        let files = watcher.changes()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task {
                for await paths in files where paths.contains(where: Self.matters) { continuation.yield() }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
    func items(since: Date?) async throws -> [SignalItem] { Self.items(in: folders(), since: max(since ?? .distantPast, Date(timeIntervalSinceNow: -Self.oldest))) }

    /// Hidden files, partial downloads and what lives inside a project's tooling folders are not news.
    static func matters(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        guard let name = parts.last else { return false }
        return !parts.contains { $0.hasPrefix(".") || ["node_modules", "DerivedData", "__pycache__"].contains($0) } && !name.hasPrefix("~$") && !["download", "crdownload", "part", "tmp"].contains((String(name) as NSString).pathExtension.lowercased())
    }
    static func items(in folders: [URL], since: Date) -> [SignalItem] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey, .addedToDirectoryDateKey, .fileSizeKey]
        var found: [SignalItem] = [], left = visited
        for folder in folders {
            // Three levels: the folders people watch hold documents, not whole disks.
            guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let file as URL in files {
                left -= 1
                guard left > 0 else { break }
                if files.level >= 3 { files.skipDescendants() }
                let relative = String(file.path.dropFirst(folder.path.count))
                guard matters(relative) else { files.skipDescendants(); continue }
                guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true, let changed = values.contentModificationDate else { continue }
                // A file moved or downloaded here keeps its old modification date.
                let date = max(changed, values.addedToDirectoryDate ?? changed)
                guard date > since else { continue }
                let size = ByteCountFormatter.string(fromByteCount: Int64(values.fileSize ?? 0), countStyle: .file)
                found.append(SignalItem(id: file.path + "@\(Int(date.timeIntervalSince1970))", kind: .files, title: file.lastPathComponent.brief(200), detail: LF("%@ en %@", size, folder.lastPathComponent + relative), date: date))
            }
        }
        return Array(found.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }.prefix(most))
    }
}

/// The sources that read the Mac. Tasks and finished missions come from the store.
public enum MacSignals {
    public static func calendar(_ service: any CalendarService) -> any SignalSource { CalendarSignal(service: service) }
    public static func reminders(_ service: any ReminderService) -> any SignalSource { ReminderSignal(service: service) }
    public static func mail() -> any SignalSource { MailSignal(service: AppleMail()) }
    /// `folders` is read each time, so a folder added in Settings counts from the next look.
    public static func files(_ folders: @escaping @Sendable () -> [URL]) -> any SignalSource { FileSignal(folders: folders) }
}
