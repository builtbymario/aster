import assert from 'node:assert/strict';
import { beforeEach, describe, test } from 'node:test';
import { nextSchedule } from '../src/core/time.mjs';
import { readFeed, readPage } from '../src/lumi/extract.mjs';
import { createLumi } from '../src/lumi/lumi.mjs';
import { readVerdict } from '../src/lumi/triage.mjs';
import { fakeServer, json, startHub } from '../testing/support.mjs';

describe('reading', () => {
  test('pages give their text without scripts, menus or tricks', () => {
    const { title, lines } = readPage('<html><head><title>Obras &amp; plazos</title></head><body><nav>Menú</nav><script>alert("no")</script><main><h1>Licitación</h1><p>Plazo:&nbsp;<b>5 de mayo</b></p><!-- oculto --><p>Plazo:&nbsp;<b>5 de mayo</b></p></main><footer>Pie</footer></body></html>');
    assert.deepEqual([title, lines], ['Obras & plazos', ['Licitación', 'Plazo: 5 de mayo']]);
    assert.deepEqual(readPage('<p>Uno dos</p><script>sin cerrar <p>tres</p>').lines, ['Uno dos']);
  });
  test('RSS and Atom', () => {
    const rss = readFeed('<rss><channel><title>Boletín</title><item><title><![CDATA[Ayuda & más]]></title><link>https://e.com/1?a=1&amp;b=2</link><guid>1</guid><description>&lt;p&gt;Texto&lt;/p&gt;</description></item></channel></rss>');
    assert.deepEqual(rss, { title: 'Boletín', items: [{ key: '1', title: 'Ayuda & más', link: 'https://e.com/1?a=1&b=2', summary: 'Texto' }] });
    const atom = readFeed('<feed><title>A</title><entry><id>x</id><title>T</title><link rel="self" href="https://e.com/self"/><link rel="alternate" href="https://e.com/x"/><summary>S</summary></entry></feed>');
    assert.deepEqual([atom.items[0].link, atom.items[0].key], ['https://e.com/x', 'x']);
  });
  test('large hostile pages take milliseconds', () => {
    const start = performance.now();
    for (const text of ['<script'.repeat(3e5), '<!--'.repeat(5e5), '<main>'.repeat(3e5), '<item>'.repeat(3e5), '&#'.repeat(1e6), '<link rel='.repeat(2e5)]) { readPage(text); readFeed(text); }
    assert.ok(performance.now() - start < 4000, `${Math.round(performance.now() - start)} ms`);
  });
  test('a model can only fill in the card', () => {
    assert.deepEqual(readVerdict('Claro: {"relevant":true,"title":"T","body":"B","importance":9,"notes":"n","next_minutes":-5,"actions":["borrar"]}'), { relevant: true, title: 'T', body: 'B', importance: 1, notes: 'n', nextMinutes: 1 });
    assert.equal(readVerdict('{"relevant":"true","title":"T"}').relevant, false);
    assert.throws(() => readVerdict('no sé'), { code: 'invalid_response' });
  });
});

test('schedules follow the time zone across clock changes', () => {
  const at = (text, days) => new Date(nextSchedule({ hour: 9, minute: 0, weekdays: days, timeZone: 'Europe/Madrid' }, Date.parse(text))).toISOString();
  assert.equal(at('2026-03-28T09:00:00Z', []), '2026-03-29T07:00:00.000Z');
  assert.equal(at('2026-10-24T08:00:00Z', []), '2026-10-25T08:00:00.000Z');
  assert.equal(at('2026-10-24T08:00:00Z', [2]), '2026-10-26T08:00:00.000Z');
});

describe('assignments', () => {
  let app, person, page, upstream, answer, lumi;
  const id = '0B6F7C1E-4C1B-4F0A-9C55-0123456789AB';
  const assignment = (changes = {}) => ({ id, title: 'Licitaciones', brief: 'Avísame de plazos en https://web.example/obras.', trigger: { adaptive: { minimum: 1800, maximum: 86400 } }, autonomy: 'observe', enabled: true, created: '2026-10-01T10:00:00Z', notes: '', ...changes });
  beforeEach(async context => {
    answer = { relevant: true, title: 'Nuevo plazo', body: 'Hasta el 5 de mayo.', importance: 0.7, notes: 'Visto el 5 de mayo.', next_minutes: 60 };
    upstream = await fakeServer((request, response) => json(response, { choices: [{ message: { content: JSON.stringify(answer) } }], usage: { prompt_tokens: 100, completion_tokens: 50 } }));
    app = await startHub();
    app.connection(upstream, { models: { small: { input: 1, output: 1 } } });
    person = app.person();
    page = { text: '<main><p>Primera línea</p></main>', type: 'text/html' };
    const { hub } = app;
    // Pages come from here: the tests of outgoing addresses cover the real reader.
    lumi = createLumi({ ...hub, read: async (url, { allows }) => { assert.ok(allows(new URL(url).hostname)); if (page instanceof Error) throw page; return { url, ...page }; }, triage: (await import('../src/lumi/triage.mjs')).createTriage(hub), poke() {}, log: { error() {} } });
    context.after(async () => { await app.stop(); await upstream.close(); });
  });
  const run = async (wait = 0) => { app.clock.advance(wait); await lumi.run(); };

  test('the Mac can create, change, run and delete them, and gets back what it sent', async () => {
    const call = (method, path, body) => app.call(method, path, { token: person.token, body });
    const created = await call('POST', '/v1/responsibilities', assignment({ route: { automatic: { _0: 'fast' } }, scope: { people: [], words: ['plazo'] } }));
    assert.equal(created.status, 200);
    assert.deepEqual([created.body.id, created.body.trigger, created.body.scope, created.body.created, created.body.sources], [id, { adaptive: { minimum: 1800, maximum: 86400 } }, { people: [], words: ['plazo'] }, '2026-10-01T10:00:00Z', ['https://web.example/obras']]);
    assert.deepEqual(Object.keys((await call('GET', '/v1/responsibilities')).body), ['responsibilities']);
    assert.equal((await call('PATCH', `/v1/responsibilities/${id.toLowerCase()}`, assignment({ title: 'Otra', enabled: false }))).body.title, 'Otra');
    const stranger = app.person();
    // What a change does not name stays; what it empties goes.
    const limited = (await call('PATCH', `/v1/responsibilities/${id}`, { ends: '2027-06-01T00:00:00Z' })).body;
    assert.deepEqual([limited.ends, limited.route], ['2027-06-01T00:00:00Z', { automatic: { _0: 'fast' } }]);
    const open = (await call('PATCH', `/v1/responsibilities/${id}`, { ends: null, route: null })).body;
    assert.deepEqual([open.ends, open.route, open.scope], [undefined, undefined, { people: [], words: ['plazo'] }]);
    assert.equal((await app.call('PATCH', `/v1/responsibilities/${id}`, { token: stranger.token, body: { title: 'Mía' } })).status, 404);
    assert.equal((await app.call('POST', '/v1/responsibilities', { token: stranger.token, body: assignment() })).status, 400);
    app.clock.advance(120_000);
    assert.equal((await call('POST', `/v1/responsibilities/${id.toLowerCase()}/run`)).status, 200);
    assert.equal((await call('DELETE', `/v1/responsibilities/${id.toLowerCase()}`)).status, 200);
    assert.deepEqual((await call('GET', '/v1/responsibilities')).body.responsibilities, []);
    for (const [changes, code] of [[{ brief: 'Sin dirección' }, 'invalid_input'], [{ trigger: { signal: { _0: ['mail'] } } }, 'unsupported'], [{ trigger: { schedule: { hour: 25, minute: 0, weekdays: [], timeZone: 'UTC' } } }, 'invalid_input'], [{ brief: 'Mira http://127.0.0.1/x' }, 'blocked_by_policy'], [{ brief: 'Mira http://169.254.169.254/' }, 'blocked_by_policy']]) {
      assert.equal((await call('POST', '/v1/responsibilities', assignment(changes))).body.error.code, code, JSON.stringify(changes));
    }
  });

  test('the first look is the baseline; later only what is new becomes a card', async () => {
    app.hub.settings.set({ lumiModel: 'openai/small' });
    lumi.create(person.user, assignment());
    await run();
    assert.deepEqual([upstream.seen.length, lumi.feed(person.user).length], [0, 0]);
    await run(2 * 3_600_000);
    assert.equal(upstream.seen.length, 0, 'nothing new costs nothing');
    page = { ...page, text: '<main><p>Plazo hasta el 5 de mayo</p><p>Primera línea</p></main>' };
    await run(3 * 3_600_000);
    const [card] = lumi.feed(person.user), question = JSON.parse(upstream.seen[0].body.messages[1].content);
    assert.deepEqual(question.new_passages.map(passage => passage.text), ['Plazo hasta el 5 de mayo']);
    assert.deepEqual([card.title, card.kind, card.state, card.actions, card.sources[0].url, card.responsibility], ['Nuevo plazo', 'update', 'open', [], 'https://web.example/obras', id]);
    const stored = lumi.list(person.user)[0];
    assert.equal(stored.notes, 'Visto el 5 de mayo.');
    assert.equal(Date.parse(stored.nextRun) - Date.parse(stored.lastRun), 3_600_000, 'the model asked for an hour');
    assert.ok(app.hub.budgets.spent('user', person.id) > 0);
    // Swapping two lines is not news.
    page = { ...page, text: '<main><p>Primera línea</p><p>Plazo hasta el 5 de mayo</p></main>' };
    await run(3 * 3_600_000);
    assert.equal(upstream.seen.length, 1);
  });

  test('an endless line is news like any other and does not hide the next ones', async () => {
    lumi.create(person.user, assignment());
    await run();
    page = { ...page, text: `<main><p>Primera línea</p><p>${'Plazo ampliado. '.repeat(2000)}</p><p>Nueva obra</p></main>` };
    await run(3_600_000);
    const [item] = lumi.list(person.user), [card] = lumi.feed(person.user);
    assert.equal(item.problem, undefined);
    assert.match(card.body, /^Plazo ampliado\.[^]*\nNueva obra$/);
  });

  test('the feed gives what changed and remembers what the person did', async () => {
    lumi.create(person.user, assignment());
    await run();
    page = { ...page, text: '<main><p>Algo nuevo de verdad</p></main>' };
    await run(3 * 3_600_000);
    const call = (method, path, body) => app.call(method, path, { token: person.token, body });
    const first = (await call('GET', '/v1/feed')).body;
    assert.deepEqual([Object.keys(first), first.cards.length, upstream.seen.length], [['cards'], 1, 0], 'without a model Lumi only says that something changed');
    app.clock.advance(5000);
    const since = new Date(app.clock.now()).toISOString();
    assert.equal((await call('GET', `/v1/feed?since=${since}`)).body.cards.length, 0);
    app.clock.advance(1000);
    assert.equal((await call('POST', `/v1/feed/${first.cards[0].id.toLowerCase()}`, { state: 'done' })).status, 200);
    assert.equal((await call('GET', `/v1/feed?since=${since}`)).body.cards[0].state, 'done');
    assert.equal((await app.call('POST', `/v1/feed/${first.cards[0].id}`, { token: app.person().token, body: { state: 'done' } })).status, 404);
  });

  test('failures wait longer each time, and the policy and the budget rule', async () => {
    app.hub.settings.set({ lumiModel: 'openai/small' });
    lumi.create(person.user, assignment({ trigger: { interval: { _0: 1800 } } }));
    page = new Error('caído');
    const wait = () => { const row = app.hub.db.get('SELECT next, last FROM responsibilities'); return row.next - row.last; };
    await run(); const first = wait();
    await run(first); const second = wait();
    assert.ok(second > first && lumi.list(person.user)[0].problem);
    page = { text: '<p>Hola a todos</p>', type: 'text/html' };
    await run(second);
    assert.equal(lumi.list(person.user)[0].problem, undefined);
    app.hub.budgets.save('user', person.id, { usd: 0 });
    page = { text: '<p>Otra novedad</p>', type: 'text/html' };
    await run(1_800_000);
    assert.deepEqual([upstream.seen.length, lumi.feed(person.user).length], [0, 0]);
    assert.match(lumi.list(person.user)[0].problem, /presupuesto/);
    app.hub.budgets.save('user', person.id, { usd: null });
    await run(7_200_000);
    assert.equal(lumi.feed(person.user).length, 1, 'what could not be judged is not lost');
    app.hub.policy.save('', { allowLumi: false }, 0, { id: 't', name: 'T' }, 'company');
    assert.throws(() => lumi.create(person.user, assignment()), { code: 'blocked_by_policy' });
  });
});
