// Records what a real Hub answers to the Mac client, so the client's own tests read genuine
// answers and a genuine signature: `node testing/record.mjs`, after changing the device API.
import { writeFileSync } from 'node:fs';
import { createLumi } from '../src/lumi/lumi.mjs';
import { startHub, until } from './support.mjs';

const target = new URL('../../../Tests/AsterPolicyTests/HubAnswers.swift', import.meta.url);
const app = await startHub({ time: Date.parse('2027-01-01T09:00:00Z') });
const { hub } = app;
const exchanges = [], tokens = [];

/** Sends a request as the Mac does and keeps both sides. Codes and tokens are replaced: the client only repeats them. */
async function record(method, path, body, headers = {}) {
  const response = await app.call(method, path, { token: tokens.at(-1), body, headers });
  let text = response.status === 304 ? '' : JSON.stringify(response.body);
  if (response.body?.token) { tokens.push(response.body.token); text = text.replace(response.body.token, `token-${tokens.length}`); }
  exchanges.push({ method, path, status: response.status, etag: response.headers.get('etag') ?? '', request: body === undefined ? '' : JSON.stringify(body.code ? { ...body, code: 'ABCD-EFGH-JKMN' } : body), answer: text });
  return response;
}

const DAY = 86_400_000;
const actor = { id: 'admin', name: 'Admin' };
hub.settings.set({ name: 'Café & Compañía / «Norte»' });
const team = app.team('Ventas');
const save = (scope, policy, name) => hub.policy.save(scope, policy, 0, actor, name);
save('', { allowMacControl: true, allowPersonalKeys: false, blockedModels: ['*/*-mini'], blockedWebHosts: ['*.juegos.example'], maximumAutonomy: 'ask', retentionDays: 365, monthlyBudgetUSD: 40.5 }, 'company');
save(team, { allowMacControl: false, blockedApps: ['com.example.Banco'], redactPersonalData: true }, 'Ventas');
const user = hub.directory.create({ name: 'Ana Ruiz', email: 'ana@empresa.example', role: 'member', team });

await record('GET', '/v1/info');
await record('POST', '/v1/enroll', { code: hub.identity.enrollmentCode(user.id).code, device: { name: 'Mac de Ana', platform: 'macOS', app_version: '1.0' } });
const { headers } = await record('GET', '/v1/policy');
await record('GET', '/v1/policy', undefined, { 'if-none-match': headers.get('etag') });
await record('POST', '/v1/token/refresh');
await record('POST', '/v1/audit', { events: [{ id: '1', date: '2027-01-01T09:00:00Z', action: 'tool.run', actor: 'aster', target: 'web', outcome: 'ok', detail: { host: 'empresa.example' } }] });

const id = '0B6F7C1E-4C1B-4F0A-9C55-0123456789AB';
const assignment = {
  id, title: 'Licitaciones', brief: 'Avísame de plazos nuevos en https://web.example/obras.', trigger: { adaptive: { minimum: 1800, maximum: 86400 } },
  autonomy: 'observe', enabled: true, created: '2027-01-01T09:00:00Z', notes: '', scope: { people: [], words: ['plazo'], weekdays: [], monthDays: [], moreTimes: [] },
};
await record('POST', '/v1/responsibilities', assignment);
// The Hub looks at once and finds no such site; the looks that count read from here.
await until(() => hub.db.get('SELECT last FROM responsibilities').last);
let page = '<main><p>Primera línea</p></main>';
const lumi = createLumi({ ...hub, read: async url => ({ url, type: 'text/html', text: page }), triage: null, poke() {}, log: { error() {} } });
app.clock.advance(DAY);
await lumi.run();
page = '<main><p>Plazo hasta el 5 de mayo</p></main>';
app.clock.advance(DAY);
await lumi.run();
await record('GET', '/v1/responsibilities');
const { body } = await record('GET', '/v1/feed');
await record('POST', `/v1/feed/${body.cards[0].id.toLowerCase()}`, { state: 'done' });
await record('POST', '/v1/responsibilities', { ...assignment, id: '1B6F7C1E-4C1B-4F0A-9C55-0123456789AB', brief: 'Sin dirección' });
await record('DELETE', `/v1/responsibilities/${id.toLowerCase()}`);
await app.stop();

const raw = text => `#"""\n        ${text}\n        """#`;
writeFileSync(target, `// Written by services/hub/testing/record.mjs. Do not edit: run it again.

/// One request of the Mac client and what a real Hub answered.
struct HubExchange: Sendable {
    var method: String, path: String, status: Int, etag: String, request: String, answer: String
}

enum HubAnswers {
    static let all = [
${exchanges.map(entry => `        HubExchange(method: "${entry.method}", path: "${entry.path}", status: ${entry.status}, etag: #"${entry.etag}"#, request: ${raw(entry.request)}, answer: ${raw(entry.answer)}),`).join('\n')}
    ]
}
`);
