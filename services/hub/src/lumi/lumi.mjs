import { randomUUID } from 'node:crypto';
import { HubError, invalid, notFound } from '../core/errors.mjs';
import { reason } from '../core/log.mjs';
import * as s from '../core/schema.mjs';
import { DAY, HOUR, MINUTE, isTimeZone, iso, nextSchedule } from '../core/time.mjs';
import { looksLikeFeed, mark, readFeed, readPage } from './extract.mjs';

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const seconds = s.number({ min: 60, max: 366 * 86_400 });
/** `Trigger` exactly as Swift encodes it. */
const trigger = (value, path) => {
  const kinds = {
    adaptive: s.object({ minimum: seconds, maximum: seconds }, { loose: true }), interval: s.object({ _0: seconds }, { loose: true }),
    schedule: s.object({ hour: s.number({ min: 0, max: 23, whole: true }), minute: s.number({ min: 0, max: 59, whole: true }), weekdays: s.array(s.number({ min: 1, max: 7, whole: true }), { max: 7 }), timeZone: s.string({ min: 1, max: 64 }) }, { loose: true }),
    signal: s.object({ _0: s.array(s.string({ max: 40 }), { max: 20 }) }, { loose: true }),
  };
  const [kind, ...rest] = Object.keys(value ?? {});
  if (!kinds[kind] || rest.length) throw invalid(`${path}: no es un aviso conocido.`, `${path}: is not a known trigger.`);
  const clean = kinds[kind](value[kind], `${path}.${kind}`);
  if (kind === 'schedule' && !isTimeZone(clean.timeZone)) throw invalid(`${path}: esa zona horaria no existe.`, `${path}: that time zone does not exist.`);
  if (kind === 'signal' && !clean._0.includes('web')) throw new HubError('unsupported', 'En el Hub, Lumi solo puede mirar páginas web y canales RSS. Deja este encargo en el Mac.', 'In the Hub, Lumi can only watch web pages and RSS feeds. Keep this assignment on the Mac.');
  return { [kind]: clean };
};
const id = s.string({ pattern: UUID, hint: ['debe ser un UUID', 'must be a UUID'] });
const anything = value => value;
const responsibilitySchema = s.object({
  id: s.optional(id), title: s.name(200), brief: s.string({ min: 1, max: 8000, lines: true }), trigger, autonomy: s.optional(s.oneOf('observe', 'prepare', 'ask', 'act')),
  project: s.nullable(s.optional(id)), route: s.nullable(s.optional(anything)), enabled: s.optional(s.boolean()), created: s.optional(s.date()), ends: s.nullable(s.optional(s.date())),
  notes: s.optional(s.string({ max: 8000, lines: true })), scope: s.nullable(s.optional(anything)), sources: s.optional(s.array(s.string({ min: 8, max: 2000 }), { max: 10 })),
}, { loose: true });

/** What a model reads at most in one run, and what one passage may take of it: a page can be a single endless line. */
const READS = 12_000, PASSAGE = 2000;

const addresses = brief => [...new Set([...brief.matchAll(/https?:\/\/[^\s<>"'«»]+/gi)].map(match => match[0].replace(/[.,;:!?)\]]+$/, '')))].slice(0, 10);

/** Assignments that keep running with the Mac off, and the cards they leave for the person. */
export function createLumi({ db, settings, policy, read, triage, network, audit, directory, now, poke, log }) {
  const present = row => {
    const body = JSON.parse(row.body);
    return { ...body, enabled: Boolean(row.enabled), lastRun: iso(row.last) ?? undefined, nextRun: iso(row.next) ?? undefined, sources: JSON.parse(row.sources), problem: row.problem ?? undefined };
  };
  const own = (user, key) => db.get('SELECT * FROM responsibilities WHERE id = ? AND user = ?', key.toUpperCase(), user) ?? (() => { throw notFound('Ese encargo no está en el Hub.', 'That assignment is not in the Hub.'); })();
  const allowed = user => { if (policy.effective(user.team).policy.allowLumi === false) throw new HubError('blocked_by_policy', 'Tu organización no permite usar Lumi.', 'Your organization does not allow Lumi.'); };

  /** When to look next. `wish` is what the model suggested, only for adaptive assignments. */
  function plan(body, from, wish = null) {
    const floor = settings.all.lumiMinimumMinutes * MINUTE, [kind, value] = Object.entries(body.trigger)[0];
    let next;
    if (kind === 'schedule') next = nextSchedule(value, from);
    else if (kind === 'interval') next = from + Math.max(floor, value._0 * 1000);
    else {
      const low = Math.max(floor, kind === 'adaptive' ? value.minimum * 1000 : HOUR), high = Math.max(low, kind === 'adaptive' ? value.maximum * 1000 : DAY);
      next = from + Math.min(high, Math.max(low, wish ? wish * MINUTE : low * 2));
    }
    return body.ends && next > Date.parse(body.ends) ? null : next;
  }

  /** Checks what a person sends and turns it into what is stored. */
  function prepare(user, input) {
    allowed(user);
    const { sources, ...body } = input, list = sources?.length ? sources : addresses(body.brief);
    if (!list.length) throw invalid('Añade al menos una dirección web en el encargo: es lo que Lumi mirará desde el Hub.', 'Add at least one web address to the assignment: it is what Lumi will watch from the Hub.');
    for (const source of list) {
      const url = network.parse(source);
      if (!policy.allowsHost(user, url.hostname)) throw new HubError('blocked_by_policy', `Tu organización no permite leer ${url.hostname}.`, `Your organization does not allow reading ${url.hostname}.`);
    }
    return { sources: list, body: { ...body, id: (body.id ?? randomUUID()).toUpperCase(), autonomy: body.autonomy ?? 'observe', created: iso(body.created ?? now()), ends: iso(body.ends) ?? undefined, project: body.project ?? undefined, route: body.route ?? undefined, scope: body.scope ?? undefined, notes: body.notes ?? '' } };
  }

  /** What is new in one source, and what to remember so the next look can tell. Only hashes are kept. */
  async function look(user, source, memory, signal) {
    const page = await read(source, { etag: memory?.etag, modified: memory?.modified, signal, allows: host => policy.allowsHost(user, host) });
    if (page.unchanged) return { memory, news: [] };
    let title, entries;
    if (looksLikeFeed(page.type, page.text)) {
      const feed = readFeed(page.text);
      title = feed.title; entries = feed.items.map(item => ({ key: mark(item.key), text: [item.title, item.summary].filter(Boolean).join('. '), url: /^https?:\/\//i.test(item.link) ? item.link : page.url, title: item.title }));
    } else {
      const { title: name, lines } = readPage(page.text);
      title = name; entries = lines.slice(0, 5000).map(line => ({ key: mark(line), text: line, url: page.url, title: name }));
    }
    const known = new Set(memory?.seen), first = !memory;
    const seen = [...new Set([...entries.map(entry => entry.key), ...(memory?.seen ?? [])])].slice(0, 6000);
    return { memory: { etag: page.etag, modified: page.modified, seen }, news: first ? [] : entries.filter(entry => !known.has(entry.key)), title: title || new URL(page.url).hostname };
  }

  function save(user, card) {
    // The same matter twice updates nothing: one card per subject.
    return db.run('INSERT INTO cards(id, user, responsibility, body, state, fingerprint, updated) VALUES(?, ?, ?, ?, ?, ?, ?) ON CONFLICT(user, fingerprint) DO NOTHING', card.id, user.id, card.responsibility, JSON.stringify(card), 'open', card.fingerprint, now()).changes > 0;
  }

  const chosenModel = body => {
    const exact = body.route?.exact?._0;
    // The Mac names the Hub's models by its own connection first; here the rest is the model.
    return typeof exact?.model === 'string' && exact.model.includes('/') ? exact.model : settings.all.lumiModel;
  };

  async function run(row) {
    const user = directory.user(row.user), body = JSON.parse(row.body), started = now();
    const state = JSON.parse(row.state), request = randomUUID(), signal = AbortSignal.timeout(180_000);
    let wish = null, problem = null, failures = 0, notes = body.notes, result = 'nothing_new', memory = row.state;
    try {
      if (user.status !== 'active') throw new HubError('denied', 'La cuenta no está activa.', 'The account is not active.');
      allowed(user);
      const news = [], problems = [];
      for (const source of JSON.parse(row.sources)) {
        const key = mark(source);
        try { const seen = await look(user, source, state[key], signal); state[key] = seen.memory; news.push(...seen.news.map(entry => ({ ...entry, text: entry.text.slice(0, PASSAGE), source: seen.title }))); } catch (error) { problems.push(error.es ?? `No se puede leer ${new URL(source).hostname}.`); }
      }
      if (problems.length === JSON.parse(row.sources).length) throw new HubError('network', problems.join(' '), problems.join(' '));
      problem = problems.join(' ') || null;
      if (news.length) {
        let budget = READS;
        const passages = news.filter(entry => (budget -= entry.text.length) >= 0).slice(0, 80);
        const model = chosenModel(body);
        let verdict;
        if (model) verdict = await triage({ user, model, title: body.title, brief: body.brief, notes: body.notes, passages: passages.map(({ text, url, source }) => ({ source, url, text })), request, signal });
        // Without a model Lumi still says that something changed; it just cannot judge it.
        else verdict = { relevant: true, title: `Novedades en ${passages[0].source}`.slice(0, 120), body: passages.slice(0, 5).map(entry => entry.text.slice(0, 200)).join('\n'), importance: 0.4, notes: body.notes, nextMinutes: null };
        wish = verdict.nextMinutes; notes = verdict.notes || body.notes; result = verdict.relevant ? 'card' : 'not_relevant';
        if (verdict.relevant) {
          const links = [...new Map(passages.map(entry => [entry.url, { title: entry.title || entry.source, url: entry.url }])).values()].slice(0, 5);
          save(user, { id: randomUUID().toUpperCase(), kind: 'update', title: verdict.title, body: verdict.body, actions: [], importance: verdict.importance, state: 'open', responsibility: row.id, sources: links, fingerprint: `hub|${row.id}|${mark(passages.map(entry => entry.key).join())}`, created: iso(now()), why: `Lo ha visto Lumi en el Hub al revisar «${body.title}».` });
        }
      }
      // Only now: news that could not be judged must come up again next time.
      memory = JSON.stringify(state);
    } catch (error) {
      if (!(error instanceof HubError)) log.error('An assignment failed', { responsibility: row.id, ...reason(error) });
      problem = error.es ?? 'La revisión ha fallado. Se repetirá más tarde.';
      failures = row.failures + 1; result = 'failed';
    }
    // The person may have changed or deleted it while it was running.
    const current = db.get('SELECT body, enabled FROM responsibilities WHERE id = ?', row.id);
    if (!current) return;
    const latest = JSON.parse(current.body), edited = current.body !== row.body;
    const next = failures ? Math.max(plan(latest, started) ?? 0, started + Math.min(DAY, 15 * MINUTE * 2 ** Math.min(7, failures))) : plan(latest, started, wish);
    db.tx(() => {
      db.run('UPDATE responsibilities SET last = ?, next = ?, state = ?, failures = ?, problem = ?, body = ?, enabled = ? WHERE id = ?', started, next, edited && latest.brief !== body.brief ? '{}' : memory, failures, problem, JSON.stringify(edited ? latest : { ...body, notes }), next === null ? 0 : current.enabled, row.id);
      audit.record({ action: 'lumi.run', actor: 'lumi', user: row.user, target: body.title, outcome: failures ? 'error' : 'ok', detail: { responsibility: row.id, result } });
    });
  }

  return {
    list: user => db.all('SELECT * FROM responsibilities WHERE user = ? ORDER BY rowid', user.id).map(present),
    /** `input` comes as it was sent; sending the same id again updates it. */
    create(user, input) {
      const { sources, body } = prepare(user, responsibilitySchema(input));
      if (db.get('SELECT COUNT(*) AS total FROM responsibilities WHERE user = ?', user.id).total >= settings.all.lumiPerPerson) throw invalid(`Ya tienes ${settings.all.lumiPerPerson} encargos en el Hub. Quita alguno antes de añadir otro.`, `You already have ${settings.all.lumiPerPerson} assignments in the Hub. Remove one before adding another.`);
      const existing = db.get('SELECT user FROM responsibilities WHERE id = ?', body.id);
      if (existing?.user === user.id) return this.update(user, body.id, input);
      if (existing) throw invalid('id: ya existe.', 'id: already exists.');
      const enabled = body.enabled !== false;
      db.tx(() => {
        db.run('INSERT INTO responsibilities(id, user, body, sources, enabled, next) VALUES(?, ?, ?, ?, ?, ?)', body.id, user.id, JSON.stringify(body), JSON.stringify(sources), enabled ? 1 : 0, now());
        audit.record({ action: 'lumi.create', user: user.id, target: body.title, detail: { responsibility: body.id, sources: sources.map(source => new URL(source).hostname).join(', ') } });
      });
      poke();
      return present(own(user.id, body.id));
    },
    update(user, key, input) {
      const row = own(user.id, key), before = JSON.parse(row.body), merged = responsibilitySchema({ ...before, sources: undefined, ...input, id: row.id });
      if (input.sources === undefined && merged.brief === before.brief) merged.sources = JSON.parse(row.sources); else if (input.sources === undefined) delete merged.sources;
      const { sources, body } = prepare(user, merged), enabled = merged.enabled !== false;
      const same = JSON.stringify(sources) === row.sources && merged.brief === before.brief;
      db.tx(() => {
        db.run('UPDATE responsibilities SET body = ?, sources = ?, enabled = ?, next = ?, state = ?, failures = 0, problem = NULL WHERE id = ?', JSON.stringify(body), JSON.stringify(sources), enabled ? 1 : 0, same && row.last ? plan(body, row.last) ?? now() : now(), same ? row.state : '{}', row.id);
        audit.record({ action: 'lumi.update', user: user.id, target: body.title, detail: { responsibility: row.id, enabled } });
      });
      poke();
      return present(own(user.id, key));
    },
    remove(user, key) {
      const row = own(user.id, key);
      db.tx(() => { db.run('DELETE FROM responsibilities WHERE id = ?', row.id); audit.record({ action: 'lumi.delete', user: user.id, target: JSON.parse(row.body).title }); });
    },
    runNow(user, key) {
      allowed(user);
      const row = own(user.id, key);
      if (row.last && now() - row.last < MINUTE) throw new HubError('rate_limited', 'Lumi acaba de mirarlo. Espera un minuto.', 'Lumi just looked at it. Wait a minute.', { retryAfter: (row.last + MINUTE - now()) / 1000 });
      db.run('UPDATE responsibilities SET next = ?, enabled = 1 WHERE id = ?', now(), row.id);
      poke();
    },
    feed: (user, since) => db.all('SELECT body, state FROM cards WHERE user = ? AND updated > ? ORDER BY updated LIMIT 500', user.id, since ?? 0).map(row => ({ ...JSON.parse(row.body), state: row.state })),
    setCard(user, key, state) {
      if (!db.run('UPDATE cards SET state = ?, updated = ? WHERE id = ? AND user = ?', state, now(), key.toUpperCase(), user.id).changes) throw notFound('Esa novedad ya no está en el Hub.', 'That item is no longer in the Hub.');
    },
    /** For the dashboard: who watches what, without the brief or the notes, which are personal. */
    overview: ({ limit, offset }) => ({
      total: db.get('SELECT COUNT(*) AS total FROM responsibilities').total,
      responsibilities: db.all('SELECT r.*, u.name, u.email FROM responsibilities r JOIN users u ON u.id = r.user ORDER BY u.name COLLATE NOCASE, r.rowid LIMIT ? OFFSET ?', limit, offset).map(row => ({ id: row.id, title: JSON.parse(row.body).title, person: { name: row.name, email: row.email }, sources: JSON.parse(row.sources).map(source => new URL(source).hostname), enabled: Boolean(row.enabled), last: iso(row.last), next: row.enabled ? iso(row.next) : null, problem: row.problem })),
    }),
    setEnabled(key, enabled, actor) {
      const row = db.get('SELECT * FROM responsibilities WHERE id = ?', key.toUpperCase());
      if (!row) throw notFound('Ese encargo ya no existe.', 'That assignment no longer exists.');
      db.tx(() => {
        db.run('UPDATE responsibilities SET enabled = ?, next = ? WHERE id = ?', enabled ? 1 : 0, enabled ? now() : row.next, row.id);
        audit.record({ action: enabled ? 'lumi.resume' : 'lumi.pause', user: actor.id, target: JSON.parse(row.body).title, detail: { responsibility: row.id } });
      });
      poke();
    },
    next: () => db.get('SELECT MIN(next) AS next FROM responsibilities WHERE enabled = 1').next,
    /** Four at a time: a Monday at nine should not open a hundred connections. */
    async run() {
      const due = db.all('SELECT * FROM responsibilities WHERE enabled = 1 AND next <= ? ORDER BY next LIMIT 40', now());
      await Promise.all(Array.from({ length: Math.min(4, due.length) }, async () => { for (let row; (row = due.shift());) await run(row); }));
    },
    prune: () => Number(db.run("DELETE FROM cards WHERE updated < ? AND (state <> 'open' OR updated < ?)", now() - 30 * DAY, now() - 90 * DAY).changes),
  };
}
