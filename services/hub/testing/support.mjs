import { randomBytes } from 'node:crypto';
import http from 'node:http';
import { keyID } from '../src/core/config.mjs';
import { createHub } from '../src/hub.mjs';

const silent = { debug() {}, info() {}, warn() {}, error() {} };
export const newKey = () => { const key = randomBytes(32); return { id: keyID(key), key }; };

/** A Hub in memory on a free port, with a clock tests can move and names resolved to this machine. */
export async function startHub({ time, lines, names = {}, privateRanges, read, path = ':memory:', keys = { current: newKey(), previous: [] }, ...changes } = {}) {
  const clock = { offset: time ? time - Date.now() : 0, now: () => Date.now() + clock.offset, advance(ms) { clock.offset += ms; } };
  const log = lines ? Object.fromEntries(['debug', 'info', 'warn', 'error'].map(level => [level, (message, fields) => lines.push(JSON.stringify({ level, message, ...fields }))])) : silent;
  const config = {
    origin: 'http://localhost:8080', secure: false, host: '127.0.0.1', port: 0, dataDir: '.', keys, trustedProxies: [], privateNames: [], privateRanges: privateRanges ?? [{ address: '127.0.0.1', bits: 32, family: 'ipv4' }],
    metricsToken: 'metrics-token-for-tests', logLevel: 'silent', maxBody: 4 << 20, idleTimeout: 5000, shutdownTimeout: 200, ...changes,
  };
  const resolve = (host, options, done) => names[host] ? done(null, [].concat(names[host]).map(address => ({ address, family: address.includes(':') ? 6 : 4 }))) : done(Object.assign(new Error('ENOTFOUND'), { code: 'ENOTFOUND' }));
  const hub = createHub(config, { now: clock.now, log, resolve, read, path, pause: async () => {} });
  const { port } = await hub.start();
  const base = `http://127.0.0.1:${port}`;

  /** One request; `body` goes as JSON. */
  async function call(method, path, { token, session, body, headers = {}, raw = false } = {}) {
    const response = await fetch(base + path, {
      method, redirect: 'manual', headers: { ...(token && { authorization: `Bearer ${token}` }), ...(session && { cookie: session.cookie, 'x-aster-csrf': session.csrf }), ...(body !== undefined && { 'content-type': 'application/json' }), ...headers },
      body: body === undefined ? undefined : typeof body === 'string' ? body : JSON.stringify(body),
    });
    if (raw) return response;
    const text = await response.text();
    let value;
    try { value = JSON.parse(text); } catch { value = text; }
    return { status: response.status, headers: response.headers, body: value };
  }
  let people = 0;
  return {
    hub, clock, base, call,
    /** Someone who already joined, with a dashboard session when the role has one. */
    person(role = 'member', { team = null, name = `Persona ${++people}` } = {}) {
      const user = hub.directory.create({ name, email: `${role}${++people}@empresa.com`, role, team });
      const enrolled = hub.identity.enroll({ code: hub.identity.enrollmentCode(user.id).code, device: { name: 'Mac', platform: 'macOS', app_version: '1.0' } }, 'test');
      const person = { user: hub.directory.user(user.id), id: user.id, token: enrolled.token, device: enrolled.device };
      if (role !== 'member') {
        let cookie;
        const { csrf } = hub.identity.openSession({ request: { headers: {} }, ip: 'test', cookie: value => { cookie = value.split(';')[0]; } }, person.user, 'test');
        person.session = { cookie, csrf };
      }
      return person;
    },
    team: name => hub.directory.saveTeam(null, name, { id: 'test' }).id,
    /** A connection to a fake vendor with the given models, without asking for its list. */
    connection(upstream, { id = 'openai', vendor = 'openai', models = { 'gpt-test': { input: 10, output: 20 } }, ...options } = {}) {
      hub.connections.create({ id, name: id, vendor, base_url: upstream.url, key: 'sk-company-secret', ...options }, { id: 'test' });
      hub.db.run('UPDATE connections SET synced = ? WHERE id = ?', clock.now(), id);
      for (const [model, pricing] of Object.entries(models)) hub.connections.addModel(id, { id: model, ...(pricing && { pricing }), max_output: 1000 }, { id: 'test' });
    },
    stop: () => hub.stop(),
  };
}

/** A fake server. `handler(request, response, body)` answers; every request is kept in `seen`. */
export async function fakeServer(handler) {
  const seen = [];
  const server = http.createServer(async (request, response) => {
    let text = '';
    try { for await (const chunk of request) text += chunk; } catch { return; }
    let body = text;
    try { body = JSON.parse(text); } catch { /* Not JSON. */ }
    seen.push({ method: request.method, url: request.url, headers: request.headers, body });
    await handler(request, response, body);
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();
  return { url: `http://127.0.0.1:${port}`, port, seen, close: () => { server.closeAllConnections(); return new Promise(resolve => server.close(resolve)); } };
}
export const json = (response, value, status = 200, headers = {}) => response.writeHead(status, { 'content-type': 'application/json', ...headers }).end(JSON.stringify(value));
export const tick = (ms = 5) => new Promise(resolve => setTimeout(resolve, ms));
/** Waits for something that happens a moment later, without guessing how long. */
export async function until(check, limit = 2000) {
  const end = Date.now() + limit;
  for (;;) { const value = await check(); if (value) return value; if (Date.now() > end) throw new Error('It never happened'); await tick(); }
}
