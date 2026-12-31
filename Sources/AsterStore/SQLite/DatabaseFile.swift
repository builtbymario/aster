import AsterKit
import CSQLite
import Foundation

/// The tables of one kind of file and how to reach them from any earlier version.
struct Schema: Sendable {
    /// Marks the file as ours, so another app's database is never migrated by mistake.
    var applicationID: Int
    /// `migrations[n]` takes the file from version n to n + 1.
    var migrations: [@Sendable (Connection) throws -> Void]
    /// Set when readable rows of a damaged file should be copied to the new one. Runs after the copy,
    /// before rows whose parent was lost are dropped, to give them a new parent.
    var adoptOrphans: (@Sendable (Connection) throws -> Void)?
}

/// What happened when a damaged file was found while opening.
public struct StoreRecovery: Sendable, Hashable {
    /// The damaged file, kept next to the new one.
    public var damagedFile: URL
    public var recoveredRows: Int
    /// For the person.
    public var message: String
}

/// Opens, checks, migrates and repairs a database file.
enum DatabaseFile {
    /// After an abrupt end, larger files are not checked while opening: it would delay the start. An
    /// error while using them, or `verifyIntegrity`, asks for a check at the next one.
    private static let automaticCheckLimit = 16 << 20

    static func open(_ url: URL, schema: Schema, now: Date) throws -> (Connection, StoreRecovery?) {
        do {
            try prepareFolderAndFile(url)
            do { return (try openHealthy(url, schema: schema), nil) }
            catch let error as SQLiteError where error.isDamage { return try recover(url, schema: schema, now: now) }
        } catch let error as SQLiteError { throw error.forPerson }
    }
    static func inMemory(_ schema: Schema) throws -> Connection {
        let connection = try Connection(path: ":memory:")
        try connection.execute("PRAGMA foreign_keys=ON")
        try migrate(connection, schema: schema)
        return connection
    }

    /// Asks the next start to check the whole file.
    static func requestCheck(_ url: URL) { _ = FileManager.default.createFile(atPath: checkMarker(url).path, contents: nil, attributes: [.posixPermissions: 0o600]) }
    private static func checkMarker(_ url: URL) -> URL { sibling(url, "-check") }
    private static func sibling(_ url: URL, _ suffix: String) -> URL { URL(fileURLWithPath: url.path + suffix) }
    private static func size(_ url: URL) -> Int { (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0 }

    private static func prepareFolderAndFile(_ url: URL) throws {
        let files = FileManager.default, folder = url.deletingLastPathComponent()
        do {
            if !files.fileExists(atPath: folder.path) { try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
            if !files.fileExists(atPath: url.path), !files.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) { throw CocoaError(.fileWriteNoPermission) }
            // SQLite gives the log files the same permissions as the main file.
            for file in [url, sibling(url, "-wal"), sibling(url, "-shm")] where files.fileExists(atPath: file.path) {
                try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            }
        } catch { throw SQLiteError(code: SQLITE_CANTOPEN, message: error.localizedDescription) }
    }

    private static func openHealthy(_ url: URL, schema: Schema) throws -> Connection {
        let marker = checkMarker(url), asked = FileManager.default.fileExists(atPath: marker.path)
        // A clean exit removes the log, so finding one means the last session ended abruptly.
        let abrupt = size(sibling(url, "-wal")) > 0 && size(url) <= automaticCheckLimit
        let connection = try Connection(path: url.path)
        try connection.execute("PRAGMA auto_vacuum=INCREMENTAL")
        let owner = try connection.integer("PRAGMA application_id"), version = try connection.integer("PRAGMA user_version")
        guard owner == schema.applicationID || (owner == 0 && version == 0) else {
            throw AsterError(.storage, LF("El archivo %@ no es de Aster. Elige otra ubicación.", url.lastPathComponent))
        }
        guard version <= schema.migrations.count else {
            throw AsterError(.storage, L("Estos datos son de una versión más reciente de Aster. Actualiza la app para abrirlos."))
        }
        if asked || abrupt { try check(connection) }
        try connection.execute("PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA checkpoint_fullfsync=ON; PRAGMA journal_size_limit=16777216; PRAGMA foreign_keys=ON")
        try migrate(connection, schema: schema)
        if asked { try? FileManager.default.removeItem(at: marker) }
        return connection
    }

    static func migrate(_ connection: Connection, schema: Schema) throws {
        guard try connection.integer("PRAGMA user_version") < schema.migrations.count else { return }
        // Read the version again inside: another process may have migrated in between.
        try connection.transaction {
            let current = try connection.integer("PRAGMA user_version")
            for migration in schema.migrations.dropFirst(current) { try migration(connection) }
            try connection.execute("PRAGMA application_id=\(schema.applicationID); PRAGMA user_version=\(schema.migrations.count)")
        }
    }

    /// Throws SQLITE_CORRUPT when the file is damaged. A damaged search index alone is rebuilt.
    static func check(_ connection: Connection) throws {
        var problems = try problems(connection)
        if !problems.isEmpty, problems.allSatisfy({ $0.localizedCaseInsensitiveContains("fts5") }) {
            try rebuildSearch(connection)
            problems = try self.problems(connection)
        }
        if let problem = problems.first { throw SQLiteError(code: SQLITE_CORRUPT, message: problem) }
    }
    static func problems(_ connection: Connection) throws -> [String] {
        try connection.all("PRAGMA quick_check(20)") { $0.text(0) }.filter { $0 != "ok" }
    }
    static func rebuildSearch(_ connection: Connection) throws {
        for table in try searchTables(connection) { try connection.execute("INSERT INTO \(table)(\(table)) VALUES('rebuild')") }
    }
    static func searchTables(_ connection: Connection) throws -> [String] {
        try connection.all("SELECT name FROM sqlite_master WHERE type='table' AND sql LIKE 'CREATE VIRTUAL TABLE%fts5%'") { $0.text(0) }
    }

    // MARK: Recovery

    /// Files set aside by earlier recoveries of `url`.
    static func damagedCopies(of url: URL) -> [URL] {
        let folder = url.deletingLastPathComponent(), prefix = url.deletingPathExtension().lastPathComponent + "-damaged-"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasPrefix(prefix) }.map { folder.appendingPathComponent($0) }
    }
    private static func recover(_ url: URL, schema: Schema, now: Date) throws -> (Connection, StoreRecovery) {
        let stamp = Int(now.timeIntervalSince1970), base = url.deletingPathExtension()
        var aside = base.deletingLastPathComponent().appendingPathComponent("\(base.lastPathComponent)-damaged-\(stamp).sqlite"), attempt = 1
        while FileManager.default.fileExists(atPath: aside.path) {
            aside = base.deletingLastPathComponent().appendingPathComponent("\(base.lastPathComponent)-damaged-\(stamp)-\(attempt).sqlite"); attempt += 1
        }
        do {
            try FileManager.default.moveItem(at: url, to: aside)
            if FileManager.default.fileExists(atPath: sibling(url, "-wal").path) { try FileManager.default.moveItem(at: sibling(url, "-wal"), to: sibling(aside, "-wal")) }
        } catch { throw SQLiteError(code: SQLITE_CANTOPEN, message: error.localizedDescription) }
        try? FileManager.default.removeItem(at: sibling(url, "-shm"))
        try? FileManager.default.removeItem(at: checkMarker(url))
        try prepareFolderAndFile(url)
        let connection = try openHealthy(url, schema: schema)
        let rows = schema.adoptOrphans.map { var salvage = Salvage(connection); return salvage.copy(from: aside, adoptOrphans: $0) } ?? 0
        let message = rows > 0
            ? LF("El archivo de datos estaba dañado. Aster ha recuperado %@ elementos y guarda el original en %@.", String(rows), aside.lastPathComponent)
            : LF("El archivo de datos estaba dañado y Aster ha empezado uno nuevo. El original se conserva en %@.", aside.lastPathComponent)
        return (connection, .init(damagedFile: aside, recoveredRows: rows, message: message))
    }
}

/// Copies every row that can still be read from a damaged file of the same version. Rows are read with
/// their own connection: a failed read inside a write transaction would spoil the new file's too.
private struct Salvage {
    private let connection: Connection
    /// Reads that may still fail before giving up on a hopeless file.
    private var allowance = 20_000
    init(_ connection: Connection) { self.connection = connection }

    mutating func copy(from damaged: URL, adoptOrphans: (Connection) throws -> Void) -> Int {
        do {
            let source = try Connection(path: damaged.path, readOnly: true)
            guard try source.integer("PRAGMA user_version") == connection.integer("PRAGMA user_version") else { return 0 }
            try connection.execute("PRAGMA foreign_keys=OFF")
            defer { try? connection.execute("PRAGMA foreign_keys=ON") }
            return try connection.transaction {
                let tables = try connection.all("""
                    SELECT name FROM sqlite_master WHERE type='table' AND sql NOT LIKE 'CREATE VIRTUAL%'
                    AND name NOT LIKE '%\\_fts\\_%' ESCAPE '\\' AND name NOT LIKE 'sqlite\\_%' ESCAPE '\\' ORDER BY rowid
                    """) { $0.text(0) }
                var rows = 0
                for table in tables { rows += try copy(table: table, from: source) }
                try adoptOrphans(connection)
                let orphans = try connection.all("SELECT \"table\", rowid FROM pragma_foreign_key_check WHERE rowid IS NOT NULL") { ($0.text(0), $0.int(1)) }
                for (table, row) in orphans { try connection.execute("DELETE FROM \(table) WHERE rowid=\(row)") }
                return rows
            }
        } catch { return 0 }
    }
    private mutating func copy(table: String, from source: Connection) throws -> Int {
        let columns = try connection.all("SELECT name, type, pk FROM pragma_table_info(?)", table) { ($0.text(0), $0.text(1), $0.int(2)) }
        let list = columns.map { "\"\($0.0)\"" }.joined(separator: ","), marks = columns.map { _ in "?" }.joined(separator: ",")
        let insert = "INSERT OR IGNORE INTO \(table)(\(list)) VALUES (\(marks))", count = Int32(columns.count)
        guard let key = columns.first(where: { $0.2 == 1 && $0.1 == "INTEGER" })?.0 else {
            return try read(source, "SELECT \(list) FROM \(table)", [], insert, count).rows
        }
        let last = (try? source.first("SELECT \(key) FROM \(table) ORDER BY \(key) DESC LIMIT 1") { $0.int(0) }) ?? 1 << 20
        return try copy(source, "SELECT \(list) FROM \(table) WHERE \(key) BETWEEN ? AND ? ORDER BY \(key)", 1, last, insert, count)
    }
    /// Halves the range around unreadable pages until only the lost rows are left out.
    private mutating func copy(_ source: Connection, _ select: String, _ low: Int, _ high: Int, _ insert: String, _ columns: Int32) throws -> Int {
        guard low <= high, allowance > 0 else { return 0 }
        let (rows, complete) = try read(source, select, [low, high], insert, columns)
        guard !complete else { return rows }
        allowance -= 1
        guard low < high else { return rows }
        let middle = low + (high - low) / 2
        return try rows + copy(source, select, low, middle, insert, columns) + copy(source, select, middle + 1, high, insert, columns)
    }
    /// Copies rows until the end or the first unreadable one. Failing to write still throws.
    private func read(_ source: Connection, _ select: String, _ range: [Int], _ insert: String, _ columns: Int32) throws -> (rows: Int, complete: Bool) {
        var rows = 0, writing: Error?
        do {
            try source.each(select, range) { row in
                do { rows += try connection.run(insert, (0..<columns).map { RawColumn(row: row, index: $0) }) } catch { writing = error; throw error }
            }
            return (rows, true)
        } catch { if let writing { throw writing }; return (rows, false) }
    }
}
