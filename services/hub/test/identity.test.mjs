import assert from 'node:assert/strict';
import { createHash, createPublicKey, generateKeyPairSync, randomBytes, sign, verify } from 'node:crypto';
import { beforeEach, describe, test } from 'node:test';
import { totp } from '../src/identity/totp.mjs';
import { startHub } from '../testing/support.mjs';

const device = { name: 'Mac de Ana', platform: 'macOS', app_version: '1.0' };
let app;
beforeEach(async context => { app = await startHub(); context.after(() => app.stop()); });

describe('devices', () => {
  test('a code works once, expires, and gives a token that rotates and can be revoked', async () => {
    const admin = app.person('admin');
    const created = await app.call('POST', '/admin/v1/users', { session: admin.session, body: { name: 'Ana', email: 'ana@empresa.com' } });
    assert.equal(created.body.user.status, 'invited');
    const enroll = code => app.call('POST', '/v1/enroll', { body: { code, device } });
    const first = await enroll(created.body.code.toLowerCase().replaceAll('-', ' '));
    assert.equal(first.status, 200);
    assert.deepEqual([first.body.user.email, first.body.user.team, Buffer.from(first.body.policy_key, 'base64').length], ['ana@empresa.com', null, 32]);
    assert.match(first.body.expires, /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/);
    assert.equal((await enroll(created.body.code)).status, 401);

    const again = (await app.call('POST', `/admin/v1/users/${first.body.user.id}/code`, { session: admin.session })).body;
    app.clock.advance(73 * 3_600_000);
    assert.equal((await enroll(again.code)).status, 401);

    const { token } = first.body, policy = value => app.call('GET', '/v1/policy', { token: value });
    const next = (await app.call('POST', '/v1/token/refresh', { token })).body;
    assert.deepEqual([(await policy(token)).status, (await policy(next.token)).status], [200, 200]);
    app.clock.advance(6 * 60_000);
    assert.deepEqual([(await policy(token)).status, (await policy(next.token)).status], [401, 200]);
    // Refreshing again after losing the answer does not leave tokens behind.
    await app.call('POST', '/v1/token/refresh', { token: next.token });
    await app.call('POST', '/v1/token/refresh', { token: next.token });
    assert.equal(app.hub.db.get('SELECT COUNT(*) AS total FROM tokens t JOIN devices d ON d.id = t.device WHERE d.user = ? AND t.expires > ?', first.body.user.id, app.clock.now()).total, 2);
    assert.equal((await app.call('POST', '/v1/signout', { token: next.token })).status, 200);
    assert.equal((await policy(next.token)).status, 401);
  });
  test('deactivating a person cuts every device at once', async () => {
    const admin = app.person('admin'), member = app.person();
    assert.equal((await app.call('PATCH', `/admin/v1/users/${member.id}`, { session: admin.session, body: { status: 'disabled' } })).status, 200);
    assert.equal((await app.call('GET', '/v1/models', { token: member.token })).status, 401);
  });
  test('codes cannot be guessed at speed', async () => {
    let status;
    for (let attempt = 0; attempt < 12; attempt++) status = (await app.call('POST', '/v1/enroll', { body: { code: `AAAA-AAAA-AA${attempt}`, device } })).status;
    assert.equal(status, 429);
  });
  test('stored tokens and codes are only hashes', async () => {
    const member = app.person(), code = app.hub.identity.enrollmentCode(member.id).code;
    const stored = JSON.stringify(['tokens', 'links', 'devices', 'users'].map(table => app.hub.db.all(`SELECT * FROM ${table}`)));
    assert.doesNotMatch(stored, new RegExp(`${member.token}|${code}|${code.replaceAll('-', '')}`));
  });
});

describe('dashboard access', () => {
  test('password, second step, recovery codes and throttling', async () => {
    const user = app.hub.directory.create({ name: 'Ana Ruiz', email: 'ana@empresa.com', role: 'owner' });
    const token = app.hub.identity.newAccountLink(user).url.split('/').pop(), password = 'caballo lento verde';
    const { secret } = (await app.call('POST', '/admin/v1/welcome', { body: { token } })).body;
    const now = () => totp(secret, Math.floor(app.clock.now() / 30_000));
    assert.equal((await app.call('POST', '/admin/v1/welcome', { body: { token } })).body.secret, secret);
    const finish = body => app.call('POST', '/admin/v1/welcome/finish', { body: { token, password, code: now(), ...body } });
    assert.equal((await finish({ password: 'corta' })).status, 400);
    assert.equal((await finish({ password: 'ana ana ana ana ana' })).status, 400);
    assert.equal((await finish({ code: '000000' })).status, 400);
    const spent = now(), done = await finish({ code: spent });
    assert.equal(done.status, 200);
    assert.equal(done.body.recovery_codes.length, 10);
    assert.match(done.headers.get('set-cookie'), /^aster_session=ahs_[\w-]{43}; Path=\/; HttpOnly; SameSite=Strict$/);
    assert.equal((await finish({})).status, 404);

    const login = (secretWord = password, email = 'ANA@empresa.com') => app.call('POST', '/admin/v1/login', { body: { email, password: secretWord } });
    const step = (ticket, code) => app.call('POST', '/admin/v1/login/code', { body: { ticket, code } });
    const first = await login();
    assert.deepEqual([first.body.next, first.headers.get('set-cookie')], ['code', null]);
    // The code used to finish cannot be used again.
    assert.equal((await step(first.body.ticket, spent)).status, 401);
    app.clock.advance(30_000);
    assert.equal((await step((await login()).body.ticket, now())).status, 200);
    const recovery = done.body.recovery_codes[0];
    assert.equal((await step((await login()).body.ticket, recovery)).status, 200);
    assert.equal((await step((await login()).body.ticket, recovery)).status, 401);

    const [wrong, unknown] = [await login('otra cosa larga'), await login('otra cosa larga', 'nadie@empresa.com')];
    assert.deepEqual([wrong.status, wrong.body], [unknown.status, unknown.body]);
    for (let attempt = 0; attempt < 5; attempt++) await login('otra cosa larga');
    assert.equal((await login()).status, 429);
    app.clock.advance(3_600_000);
    assert.equal((await login()).status, 200);
  });

  test('passkeys: created and used with real signatures, refused when anything is off', async () => {
    const owner = app.person('owner'), { publicKey, privateKey } = generateKeyPairSync('ec', { namedCurve: 'P-256' });
    const client = (type, challenge, origin = 'http://localhost:8080') => Buffer.from(JSON.stringify({ type, challenge, origin, crossOrigin: false })).toString('base64url');
    const data = (counter, flags = 0b101, host = 'localhost') => { const bytes = Buffer.alloc(37); createHash('sha256').update(host).digest().copy(bytes); bytes[32] = flags; bytes.writeUInt32BE(counter, 33); return bytes.toString('base64url'); };
    const start = (await app.call('POST', '/admin/v1/account/passkeys/start', { session: owner.session, body: {} })).body, id = randomBytes(16).toString('base64url');
    const saved = await app.call('POST', '/admin/v1/account/passkeys', { session: owner.session, body: { ticket: start.ticket, id, name: 'Portátil', clientData: client('webauthn.create', start.challenge), authenticatorData: data(1), publicKey: publicKey.export({ format: 'der', type: 'spki' }).toString('base64url'), algorithm: -7 } });
    assert.equal(saved.status, 200);
    const login = async (counter, { flags, host, origin, key = privateKey } = {}) => {
      const { ticket, challenge } = (await app.call('POST', '/admin/v1/login/passkey/start', { body: {} })).body;
      const clientData = client('webauthn.get', challenge, origin), authenticatorData = data(counter, flags, host);
      const signed = Buffer.concat([Buffer.from(authenticatorData, 'base64url'), createHash('sha256').update(Buffer.from(clientData, 'base64url')).digest()]);
      return (await app.call('POST', '/admin/v1/login/passkey', { body: { ticket, id, clientData, authenticatorData, signature: sign('sha256', signed, key).toString('base64url') } })).status;
    };
    assert.equal(await login(2), 200);
    assert.equal(await login(2), 401, 'copied key');
    assert.equal(await login(3, { flags: 0b001 }), 401, 'without checking the person');
    assert.equal(await login(3, { origin: 'http://localhost:9999' }), 401, 'another site');
    assert.equal(await login(3, { host: 'evil.com' }), 401);
    assert.equal(await login(3, { key: generateKeyPairSync('ec', { namedCurve: 'P-256' }).privateKey }), 401);
    assert.equal(await login(3), 200);
  });

  test('forged requests from other sites are refused', async () => {
    const admin = app.person('admin'), body = { name: 'Equipo' };
    const post = options => app.call('POST', '/admin/v1/teams', { session: admin.session, body, ...options });
    assert.equal((await post({ session: { cookie: admin.session.cookie, csrf: 'x' } })).status, 403);
    assert.equal((await post({ headers: { origin: 'https://evil.com' } })).status, 403);
    assert.equal((await post({ headers: { 'sec-fetch-site': 'cross-site' } })).status, 403);
    assert.equal((await post({ headers: { 'content-type': 'text/plain' } })).status, 415);
    assert.equal((await post({ headers: { origin: 'http://localhost:8080', 'sec-fetch-site': 'same-origin' } })).status, 200);
    assert.equal((await app.call('POST', '/admin/v1/login', { body: { email: 'a', password: 'b' }, headers: { origin: 'https://evil.com' } })).status, 403);
  });

  test('sessions expire, close and follow the role', async () => {
    const owner = app.person('owner'), admin = app.person('admin'), read = person => app.call('GET', '/admin/v1/session', { session: person.session });
    assert.equal((await read(admin)).status, 200);
    await app.call('PATCH', `/admin/v1/users/${admin.id}`, { session: owner.session, body: { role: 'auditor' } });
    assert.equal((await read(admin)).status, 401);
    await app.call('POST', '/admin/v1/logout', { session: owner.session });
    assert.equal((await read(owner)).status, 401);
    const other = app.person('owner');
    app.clock.advance(13 * 3_600_000);
    assert.equal((await read(other)).status, 401);
  });
});

describe('roles', () => {
  const RANK = { auditor: 1, admin: 2, owner: 3 };
  test('every dashboard route refuses whoever has less than its role, and every device token', async () => {
    const people = { auditor: app.person('auditor'), admin: app.person('admin'), owner: app.person('owner') }, member = app.person();
    // One attempt per route: a refusal comes before anything is read or changed.
    app.hub.db.run('UPDATE sessions SET expires = ?', app.clock.now() + 1e9);
    const routes = app.hub.router.routes.map(entry => entry.route).filter(route => route.path.startsWith('/admin/'));
    const free = routes.filter(route => route.access === 'public').map(route => route.path).sort();
    assert.deepEqual(free, ['/admin/v1/login', '/admin/v1/login/code', '/admin/v1/login/passkey', '/admin/v1/login/passkey/start', '/admin/v1/login/sso', '/admin/v1/start', '/admin/v1/welcome', '/admin/v1/welcome/finish']);
    for (const route of routes.filter(entry => entry.access !== 'public')) {
      assert.ok(RANK[route.role], route.path);
      const path = route.path.replace(/:\w+/g, 'x');
      assert.equal((await app.call(route.method, path, { token: member.token })).status, 401, path);
      for (const [role, person] of Object.entries(people)) {
        if (RANK[role] >= RANK[route.role]) continue;
        const { status, body } = await app.call(route.method, path, { session: person.session, body: route.method === 'GET' ? undefined : {} });
        assert.deepEqual([status, body.error.code], [403, 'denied'], `${role} ${route.method} ${path}`);
      }
      // Whatever changes something is never open to an auditor, except their own account.
      if (route.method !== 'GET' && route.role === 'auditor') assert.match(route.path, /^\/admin\/v1\/(account|logout|audit\/verify)/);
    }
  });
  test('an admin cannot reach an owner or make one', async () => {
    const owner = app.person('owner'), admin = app.person('admin'), member = app.person(), session = admin.session;
    const attempts = [
      ['PATCH', `/users/${member.id}`, { role: 'admin' }], ['PATCH', `/users/${owner.id}`, { role: 'member' }], ['PATCH', `/users/${owner.id}`, { status: 'disabled' }], ['PATCH', `/users/${owner.id}`, { email: 'mine@evil.com' }],
      ['DELETE', `/users/${owner.id}`], ['POST', `/users/${owner.id}/link`], ['POST', `/users/${owner.id}/code`], ['DELETE', `/devices/${owner.device}`], ['POST', '/users', { name: 'X', email: 'x@empresa.com', role: 'owner' }],
    ];
    for (const [method, path, body] of attempts) assert.equal((await app.call(method, `/admin/v1${path}`, { session, body })).status, 403, `${method} ${path}`);
    assert.equal(app.hub.directory.user(owner.id).role, 'owner');
    assert.equal((await app.call('PATCH', `/admin/v1/users/${owner.id}`, { session: owner.session, body: { role: 'admin' } })).status, 400, 'the last owner stays');
  });
  test('paths and headers do not get around the checks', async () => {
    for (const path of ['/admin/v1/users/', '//admin/v1/users', '/admin/v1/%75sers', '/admin/v1/../v1/users', '/ADMIN/v1/users', '/v1/models/']) {
      const response = await app.call('GET', path);
      assert.ok([401, 404].includes(response.status), `${path} ${response.status}`);
    }
    assert.equal((await app.call('GET', '/v1/models', { headers: { authorization: 'Bearer ' } })).status, 401);
    assert.equal((await app.call('GET', '/v1/models', { headers: { authorization: "Bearer ' OR 1=1 --" } })).status, 401);
    assert.equal((await app.call('GET', '/metrics')).status, 401);
    assert.match(String((await app.call('GET', '/metrics', { headers: { authorization: 'Bearer metrics-token-for-tests' } })).body), /aster_http_requests_total/);
  });
});

test('answers carry the security headers', async () => {
  const page = await app.call('GET', '/', { raw: true }), api = await app.call('GET', '/v1/info', { raw: true });
  assert.match(page.headers.get('content-security-policy'), /default-src 'none'; script-src 'self'; style-src 'self'/);
  assert.doesNotMatch(page.headers.get('content-security-policy'), /unsafe/);
  for (const response of [page, api]) assert.deepEqual([response.headers.get('x-content-type-options'), response.headers.get('referrer-policy')], ['nosniff', 'no-referrer']);
  assert.equal(api.headers.get('cache-control'), 'no-store');
  assert.deepEqual((await app.call('GET', '/v1/info')).body, { name: 'Aster Hub', version: '1.0.0', sso: false, enrollment: ['code'] });
});

describe('policy', () => {
  const actor = { id: 'test', name: 'Test' };
  test('the signed text verifies with the enrolment key and only that text', async () => {
    const admin = app.person('admin'), code = app.hub.identity.enrollmentCode(admin.id).code;
    const { policy_key: raw, token } = (await app.call('POST', '/v1/enroll', { body: { code, device } })).body;
    app.hub.policy.save('', { allowLumi: false, blockedModels: ['openai/*'] }, 0, actor, 'company');
    const first = await app.call('GET', '/v1/policy', { token });
    const key = createPublicKey({ key: { kty: 'OKP', crv: 'Ed25519', x: Buffer.from(raw, 'base64').toString('base64url') }, format: 'jwk' }), signature = Buffer.from(first.body.signature, 'base64');
    assert.ok(verify(null, Buffer.from(first.body.payload), key, signature));
    assert.ok(!verify(null, Buffer.from(first.body.payload.replace('false', 'true ')), key, signature));
    const payload = JSON.parse(first.body.payload);
    assert.deepEqual([payload.policy.allowLumi, payload.user, payload.policy.hubURL, payload.version], [false, admin.id, 'http://localhost:8080', first.body.version]);
    assert.ok(new Date(payload.expires) > new Date(payload.issued));
    const tag = first.headers.get('etag'), same = await app.call('GET', '/v1/policy', { token, headers: { 'if-none-match': tag } });
    assert.deepEqual([same.status, same.body], [304, '']);
    app.hub.policy.save('', { allowLumi: true }, first.body.version && app.hub.policy.stored('').version, actor, 'company');
    const changed = await app.call('GET', '/v1/policy', { token, headers: { 'if-none-match': tag } });
    assert.equal(changed.status, 200);
    assert.ok(changed.body.version > first.body.version);
  });
  test('a team can only tighten', async () => {
    const team = app.team('Ventas');
    app.hub.policy.save('', { allowedModels: ['openai/*', 'anthropic/claude-*'], blockedModels: ['*/old'], allowMacControl: false, maximumAutonomy: 'prepare', monthlyBudgetUSD: 10, allowedWebHosts: ['empresa.com'], alwaysAskForWrites: true }, 0, actor, 'company');
    app.hub.policy.save(team, { allowedModels: ['*'], allowMacControl: true, maximumAutonomy: 'act', monthlyBudgetUSD: 99, allowedWebHosts: ['docs.empresa.com', 'evil.com'], blockedModels: ['openai/x'], alwaysAskForWrites: false, retentionDays: 30 }, 0, actor, 'Ventas');
    assert.deepEqual(app.hub.policy.effective(team).policy, {
      allowedModels: ['anthropic/claude-*', 'openai/*'], blockedModels: ['*/old', 'openai/x'], allowMacControl: false, allowedWebHosts: ['docs.empresa.com'], maximumAutonomy: 'prepare', alwaysAskForWrites: true, monthlyBudgetUSD: 10, retentionDays: 30,
    });
    app.hub.policy.save(team, { allowedModels: ['*-mini'] }, app.hub.policy.stored(team).version, actor, 'Ventas');
    assert.deepEqual(app.hub.policy.effective(team).policy.allowedModels, ['anthropic/claude-*-mini', 'anthropic/claude-mini', 'openai/*-mini']);
  });
  test('two people editing at once do not overwrite each other', async () => {
    const admin = app.person('admin'), put = (policy, base) => app.call('PUT', '/admin/v1/policy/company', { session: admin.session, body: { policy, base } });
    const { version } = (await put({ allowPlans: false }, 0)).body;
    assert.equal((await put({ allowPlans: true }, 0)).status, 409);
    assert.equal((await put({ allowPlans: true }, version)).status, 200);
    const wrong = await put({ allowPlanes: true }, version);
    assert.deepEqual([wrong.status, wrong.body.error.message], [400, 'policy.allowPlanes: no es un campo conocido.']);
  });
});
