import AsterKit
import Foundation
import Testing
@testable import AsterStore

/// A folder that disappears with the test.
final class TemporaryFolder: Sendable {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("aster-store-" + UUID().uuidString)
    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }
    func file(_ name: String) -> URL { url.appendingPathComponent(name) }
}

/// A clock the test moves by hand.
final class TestClock: @unchecked Sendable {
    // `date` is only touched while holding `lock`.
    private let lock = NSLock()
    private var date = Date(timeIntervalSinceReferenceDate: 820_000_000)
    var now: Date { lock.withLock { date } }
    func advance(_ seconds: TimeInterval) { lock.withLock { date += seconds } }
}

func permissions(_ url: URL) throws -> Int { try #require(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber).intValue }

/// Reads exactly `count` changes, or fewer if the stream ends.
func take(_ count: Int, from stream: AsyncStream<StoreChange>) async -> [StoreChange] {
    var result: [StoreChange] = []
    for await change in stream { result.append(change); if result.count == count { break } }
    return result
}
