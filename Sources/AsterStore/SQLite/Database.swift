import AsterKit
import CSQLite
import Foundation

/// A SQLite file with one writer and a few concurrent readers (WAL). Every statement runs on a
/// private queue, never on the cooperative thread pool. In memory there is a single connection.
final class Database: @unchecked Sendable {
    // Why it is safe: `writer` is only touched on `writerQueue`, and the reader pool only while
    // holding `lock`.
    private final class Reader: @unchecked Sendable {
        // `connection` is only touched on `queue`.
        let queue = DispatchQueue(label: "aster.store.read", qos: .userInitiated)
        private var connection: Connection?
        func open(_ path: String) throws -> Connection {
            if let connection { return connection }
            let opened = try Connection(path: path, readOnly: true)
            connection = opened
            return opened
        }
        /// After whatever it is reading.
        func close() async { await withCheckedContinuation { continuation in queue.async { self.connection = nil; continuation.resume() } } }
    }
    /// A read that can be cancelled while it waits or while it runs.
    private final class ReadTicket: @unchecked Sendable {
        private let lock = NSLock()
        private var running: Connection?
        private var cancelled = false
        func begin(_ connection: Connection) -> Bool {
            lock.withLock {
                guard !cancelled else { return false }
                connection.allowQueries()
                running = connection
                return true
            }
        }
        func end() { lock.withLock { running?.allowQueries(); running = nil } }
        func cancel() { lock.withLock { cancelled = true; running?.interrupt() } }
        var isCancelled: Bool { lock.withLock { cancelled } }
    }
    private typealias ReadJob = @Sendable (Result<Connection, Error>) -> Void

    let url: URL?
    private let writerQueue = DispatchQueue(label: "aster.store.write", qos: .userInitiated)
    private var writer: Connection?
    private let lock = NSLock()
    private var idle: [Reader] = []
    private var readers: [Reader] = []
    private var waiting: [ReadJob] = []
    private var closed = false
    private static let maximumReaders = 4

    /// `connection` must not be used by anyone else afterwards.
    init(connection: Connection, url: URL?) { writer = connection; self.url = url }

    private static var closedError: AsterError { .init(.storage, L("Los datos de Aster están cerrados. Vuelve a abrir la app.")) }

    // MARK: Writing

    /// Runs `body` in one transaction and returns when it is on disk. `committed` runs right after
    /// the commit, before the caller continues. Cancelling the caller does not undo a write.
    @discardableResult func write<T: Sendable>(_ body: @escaping @Sendable (Connection) throws -> T, committed: @escaping @Sendable (T) -> Void = { _ in }) async throws -> T {
        try await onWriter { connection in
            let result = try connection.transaction { try body(connection) }
            committed(result)
            return result
        }
    }
    /// Work that cannot run inside a transaction (VACUUM, checkpoints, attached files).
    func onWriter<T: Sendable>(_ body: @escaping @Sendable (Connection) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            writerQueue.async { [self] in
                guard let writer else { return continuation.resume(throwing: Self.closedError) }
                do { continuation.resume(returning: try body(writer)) } catch { continuation.resume(throwing: translate(error)) }
                // After answering, so nobody waits for it.
                writer.checkpointIfNeeded()
            }
        }
    }
    /// Queues work for the writer without waiting for it. `body` gets nil when the file is closed.
    func enqueue(_ body: @escaping @Sendable (Connection?) -> Void) {
        writerQueue.async { [self] in body(writer); writer?.checkpointIfNeeded() }
    }

    // MARK: Reading

    /// Runs `body` over one consistent snapshot. Cancelling the task stops the query.
    func read<T: Sendable>(_ body: @escaping @Sendable (Connection) throws -> T) async throws -> T {
        let ticket = ReadTicket()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                submit { [self] source in
                    do {
                        let connection = try source.get()
                        guard ticket.begin(connection) else { throw CancellationError() }
                        defer { ticket.end() }
                        continuation.resume(returning: try connection.transaction("BEGIN") { try body(connection) })
                    } catch { continuation.resume(throwing: ticket.isCancelled ? CancellationError() : translate(error)) }
                }
            }
        } onCancel: { ticket.cancel() }
    }
    private func submit(_ job: @escaping ReadJob) {
        guard let url else {
            return writerQueue.async { [self] in job(writer.map { .success($0) } ?? .failure(Self.closedError)) }
        }
        lock.lock()
        if closed { lock.unlock(); return job(.failure(Self.closedError)) }
        let reader: Reader
        if let free = idle.popLast() { reader = free }
        else if readers.count < Self.maximumReaders { reader = Reader(); readers.append(reader) }
        else { waiting.append(job); lock.unlock(); return }
        lock.unlock()
        start(job, on: reader, path: url.path)
    }
    private func start(_ job: @escaping ReadJob, on reader: Reader, path: String) {
        reader.queue.async { [self] in
            job(Result { try reader.open(path) })
            lock.lock()
            let next = waiting.isEmpty ? nil : waiting.removeFirst()
            if next == nil, !closed { idle.append(reader) }
            lock.unlock()
            if let next { start(next, on: reader, path: path) }
        }
    }

    /// Finishes what is under way and closes every connection. Later calls fail with a clear error.
    /// The writer goes last, so it empties and removes the log.
    func close() async {
        let (open, unserved) = lock.withLock {
            closed = true
            defer { readers = []; idle = []; waiting = [] }
            return (readers, waiting)
        }
        for job in unserved { job(.failure(Self.closedError)) }
        for reader in open { await reader.close() }
        await withCheckedContinuation { continuation in
            writerQueue.async { [self] in writer = nil; continuation.resume() }
        }
    }

    private func translate(_ error: Error) -> Error {
        guard let error = error as? SQLiteError else { return error }
        if error.isDamage, let url { DatabaseFile.requestCheck(url) }
        return error.forPerson
    }
}

/// Runs blocking work (opening files, parsing big imports) away from the cooperative pool.
func offPool<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async { continuation.resume(with: Result { try body() }) }
    }
}
