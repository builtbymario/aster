/** Applied in order inside one transaction each. Never edit a released one: add another. */
export const migrations = [
  `
  CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL) STRICT, WITHOUT ROWID;
  CREATE TABLE settings(key TEXT PRIMARY KEY, value TEXT NOT NULL) STRICT, WITHOUT ROWID;
  -- Keys the Hub creates for itself, sealed with the master key.
  CREATE TABLE secrets(name TEXT PRIMARY KEY, sealed TEXT NOT NULL) STRICT, WITHOUT ROWID;

  CREATE TABLE teams(id TEXT PRIMARY KEY, name TEXT NOT NULL UNIQUE COLLATE NOCASE, created INTEGER NOT NULL) STRICT;
  CREATE TABLE users(
    id TEXT PRIMARY KEY, email TEXT NOT NULL UNIQUE COLLATE NOCASE, name TEXT NOT NULL, role TEXT NOT NULL,
    team TEXT REFERENCES teams(id) ON DELETE SET NULL, status TEXT NOT NULL, created INTEGER NOT NULL, seen INTEGER,
    password TEXT, totp TEXT, totp_step INTEGER NOT NULL DEFAULT 0, subject TEXT UNIQUE) STRICT;
  CREATE INDEX users_team ON users(team);
  CREATE TABLE recovery_codes(user TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE, hash TEXT NOT NULL, PRIMARY KEY(user, hash)) STRICT, WITHOUT ROWID;
  CREATE TABLE passkeys(
    id TEXT PRIMARY KEY, user TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE, name TEXT NOT NULL,
    public_key TEXT NOT NULL, algorithm INTEGER NOT NULL, counter INTEGER NOT NULL, created INTEGER NOT NULL, used INTEGER) STRICT;
  -- One-time codes: 'enroll' adds a device, 'web' opens an account in the dashboard.
  CREATE TABLE links(
    hash TEXT PRIMARY KEY, kind TEXT NOT NULL, user TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    created INTEGER NOT NULL, expires INTEGER NOT NULL, challenge TEXT, totp TEXT) STRICT;
  CREATE INDEX links_user ON links(user, kind);
  CREATE TABLE devices(
    id TEXT PRIMARY KEY, user TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE, name TEXT NOT NULL, platform TEXT NOT NULL,
    app_version TEXT NOT NULL, created INTEGER NOT NULL, seen INTEGER) STRICT;
  CREATE INDEX devices_user ON devices(user);
  CREATE TABLE tokens(hash TEXT PRIMARY KEY, device TEXT NOT NULL REFERENCES devices(id) ON DELETE CASCADE, expires INTEGER NOT NULL) STRICT, WITHOUT ROWID;
  CREATE INDEX tokens_device ON tokens(device);
  CREATE TABLE sessions(
    hash TEXT PRIMARY KEY, id TEXT NOT NULL UNIQUE, user TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE, csrf TEXT NOT NULL,
    created INTEGER NOT NULL, seen INTEGER NOT NULL, expires INTEGER NOT NULL, method TEXT NOT NULL, agent TEXT NOT NULL) STRICT, WITHOUT ROWID;
  CREATE INDEX sessions_user ON sessions(user);
  CREATE TABLE flows(
    hash TEXT PRIMARY KEY, kind TEXT NOT NULL, browser TEXT, data TEXT NOT NULL, expires INTEGER NOT NULL) STRICT, WITHOUT ROWID;
  CREATE TABLE throttle(key TEXT PRIMARY KEY, failures INTEGER NOT NULL, until INTEGER NOT NULL) STRICT, WITHOUT ROWID;

  CREATE TABLE connections(
    id TEXT PRIMARY KEY, name TEXT NOT NULL, vendor TEXT NOT NULL, base_url TEXT NOT NULL, key TEXT, apis TEXT NOT NULL,
    metered INTEGER NOT NULL, teams TEXT, enabled INTEGER NOT NULL, created INTEGER NOT NULL,
    health TEXT NOT NULL DEFAULT 'unknown', health_detail TEXT, checked INTEGER, synced INTEGER) STRICT;
  CREATE TABLE models(
    connection TEXT NOT NULL REFERENCES connections(id) ON DELETE CASCADE, id TEXT NOT NULL, name TEXT NOT NULL,
    context INTEGER, max_output INTEGER, capabilities TEXT NOT NULL, pricing TEXT, price_source TEXT, override TEXT,
    enabled INTEGER NOT NULL DEFAULT 1, manual INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(connection, id)) STRICT, WITHOUT ROWID;

  -- scope: '' is the whole company, otherwise a team id.
  CREATE TABLE policies(
    version INTEGER PRIMARY KEY AUTOINCREMENT, scope TEXT NOT NULL, policy TEXT NOT NULL, author TEXT, created INTEGER NOT NULL) STRICT;
  CREATE INDEX policies_scope ON policies(scope, version);

  -- scope: org, team, user, and each_team / each_user for the defaults.
  CREATE TABLE budgets(scope TEXT NOT NULL, target TEXT NOT NULL, usd REAL, rpm INTEGER, PRIMARY KEY(scope, target)) STRICT, WITHOUT ROWID;
  CREATE TABLE spend(scope TEXT NOT NULL, target TEXT NOT NULL, month TEXT NOT NULL, usd REAL NOT NULL, PRIMARY KEY(scope, target, month)) STRICT, WITHOUT ROWID;
  CREATE TABLE alerts(scope TEXT NOT NULL, target TEXT NOT NULL, month TEXT NOT NULL, threshold INTEGER NOT NULL, created INTEGER NOT NULL, PRIMARY KEY(scope, target, month, threshold)) STRICT, WITHOUT ROWID;
  -- Requests in flight, so a crash cannot make their cost disappear.
  CREATE TABLE reservations(id TEXT PRIMARY KEY, record TEXT NOT NULL) STRICT, WITHOUT ROWID;
  CREATE TABLE usage(
    id INTEGER PRIMARY KEY, request TEXT NOT NULL, date INTEGER NOT NULL, day TEXT NOT NULL, user TEXT NOT NULL, team TEXT, device TEXT,
    connection TEXT NOT NULL, vendor TEXT NOT NULL, model TEXT NOT NULL, feature TEXT NOT NULL, project TEXT, api TEXT NOT NULL, status TEXT NOT NULL,
    input INTEGER, output INTEGER, cached INTEGER, cache_write INTEGER, cost REAL, estimated INTEGER NOT NULL, first_ms INTEGER, total_ms INTEGER NOT NULL) STRICT;
  CREATE INDEX usage_day ON usage(day);
  CREATE INDEX usage_user ON usage(user, day);

  CREATE TABLE audit(
    seq INTEGER PRIMARY KEY, id TEXT NOT NULL UNIQUE, received INTEGER NOT NULL, date INTEGER NOT NULL, source TEXT NOT NULL,
    user TEXT, device TEXT, action TEXT NOT NULL, actor TEXT NOT NULL, target TEXT NOT NULL, outcome TEXT NOT NULL,
    detail TEXT NOT NULL, hash TEXT NOT NULL) STRICT;
  CREATE INDEX audit_date ON audit(date);
  CREATE INDEX audit_user ON audit(user, seq);
  CREATE INDEX audit_action ON audit(action, seq);
  CREATE TRIGGER audit_append_only BEFORE UPDATE ON audit BEGIN SELECT RAISE(ABORT, 'the audit log is append only'); END;
  CREATE TRIGGER audit_keep BEFORE DELETE ON audit
    WHEN OLD.seq > CAST(COALESCE((SELECT value FROM meta WHERE key = 'audit_pruned'), '0') AS INTEGER)
    BEGIN SELECT RAISE(ABORT, 'the audit log is append only'); END;

  CREATE TABLE webhooks(
    id TEXT PRIMARY KEY, name TEXT NOT NULL, url TEXT NOT NULL, secret TEXT NOT NULL, audit INTEGER NOT NULL, alerts INTEGER NOT NULL,
    enabled INTEGER NOT NULL, created INTEGER NOT NULL, cursor INTEGER NOT NULL, failures INTEGER NOT NULL DEFAULT 0,
    next INTEGER, last_status TEXT, last_date INTEGER) STRICT;
  CREATE TABLE outbox(id INTEGER PRIMARY KEY, webhook TEXT NOT NULL REFERENCES webhooks(id) ON DELETE CASCADE, body TEXT NOT NULL) STRICT;

  CREATE TABLE responsibilities(
    id TEXT NOT NULL PRIMARY KEY, user TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE, body TEXT NOT NULL, sources TEXT NOT NULL,
    enabled INTEGER NOT NULL, next INTEGER, last INTEGER, state TEXT NOT NULL DEFAULT '{}', failures INTEGER NOT NULL DEFAULT 0, problem TEXT) STRICT;
  CREATE INDEX responsibilities_next ON responsibilities(next) WHERE enabled = 1;
  CREATE INDEX responsibilities_user ON responsibilities(user);
  CREATE TABLE cards(
    id TEXT PRIMARY KEY, user TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE, responsibility TEXT, body TEXT NOT NULL,
    state TEXT NOT NULL, fingerprint TEXT NOT NULL, updated INTEGER NOT NULL, UNIQUE(user, fingerprint)) STRICT;
  CREATE INDEX cards_user ON cards(user, updated);
  `,
];
