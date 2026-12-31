import assert from 'node:assert/strict';
import { createHash, createHmac, generateKeyPairSync, randomBytes, sign } from 'node:crypto';
import { beforeEach, test } from 'node:test';
import { fakeServer, json, startHub } from '../testing/support.mjs';

const rsa = generateKeyPairSync('rsa', { modulusLength: 2048 }), other = generateKeyPairSync('rsa', { modulusLength: 2048 }), ec = generateKeyPairSync('ec', { namedCurve: 'P-256' });
const b64 = value => Buffer.from(typeof value === 'string' ? value : JSON.stringify(value)).toString('base64url');
function token(claims, { alg = 'RS256', kid = 'rsa', key = rsa.privateKey, signature } = {}) {
  const text = `${b64({ alg, kid })}.${b64(claims)}`;
  return `${text}.${(signature ?? (data => sign('sha256', data, alg === 'ES256' ? { key, dsaEncoding: 'ieee-p1363' } : key)))(Buffer.from(text)).toString('base64url')}`;
}
let app, issuer, make, exchange;
beforeEach(async context => {
  issuer = await fakeServer((request, response, body) => {
    if (request.url === '/.well-known/openid-configuration') return json(response, { issuer: issuer.url, authorization_endpoint: `${issuer.url}/authorize`, token_endpoint: `${issuer.url}/token`, jwks_uri: `${issuer.url}/keys` });
    if (request.url === '/keys') return json(response, { keys: [{ ...rsa.publicKey.export({ format: 'jwk' }), kid: 'rsa', use: 'sig' }, { ...ec.publicKey.export({ format: 'jwk' }), kid: 'ec' }] });
    exchange = new URLSearchParams(body);
    return json(response, { id_token: make(exchange) });
  });
  app = await startHub();
  context.after(async () => { await app.stop(); await issuer.close(); });
  configure();
});
function configure(changes) { app.hub.settings.set({ sso: { enabled: true, issuer: issuer.url, client_id: 'aster', secret: null, scopes: 'openid email profile', domains: ['empresa.com'], provision: true, trust_email: false, default_team: null, groups_claim: 'groups', group_teams: {}, ...changes } }); }

/** The whole trip of a browser. `change` alters the claims; `options`, how the token is signed. */
async function travel({ change = {}, options, path = '/v1/sso/start?redirect=aster%3A%2F%2Fenroll', keepCookie = true, state } = {}) {
  const start = await app.call('GET', path, { raw: true });
  const url = new URL(start.headers.get('location')), cookie = start.headers.get('set-cookie').split(';')[0], time = Math.floor(app.clock.now() / 1000);
  make = form => {
    assert.equal(createHash('sha256').update(form.get('code_verifier')).digest('base64url'), url.searchParams.get('code_challenge'));
    return token({ iss: issuer.url, aud: 'aster', sub: 'ana-1', email: 'Ana@empresa.com', email_verified: true, name: 'Ana', nonce: url.searchParams.get('nonce'), iat: time, exp: time + 300, ...change }, options);
  };
  const back = await app.call('GET', `/v1/sso/callback?${new URLSearchParams({ code: 'c', state: state ?? url.searchParams.get('state') })}`, { headers: keepCookie ? { cookie } : {}, raw: true });
  return { back, location: new URL(back.headers.get('location') ?? back.headers.get('refresh').slice(6), 'http://localhost:8080'), url, cookie };
}
const enroll = body => app.call('POST', '/v1/enroll', { body: { device: { name: 'Mac', platform: 'macOS', app_version: '1.0' }, ...body } });

test('a new person signs in, gets an account and a device, and only the app that asked can use the code', async () => {
  const verifier = randomBytes(48).toString('base64url'), challenge = createHash('sha256').update(verifier).digest('base64url');
  const { location } = await travel({ path: `/v1/sso/start?redirect=aster%3A%2F%2Fenroll&challenge=${challenge}` });
  assert.equal(location.protocol, 'aster:');
  const code = location.searchParams.get('code');
  assert.equal((await enroll({ code })).status, 401);
  assert.equal((await enroll({ code, verifier })).body.user.email, 'ana@empresa.com');
  assert.equal((await enroll({ code, verifier })).status, 401);
  const again = await travel({ options: { alg: 'ES256', kid: 'ec', key: ec.privateKey } });
  assert.equal((await enroll({ code: again.location.searchParams.get('code') })).status, 200);
  assert.equal(app.hub.directory.list({}, { limit: 10, offset: 0 }).total, 1);
});

test('tokens that are expired, for others, unsigned or signed by others are refused', async () => {
  const time = Math.floor(app.clock.now() / 1000), pem = rsa.publicKey.export({ format: 'pem', type: 'spki' });
  const cases = {
    expired: { change: { exp: time - 120 } }, future: { change: { iat: time + 600 } }, audience: { change: { aud: 'other' } }, shared: { change: { aud: ['aster', 'other'], azp: 'other' } }, issuer: { change: { iss: 'https://evil.example' } },
    nonce: { change: { nonce: 'x' } }, subject: { change: { sub: '' } }, none: { options: { alg: 'none', signature: () => Buffer.alloc(0) } }, key: { options: { key: other.privateKey } }, unknown: { options: { kid: 'new' } },
    confusion: { options: { alg: 'HS256', signature: data => createHmac('sha256', pem).update(data).digest() } }, mixed: { options: { alg: 'ES256', kid: 'rsa', key: ec.privateKey } },
    unverified: { change: { email_verified: false } }, silent: { change: { email_verified: undefined } }, domain: { change: { email: 'ana@evil.example' } }, 'similar domain': { change: { email: 'ana@evil.example@empresa.com.evil.example' } },
  };
  for (const [name, options] of Object.entries(cases)) {
    const { location } = await travel(options);
    assert.ok(location.searchParams.get('error'), name);
    assert.equal(location.searchParams.get('code'), null, name);
  }
  assert.equal(app.hub.directory.list({}, { limit: 10, offset: 0 }).total, 0);
});

test('the answer is worth nothing in another browser or twice', async () => {
  const first = await travel(), state = first.url.searchParams.get('state');
  const again = await app.call('GET', `/v1/sso/callback?${new URLSearchParams({ code: 'c', state })}`, { headers: { cookie: first.cookie }, raw: true });
  assert.match(again.headers.get('refresh'), /#\/entrar\?error=/);
  assert.equal((await travel({ keepCookie: false })).location.searchParams.get('code'), null);
  assert.ok(!(await travel({ state: 'forged' })).location.searchParams.get('code'));
});

test('groups choose the team, and the dashboard asks for a role', async () => {
  const sales = app.team('Ventas');
  configure({ group_teams: { ventas: sales } });
  const member = await travel({ path: '/admin/v1/login/sso', change: { groups: ['todos', 'ventas'] } });
  assert.match(member.location.hash, /error=/);
  const user = app.hub.directory.byEmail('ana@empresa.com');
  assert.equal(user.team, sales);
  app.hub.directory.update(user.id, { role: 'auditor' });
  const auditor = await travel({ path: '/admin/v1/login/sso' });
  assert.equal(auditor.location.hash, '');
  assert.match(auditor.back.headers.get('set-cookie'), /aster_session=ahs_/);
});

test('without automatic accounts, only invited people come in', async () => {
  configure({ provision: false, domains: [] });
  assert.ok((await travel()).location.searchParams.get('error'));
  app.hub.directory.create({ name: 'Ana', email: 'ana@empresa.com' });
  assert.ok((await travel()).location.searchParams.get('code'));
  assert.ok((await travel({ change: { sub: 'someone-else' } })).location.searchParams.get('error'), 'the account is already linked');
});
