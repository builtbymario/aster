import AsterKit
import Foundation
import Testing
@testable import AsterStore

@Suite struct AuditTests {
    private let clock = TestClock()
    private func event(_ i: Int, action: String = "tool.run", target: String? = nil) -> AuditEvent {
        AuditEvent(date: clock.now + Double(i), action: action, actor: i % 2 == 0 ? "user" : "lumi", target: target ?? "t\(i)", outcome: "ok", detail: ["ñ": "\(i)", "a": "b"])
    }
    private func log(_ count: Int, key: [UInt8]? = nil) async throws -> AuditDatabase {
        let log = try AuditDatabase.inMemory(key: key, now: { [clock] in clock.now })
        for i in 1...count { await log.append(event(i)) }
        return log
    }

    @Test func appendsInOrderAndVerifies() async throws {
        let log = try await log(25)
        let page = try await log.entries(limit: 10)
        #expect(page.map(\.sequence) == Array((16...25).reversed()))
        #expect(page.first?.event == event(25))
        #expect(try await log.entries(limit: 100, before: 16).map(\.sequence) == Array((1...15).reversed()))
        let check = try await log.verify()
        #expect(check.isIntact && check.entries == 25 && !check.isSealed)
        #expect(try await AuditDatabase.inMemory().verify() == AuditVerification(entries: 0, broken: nil, isSealed: false))
    }
    @Test func filters() async throws {
        let log = try await log(10)
        await log.append(event(11, action: "toolbox", target: "50%_x")); await log.append(event(12, action: "policy.block"))
        #expect(try await log.count(AuditFilter(action: "tool.")) == 10)
        #expect(try await log.count(AuditFilter(action: "toolbox")) == 1)
        #expect(try await log.count(AuditFilter(actor: "user", outcome: "ok")) == 6)
        #expect(try await log.count(AuditFilter(target: "%_")) == 1)
        #expect(try await log.entries(AuditFilter(from: clock.now + 3, to: clock.now + 5)).map(\.sequence) == [4, 3])
    }

    @Test(arguments: [
        ("UPDATE entries SET target = 'otro' WHERE n = 7", 7, AuditVerification.Break.Reason.changed), ("UPDATE entries SET detail = NULL WHERE n = 3", 3, .changed),
        ("UPDATE entries SET detail = '{' WHERE n = 3", 3, .changed), ("UPDATE entries SET date = date + 1 WHERE n = 1", 1, .changed), ("UPDATE entries SET hash = zeroblob(32) WHERE n = 5", 5, .changed),
        ("DELETE FROM entries WHERE n = 4", 4, .missing), ("DELETE FROM entries WHERE n = 1", 1, .missing), ("DELETE FROM entries WHERE n >= 9", 9, .end), ("DELETE FROM entries", 1, .end), ("DELETE FROM head", 11, .end),
    ])
    func tamperingShows(_ sql: String, _ sequence: Int, _ reason: AuditVerification.Break.Reason) async throws {
        let log = try await log(10)
        try await log.flush()
        try await log.database.write { try $0.execute(sql) }
        #expect(try await log.verify().broken == .init(sequence: sequence, reason: reason))
    }
    @Test func aKeyCatchesARewrittenChain() async throws {
        let folder = try TemporaryFolder(), url = folder.file("audit.sqlite"), key = Array("secret".utf8)
        do {
            let log = try await AuditDatabase.open(at: url, key: key)
            await log.append(event(1))
            #expect(try await log.verify().isSealed)
            await log.close()
        }
        do {
            // Someone deletes the file and writes a new, consistent chain without the key.
            try FileManager.default.removeItem(at: url)
            let forged = try await AuditDatabase.open(at: url, key: Array("other".utf8))
            await forged.append(event(1, target: "inocente"))
            await forged.close()
        }
        #expect(try await AuditDatabase.open(at: url, key: key).verify().broken?.reason == .end)
    }
    @Test func purgingKeepsTheChainVerifiable() async throws {
        let log = try await log(20, key: [1, 2, 3])
        clock.advance(100)
        #expect(try await log.purge(before: clock.now - 100 + 11) == 10)
        #expect(try await log.purge(before: clock.now - 100 + 16) == 5)
        #expect(try await log.purge(before: clock.now - 1000) == 0)
        await log.append(event(200))
        let check = try await log.verify()
        #expect(check.isIntact && check.isSealed && check.entries == 8, "\(check)")
        #expect(try await log.entries().last?.sequence == 16)
        try await log.database.write { try $0.execute("DELETE FROM entries WHERE n = 16") }
        #expect(try await log.verify().broken == .init(sequence: 16, reason: .missing))
    }
    @Test func aForgedCheckpointShows() async throws {
        let log = try await log(20)
        clock.advance(100)
        try await log.purge(before: clock.now - 100 + 11)
        // Pretending the purge reached further, with a recalculated checksum.
        try await log.database.write { db in
            let hash = try #require(try db.first("SELECT hash FROM entries WHERE n = 14") { [UInt8]($0.data(0)) })
            try db.run("DELETE FROM entries WHERE n <= 14")
            try db.run("INSERT INTO checkpoints VALUES (14, ?, 4, 0, ?)", Data(hash), Data(AuditChain.seal("checkpoint", sequence: 14, hash: hash, key: nil)))
        }
        #expect(try await log.verify().broken?.reason == .checkpoint)
    }
    @Test func sendingToTheHubContinuesWhereItStopped() async throws {
        let log = try await log(12)
        let first = try await log.unsent(limit: 5)
        #expect(first.map(\.sequence) == [1, 2, 3, 4, 5])
        try await log.markSent(through: 5); try await log.markSent(through: 2)
        #expect(try await log.unsent().map(\.sequence) == Array(6...12))
        #expect(try await log.purge(before: clock.now + 1000, keepUnsent: true) == 5)
        try await log.markSent(through: 999)
        #expect(try await log.unsent().isEmpty)
        await log.append(event(50))
        #expect(try await log.unsent().count == 1, "A cursor beyond the end never hides later entries")
    }
    @Test func manyCallersAtOnceKeepOneChain() async throws {
        let folder = try TemporaryFolder(), log = try await AuditDatabase.open(at: folder.file("audit.sqlite")), other = try await AuditDatabase.open(at: folder.file("audit.sqlite"))
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<500 { group.addTask { await (i % 5 == 0 ? other : log).append(event(i)) } }
        }
        try await other.flush()
        let check = try await log.verify()
        #expect(check.isIntact && check.entries == 500)
    }
    @Test func eventsWaitWhenTheDiskRefuses() async throws {
        let log = try await log(1)
        try await log.flush()
        try await log.database.write { try $0.execute("ALTER TABLE entries RENAME TO away") }
        await log.append(event(2))
        await #expect(throws: AsterError.self) { try await log.flush() }
        try await log.database.write { try $0.execute("ALTER TABLE away RENAME TO entries") }
        await log.append(event(3))
        #expect(try await log.entries().map(\.event.target) == ["t3", "t2", "t1"])
        #expect(try await log.verify().isIntact)
    }
    @Test func aDamagedFileStartsANewChainAndSaysSo() async throws {
        let folder = try TemporaryFolder(), url = folder.file("audit.sqlite")
        try Data(repeating: 1, count: 5000).write(to: url)
        let log = try await AuditDatabase.open(at: url)
        #expect(log.recovery != nil)
        #expect(try await log.entries().first?.event.action == "audit.recovered")
    }

    // MARK: Export

    @Test func exportsCompleteAndPrivateFiles() async throws {
        let folder = try TemporaryFolder(), log = try await log(3), json = folder.file("a.jsonl"), csv = folder.file("a.csv")
        await log.append(AuditEvent(date: clock.now, action: "x", actor: "=1+1", target: "a,\"b\"\nc", outcome: "@SUM(A1)", detail: ["k": "v"]))
        try Data("viejo".utf8).write(to: json)
        #expect(try await log.export(.jsonl, to: json) == 4)
        let lines = try String(contentsOf: json, encoding: .utf8).split(separator: "\n")
        #expect(lines.count == 4)
        let last = try JSONValue(parsing: String(lines[3]))
        #expect(last["target"]?.string == "a,\"b\"\nc" && last["detail"]?["k"]?.string == "v" && last["sequence"]?.int == 4)
        #expect(try permissions(json) == 0o600)
        #expect(try await log.export(.csv, to: csv, filter: AuditFilter(action: "x")) == 1)
        let text = try String(contentsOf: csv, encoding: .utf8)
        #expect(text.contains(",'=1+1,\"a,\"\"b\"\"\nc\",'@SUM(A1),"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path).sorted() == ["a.csv", "a.jsonl"], "Nothing half written stays")
        await #expect(throws: AsterError.self) { try await log.export(.csv, to: folder.file("no/existe.csv")) }
    }
    @Test(arguments: [("=cmd|' /C calc'!A0", "'=cmd|' /C calc'!A0"), ("+1", "'+1"), ("-2", "'-2"), ("@a", "'@a"), ("\tx", "\"'\tx\""), (" =1", "' =1"), ("＝1", "'＝1"), ("a;b", "\"a;b\""), ("normal", "normal"), ("", "")])
    func spreadsheetsNeverRunACell(_ text: String, _ expected: String) { #expect(CSV.cell(text) == expected) }
}
