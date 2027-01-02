import AsterKit
import Foundation

public struct RetentionResult: Sendable, Hashable {
    public var conversations = 0
    public var messages = 0
    public var runs = 0
    public var cards = 0
}
public struct StoreStatistics: Sendable, Hashable {
    public var conversations: Int
    public var messages: Int
    /// Size of the database, its free space included.
    public var bytes: Int
}

/// Upkeep of the file. Nothing here runs on its own: the app calls it when it is idle.
extension WorkspaceDatabase {
    /// Deletes what has not been touched for `days`: conversations (pinned ones too, unless
    /// `keepPinned`), finished runs and closed cards. Lumi's continuous conversation stays and only
    /// loses its old messages. Work in progress is never deleted. Usage totals hold no content and stay.
    @discardableResult public func applyRetention(days: Int, keepPinned: Bool = false) async throws -> RetentionResult {
        guard days > 0 else { throw AsterError(.invalidInput, L("Indica cuántos días quieres conservar.")) }
        return try await transaction { t in
            let limit = t.now.addingTimeInterval(-Double(days) * 86400)
            var result = RetentionResult()
            let old = try t.db.all("SELECT id FROM conversations WHERE updated < ? AND kind <> 'lumi' AND status NOT IN ('running', 'waitingForUser') AND (pinned = 0 OR ? = 0)", limit, keepPinned) { $0.uuid(0) }
            for id in old.compactMap({ $0 }) {
                result.messages += try t.db.first("SELECT count(*) FROM messages WHERE conversation = (SELECT n FROM conversations WHERE id = ?)", id) { $0.int(0) } ?? 0
                result.conversations += try t.db.run("DELETE FROM conversations WHERE id = ?", id)
                t.note(.conversation(id)); t.note(.messages(id))
            }
            if !old.isEmpty { try t.unlinkMissingConversations() }
            for lumi in try t.db.all("SELECT n, id FROM conversations WHERE kind = 'lumi'", read: { ($0.int(0), $0.uuid(1)) }) {
                let deleted = try t.db.run("DELETE FROM messages WHERE conversation = ? AND date < ?", lumi.0, limit)
                result.messages += deleted
                if deleted > 0, let id = lumi.1 { t.note(.messages(id)) }
            }
            for id in try t.db.all("SELECT id FROM runs WHERE coalesce(ended, started) < ? AND status NOT IN ('running', 'waitingForUser')", limit, read: { $0.uuid(0) }).compactMap({ $0 }) {
                result.runs += try t.db.run("DELETE FROM runs WHERE id = ?", id)
                t.note(.run(id))
            }
            result.cards = try t.db.run("DELETE FROM feed WHERE created < ? AND state <> 'open'", limit)
            if result.cards > 0 { t.note(.feed) }
            return result
        }
    }

    /// Erases every row, the free space where they were, and the copies kept by earlier recoveries.
    public func deleteEverything() async throws {
        try await transaction { t in
            let conversations = try t.db.all("SELECT id FROM conversations") { $0.uuid(0) }
            for table in ["conversations", "messages", "message_blobs", "blobs", "memories", "tasks", "responsibilities", "projects", "feed", "run_steps", "runs", "usage", "models", "settings"] {
                try t.db.run("DELETE FROM \(table)")
            }
            for change in [StoreChange.projects, .memories, .tasks, .responsibilities, .feed, .usage, .settings] { t.note(change) }
            for id in conversations.compactMap({ $0 }) { t.note(.conversation(id)) }
        }
        let url = database.url
        try await database.onWriter { db in
            // The search index keeps deleted words until it is written again.
            try DatabaseFile.rebuildSearch(db)
            db.forgetStatements()
            try db.execute("VACUUM; PRAGMA wal_checkpoint(TRUNCATE)")
            for copy in url.map(DatabaseFile.damagedCopies) ?? [] { try FileManager.default.removeItem(at: copy) }
        }
    }

    /// Returns up to `megabytes` of free space to the disk, tidies the indexes and empties the log.
    public func compact(megabytes: Int = 64) async throws {
        try await database.onWriter { db in
            for table in try DatabaseFile.searchTables(db) { try db.execute("INSERT INTO \(table)(\(table), rank) VALUES('merge', 500)") }
            try db.execute("PRAGMA incremental_vacuum(\(max(1, megabytes) * 256)); PRAGMA optimize; PRAGMA wal_checkpoint(TRUNCATE)")
        }
    }
    /// Moves the log into the main file, for example before copying it.
    public func checkpoint() async throws { try await database.onWriter { try $0.execute("PRAGMA wal_checkpoint(TRUNCATE)") } }

    /// Reads the whole file and returns the problems found; empty when it is sound. With problems, the
    /// next `open` repairs the file or sets it aside.
    public func verifyIntegrity() async throws -> [String] {
        let url = database.url
        return try await database.onWriter { db in
            var problems = try DatabaseFile.problems(db)
            for table in try DatabaseFile.searchTables(db) {
                do { try db.execute("INSERT INTO \(table)(\(table), rank) VALUES('integrity-check', 1)") } catch { problems.append("\(table): \(error)") }
            }
            if let url, !problems.isEmpty { DatabaseFile.requestCheck(url) }
            return problems
        }
    }
    /// Writes the search index again from the saved texts.
    public func rebuildSearch() async throws { try await database.write { try DatabaseFile.rebuildSearch($0) } }

    public func statistics() async throws -> StoreStatistics {
        try await database.read { db in
            StoreStatistics(conversations: try db.integer("SELECT count(*) FROM conversations"), messages: try db.integer("SELECT count(*) FROM messages"),
                            bytes: try db.integer("PRAGMA page_count") * db.integer("PRAGMA page_size"))
        }
    }
}
