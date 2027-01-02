import AsterKit
import Foundation

/// The tables of `aster.sqlite`. Ids are 16-byte blobs and dates are seconds since 2001. Every table
/// has its own integer key `n`, which stays the same after VACUUM so the search index can use it.
enum WorkspaceSchema {
    static let current = Schema(applicationID: 0x41535452, migrations: [version1], adoptOrphans: { connection in
        // Messages whose conversation was lost get a new one instead of disappearing.
        try connection.run("""
            INSERT INTO conversations(n, id, kind, title, status, created, updated, pinned, archived, unread, exposed)
            SELECT conversation, randomblob(16), 'chat', ?, 'idle', min(date), max(date), 0, 0, 0, 1 FROM messages
            WHERE conversation NOT IN (SELECT n FROM conversations) GROUP BY conversation
            """, L("Conversación recuperada"))
    })

    private static let version1: @Sendable (Connection) throws -> Void = { connection in
        try connection.execute(tables)
        for (table, columns) in [("messages", ["text"]), ("conversations", ["title"]), ("memories", ["text"]), ("tasks", ["title", "notes"]), ("projects", ["name", "goal", "instructions"])] {
            try connection.execute(searchIndex(table, columns))
        }
    }

    /// Words by Unicode rules, without accents: "reunion" finds "reunión".
    static let tokenizer = "unicode61 remove_diacritics 2"

    /// An FTS5 index that reads its text from `table`, kept in step by triggers.
    static func searchIndex(_ table: String, _ columns: [String]) -> String {
        let list = columns.joined(separator: ", "), index = table + "_fts"
        let old = columns.map { "OLD." + $0 }.joined(separator: ", "), new = columns.map { "NEW." + $0 }.joined(separator: ", ")
        let changed = columns.map { "OLD.\($0) IS NOT NEW.\($0)" }.joined(separator: " OR ")
        let add = "INSERT INTO \(index)(rowid, \(list)) VALUES (NEW.n, \(new));"
        let remove = "INSERT INTO \(index)(\(index), rowid, \(list)) VALUES ('delete', OLD.n, \(old));"
        return """
        CREATE VIRTUAL TABLE \(index) USING fts5(\(list), content='\(table)', content_rowid='n', tokenize='\(tokenizer)', prefix='2 3');
        CREATE TRIGGER \(table)_search_insert AFTER INSERT ON \(table) BEGIN \(add) END;
        CREATE TRIGGER \(table)_search_delete AFTER DELETE ON \(table) BEGIN \(remove) END;
        CREATE TRIGGER \(table)_search_update AFTER UPDATE OF \(list) ON \(table) WHEN \(changed) BEGIN \(remove) \(add) END;
        """
    }

    private static let tables = """
    CREATE TABLE models(n INTEGER PRIMARY KEY, provider TEXT NOT NULL, model TEXT NOT NULL, UNIQUE(provider, model));
    CREATE TABLE projects(n INTEGER PRIMARY KEY, id BLOB NOT NULL UNIQUE, name TEXT NOT NULL, goal TEXT NOT NULL, instructions TEXT NOT NULL,
        symbol TEXT NOT NULL, created REAL NOT NULL, archived INTEGER NOT NULL);
    CREATE TABLE conversations(n INTEGER PRIMARY KEY, id BLOB NOT NULL UNIQUE, kind TEXT NOT NULL, title TEXT NOT NULL,
        project BLOB REFERENCES projects(id) ON DELETE SET NULL, route_model INTEGER REFERENCES models(n), route_tier TEXT, effort TEXT, status TEXT NOT NULL,
        created REAL NOT NULL, updated REAL NOT NULL, pinned INTEGER NOT NULL, archived INTEGER NOT NULL, unread INTEGER NOT NULL, exposed INTEGER NOT NULL);
    CREATE INDEX conversations_recent ON conversations(archived, updated);
    CREATE INDEX conversations_project ON conversations(project, updated);
    CREATE TABLE messages(n INTEGER PRIMARY KEY, id BLOB NOT NULL UNIQUE, conversation INTEGER NOT NULL REFERENCES conversations(n) ON DELETE CASCADE,
        role TEXT NOT NULL, date REAL NOT NULL, model INTEGER REFERENCES models(n), text TEXT NOT NULL, parts BLOB);
    CREATE INDEX messages_conversation ON messages(conversation, date);
    CREATE TABLE blobs(hash BLOB PRIMARY KEY NOT NULL, data BLOB NOT NULL);
    CREATE TABLE message_blobs(message INTEGER NOT NULL REFERENCES messages(n) ON DELETE CASCADE, hash BLOB NOT NULL REFERENCES blobs(hash), PRIMARY KEY(message, hash)) WITHOUT ROWID;
    CREATE INDEX message_blobs_hash ON message_blobs(hash);
    CREATE TRIGGER blobs_unused AFTER DELETE ON message_blobs WHEN NOT EXISTS (SELECT 1 FROM message_blobs WHERE hash = OLD.hash)
        BEGIN DELETE FROM blobs WHERE hash = OLD.hash; END;
    CREATE TABLE memories(n INTEGER PRIMARY KEY, id BLOB NOT NULL UNIQUE, text TEXT NOT NULL, project BLOB REFERENCES projects(id) ON DELETE CASCADE,
        source TEXT NOT NULL, created REAL NOT NULL, updated REAL NOT NULL);
    CREATE INDEX memories_project ON memories(project, updated);
    CREATE TABLE tasks(n INTEGER PRIMARY KEY, id BLOB NOT NULL UNIQUE, title TEXT NOT NULL, notes TEXT NOT NULL, due REAL, done INTEGER NOT NULL,
        project BLOB REFERENCES projects(id) ON DELETE SET NULL, conversation BLOB, created REAL NOT NULL);
    CREATE INDEX tasks_project ON tasks(project, created);
    CREATE TABLE responsibilities(n INTEGER PRIMARY KEY, id BLOB NOT NULL UNIQUE, title TEXT NOT NULL, brief TEXT NOT NULL, wakes BLOB NOT NULL, autonomy TEXT NOT NULL,
        project BLOB REFERENCES projects(id) ON DELETE SET NULL, route_model INTEGER REFERENCES models(n), route_tier TEXT, enabled INTEGER NOT NULL,
        created REAL NOT NULL, ends REAL, last_run REAL, next_run REAL, notes TEXT NOT NULL, scope BLOB, hub INTEGER NOT NULL, problem TEXT);
    CREATE INDEX responsibilities_project ON responsibilities(project);
    CREATE TABLE feed(n INTEGER PRIMARY KEY, id BLOB NOT NULL UNIQUE, kind TEXT NOT NULL, title TEXT NOT NULL, body TEXT NOT NULL, actions BLOB, importance REAL NOT NULL,
        state TEXT NOT NULL, responsibility BLOB, conversation BLOB, sources BLOB, fingerprint TEXT NOT NULL, created REAL NOT NULL, why TEXT);
    CREATE INDEX feed_state ON feed(state, created);
    CREATE INDEX feed_created ON feed(created);
    CREATE INDEX feed_fingerprint ON feed(fingerprint);
    CREATE TABLE runs(n INTEGER PRIMARY KEY, id BLOB NOT NULL UNIQUE, feature TEXT NOT NULL, title TEXT NOT NULL, status TEXT NOT NULL, started REAL NOT NULL, ended REAL,
        conversation BLOB, responsibility BLOB, summary TEXT NOT NULL);
    CREATE INDEX runs_started ON runs(started);
    CREATE INDEX runs_feature ON runs(feature, started);
    CREATE TABLE run_steps(run INTEGER NOT NULL REFERENCES runs(n) ON DELETE CASCADE, position INTEGER NOT NULL, id BLOB NOT NULL, date REAL NOT NULL, title TEXT NOT NULL,
        detail TEXT NOT NULL, status TEXT NOT NULL, milliseconds REAL, PRIMARY KEY(run, position)) WITHOUT ROWID;
    CREATE TABLE usage(n INTEGER PRIMARY KEY, id BLOB NOT NULL UNIQUE, date REAL NOT NULL, model INTEGER NOT NULL REFERENCES models(n), feature TEXT NOT NULL, conversation BLOB,
        project BLOB, input INTEGER NOT NULL, output INTEGER NOT NULL, cached INTEGER NOT NULL, cache_write INTEGER NOT NULL, cost REAL, first_token REAL, total REAL NOT NULL);
    CREATE INDEX usage_date ON usage(date);
    CREATE TABLE settings(key TEXT PRIMARY KEY NOT NULL, value BLOB NOT NULL) WITHOUT ROWID;
    """
}
