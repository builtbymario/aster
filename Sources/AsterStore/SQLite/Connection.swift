import CSQLite
import Foundation

/// One SQLite connection with its prepared statements. Not thread-safe: `Database` confines each
/// connection to one queue.
final class Connection {
    private final class Statement {
        let pointer: OpaquePointer
        var running = false
        init(_ pointer: OpaquePointer) { self.pointer = pointer }
        deinit { sqlite3_finalize(pointer) }
    }
    /// Asks a query to stop, also when it has not begun: SQLite forgets an interrupt that arrives early.
    private final class StopFlag: @unchecked Sendable {
        // `raised` is only touched while holding `lock`.
        private let lock = NSLock()
        private var raised = false
        var isRaised: Bool { get { lock.withLock { raised } } set { lock.withLock { raised = newValue } } }
    }
    private let handle: OpaquePointer
    private let stop = StopFlag()
    private var statements: [String: Statement] = [:]
    /// Pages waiting in the write-ahead log after the last commit; written by SQLite's hook.
    private let walPages = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
    private static let maximumStatements = 160

    init(path: String, readOnly: Bool = false) throws {
        var opened: OpaquePointer?
        let code = sqlite3_open_v2(path, &opened, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX, nil)
        guard code == SQLITE_OK, let opened else {
            let error = SQLiteError(code: code, message: opened.map { String(cString: sqlite3_errmsg($0)) } ?? "open")
            sqlite3_close_v2(opened)
            throw error
        }
        handle = opened
        walPages.initialize(to: 0)
        sqlite3_extended_result_codes(handle, 1)
        sqlite3_busy_timeout(handle, 5000)
        _ = aster_defensive(handle)
        sqlite3_wal_hook(handle, { context, _, _, pages in
            context?.assumingMemoryBound(to: Int32.self).pointee = pages
            return SQLITE_OK
        }, walPages)
        sqlite3_progress_handler(handle, 20_000, { context in
            guard let context else { return 0 }
            return Unmanaged<StopFlag>.fromOpaque(context).takeUnretainedValue().isRaised ? 1 : 0
        }, Unmanaged.passUnretained(stop).toOpaque())
        // Only shapes of SQL written here may run; a doctored schema cannot call unsafe functions.
        try execute("PRAGMA trusted_schema=OFF; PRAGMA temp_store=MEMORY; PRAGMA cache_size=-4000")
        if readOnly { try execute("PRAGMA query_only=ON") }
    }
    deinit {
        statements.removeAll()
        sqlite3_close_v2(handle)
        walPages.deallocate()
    }

    var changes: Int { Int(sqlite3_changes(handle)) }
    /// Stops the running statement, or the next one, from any thread; it fails with SQLITE_INTERRUPT.
    func interrupt() { stop.isRaised = true; sqlite3_interrupt(handle) }
    func allowQueries() { stop.isRaised = false }

    private func failure(_ code: Int32) -> SQLiteError { .init(code: code, message: String(cString: sqlite3_errmsg(handle))) }

    /// One or more statements without values.
    func execute(_ sql: String) throws {
        let code = sqlite3_exec(handle, sql, nil, nil, nil)
        guard code == SQLITE_OK else { throw failure(code) }
    }
    /// Runs a statement and returns how many rows it changed.
    @discardableResult func run(_ sql: String, _ values: (any SQLBindable)?...) throws -> Int { try run(sql, values) }
    @discardableResult func run(_ sql: String, _ values: [(any SQLBindable)?]) throws -> Int {
        try each(sql, values) { _ in }
        return changes
    }
    func all<T>(_ sql: String, _ values: (any SQLBindable)?..., read: (Row) throws -> T) throws -> [T] { try all(sql, values, read: read) }
    func all<T>(_ sql: String, _ values: [(any SQLBindable)?], read: (Row) throws -> T) throws -> [T] {
        var result: [T] = []
        try each(sql, values) { result.append(try read($0)) }
        return result
    }
    func first<T>(_ sql: String, _ values: (any SQLBindable)?..., read: (Row) throws -> T) throws -> T? {
        var result: T?
        try each(sql, values) { if result == nil { result = try read($0) } }
        return result
    }
    func each(_ sql: String, _ values: [(any SQLBindable)?] = [], _ body: (Row) throws -> Void) throws {
        let statement = try prepare(sql)
        statement.running = true
        defer { sqlite3_reset(statement.pointer); sqlite3_clear_bindings(statement.pointer); statement.running = false }
        for (offset, value) in values.enumerated() {
            guard let value else { continue }
            let code = value.bind(to: statement.pointer, at: Int32(offset + 1))
            guard code == SQLITE_OK else { throw failure(code) }
        }
        while true {
            switch sqlite3_step(statement.pointer) {
            case SQLITE_ROW: try body(Row(statement: statement.pointer))
            case SQLITE_DONE: return
            case let code: throw failure(code)
            }
        }
    }
    private func prepare(_ sql: String) throws -> Statement {
        if let cached = statements[sql], !cached.running { return cached }
        var pointer: OpaquePointer?
        let code = sqlite3_prepare_v3(handle, sql, -1, UInt32(SQLITE_PREPARE_PERSISTENT), &pointer, nil)
        guard code == SQLITE_OK, let pointer else { throw failure(code) }
        let statement = Statement(pointer)
        // The same SQL can be running further up (nested reads): that second copy is not kept.
        if statements[sql] == nil {
            if statements.count >= Self.maximumStatements { statements = statements.filter { $0.value.running } }
            statements[sql] = statement
        }
        return statement
    }
    /// Frees every idle statement: some commands (VACUUM) refuse to run next to open ones.
    func forgetStatements() { statements = statements.filter { $0.value.running } }

    func transaction<T>(_ begin: String = "BEGIN IMMEDIATE", _ body: () throws -> T) throws -> T {
        try run(begin)
        do {
            let result = try body()
            try run("COMMIT")
            return result
        } catch {
            // Some failures (disk full) already rolled back.
            if sqlite3_get_autocommit(handle) == 0 { _ = try? run("ROLLBACK") }
            throw error
        }
    }
    /// Copies the log into the file when it has grown. `PASSIVE` never waits for readers.
    func checkpointIfNeeded(pages: Int32 = 1000) {
        guard walPages.pointee >= pages else { return }
        sqlite3_wal_checkpoint_v2(handle, nil, SQLITE_CHECKPOINT_PASSIVE, nil, nil)
        walPages.pointee = 0
    }
    func integer(_ sql: String) throws -> Int { try first(sql) { $0.int(0) } ?? 0 }
}
