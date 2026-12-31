import assert from 'node:assert/strict';
import { execFile, spawn } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import http from 'node:http';
import net from 'node:net';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { describe, test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { ConfigError, readConfig } from '../src/core/config.mjs';

const server = fileURLToPath(new URL('../server.mjs', import.meta.url)), key = randomBytes(32).toString('base64');
const run = (args, env) => new Promise(done => execFile(process.execPath, ['--disable-warning=ExperimentalWarning', server, ...args], { env: { PATH: process.env.PATH, ...env } }, (error, stdout, stderr) => done({ code: error?.code ?? 0, stdout, stderr })));

describe('configuration', () => {
  test('mistakes stop the start with an explanation', () => {
    for (const [changes, expected] of [
      [{ HUB_MASTER_KEY: '' }, /HUB_MASTER_KEY/], [{ HUB_MASTER_KEY: 'corta' }, /32 bytes/], [{ HUB_PUBLIC_URL: 'http://hub.empresa.com' }, /https/], [{ HUB_PUBLIC_URL: 'https://empresa.com/hub' }, /origin/],
      [{ HUB_PORT: '99999' }, /HUB_PORT/], [{ HUB_TRUSTED_PROXIES: 'proxy' }, /HUB_TRUSTED_PROXIES/], [{ HUB_METRICS_TOKEN: 'corto' }, /16/], [{ HUB_MASTER_KEY_FILE: '/no/existe' }, /ENOENT/],
    ]) assert.throws(() => readConfig({ HUB_MASTER_KEY: key, ...changes }), error => error instanceof ConfigError && expected.test(error.message) && !error.message.includes(key), JSON.stringify(changes));
  });
  test('every variable of the example is one the Hub reads', () => {
    const example = readFileSync(new URL('../.env.example', import.meta.url), 'utf8'), source = readFileSync(new URL('../src/core/config.mjs', import.meta.url), 'utf8');
    // HUB_DOMAIN is for the proxy of compose.yaml.
    const names = [...example.matchAll(/^#? ?(HUB_[A-Z_]+)=/gm)].map(match => match[1].replace(/_FILE$/, ''));
    assert.ok(names.length > 10);
    assert.deepEqual(names.filter(name => name !== 'HUB_DOMAIN' && !source.includes(`'${name}'`) && !source.includes(`env.${name}`)), []);
  });
});

test('from the first start to a copy: owner, health, a stream that ends before stopping', { timeout: 20_000 }, async context => {
  const folder = mkdtempSync(join(tmpdir(), 'aster-hub-'));
  context.after(() => rmSync(folder, { recursive: true, force: true }));
  const probe = net.createServer().listen(0, '127.0.0.1');
  await new Promise(done => probe.once('listening', done));
  const { port } = probe.address();
  await new Promise(done => probe.close(done));
  const file = join(folder, 'master-key');
  writeFileSync(file, `${key}\n`);
  const env = { HUB_MASTER_KEY_FILE: file, HUB_DATA_DIR: join(folder, 'data'), HUB_PORT: String(port), HUB_LOG_LEVEL: 'info' };

  const setup = await run(['--setup', '--email', 'Ana@Empresa.com', '--name', 'Ana', '--company', 'Acme'], env);
  assert.match(setup.stdout, /http:\/\/localhost:8080\/\S+/);
  assert.equal((await run(['--health'], env)).code, 1, 'nothing is running yet');

  const child = spawn(process.execPath, ['--disable-warning=ExperimentalWarning', server], { env });
  let log = '';
  child.stdout.on('data', chunk => { log += chunk; });
  child.stderr.on('data', chunk => { log += chunk; });
  const exited = new Promise(done => child.once('exit', done));
  context.after(() => child.kill('SIGKILL'));
  while (!log.includes('is ready')) { assert.equal(child.exitCode, null, log); await new Promise(done => setTimeout(done, 10)); }
  assert.equal((await run(['--health'], env)).code, 0);

  // A request whose body is still arriving when the order to stop comes is answered.
  const answer = new Promise((done, fail) => {
    const request = http.request({ port, host: '127.0.0.1', method: 'POST', path: '/v1/enroll', headers: { 'content-type': 'application/json' } }, response => { response.resume(); done(response.statusCode); }).on('error', fail);
    request.write('{"code":');
    setTimeout(() => { child.kill('SIGTERM'); setTimeout(() => request.end('"NOPE","device":{"name":"Mac"}}'), 50); }, 50);
  });
  assert.ok([400, 401].includes(await answer));
  assert.equal(await exited, 0);
  assert.ok(!log.includes(key));

  const copy = join(folder, 'copy.sqlite');
  assert.equal((await run(['--backup', copy], env)).code, 0);
  assert.match((await run(['--verify-audit'], env)).stdout, /intact/);
  const next = randomBytes(32).toString('base64');
  assert.match((await run(['--rotate-key'], { ...env, HUB_MASTER_KEY_FILE: '', HUB_MASTER_KEY: next, HUB_MASTER_KEY_PREVIOUS: key })).stdout, /secrets now use/);
  const wrong = await run(['--verify-audit'], env);
  assert.equal(wrong.code, 1);
  assert.match(wrong.stderr, /^This database was sealed with another master key \(\w{8}\)\. .+\n$/, 'an explanation, not a stack');
});
