// What the gateway adds: `npm run bench`. The upstream, the Hub and the client are three processes,
// so the numbers of the Hub are its own. Everything stays on this machine.
import { fork, spawn } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import http from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { readConfig } from '../src/core/config.mjs';
import { createHub } from '../src/hub.mjs';

const EVENTS = 200, GAP = 10, STREAMS = 200, SAMPLES = 400;
const event = value => `data: ${JSON.stringify(value)}\n\n`;
const delta = event({ choices: [{ delta: { content: 'palabra '.repeat(8) } }], usage: null });
const last = event({ choices: [], usage: { prompt_tokens: 900, completion_tokens: 300 } }) + event('[DONE]').replaceAll('"', '');

/** A vendor that answers at once, or streams for two seconds when asked. */
function upstream() {
  const server = http.createServer(async (request, response) => {
    let text = '';
    for await (const chunk of request) text += chunk;
    response.writeHead(200, { 'content-type': 'text/event-stream' });
    if (!text.includes('"slow"')) return response.end(delta + last);
    let left = EVENTS;
    const timer = setInterval(() => { if (left-- > 0) response.write(delta); else { clearInterval(timer); response.end(last); } }, GAP);
    response.on('close', () => clearInterval(timer));
  });
  server.listen(0, '127.0.0.1', () => process.send(server.address().port));
}

const agent = new http.Agent({ keepAlive: true, maxSockets: 512 });
/** Times one request until its first byte and until its end. */
function ask(url, token, content) {
  const body = JSON.stringify({ model: 'bench/modelo', stream: true, max_tokens: 500, messages: [{ role: 'user', content }] });
  return new Promise((resolve, reject) => {
    const start = performance.now();
    http.request(url, { method: 'POST', agent, headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json', 'content-length': Buffer.byteLength(body) } }, response => {
      let first, size = 0;
      response.on('data', chunk => { first ??= performance.now() - start; size += chunk.length; });
      response.on('end', () => response.statusCode === 200 ? resolve({ first, total: performance.now() - start, size }) : reject(new Error(`HTTP ${response.statusCode}`)));
      response.on('error', reject);
    }).on('error', reject).end(body);
  });
}
const at = (values, part) => values.toSorted((a, b) => a - b)[Math.min(values.length - 1, Math.floor(values.length * part))];
const memory = pid => Number(/VmRSS:\s+(\d+)/.exec(readFileSync(`/proc/${pid}/status`, 'utf8'))[1]) / 1024;

async function measure(url, tokens, content, parallel) {
  const times = [];
  let left = SAMPLES;
  for (let warm = 0; warm < 100; warm += 1) await ask(url, tokens[warm % tokens.length], content);
  await Promise.all(Array.from({ length: parallel }, async () => { while (left-- > 0) times.push((await ask(url, tokens[left % tokens.length], content)).first); }));
  return times;
}

async function main() {
  const folder = mkdtempSync(join(tmpdir(), 'aster-hub-bench-')), vendor = fork(fileURLToPath(import.meta.url), ['upstream']);
  let server;
  try {
    const port = await new Promise(resolve => vendor.once('message', resolve)), hubPort = port === 65535 ? port - 1 : port + 1;
    const env = { ...process.env, HUB_MASTER_KEY: randomBytes(32).toString('base64'), HUB_DATA_DIR: folder, HUB_PORT: String(hubPort), HUB_PRIVATE_HOSTS: '127.0.0.1', HUB_LOG_LEVEL: 'warn' };
    const hub = createHub(readConfig(env)), actor = { id: 'bench', name: 'bench' };
    hub.settings.set({ requestsPerMinute: 100_000 });
    hub.connections.create({ id: 'bench', name: 'bench', vendor: 'compatible', base_url: `http://127.0.0.1:${port}/v1`, key: 'bench', apis: ['chat'], metered: true }, actor);
    hub.connections.addModel('bench', { id: 'modelo', pricing: { input: 1, output: 2 }, max_output: 1000 }, actor);
    const tokens = Array.from({ length: STREAMS }, (_, index) => hub.identity.enroll({ code: hub.identity.enrollmentCode(hub.directory.create({ name: `Persona ${index}`, email: `p${index}@example.com`, role: 'member' }).id).code, device: { name: 'Mac', platform: 'macOS', app_version: '1.0' } }, 'bench').token);
    hub.network.close(); hub.db.close();

    server = spawn(process.execPath, ['--disable-warning=ExperimentalWarning', fileURLToPath(new URL('../server.mjs', import.meta.url))], { env, stdio: 'inherit' });
    const base = `http://127.0.0.1:${hubPort}`, direct = `http://127.0.0.1:${port}/v1/chat/completions`, through = `${base}/v1/chat/completions`;
    for (let tries = 0; ; tries += 1) { try { if ((await fetch(`${base}/readyz`)).ok) break; } catch { if (tries > 100) throw new Error('The Hub did not start'); } await new Promise(resolve => setTimeout(resolve, 50)); }

    const idle = memory(server.pid);
    for (const parallel of [1, 16]) {
      const without = await measure(direct, tokens, 'Hola', parallel), behind = await measure(through, tokens, 'Hola', parallel);
      const row = part => `${at(without, part).toFixed(1)} → ${at(behind, part).toFixed(1)} ms (+${(at(behind, part) - at(without, part)).toFixed(1)})`;
      console.log(`First byte, ${parallel} at a time: p50 ${row(0.5)}, p95 ${row(0.95)}`);
    }
    const before = memory(server.pid);
    let peak = before;
    const watch = setInterval(() => { peak = Math.max(peak, memory(server.pid)); }, 50);
    const [alone, all] = [await Promise.all(tokens.map(token => ask(direct, token, 'slow'))), await Promise.all(tokens.map(token => ask(through, token, 'slow')))];
    clearInterval(watch);
    const whole = all.every((stream, index) => stream.size === alone[index].size);
    console.log(`${STREAMS} streams at once, ${EVENTS} events each: ${whole ? 'all complete' : 'SOME CUT'}, whole answer p95 ${at(alone.map(stream => stream.total), 0.95).toFixed(0)} → ${at(all.map(stream => stream.total), 0.95).toFixed(0)} ms, first byte p95 ${at(all.map(stream => stream.first), 0.95).toFixed(0)} ms`);
    console.log(`Memory: ${idle.toFixed(0)} MB idle, ${before.toFixed(0)} MB before the streams, ${peak.toFixed(0)} MB at most`);
  } finally {
    agent.destroy(); vendor.kill();
    if (server) { const gone = new Promise(resolve => server.once('exit', resolve)); server.kill(); await gone; }
    rmSync(folder, { recursive: true, force: true });
  }
}

if (process.argv[2] === 'upstream') upstream(); else await main();
