import AsterKit
import Foundation

public struct AuditFilter: Sendable, Hashable {
    public var from: Date?
    public var to: Date?
    /// "tool.run" for one action; "tool." for every action that begins like that.
    public var action: String?
    public var actor: String?
    public var outcome: String?
    /// Text inside the target.
    public var target: String?
    public init(from: Date? = nil, to: Date? = nil, action: String? = nil, actor: String? = nil, outcome: String? = nil, target: String? = nil) {
        self.from = from; self.to = to; self.action = action; self.actor = actor; self.outcome = outcome; self.target = target
    }
}

/// The record of what Aster did: `audit.sqlite`, append-only, each entry chained to the previous one.
public final class AuditDatabase: AuditLog {
    let database: Database
    private let queue = AuditQueue()
    private let key: [UInt8]?
    private let now: @Sendable () -> Date
    /// Set when the file was damaged at opening and a new chain began.
    public let recovery: StoreRecovery?

    private init(database: Database, key: [UInt8]?, recovery: StoreRecovery?, now: @escaping @Sendable () -> Date) {
        self.database = database; self.key = key; self.recovery = recovery; self.now = now
    }
    /// `key` (from the Keychain) signs the end of the chain. Without it, `verify` detects edits and
    /// gaps, but not somebody who recalculates the whole file.
    public static func open(at url: URL, key: [UInt8]? = nil, now: @escaping @Sendable () -> Date = { Date() }) async throws -> AuditDatabase {
        let audit = try await offPool {
            let (connection, recovery) = try DatabaseFile.open(url, schema: AuditSchema.current, now: now())
            return AuditDatabase(database: Database(connection: connection, url: url), key: key, recovery: recovery, now: now)
        }
        if let recovery = audit.recovery {
            await audit.append(AuditEvent(date: now(), action: "audit.recovered", actor: "aster", target: recovery.damagedFile.lastPathComponent, outcome: "new_chain"))
        }
        return audit
    }
    public static func inMemory(key: [UInt8]? = nil, now: @escaping @Sendable () -> Date = { Date() }) throws -> AuditDatabase {
        AuditDatabase(database: Database(connection: try DatabaseFile.inMemory(AuditSchema.current), url: nil), key: key, recovery: nil, now: now)
    }
    public func close() async { try? await flush(); await database.close() }

    // MARK: Appending

    /// Returns at once; events are written in batches moments later. Use `flush` when it must be on
    /// disk before going on. Events that cannot be written wait for the next attempt.
    public func append(_ event: AuditEvent) async {
        if queue.add(event.trimmed) { database.enqueue { [self] in writeQueued($0) } }
    }
    /// Waits until everything appended so far is on disk, or says why it cannot be.
    public func flush() async throws {
        let failure: Error? = await withCheckedContinuation { continuation in
            database.enqueue { [self] db in writeQueued(db); continuation.resume(returning: queue.failure) }
        }
        if let failure { throw (failure as? SQLiteError)?.forPerson ?? failure }
    }
    private func writeQueued(_ db: Connection?) {
        let (events, lost) = queue.take()
        guard !events.isEmpty || lost > 0 else { return }
        do {
            guard let db else { throw AsterError(.storage, L("La auditoría está cerrada. Vuelve a abrir Aster.")) }
            try db.transaction {
                var chain = try AuditWriter(db, key: key)
                if lost > 0 { try chain.append(UUID(), AuditEvent(date: now(), action: "audit.gap", actor: "aster", target: "audit", outcome: "lost", detail: ["events": String(lost)])) }
                for (id, event) in events { try chain.append(id, event) }
                try chain.finish()
            }
            queue.succeeded()
        } catch { queue.putBack(events, lost: lost, failure: error) }
    }

    // MARK: Reading

    /// Newest first; `before` is the sequence of the last entry of the previous page.
    public func entries(_ filter: AuditFilter = AuditFilter(), limit: Int = 100, before: Int? = nil) async throws -> [AuditEntry] {
        try await flush()
        return try await database.read { db in
            var conditions = filter.conditions
            if let before { conditions.add("n < ?", before) }
            return try db.all(AuditSchema.entries + conditions.sql + " ORDER BY n DESC LIMIT ?", conditions.values + [max(0, limit)], read: AuditSchema.read).compactMap { $0 }
        }
    }
    public func count(_ filter: AuditFilter = AuditFilter()) async throws -> Int {
        try await flush()
        return try await database.read { db in try db.all("SELECT count(*) FROM entries" + filter.conditions.sql, filter.conditions.values) { $0.int(0) }.first ?? 0 }
    }

    /// Recalculates the whole chain and reports the first entry that does not fit.
    public func verify() async throws -> AuditVerification {
        try await flush()
        return try await database.read { [key] db in try AuditVerifier(db, key: key).run() }
    }

    // MARK: Retention

    /// Deletes the entries older than `date`, from the beginning and without leaving gaps. The last
    /// deleted hash stays in a signed checkpoint, and the purge itself is recorded, so what remains
    /// can still be verified. With `keepUnsent`, entries the Hub has not received are kept.
    @discardableResult public func purge(before date: Date, keepUnsent: Bool = false) async throws -> Int {
        try await flush()
        return try await database.write { [key, now] db in
            var last = try db.first("SELECT coalesce((SELECT min(n) - 1 FROM entries WHERE date >= ?), (SELECT max(n) FROM entries), 0)", date) { $0.int(0) } ?? 0
            if keepUnsent { last = min(last, try AuditSchema.sent(db)) }
            guard let hash = try db.first("SELECT hash FROM entries WHERE n = ?", last, read: { [UInt8]($0.data(0)) }) else { return 0 }
            let removed = try db.run("DELETE FROM entries WHERE n <= ?", last), seal = AuditChain.seal("checkpoint", sequence: last, hash: hash, key: key)
            try db.run("INSERT INTO checkpoints(n, hash, removed, date, seal) VALUES (?, ?, ?, ?, ?)", last, Data(hash), removed, now(), Data(seal))
            var chain = try AuditWriter(db, key: key)
            try chain.append(UUID(), AuditEvent(date: now(), action: AuditSchema.purge, actor: "aster", target: "audit", outcome: "done",
                                                detail: ["through": String(last), "removed": String(removed), "seal": seal.hexString]))
            try chain.finish()
            return removed
        }
    }

    // MARK: Sending to the Hub

    /// The next entries to send, oldest first.
    public func unsent(limit: Int = 500) async throws -> [AuditEntry] {
        try await flush()
        return try await database.read { db in
            try db.all(AuditSchema.entries + " WHERE n > ? ORDER BY n LIMIT ?", try AuditSchema.sent(db), max(0, limit), read: AuditSchema.read).compactMap { $0 }
        }
    }
    /// Remembers that everything up to `sequence` reached the Hub. It never goes back.
    public func markSent(through sequence: Int) async throws {
        try await database.write { db in
            try db.run("INSERT INTO state(key, value) VALUES ('sent', min(?, coalesce((SELECT max(n) FROM entries), 0))) ON CONFLICT(key) DO UPDATE SET value = max(value, excluded.value)", sequence)
        }
    }

    /// Reads every matching entry in order, without loading them all at once.
    func each(_ filter: AuditFilter, _ body: @escaping @Sendable (AuditEntry) throws -> Void) async throws {
        try await flush()
        try await database.read { db in
            try db.each(AuditSchema.entries + filter.conditions.sql + " ORDER BY n", filter.conditions.values) { if let entry = AuditSchema.read($0) { try body(entry) } }
        }
    }
}

extension AuditFilter {
    fileprivate var conditions: Filter {
        var filter = Filter()
        if let from { filter.add("date >= ?", from) }
        if let to { filter.add("date < ?", to) }
        if let action { action.hasSuffix(".") ? filter.add("action", beginsWith: action) : filter.add("action = ?", action) }
        if let actor { filter.add("actor = ?", actor) }
        if let outcome { filter.add("outcome = ?", outcome) }
        if let target, !target.isEmpty { filter.add("instr(target, ?)", target) }
        return filter
    }
}
extension AuditEvent {
    /// The log records what happened, not contents: an oversized field is cut.
    fileprivate var trimmed: AuditEvent {
        let sizes = [action, actor, target, outcome].map(\.utf8.count) + detail.values.map(\.utf8.count)
        if detail.count <= 64, sizes.allSatisfy({ $0 <= 200 }) { return self }
        func cut(_ text: String, _ limit: Int) -> String { text.utf8.count <= limit ? text : String(text.prefix(limit)) + "…" }
        var event = self
        event.action = cut(action, 200); event.actor = cut(actor, 200); event.target = cut(target, 2000); event.outcome = cut(outcome, 500)
        event.detail = Dictionary(uniqueKeysWithValues: detail.sorted { $0.key < $1.key }.prefix(64).map { ($0.key, cut($0.value, 2000)) })
        return event
    }
}

/// Events waiting to be written.
private final class AuditQueue: @unchecked Sendable {
    // Every field is only touched while holding `lock`.
    private let lock = NSLock()
    private var events: [(UUID, AuditEvent)] = []
    private var lost = 0
    private var scheduled = false
    private var problem: Error?
    /// If the disk refuses writes for long, memory must not grow without end. What is lost is counted.
    private static let maximum = 20_000

    /// True when a write has to be scheduled.
    func add(_ event: AuditEvent) -> Bool {
        lock.withLock {
            if events.count < Self.maximum { events.append((UUID(), event)) } else { lost += 1 }
            defer { scheduled = true }
            return !scheduled
        }
    }
    func take() -> ([(UUID, AuditEvent)], Int) {
        lock.withLock { defer { events = []; lost = 0; scheduled = false }; return (events, lost) }
    }
    func succeeded() { lock.withLock { problem = nil } }
    func putBack(_ failed: [(UUID, AuditEvent)], lost count: Int, failure: Error) {
        lock.withLock {
            let all = failed + events
            events = Array(all.prefix(Self.maximum)); lost += count + all.count - events.count; problem = failure
        }
    }
    var failure: Error? { lock.withLock { problem } }
}

enum AuditSchema {
    static let purge = "audit.purge"
    static let current = Schema(applicationID: 0x41535441, migrations: [{ try $0.execute("""
        CREATE TABLE entries(n INTEGER PRIMARY KEY, id BLOB NOT NULL UNIQUE, date REAL NOT NULL, action TEXT NOT NULL, actor TEXT NOT NULL, target TEXT NOT NULL, outcome TEXT NOT NULL,
            detail TEXT, hash BLOB NOT NULL);
        CREATE INDEX entries_date ON entries(date);
        CREATE INDEX entries_action ON entries(action);
        CREATE TABLE checkpoints(n INTEGER PRIMARY KEY, hash BLOB NOT NULL, removed INTEGER NOT NULL, date REAL NOT NULL, seal BLOB NOT NULL);
        CREATE TABLE head(one INTEGER PRIMARY KEY CHECK (one = 1), n INTEGER NOT NULL, hash BLOB NOT NULL, seal BLOB);
        CREATE TABLE state(key TEXT PRIMARY KEY NOT NULL, value INTEGER NOT NULL) WITHOUT ROWID;
        """) }])

    static let entries = "SELECT n, id, date, action, actor, target, outcome, detail, hash FROM entries"
    /// nil when the row cannot be an entry any more.
    static func read(_ r: Row) -> AuditEntry? {
        guard let id = r.uuid(1) else { return nil }
        var detail: [String: String] = [:]
        if !r.isNull(7) {
            guard let stored = try? JSONDecoder().decode([String: String].self, from: Data(r.text(7).utf8)) else { return nil }
            detail = stored
        }
        return AuditEntry(sequence: r.int(0), id: id, event: AuditEvent(date: r.date(2), action: r.text(3), actor: r.text(4), target: r.text(5), outcome: r.text(6), detail: detail), hash: [UInt8](r.data(8)))
    }
    static func sent(_ db: Connection) throws -> Int { try db.integer("SELECT value FROM state WHERE key = 'sent'") }
    /// Where the remaining chain starts: the last checkpoint, or the beginning.
    static func start(_ db: Connection) throws -> (sequence: Int, hash: [UInt8], seal: [UInt8]?) {
        try db.first("SELECT n, hash, seal FROM checkpoints ORDER BY n DESC LIMIT 1") { ($0.int(0), [UInt8]($0.data(1)), [UInt8]($0.data(2))) } ?? (0, AuditChain.genesis, nil)
    }
}

/// Adds entries to the end of the chain, inside a transaction.
private struct AuditWriter {
    private let db: Connection
    private let key: [UInt8]?
    private var sequence: Int
    private var hash: [UInt8]

    init(_ db: Connection, key: [UInt8]?) throws {
        self.db = db; self.key = key
        // Read from the file every time: the command line may have written too.
        let start = try AuditSchema.start(db)
        (sequence, hash) = try db.first("SELECT n, hash FROM entries ORDER BY n DESC LIMIT 1") { ($0.int(0), [UInt8]($0.data(1))) } ?? (start.sequence, start.hash)
    }
    mutating func append(_ id: UUID, _ event: AuditEvent) throws {
        sequence += 1
        hash = AuditChain.hash(previous: hash, sequence: sequence, id: id, event: event)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let detail = event.detail.isEmpty ? nil : String(decoding: try encoder.encode(event.detail), as: UTF8.self)
        try db.run("INSERT INTO entries(n, id, date, action, actor, target, outcome, detail, hash) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
                   sequence, id, event.date, event.action, event.actor, event.target, event.outcome, detail, Data(hash))
    }
    func finish() throws {
        try db.run("INSERT INTO head(one, n, hash, seal) VALUES (1, ?, ?, ?) ON CONFLICT(one) DO UPDATE SET n = excluded.n, hash = excluded.hash, seal = excluded.seal",
                   sequence, Data(hash), key.map { Data(AuditChain.seal("head", sequence: sequence, hash: hash, key: $0)) })
    }
}

private struct AuditVerifier {
    private struct Stop: Error { var broken: AuditVerification.Break }
    let db: Connection
    let key: [UInt8]?
    init(_ db: Connection, key: [UInt8]?) { self.db = db; self.key = key }

    func run() throws -> AuditVerification {
        let start = try AuditSchema.start(db)
        var previous = start.hash, expected = start.sequence + 1, count = 0, purgeSeal: String?
        var result = AuditVerification(entries: 0, broken: nil, isSealed: false)
        if let seal = start.seal, seal != AuditChain.seal("checkpoint", sequence: start.sequence, hash: start.hash, key: key) {
            result.broken = .init(sequence: expected, reason: .checkpoint)
            return result
        }
        do {
            try db.each(AuditSchema.entries + " ORDER BY n") { row in
                let sequence = row.int(0)
                guard sequence == expected else { throw Stop(broken: .init(sequence: expected, reason: .missing)) }
                guard let entry = AuditSchema.read(row), entry.hash == AuditChain.hash(previous: previous, sequence: sequence, id: entry.id, event: entry.event) else {
                    throw Stop(broken: .init(sequence: sequence, reason: .changed))
                }
                if entry.event.action == AuditSchema.purge, entry.event.detail["through"] == String(start.sequence) { purgeSeal = entry.event.detail["seal"] }
                previous = entry.hash; expected += 1; count += 1
            }
        } catch let stop as Stop { result.entries = count; result.broken = stop.broken; return result }
        result.entries = count
        if let seal = start.seal, purgeSeal != seal.hexString { result.broken = .init(sequence: start.sequence + 1, reason: .checkpoint); return result }
        let head = try db.first("SELECT n, hash, seal FROM head") { ($0.int(0), [UInt8]($0.data(1)), $0.optional(2, $0.data).map { [UInt8]($0) }) }
        guard head?.0 ?? 0 == expected - 1, head?.1 ?? AuditChain.genesis == previous else { result.broken = .init(sequence: expected, reason: .end); return result }
        if let key, let head, let seal = head.2 {
            guard seal == AuditChain.seal("head", sequence: head.0, hash: head.1, key: key) else { result.broken = .init(sequence: head.0, reason: .end); return result }
            result.isSealed = true
        }
        return result
    }
}
