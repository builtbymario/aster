import CoreServices
import Foundation

/// Folder changes from FSEvents. The system groups them, so a quiet folder costs nothing.
final class FileWatcher: Sendable {
    private let broadcaster: Broadcaster<Set<String>>

    /// `paths` is read when somebody starts listening. Changes made by Aster itself are left out unless asked for.
    init(paths: @escaping @Sendable () -> [String], latency: TimeInterval = 1, includesOwnChanges: Bool = false) {
        broadcaster = Broadcaster { emit in Self.observe(paths(), latency: latency, includesOwnChanges: includesOwnChanges, emit: emit) }
    }
    /// The files or folders touched since the last element. Unread sets are kept, up to 32.
    func changes() -> AsyncStream<Set<String>> { broadcaster.stream(.bufferingNewest(32)) }

    private final class Receiver: Sendable {
        let emit: @Sendable (Set<String>) -> Void
        init(_ emit: @escaping @Sendable (Set<String>) -> Void) { self.emit = emit }
    }
    private static let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
        guard let info, count > 0 else { return }
        let receiver = Unmanaged<Receiver>.fromOpaque(info).takeUnretainedValue()
        let list = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
        receiver.emit(Set(list))
    }
    private static func observe(_ paths: [String], latency: TimeInterval, includesOwnChanges: Bool, emit: @escaping @Sendable (Set<String>) -> Void) -> @Sendable () -> Void {
        guard !paths.isEmpty else { return {} }
        let receiver = Unmanaged.passRetained(Receiver(emit))
        var context = FSEventStreamContext(version: 0, info: receiver.toOpaque(), retain: nil, release: { info in
            if let info { Unmanaged<Receiver>.fromOpaque(info).release() }
        }, copyDescription: nil)
        var flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot
        if !includesOwnChanges { flags |= kFSEventStreamCreateFlagIgnoreSelf }
        guard let stream = FSEventStreamCreate(nil, callback, &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, FSEventStreamCreateFlags(flags)) else {
            return {}
        }
        FSEventStreamSetDispatchQueue(stream, DispatchQueue(label: "aster.files", qos: .utility))
        FSEventStreamStart(stream)
        let running = Protected<FSEventStreamRef?>(stream)
        return {
            guard let stream = running.withLock({ stream in defer { stream = nil }; return stream }) else { return }
            FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream)
        }
    }
}
