import { chmodSync, mkdirSync } from 'node:fs';
import { dirname } from 'node:path';
import { DatabaseSync, backup } from 'node:sqlite';
import { ConfigError } from './config.mjs';
import { migrations } from './migrations.mjs';

/** SQLite in WAL mode with cached statements. One process, one connection: transactions never interleave. */
export class Database {
  #statements = new Map();
  #depth = 0;
  constructor(path) {
    if (path !== ':memory:') mkdirSync(dirname(path), { recursive: true, mode: 0o700 });
    this.path = path;
    this.sqlite = new DatabaseSync(path, { enableForeignKeyConstraints: true });
    if (path !== ':memory:') chmodSync(path, 0o600);
    this.sqlite.exec('PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL; PRAGMA busy_timeout = 5000; PRAGMA temp_store = MEMORY; PRAGMA cache_size = -16000;');
  }
  #prepare(sql) {
    let statement = this.#statements.get(sql);
    if (!statement) this.#statements.set(sql, statement = this.sqlite.prepare(sql));
    return statement;
  }
  get(sql, ...values) { return this.#prepare(sql).get(...values); }
  all(sql, ...values) { return this.#prepare(sql).all(...values); }
  run(sql, ...values) { return this.#prepare(sql).run(...values); }
  /** Runs synchronous work atomically. Nested calls join the outer transaction. */
  tx(work) {
    if (this.#depth > 0) return work();
    this.sqlite.exec('BEGIN IMMEDIATE');
    this.#depth++;
    try { const result = work(); this.sqlite.exec('COMMIT'); return result; }
    catch (error) { this.sqlite.exec('ROLLBACK'); throw error; }
    finally { this.#depth--; }
  }
  migrate() {
    const from = this.sqlite.prepare('PRAGMA user_version').get().user_version;
    if (from > migrations.length) throw new ConfigError(`The database is from a newer Aster Hub (schema ${from}). Install that version or a later one.`);
    for (let version = from; version < migrations.length; version++) {
      this.tx(() => { this.sqlite.exec(migrations[version]); this.sqlite.exec(`PRAGMA user_version = ${version + 1}`); });
    }
    return { from, to: migrations.length };
  }
  meta(key) { return this.get('SELECT value FROM meta WHERE key = ?', key)?.value; }
  setMeta(key, value) { this.run('INSERT INTO meta(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value', key, String(value)); }
  /** A consistent copy while the Hub keeps working. */
  async backup(path) { await backup(this.sqlite, path); chmodSync(path, 0o600); }
  close() { this.#statements.clear(); this.sqlite.close(); }
}
