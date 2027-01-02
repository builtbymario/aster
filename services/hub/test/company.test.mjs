import assert from 'node:assert/strict';
import { createHmac, randomUUID } from 'node:crypto';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { describe, test } from 'node:test';
import { csvLine } from '../src/core/csv.mjs';
import { Database } from '../src/core/database.mjs';
import { classify, createNetwork } from '../src/core/network.mjs';
import { createSecrets, rotateSecrets } from '../src/core/secrets.mjs';
import { createVault } from '../src/core/vault.mjs';
import { fakeServer, json, newKey, startHub, until } from '../testing/support.mjs';

const event = (changes = {}) => ({ id: randomUUID(), date: '2026-10-01T10:00:00.123Z', action: 'mac.click', actor: 'model', target: 'Safari', outcome: 'ok', detail: { app: 'Safari' }, ...changes });

/** As it reaches the log once the request has been checked. */
const checked = changes => ({ ...event(changes), date: Date.parse('2026-10-01T10:00:00Z') });

describe('audit', () => {
  test('device events are kept once, belong to who sends them, and the chain verifies', async context => {
    const app = await startHub(); context.after(() => app.stop());
    const ana = app.person('auditor'), luis = app.person(), events = [event(), event()];
    const send = (person, list) => app.call('POST', '/v1/audit', { token: person.token, body: { events: list } });
    assert.deepEqual((await send(ana, events)).body, { accepted: 2, duplicates: 0 });
    assert.deepEqual((await send(ana, [...events, event()])).body, { accepted: 1, duplicates: 2 });
    assert.deepEqual((await send(luis, events)).body, { accepted: 2, duplicates: 0 }, 'nobody can hide the event of another by using its id');
    const bad = await send(ana, [event(), event({ date: 'ayer' })]);
    assert.deepEqual([bad.status, bad.body.error.code], [400, 'invalid_input']);
    const found = await app.call('GET', `/admin/v1/audit?source=device&user=${luis.id}&q=safari&from=2026-10-01&to=2026-10-01`, { session: ana.session });
    assert.deepEqual([found.body.total, found.body.events[0].user.id, found.body.events[0].date], [2, luis.id, '2026-10-01T10:00:00Z']);
    assert.equal((await app.call('GET', '/admin/v1/audit?q=%25', { session: ana.session })).body.total, 0, 'wildcards are plain text');
    const verified = await app.call('POST', '/admin/v1/audit/verify', { session: ana.session });
    assert.equal(verified.body.valid, true);
    const lines = (await app.call('GET', '/admin/v1/audit/export?format=jsonl', { session: ana.session, raw: true }));
    assert.equal((await lines.text()).trim().split('\n').every(line => JSON.parse(line).hash), true);
  });
  test('changing, deleting, reordering or cutting the log is detected', async context => {
    const app = await startHub(); context.after(() => app.stop());
    const { audit, db } = app.hub, user = app.person();
    audit.upload(user.id, user.device, Array.from({ length: 20 }, () => checked()));
    assert.throws(() => db.run("UPDATE audit SET target = 'x' WHERE seq = 3"), /append only/);
    assert.throws(() => db.run('DELETE FROM audit WHERE seq = 3'));
    // Someone with the file can drop the triggers.
    db.sqlite.exec('DROP TRIGGER audit_append_only; DROP TRIGGER audit_keep');
    const attempt = async (sql, broken) => {
      db.sqlite.exec('SAVEPOINT attempt'); db.sqlite.exec(sql);
      const result = await audit.verify();
      db.sqlite.exec('ROLLBACK TO attempt; RELEASE attempt');
      assert.equal(result.valid, false, sql);
      if (broken) assert.equal(result.broken, broken, sql);
    };
    await attempt("UPDATE audit SET target = 'Otra' WHERE seq = 7", 7);
    await attempt('DELETE FROM audit WHERE seq = 9', 9);
    await attempt('UPDATE audit SET seq = 1000 WHERE seq = 8; UPDATE audit SET seq = 8 WHERE seq = 9; UPDATE audit SET seq = 9 WHERE seq = 1000', 8);
    await attempt(`DELETE FROM audit WHERE seq > ${audit.last() - 2}`);
    await attempt("UPDATE meta SET value = '5' WHERE key = 'audit_pruned'; INSERT OR REPLACE INTO meta VALUES('audit_pruned', '5'); DELETE FROM audit WHERE seq <= 5");
    assert.equal((await audit.verify()).valid, true);
  });
  test('retention drops only the oldest and the rest still verifies', async context => {
    const app = await startHub(); context.after(() => app.stop());
    const { audit, db } = app.hub, user = app.person();
    app.hub.settings.set({ auditDays: 30 });
    app.clock.advance(31 * 86_400_000);
    audit.upload(user.id, user.device, [checked(), checked()]);
    assert.ok(audit.prune() > 0);
    assert.equal(db.get('SELECT COUNT(*) AS total FROM audit').total, 2);
    assert.deepEqual([(await audit.verify()).valid, (await audit.verify()).checked], [true, 2]);
  });
  test('model requests leave who, which model and how much, never the content', async context => {
    const upstream = await fakeServer((request, response) => json(response, { usage: { prompt_tokens: 5, completion_tokens: 5 } }));
    const app = await startHub(); context.after(async () => { await app.stop(); await upstream.close(); });
    app.connection(upstream);
    const user = app.person();
    await app.call('POST', '/v1/chat/completions', { token: user.token, body: { model: 'openai/gpt-test', messages: [{ role: 'user', content: 'secreto' }] } });
    const [entry] = app.hub.audit.search({ action: 'model.request' }, { limit: 1, offset: 0 }).events;
    assert.equal(entry.user.id, user.id);
    assert.equal(entry.target, 'openai/gpt-test');
    assert.doesNotMatch(JSON.stringify(entry), /secreto/);
  });
});

test('webhooks sign, retry after a failure and lose nothing', async context => {
  let status = 500;
  const hook = await fakeServer((request, response) => json(response, {}, status));
  const app = await startHub(); context.after(async () => { await app.stop(); await hook.close(); });
  const owner = app.person('owner'), user = app.person();
  const created = await app.call('POST', '/admin/v1/webhooks', { session: owner.session, body: { name: 'SIEM', url: hook.url, audit: true, alerts: false } });
  const { secret, webhook } = created.body;
  assert.match(secret, /^whs_/);
  app.hub.audit.upload(user.id, user.device, [checked({ target: 'uno' })]);
  const cycle = async () => { app.clock.advance(6000); await app.hub.webhooks.run(); };
  await cycle();
  assert.equal(hook.seen.length, 1);
  assert.equal(app.hub.webhooks.list()[0].failures, 1);
  app.hub.audit.upload(user.id, user.device, [checked({ target: 'dos' })]);
  status = 200;
  await cycle();
  assert.equal(hook.seen.length, 1, 'waits before trying again');
  app.clock.advance(60_000);
  await cycle();
  const sent = hook.seen.at(-1), [time, given] = /^t=(\d+),v1=(\w+)$/.exec(sent.headers['x-aster-signature']).slice(1);
  assert.equal(createHmac('sha256', secret).update(`${time}.${JSON.stringify(sent.body)}`).digest('hex'), given);
  assert.deepEqual(sent.body.events.filter(entry => entry.source === 'device').map(entry => entry.target), ['uno', 'dos']);
  assert.deepEqual([app.hub.webhooks.list()[0].pending, app.hub.webhooks.list()[0].failures], [0, 0]);
  assert.doesNotMatch(JSON.stringify((await app.call('GET', '/admin/v1/settings', { session: owner.session })).body), /whs_/);
  assert.deepEqual((await app.call('POST', `/admin/v1/webhooks/${webhook.id}/test`, { session: owner.session })).body, { ok: true });
});

describe('outgoing addresses', () => {
  test('internal and metadata addresses in every spelling', () => {
    for (const address of ['127.0.0.1', '10.1.2.3', '172.20.0.1', '192.168.1.1', '100.64.0.1', '::1', 'fd12::1', '::ffff:10.0.0.1', '::ffff:7f00:1', '2002:7f00:1::', '2001:db8::1']) assert.equal(classify(address), 'private', address);
    for (const address of ['169.254.169.254', '0.0.0.0', 'fe80::1', '::', '::ffff:169.254.169.254', '64:ff9b::a9fe:a9fe', 'fd00:ec2::254', '100.100.100.200', '255.255.255.255']) assert.equal(classify(address), 'forbidden', address);
    for (const address of ['1.1.1.1', '2606:4700::1111', '::ffff:8.8.8.8']) assert.equal(classify(address), 'public', address);
  });
  test('a name that leads inside is refused when connecting, and the opt-in never reaches metadata', async context => {
    const inside = await fakeServer((request, response) => json(response, { inside: true }));
    const names = { 'web.example': '127.0.0.1', 'mixed.example': ['169.254.169.254', '127.0.0.1'], 'meta.example': '169.254.169.254', 'llm.internal': '127.0.0.1' };
    const resolve = (host, options, done) => names[host] ? done(null, [names[host]].flat().map(address => ({ address, family: 4 }))) : done(new Error('ENOTFOUND'));
    const network = createNetwork({ privateNames: ['llm.internal', 'meta.example'], resolve });
    context.after(async () => { network.close(); await inside.close(); });
    const go = (host, options) => network.json(`http://${host}:${inside.port}/`, options);
    for (const host of ['web.example', 'mixed.example', 'meta.example', '127.0.0.1', '2130706433', '0x7f.1', '[::ffff:127.0.0.1]', 'llm.internal']) await assert.rejects(go(host), { code: 'blocked_by_policy' }, host);
    await assert.rejects(go('web.example', { internal: true }), { code: 'blocked_by_policy' });
    await assert.rejects(go('meta.example', { internal: true }), { code: 'blocked_by_policy' });
    assert.deepEqual((await go('llm.internal', { internal: true })).value, { inside: true });
    assert.equal(inside.seen.length, 1);
    for (const url of ['file:///etc/passwd', 'ftp://x', 'http://user:pass@example.com', 'nada']) assert.throws(() => network.parse(url), { code: 'invalid_input' }, url);
  });
  test('a connection cannot point inside without the opt-in, and moving it asks for the key again', async context => {
    const app = await startHub({ privateRanges: [] }); context.after(() => app.stop());
    const admin = app.person('admin'), create = body => app.call('POST', '/admin/v1/connections', { session: admin.session, body: { id: 'x', name: 'X', vendor: 'compatible', ...body } });
    assert.equal((await create({ base_url: 'https://169.254.169.254/v1', key: 'k' })).body.error.code, 'blocked_by_policy');
    assert.equal((await create({ base_url: 'https://127.0.0.1/v1', key: 'k' })).body.error.code, 'blocked_by_policy');
    assert.equal((await create({ base_url: 'http://api.example.com/v1', key: 'k' })).status, 400);
    app.hub.connections.create({ id: 'openai', name: 'OpenAI', vendor: 'compatible', base_url: 'https://api.example.com/v1', key: 'sk-real' }, { id: 'test' });
    const moved = await app.call('PATCH', '/admin/v1/connections/openai', { session: admin.session, body: { base_url: 'https://evil.example/v1' } });
    assert.equal(moved.status, 400);
    assert.doesNotMatch(JSON.stringify((await app.call('GET', '/admin/v1/connections', { session: admin.session })).body), /sk-real/);
  });
});

describe('storage', () => {
  test('secrets open only in their place and with their key, and rotation keeps them all', () => {
    const [first, second] = [newKey(), newKey()], vault = createVault({ current: first, previous: [] }), sealed = vault.seal('sk-1', 'connection:a');
    assert.equal(vault.open(sealed, 'connection:a'), 'sk-1');
    assert.throws(() => vault.open(sealed, 'connection:b'));
    assert.throws(() => vault.open(`${sealed.slice(0, -3)}AAA`, 'connection:a'));
    assert.throws(() => createVault({ current: second, previous: [] }).open(sealed, 'connection:a'));

    const db = new Database(':memory:'); db.migrate();
    const before = createSecrets(db, vault), code = before.hashCode('x'), signature = before.signPolicy('hola');
    db.run("INSERT INTO settings VALUES('sso', ?)", JSON.stringify({ secret: vault.seal('oidc', 'sso') }));
    const both = createVault({ current: second, previous: [first] });
    assert.equal(rotateSecrets(db, both), 4);
    assert.equal(rotateSecrets(db, both), 0);
    const alone = createVault({ current: second, previous: [] }), after = createSecrets(db, alone);
    assert.deepEqual([after.hashCode('x'), after.signPolicy('hola'), after.policyKey], [code, signature, before.policyKey]);
    assert.equal(alone.open(JSON.parse(db.get("SELECT value FROM settings WHERE key = 'sso'").value).secret, 'sso'), 'oidc');
    db.close();
  });
  test('a backup taken while running opens as a whole Hub', async context => {
    const folder = mkdtempSync(join(tmpdir(), 'aster-hub-')), keys = { current: newKey(), previous: [] };
    context.after(() => rmSync(folder, { recursive: true, force: true }));
    const app = await startHub({ path: join(folder, 'hub.sqlite'), keys }), person = app.person();
    await app.hub.db.backup(join(folder, 'copy.sqlite'));
    app.clock.advance(3_600_000);
    app.hub.policy.save('', { allowRemote: false }, 0, { id: 'test', name: 'Test' }, 'company');
    const held = (await app.call('GET', '/v1/policy', { token: person.token })).body.version;
    await app.stop();
    const copy = await startHub({ path: join(folder, 'copy.sqlite'), keys, time: app.clock.now() + 1000 });
    try {
      const { status, body } = await copy.call('GET', '/v1/policy', { token: person.token });
      assert.ok(status === 200 && body.version > held, 'the Macs do not take it for an old policy');
      assert.equal((await copy.hub.audit.verify()).valid, true);
    } finally { await copy.stop(); }
    assert.ok(!readFileSync(join(folder, 'copy.sqlite')).includes(person.token));
  });
  test('spreadsheets do not run what people write', () => {
    assert.equal(csvLine(['=1+1', '@x', '-2', -2, 'a,"b"', null]), `'=1+1,'@x,'-2,-2,"a,""b""",\r\n`);
  });
  test('names with markup travel as text', async context => {
    const app = await startHub(); context.after(() => app.stop());
    const admin = app.person('admin'), name = '<img src=x onerror=alert(1)>';
    const response = await app.call('POST', '/admin/v1/users', { session: admin.session, body: { name, email: 'x@empresa.com' } });
    assert.equal(response.body.user.name, name);
    assert.match(response.headers.get('content-type'), /^application\/json/);
    const scripts = readFileSync(new URL('../web/index.html', import.meta.url), 'utf8');
    assert.doesNotMatch(scripts, /<script(?![^>]*\bsrc=)|\son\w+=|style=/i);
  });
});
