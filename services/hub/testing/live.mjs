// A whole Hub on this machine for the tests of the Swift client (scripts/ci/hub-live.sh): a fake vendor
// behind it, a page that says something new each time it is read, and a clock that moves when asked.
import { fakeServer, json, startHub } from './support.mjs';

const verdict = { relevant: true, title: 'Nuevo plazo', body: 'Hasta el 5 de mayo.', importance: 0.7, notes: 'Visto el 5 de mayo.', next_minutes: 60 };
const vendor = await fakeServer((request, response, body) => {
  const usage = { prompt_tokens: 100, completion_tokens: 50 };
  if (!body.stream) return json(response, { choices: [{ message: { content: JSON.stringify(verdict) } }], usage });
  response.writeHead(200, { 'content-type': 'text/event-stream' });
  for (const content of ['Hola', ' desde', ' el Hub']) response.write(`data: ${JSON.stringify({ choices: [{ index: 0, delta: { content } }] })}\n\n`);
  response.end(`data: ${JSON.stringify({ choices: [{ index: 0, delta: {}, finish_reason: 'stop' }], usage })}\n\ndata: [DONE]\n\n`);
});
let visits = 0;
const read = async url => {
  visits += 1;
  return { url, type: 'text/html', text: `<main><p>Primera línea</p>${Array.from({ length: visits }, (_, index) => `<p>Plazo número ${index + 1}</p>`).join('')}</main>` };
};
const app = await startHub({ read });
app.hub.settings.set({ name: 'Brisa Cafés', lumiModel: 'mistral/small' });
app.connection(vendor, { id: 'mistral', vendor: 'mistral', models: { small: { input: 1, output: 2 }, secret: { input: 1, output: 2 } } });
app.hub.policy.save('', { blockedModels: ['mistral/secret'], maximumAutonomy: 'ask', redactPersonalData: true }, 0, { id: 'admin', name: 'Admin' }, 'company');
const user = app.hub.directory.create({ name: 'Ana Ruiz', email: 'ana@empresa.example', role: 'member', team: app.team('Ventas') });
// What a person would see in the dashboard, and the time that has to pass.
const control = await fakeServer((request, response) => {
  if (request.url === '/later') app.clock.advance(120_000);
  json(response, { audit: app.hub.db.all('SELECT action FROM audit').map(entry => entry.action), cards: app.hub.db.all('SELECT state FROM cards').map(card => card.state) });
});
console.log(`ASTER_HUB=${app.base}\nASTER_HUB_CONTROL=${control.url}\nASTER_HUB_CODE=${app.hub.identity.enrollmentCode(user.id).code}`);
