import AsterKit
import Foundation
import Testing
@testable import AsterStore

@Suite struct DatabaseTests {
    private static let first: @Sendable (Connection) throws -> Void = { try $0.execute("CREATE TABLE notes(n INTEGER PRIMARY KEY, text TEXT NOT NULL)") }
    private static let second: @Sendable (Connection) throws -> Void = { try $0.execute("ALTER TABLE notes ADD COLUMN stars INTEGER NOT NULL DEFAULT 0; UPDATE notes SET stars = length(text)") }
    private func schema(_ migrations: [@Sendable (Connection) throws -> Void]) -> Schema { Schema(applicationID: 77, migrations: migrations, adoptOrphans: { _ in }) }

    @Test func valuesReadBackIdentical() throws {
        let db = try Connection(path: ":memory:")
        let id = UUID(), date = Date(), data = Data([0, 255, 7]), text = "ñ «👩‍👩‍👧» \0 fin"
        try db.execute("CREATE TABLE t(a,b,c,d,e,f,g,h)")
        try db.run("INSERT INTO t VALUES (?,?,?,?,?,?,?,?)", id, date, data, text, "", Data(), nil, true)
        try db.each("SELECT * FROM t") { r in
            #expect(r.uuid(0) == id); #expect(r.date(1) == date); #expect(r.data(2) == data); #expect(r.text(3) == text)
            #expect(!r.isNull(4) && r.text(4).isEmpty); #expect(!r.isNull(5) && r.data(5).isEmpty); #expect(r.optional(6, r.int) == nil); #expect(r.bool(7))
            #expect(r.uuid(2) == nil, "Three bytes are not an id")
        }
    }
    @Test func theSameStatementCanRunInsideItself() throws {
        let db = try Connection(path: ":memory:")
        let sql = "SELECT value FROM json_each('[1,2,3]')"
        var pairs = 0
        try db.each(sql) { _ in try db.each(sql) { _ in pairs += 1 } }
        #expect(pairs == 9)
    }
    @Test func aFailedTransactionLeavesNothing() async throws {
        let database = Database(connection: try DatabaseFile.inMemory(schema([Self.first])), url: nil)
        await #expect(throws: AsterError.self) {
            try await database.write { db in
                try db.run("INSERT INTO notes(text) VALUES ('a')")
                try db.run("INSERT INTO notes(text) VALUES (?)", nil)
            }
        }
        #expect(try await database.read { try $0.integer("SELECT count(*) FROM notes") } == 0)
        try await database.write { _ = try $0.run("INSERT INTO notes(text) VALUES ('b')") }
        #expect(try await database.read { try $0.integer("SELECT count(*) FROM notes") } == 1)
    }

    // MARK: Files

    @Test func filesAndFolderArePrivate() throws {
        let folder = try TemporaryFolder(), url = folder.file("new/data.sqlite")
        let (db, recovery) = try DatabaseFile.open(url, schema: schema([Self.first]), now: Date())
        try db.run("INSERT INTO notes(text) VALUES ('x')")
        #expect(recovery == nil)
        #expect(try permissions(url.deletingLastPathComponent()) == 0o700)
        #expect(try permissions(url) == 0o600)
        #expect(try permissions(folder.file("new/data.sqlite-wal")) == 0o600)
    }
    @Test func migratesFromVersionOne() throws {
        let folder = try TemporaryFolder(), url = folder.file("data.sqlite")
        do {
            let (old, _) = try DatabaseFile.open(url, schema: schema([Self.first]), now: Date())
            try old.run("INSERT INTO notes(text) VALUES ('cuatro')")
        }
        let (db, recovery) = try DatabaseFile.open(url, schema: schema([Self.first, Self.second]), now: Date())
        #expect(recovery == nil)
        #expect(try db.integer("PRAGMA user_version") == 2)
        #expect(try db.integer("SELECT stars FROM notes") == 6)
    }
    @Test func aMigrationThatFailsChangesNothing() throws {
        let folder = try TemporaryFolder(), url = folder.file("data.sqlite")
        do { let (old, _) = try DatabaseFile.open(url, schema: schema([Self.first]), now: Date()); try old.run("INSERT INTO notes(text) VALUES ('a')") }
        let broken: @Sendable (Connection) throws -> Void = { try Self.second($0); try $0.execute("SELECT * FROM missing") }
        #expect(throws: AsterError.self) { try DatabaseFile.open(url, schema: schema([Self.first, broken]), now: Date()) }
        let (db, _) = try DatabaseFile.open(url, schema: schema([Self.first]), now: Date())
        #expect(try db.integer("PRAGMA user_version") == 1)
        #expect(try db.integer("SELECT count(*) FROM pragma_table_info('notes')") == 2)
    }
    @Test func refusesNewerAndForeignFilesWithoutTouchingThem() throws {
        let folder = try TemporaryFolder(), url = folder.file("data.sqlite")
        do { _ = try DatabaseFile.open(url, schema: schema([Self.first, Self.second]), now: Date()) }
        #expect(throws: AsterError.self) { try DatabaseFile.open(url, schema: schema([Self.first]), now: Date()) }
        #expect(throws: AsterError.self) { try DatabaseFile.open(url, schema: Schema(applicationID: 78, migrations: [Self.first]), now: Date()) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path).filter { $0.contains("damaged") }.isEmpty)
        #expect(try DatabaseFile.open(url, schema: schema([Self.first, Self.second]), now: Date()).1 == nil)
    }
    @Test func aFileThatIsNotADatabaseIsKeptAside() throws {
        let folder = try TemporaryFolder(), url = folder.file("data.sqlite"), garbage = Data((0..<9000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try garbage.write(to: url)
        let (db, recovery) = try DatabaseFile.open(url, schema: schema([Self.first]), now: Date())
        let kept = try #require(recovery)
        #expect(try Data(contentsOf: kept.damagedFile) == garbage)
        #expect(kept.recoveredRows == 0 && kept.message.contains(kept.damagedFile.lastPathComponent))
        #expect(try db.integer("SELECT count(*) FROM notes") == 0)
        #expect(DatabaseFile.damagedCopies(of: url).contains { $0.lastPathComponent == kept.damagedFile.lastPathComponent })
    }
    @Test func aDamagedPageLosesOnlyItsRows() throws {
        let folder = try TemporaryFolder(), url = folder.file("data.sqlite"), total = 2000
        do {
            let (db, _) = try DatabaseFile.open(url, schema: schema([Self.first]), now: Date())
            try db.transaction { for i in 0..<total { try db.run("INSERT INTO notes(text) VALUES (?)", "nota \(i) " + String(repeating: "x", count: 200)) } }
        }
        var bytes = try Data(contentsOf: url)
        let page = bytes.count / 4096 / 2 * 4096
        bytes.replaceSubrange(page..<page + 4096, with: Data(repeating: 0xAB, count: 4096))
        try bytes.write(to: url)
        DatabaseFile.requestCheck(url)
        let (db, recovery) = try DatabaseFile.open(url, schema: schema([Self.first]), now: Date())
        let recovered = try #require(recovery).recoveredRows
        #expect(recovered < total && recovered > total - 60, "\(recovered)")
        #expect(try db.integer("SELECT count(*) FROM notes") == recovered)
        #expect(try DatabaseFile.problems(db).isEmpty)
    }

    // MARK: Concurrency

    @Test func manyReadersAndWritersAtOnce() async throws {
        let folder = try TemporaryFolder()
        let (connection, _) = try DatabaseFile.open(folder.file("data.sqlite"), schema: schema([Self.first]), now: Date())
        let database = Database(connection: connection, url: folder.file("data.sqlite"))
        try await withThrowingTaskGroup(of: Void.self) { group in
            for writer in 0..<20 {
                group.addTask {
                    for i in 0..<10 {
                        // Two rows per transaction: a reader must never see an odd number.
                        try await database.write { db in
                            try db.run("INSERT INTO notes(text) VALUES (?)", "\(writer)-\(i)-a")
                            try db.run("INSERT INTO notes(text) VALUES (?)", "\(writer)-\(i)-b")
                        }
                    }
                }
                group.addTask {
                    for _ in 0..<20 {
                        let (a, b) = try await database.read { db in (try db.integer("SELECT count(*) FROM notes"), try db.integer("SELECT count(*) FROM notes")) }
                        #expect(a % 2 == 0 && a == b)
                    }
                }
            }
            try await group.waitForAll()
        }
        #expect(try await database.read { try $0.integer("SELECT count(*) FROM notes") } == 400)
    }
    @Test func twoProcessesCanShareAFile() async throws {
        let folder = try TemporaryFolder(), url = folder.file("data.sqlite")
        let a = Database(connection: try DatabaseFile.open(url, schema: schema([Self.first]), now: Date()).0, url: url)
        let b = Database(connection: try DatabaseFile.open(url, schema: schema([Self.first]), now: Date()).0, url: url)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for database in [a, b] { for i in 0..<50 { group.addTask { try await database.write { _ = try $0.run("INSERT INTO notes(text) VALUES (?)", "\(i)") } } } }
            try await group.waitForAll()
        }
        #expect(try await a.read { try $0.integer("SELECT count(*) FROM notes") } == 100)
    }
    @Test func cancellingARunningReadStopsIt() async throws {
        let folder = try TemporaryFolder(), url = folder.file("data.sqlite")
        let database = Database(connection: try DatabaseFile.open(url, schema: schema([Self.first]), now: Date()).0, url: url)
        let (started, signal) = AsyncStream<Void>.makeStream()
        let task = Task {
            try await database.read { db in
                signal.yield()
                // Would take minutes.
                return try db.integer("WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 5000000000) SELECT count(*) FROM c")
            }
        }
        for await _ in started { break }
        // Retried because the first interrupt can land just before the statement starts.
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try await database.read { try $0.integer("SELECT 7") } == 7, "The connection still works")
    }
    @Test func afterClosingEveryCallExplainsItself() async throws {
        let folder = try TemporaryFolder(), url = folder.file("data.sqlite")
        let database = Database(connection: try DatabaseFile.open(url, schema: schema([Self.first]), now: Date()).0, url: url)
        try await database.write { _ = try $0.run("INSERT INTO notes(text) VALUES ('x')") }
        _ = try await database.read { try $0.integer("SELECT 1") }
        await database.close()
        await #expect(throws: AsterError.self) { try await database.read { try $0.integer("SELECT 1") } }
        await #expect(throws: AsterError.self) { try await database.write { try $0.execute("SELECT 1") } }
    }
}
