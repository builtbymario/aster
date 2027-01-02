import { createHmac, randomBytes, randomUUID } from 'node:crypto';
import { notFound } from '../core/errors.mjs';
import { iso } from '../core/time.mjs';

const BATCH = 200, GATHER = 5_000;
export const signature = (secret, time, body) => `t=${time},v1=${createHmac('sha256', secret).update(`${time}.${body}`).digest('hex')}`;

/**
 * Sends the audit log and budget alerts to the company's own systems. The audit needs no queue: each
 * destination remembers the last entry it confirmed, so an outage only delays it.
 */
export function createWebhooks({ db, vault, network, audit, settings, now, poke, log }) {
  let rows = null;
  /** When each one with news should be tried; gathers a few seconds of entries in one request. */
  const due = new Map();
  const load = () => rows ??= db.all('SELECT * FROM webhooks ORDER BY name COLLATE NOCASE');
  const forget = () => { rows = null; };
  const required = id => load().find(row => row.id === id) ?? (() => { throw notFound('Ese destino ya no existe.', 'That destination no longer exists.'); })();
  const present = row => ({ id: row.id, name: row.name, url: row.url, audit: Boolean(row.audit), alerts: Boolean(row.alerts), enabled: Boolean(row.enabled), pending: row.audit ? Math.max(0, audit.last() - row.cursor) : 0, failures: row.failures, last_status: row.last_status, last_date: iso(row.last_date) });
  const secretOf = row => vault.open(row.secret, `webhook:${row.id}`);

  async function post(row, kind, body) {
    const text = JSON.stringify({ id: randomUUID(), type: kind, organization: settings.all.name, date: iso(now()), ...body }), time = Math.floor(now() / 1000);
    const { status } = await network.json(row.url, { method: 'POST', internal: true, idle: 15_000, limit: 1 << 20, body: text, headers: { 'content-type': 'application/json', 'user-agent': 'aster-hub/1.0', 'x-aster-event': kind, 'x-aster-signature': signature(secretOf(row), time, text) } });
    if (status < 200 || status > 299) throw Object.assign(new Error(`HTTP ${status}`), { code: `HTTP ${status}` });
  }

  async function deliver(row) {
    due.delete(row.id);
    try {
      for (let entry; (entry = db.get('SELECT * FROM outbox WHERE webhook = ? ORDER BY id LIMIT 1', row.id));) {
        const { type, ...body } = JSON.parse(entry.body);
        await post(row, type, body);
        db.run('DELETE FROM outbox WHERE id = ?', entry.id);
      }
      let cursor = row.cursor;
      if (row.audit) for (let events; (events = audit.after(cursor, BATCH)).length;) {
        await post(row, 'audit.events', { events });
        cursor = events.at(-1).seq;
        db.run('UPDATE webhooks SET cursor = ? WHERE id = ?', cursor, row.id);
      }
      db.run('UPDATE webhooks SET failures = 0, next = NULL, last_status = ?, last_date = ? WHERE id = ?', 'ok', now(), row.id);
    } catch (error) {
      // From one minute to six hours; nothing is dropped meanwhile.
      const failures = row.failures + 1, next = now() + Math.min(21_600_000, 60_000 * 2 ** Math.min(9, failures - 1));
      db.run('UPDATE webhooks SET failures = ?, next = ?, last_status = ?, last_date = ? WHERE id = ?', failures, next, String(error.code ?? error.message).slice(0, 100), now(), row.id);
      log.warn('A webhook did not accept the delivery', { webhook: row.id, failures, code: String(error.code ?? 'Error').slice(0, 60) });
    }
    forget();
  }
  const nextOf = row => !row.enabled ? null : row.next ?? due.get(row.id) ?? null;
  function wake(row, delay = GATHER) { if (row.enabled && !due.has(row.id)) { due.set(row.id, now() + delay); poke(); } }

  return {
    list: () => load().map(present),
    /** @returns {{webhook: object, secret: string}} The secret is shown only now. */
    create(input, actor) {
      const url = network.parse(input.url, { internal: true }).href, id = randomUUID(), secret = `whs_${randomBytes(32).toString('base64url')}`;
      db.tx(() => {
        db.run('INSERT INTO webhooks(id, name, url, secret, audit, alerts, enabled, created, cursor) VALUES(?, ?, ?, ?, ?, ?, 1, ?, ?)', id, input.name, url, vault.seal(secret, `webhook:${id}`), input.audit ? 1 : 0, input.alerts ? 1 : 0, now(), audit.last());
        audit.record({ action: 'webhook.create', user: actor.id, target: input.name, detail: { address: new URL(url).host } });
      });
      forget(); poke();
      return { webhook: present(required(id)), secret };
    },
    update(id, changes, actor) {
      const row = required(id), next = { name: row.name, url: row.url, audit: Boolean(row.audit), alerts: Boolean(row.alerts), enabled: Boolean(row.enabled), ...changes };
      next.url = network.parse(next.url, { internal: true }).href;
      db.tx(() => {
        db.run('UPDATE webhooks SET name = ?, url = ?, audit = ?, alerts = ?, enabled = ?, next = NULL, failures = 0, cursor = ? WHERE id = ?', next.name, next.url, next.audit ? 1 : 0, next.alerts ? 1 : 0, next.enabled ? 1 : 0, next.audit && !row.audit ? audit.last() : row.cursor, id);
        audit.record({ action: 'webhook.update', user: actor.id, target: next.name, detail: Object.fromEntries(Object.keys(changes).map(key => [key, String(changes[key])])) });
      });
      forget(); wake(required(id), 0);
      return present(required(id));
    },
    remove(id, actor) {
      const row = required(id);
      db.tx(() => { db.run('DELETE FROM webhooks WHERE id = ?', id); audit.record({ action: 'webhook.delete', user: actor.id, target: row.name }); });
      forget(); poke();
    },
    async test(id) {
      const row = required(id);
      try { await post(row, 'test', {}); return { ok: true }; } catch (error) { return { ok: false, detail: String(error.es ?? error.code ?? error.message).slice(0, 200) }; }
    },
    alert(type, body) {
      for (const row of load()) if (row.enabled && row.alerts) { db.run('INSERT INTO outbox(webhook, body) VALUES(?, ?)', row.id, JSON.stringify({ type, ...body })); due.delete(row.id); wake(row, 0); }
    },
    /** Called after every audit entry, so it only looks at memory. */
    recorded() { for (const row of load()) if (row.audit) wake(row); },
    start() { for (const row of load()) if ((row.audit && row.cursor < audit.last()) || db.get('SELECT 1 AS found FROM outbox WHERE webhook = ?', row.id)) wake(row, 0); },
    next: () => { const times = load().map(nextOf).filter(time => time !== null); return times.length ? Math.min(...times) : null; },
    async run() { await Promise.all(load().filter(row => (nextOf(row) ?? Infinity) <= now()).map(deliver)); },
  };
}
