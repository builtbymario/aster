import { randomUUID } from 'node:crypto';
import { setImmediate as breathe } from 'node:timers/promises';
import { csvLine } from '../core/csv.mjs';
import { DAY, iso } from '../core/time.mjs';

const COLUMNS = 'seq, id, received, date, source, user, device, action, actor, target, outcome, detail, hash';
/** The exact text each link of the chain covers. */
const canonical = row => JSON.stringify([row.seq, row.id, row.received, row.date, row.source, row.user, row.device, row.action, row.actor, row.target, row.outcome, row.detail]);
const clip = (text, max) => { const clean = String(text ?? '').replace(/[\u0000-\u001f\u007f]/g, ' '); return clean.length > max ? `${clean.slice(0, max - 1)}…` : clean; };

/**
 * Append-only log. Each entry carries a keyed hash of itself and the one before, so changing,
 * removing or reordering entries in the database file shows when verifying.
 */
export function createAudit({ db, secrets, now, settings, onRecord = () => {} }) {
  const head = () => {
    const last = db.get('SELECT seq, hash FROM audit ORDER BY seq DESC LIMIT 1');
    if (last) return last;
    const [seq, hash] = (db.meta('audit_anchor') ?? '0.').split('.');
    return { seq: Number(seq), hash };
  };
  const seal = (seq, hash, kind) => `${seq}.${hash}.${secrets.auditMAC(kind, `${seq}.${hash}`)}`;
  function unseal(value, kind) {
    const [seq, hash, mac] = (value ?? '').split('.');
    return value && secrets.auditMAC(kind, `${seq}.${hash}`) === mac ? { seq: Number(seq), hash } : null;
  }

  function append(event) {
    const last = head();
    const row = {
      seq: last.seq + 1, id: event.id, received: now(), date: event.date ?? now(), source: event.source, user: event.user ?? null, device: event.device ?? null,
      action: clip(event.action, 80), actor: clip(event.actor, 40), target: clip(event.target, 300), outcome: clip(event.outcome, 80),
      detail: JSON.stringify(Object.fromEntries(Object.entries(event.detail ?? {}).filter(([, value]) => value !== undefined && value !== null).slice(0, 24).map(([key, value]) => [clip(key, 60), clip(value, 500)]))),
    };
    row.hash = secrets.auditMAC(last.hash, canonical(row));
    db.run(`INSERT INTO audit(${COLUMNS}) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      row.seq, row.id, row.received, row.date, row.source, row.user, row.device, row.action, row.actor, row.target, row.outcome, row.detail, row.hash);
    db.setMeta('audit_head', seal(row.seq, row.hash, 'head'));
  }

  function where(filters) {
    const clauses = [], values = [];
    const add = (sql, ...bound) => { clauses.push(sql); values.push(...bound); };
    if (filters.from !== undefined) add('a.date >= ?', filters.from);
    if (filters.to !== undefined) add('a.date < ?', filters.to);
    if (filters.user) add('a.user = ?', filters.user);
    if (filters.source) add('a.source = ?', filters.source);
    if (filters.action) add("a.action LIKE ? ESCAPE '\\'", `${filters.action.replace(/[\\%_]/g, '\\$&')}%`);
    if (filters.outcome) add('a.outcome = ?', filters.outcome);
    if (filters.search) {
      const like = `%${filters.search.replace(/[\\%_]/g, '\\$&')}%`;
      add("(a.target LIKE ? ESCAPE '\\' OR a.detail LIKE ? ESCAPE '\\' OR u.email LIKE ? ESCAPE '\\' OR u.name LIKE ? ESCAPE '\\')", like, like, like, like);
    }
    return { sql: clauses.length ? `WHERE ${clauses.join(' AND ')}` : '', values };
  }
  const present = row => ({
    seq: row.seq, id: row.id, date: iso(row.date), received: iso(row.received), source: row.source, user: row.user && { id: row.user, name: row.name, email: row.email },
    device: row.device, action: row.action, actor: row.actor, target: row.target, outcome: row.outcome, detail: JSON.parse(row.detail), hash: row.hash,
  });
  const select = filter => `SELECT a.*, u.name, u.email FROM audit a LEFT JOIN users u ON u.id = a.user ${filter}`;

  return {
    /**
     * @param {{action: string, actor?: string, target: string, outcome?: string, detail?: object, user?: string, device?: string}} event
     */
    record(event) {
      db.tx(() => append({ id: randomUUID(), source: 'hub', actor: 'user', outcome: 'ok', ...event }));
      onRecord();
    },
    /** Events a device kept while working. Sending the same ones again changes nothing. */
    upload(user, device, events) {
      let accepted = 0;
      db.tx(() => {
        for (const event of events) {
          // Ids are private to each person: nobody can take another's id to hide an event.
          const id = `${user}/${event.id}`;
          if (db.get('SELECT 1 AS found FROM audit WHERE id = ?', id)) continue;
          append({ ...event, id, source: 'device', user, device });
          accepted++;
        }
      });
      if (accepted) onRecord();
      return { accepted, duplicates: events.length - accepted };
    },
    search(filters, { limit, offset }) {
      const { sql, values } = where(filters);
      return {
        total: db.get(`SELECT COUNT(*) AS total FROM audit a LEFT JOIN users u ON u.id = a.user ${sql}`, ...values).total,
        events: db.all(`${select(sql)} ORDER BY a.seq DESC LIMIT ? OFFSET ?`, ...values, limit, offset).map(present),
      };
    },
    /** The last things people changed, without the flow of model requests. */
    recent: limit => db.all(`${select("WHERE a.source = 'hub' AND a.action NOT IN ('model.request', 'lumi.run', 'device.refresh')")} ORDER BY a.seq DESC LIMIT ?`, limit).map(present),
    actions: () => db.all('SELECT DISTINCT action FROM audit ORDER BY action').map(row => row.action),
    /** Rows after `seq` in order, for forwarding. */
    after: (seq, limit) => db.all(`${select('WHERE a.seq > ?')} ORDER BY a.seq LIMIT ?`, seq, limit).map(present),
    last: () => head().seq,
    async *export(filters, format) {
      const { sql, values } = where(filters);
      const keys = ['seq', 'id', 'date', 'received', 'source', 'user', 'email', 'device', 'action', 'actor', 'target', 'outcome', 'detail', 'hash'];
      if (format === 'csv') yield csvLine(keys);
      for (let seq = 0; ;) {
        const rows = db.all(`${select(sql ? `${sql} AND a.seq > ?` : 'WHERE a.seq > ?')} ORDER BY a.seq LIMIT 1000`, ...values, seq);
        if (!rows.length) return;
        seq = rows.at(-1).seq;
        yield rows.map(row => format === 'csv' ? csvLine(keys.map(key => key === 'date' || key === 'received' ? iso(row[key]) : row[key])) : `${JSON.stringify(present(row))}\n`).join('');
        await breathe();
      }
    },
    /** Walks the whole chain. Pauses between blocks so requests keep flowing. */
    async verify() {
      const pruned = Number(db.meta('audit_pruned') ?? 0);
      const anchor = pruned ? unseal(db.meta('audit_anchor'), 'anchor') : { seq: 0, hash: '' };
      if (!anchor || anchor.seq !== pruned) return { valid: false, checked: 0, broken: pruned + 1 };
      const end = unseal(db.meta('audit_head'), 'head');
      let { seq, hash } = anchor, checked = 0;
      for (;;) {
        const rows = db.all(`SELECT ${COLUMNS} FROM audit WHERE seq > ? ORDER BY seq LIMIT 2000`, seq);
        if (!rows.length) break;
        for (const row of rows) {
          if (row.seq !== seq + 1 || secrets.auditMAC(hash, canonical(row)) !== row.hash) return { valid: false, checked, broken: seq + 1 };
          ({ seq, hash } = row); checked++;
        }
        await breathe();
      }
      // The last entries may be missing: the sealed head says where the chain has to end.
      if (end ? end.seq > seq : checked > 0) return { valid: false, checked, broken: seq + 1 };
      return { valid: true, checked, last: seq };
    },
    /** Drops what is older than the retention, keeping the hash the rest hangs from. */
    prune() {
      const limit = now() - settings.all.auditDays * DAY;
      return db.tx(() => {
        // Only a whole prefix may go; entries from devices can carry an older date than their place in the chain.
        const row = db.get('SELECT seq, hash FROM audit WHERE seq < COALESCE((SELECT MIN(seq) FROM audit WHERE received >= ?), 9e15) ORDER BY seq DESC LIMIT 1', limit);
        if (!row) return 0;
        db.setMeta('audit_pruned', row.seq);
        db.setMeta('audit_anchor', seal(row.seq, row.hash, 'anchor'));
        return Number(db.run('DELETE FROM audit WHERE seq <= ?', row.seq).changes);
      });
    },
  };
}
