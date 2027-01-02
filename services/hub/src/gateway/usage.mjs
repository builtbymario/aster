import { csvLine } from '../core/csv.mjs';
import { invalid } from '../core/errors.mjs';
import { DAY, iso, localDay } from '../core/time.mjs';

const GROUPS = { day: 'g.day', user: 'g.user', team: 'g.team', connection: 'g.connection', model: "g.connection || '/' || g.model", feature: 'g.feature', project: 'g.project' };
const SUMS = 'COUNT(*) AS requests, SUM(g.input) AS input, SUM(g.output) AS output, SUM(g.cached) AS cached, SUM(g.cost) AS cost, SUM(g.cost IS NULL) AS unknown, SUM(g.estimated) AS estimated, SUM(g.status = \'error\') AS errors';

/** One row per model request: who, which model, tokens, cost and time. Never what was said. */
export function createUsage({ db, settings, now }) {
  const day = value => /^\d{4}-\d\d-\d\d$/.test(value) && !Number.isNaN(Date.parse(value)) ? value : (() => { throw invalid('from, to: usa fechas como 2026-12-31.', 'from, to: use dates such as 2026-12-31.'); })();
  function where(filters) {
    const today = localDay(now(), settings.all.timeZone);
    const from = filters.from ? day(filters.from) : `${today.slice(0, 7)}-01`, to = filters.to ? day(filters.to) : today;
    if (from > to) throw invalid('from: debe ser anterior a to.', 'from: must be before to.');
    const clauses = ['g.day >= ?', 'g.day <= ?'], values = [from, to];
    for (const key of ['user', 'team', 'connection', 'feature']) if (filters[key]) { clauses.push(`g.${key} = ?`); values.push(filters[key]); }
    if (filters.model) { clauses.push("g.connection || '/' || g.model = ?"); values.push(filters.model); }
    return { sql: `WHERE ${clauses.join(' AND ')}`, values, from, to };
  }
  const clean = row => ({ ...row, input: row.input ?? 0, output: row.output ?? 0, cached: row.cached ?? 0, unknown: row.unknown ?? 0, estimated: row.estimated ?? 0, errors: row.errors ?? 0,
    // Nothing known is "unknown", not zero.
    cost: row.requests === 0 ? 0 : row.cost });
  const labelled = {
    user: 'SELECT id, name, email AS detail FROM users', team: 'SELECT id, name, NULL AS detail FROM teams',
  };

  return {
    write(record) {
      const cost = record.cost ?? null;
      db.run(`INSERT INTO usage(request, date, day, user, team, device, connection, vendor, model, feature, project, api, status, input, output, cached, cache_write, cost, estimated, first_ms, total_ms)
        VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      record.request, record.date, localDay(record.date, settings.all.timeZone), record.user, record.team ?? null, record.device ?? null, record.connection, record.vendor, record.model, record.feature, record.project ?? null, record.api, record.status,
      record.input ?? null, record.output ?? null, record.cached ?? null, record.cacheWrite ?? null, cost, record.estimated ? 1 : 0, record.first_ms ?? null, record.total_ms ?? 0);
    },
    report(filters, group, { limit, offset }) {
      if (!GROUPS[group]) throw invalid(`group: debe ser uno de ${Object.keys(GROUPS).join(', ')}.`, `group: must be one of ${Object.keys(GROUPS).join(', ')}.`);
      const { sql, values, from, to } = where(filters), key = GROUPS[group];
      const total = clean(db.get(`SELECT ${SUMS} FROM usage g ${sql}`, ...values));
      const count = db.get(`SELECT COUNT(DISTINCT COALESCE(${key}, '')) AS total FROM usage g ${sql}`, ...values).total;
      const rows = db.all(`SELECT ${key} AS key, ${SUMS} FROM usage g ${sql} GROUP BY ${key} ORDER BY ${group === 'day' ? 'key' : 'cost DESC, requests DESC'} LIMIT ? OFFSET ?`, ...values, group === 'day' ? 400 : limit, group === 'day' ? 0 : offset).map(clean);
      if (labelled[group]) { const names = new Map(db.all(labelled[group]).map(row => [row.id, row])); for (const row of rows) { row.name = names.get(row.key)?.name ?? null; row.detail = names.get(row.key)?.detail ?? null; } }
      return { from, to, total, count, rows };
    },
    async *export(filters) {
      const { sql, values } = where(filters);
      const keys = ['date', 'day', 'user', 'email', 'team', 'connection', 'vendor', 'model', 'feature', 'project', 'api', 'status', 'input', 'output', 'cached', 'cache_write', 'cost', 'estimated', 'first_ms', 'total_ms', 'request'];
      yield csvLine(keys);
      for (let id = 0; ;) {
        const rows = db.all(`SELECT g.*, u.email FROM usage g LEFT JOIN users u ON u.id = g.user ${sql} AND g.id > ? ORDER BY g.id LIMIT 1000`, ...values, id);
        if (!rows.length) return;
        id = rows.at(-1).id;
        yield rows.map(row => csvLine(keys.map(key => key === 'date' ? iso(row.date) : key === 'cost' ? row.cost ?? 'unknown' : row[key]))).join('');
      }
    },
    prune: () => Number(db.run('DELETE FROM usage WHERE date < ?', now() - settings.all.usageDays * DAY).changes),
  };
}
