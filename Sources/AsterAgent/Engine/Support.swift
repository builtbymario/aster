import AsterKit
import Foundation

/// Time, injected so tests never wait.
public struct AgentClock: Sendable {
    public var now: @Sendable () -> Date
    public var sleep: @Sendable (TimeInterval) async throws -> Void
    public init(now: @escaping @Sendable () -> Date, sleep: @escaping @Sendable (TimeInterval) async throws -> Void) { self.now = now; self.sleep = sleep }
    public static let system = AgentClock(now: { Date() }, sleep: { try await Task.sleep(for: .seconds($0)) })
}

/// Resumes one waiter with whichever result comes first.
private final class FirstResult<T: Sendable>: @unchecked Sendable { // every access holds `lock`
    private let lock = NSLock()
    private var result: Result<T, Error>?
    private var waiter: CheckedContinuation<T, Error>?

    func settle(_ value: Result<T, Error>) {
        let waiting: CheckedContinuation<T, Error>? = lock.withLock {
            guard result == nil else { return nil }
            result = value
            defer { waiter = nil }
            return waiter
        }
        waiting?.resume(with: value)
    }
    func wait(_ continuation: CheckedContinuation<T, Error>) {
        let ready: Result<T, Error>? = lock.withLock { if result == nil { waiter = continuation }; return result }
        if let ready { continuation.resume(with: ready) }
    }
}

/// Runs `operation` and returns the moment it ends, the caller is cancelled or the time is up, even
/// when the operation ignores cancellation: a stuck tool must never keep the person waiting.
func abandonable<T: Sendable>(timeout: TimeInterval? = nil, clock: AgentClock = .system, _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
    let first = FirstResult<T>()
    let work = Task {
        do { first.settle(.success(try await operation())) } catch { first.settle(.failure(error)) }
    }
    let timer = timeout.map { seconds in
        Task {
            try await clock.sleep(seconds)
            first.settle(.failure(AsterError(.timeout, L("La herramienta ha tardado demasiado y se ha dejado de esperar."))))
            work.cancel()
        }
    }
    defer { timer?.cancel() }
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { first.wait($0) }
    } onCancel: {
        first.settle(.failure(CancellationError()))
        work.cancel()
    }
}

/// Runs to the end even when the caller was cancelled: what must be written after a stop.
func shielded(_ operation: @escaping @Sendable () async -> Void) async { await Task { await operation() }.value }

extension String {
    /// The characters between two UTF-8 offsets, moved to whole characters. Constant time to reach.
    func slice(from start: Int, count: Int) -> Substring {
        let total = utf8.count, lower = min(max(0, start), total), upper = min(total, lower + max(0, count))
        return self[boundary(lower)..<boundary(upper)]
    }
    private func boundary(_ offset: Int) -> Index {
        var index = utf8.index(utf8.startIndex, offsetBy: offset)
        while index > startIndex, index.samePosition(in: unicodeScalars) == nil { index = utf8.index(before: index) }
        return index
    }
    func shortened(to limit: Int) -> String { utf8.count <= limit ? self : slice(from: 0, count: limit) + "…" }
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    /// Lowercase, without accents or punctuation, one space between words: to compare what people write.
    var folded: String {
        folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }
}

/// Aster's version of any error, so the person always reads something useful.
func asterError(_ error: Error) -> AsterError {
    if let error = error as? AsterError { return error }
    return AsterError(.internalError, L("Algo ha fallado. Inténtalo de nuevo.") + " (" + String(describing: type(of: error)) + ")")
}
