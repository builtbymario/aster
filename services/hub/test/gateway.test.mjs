import assert from 'node:assert/strict';
import http from 'node:http';
import { after, before, beforeEach, describe, test } from 'node:test';
import { streamMeter } from '../src/gateway/meter.mjs';
import { costOf } from '../src/providers/prices.mjs';
import { fakeServer, json, startHub, tick, until } from '../testing/support.mjs';

const sse = events => events.map(event => `data: ${typeof event === 'string' ? event : JSON.stringify(event)}\n\n`).join('');
const CHAT = sse([{ choices: [{ delta: { content: 'Hola, señor ñandú 🙂' } }], usage: null }, { choices: [], usage: { prompt_tokens: 1000, completion_tokens: 500, prompt_tokens_details: { cached_tokens: 200 } } }, '[DONE]']);
const RESPONSES = sse([{ type: 'response.output_text.delta', delta: 'Hola' }, { type: 'response.completed', response: { usage: { input_tokens: 1000, output_tokens: 500, input_tokens_details: { cached_tokens: 0 } } } }]);
const MESSAGES = `event: message_start\n${sse([{ type: 'message_start', message: { usage: { input_tokens: 100, cache_read_input_tokens: 300, cache_creation_input_tokens: 600, output_tokens: 1 } } }])}event: content_block_delta\n${sse([{ type: 'content_block_delta', delta: { type: 'text_delta', text: 'Hola' } }])}event: message_delta\n${sse([{ type: 'message_delta', usage: { output_tokens: 500 } }])}event: message_stop\n${sse([{ type: 'message_stop' }])}`;

describe('meter', () => {
  for (const [api, text, expected] of [
    ['chat', CHAT, { input: 1000, output: 500, cached: 200, cacheWrite: 0 }], ['responses', RESPONSES, { input: 1000, output: 500, cached: 0, cacheWrite: 0 }],
    ['messages', MESSAGES, { input: 1000, output: 500, cached: 300, cacheWrite: 600, cacheWriteLong: 0, searches: 0 }],
  ]) {
    test(`${api}: the same result wherever the chunks are cut`, () => {
      const bytes = Buffer.from(text.replaceAll('\n', api === 'chat' ? '\r\n' : '\n'));
      for (const size of [1, 2, 3, 7, 64, bytes.length]) {
        const meter = streamMeter(api);
        for (let at = 0; at < bytes.length; at += size) meter.push(bytes.subarray(at, at + size));
        const { usage, ended, failed } = meter.finish();
        assert.deepEqual({ usage, ended, failed }, { usage: expected, ended: true, failed: false }, `chunks of ${size}`);
      }
    });
  }
  test('text that looks like usage is not usage', () => {
    const meter = streamMeter('chat');
    meter.push(Buffer.from(sse([{ choices: [{ delta: { content: '"usage":{"prompt_tokens":9}\n\ndata: {"usage":{"prompt_tokens":9}}' } }] }])));
    assert.equal(meter.finish().usage, null);
  });
});

test('costs: cached, written and long prompts have their own price; unknown stays unknown', () => {
  const pricing = { input: 10, output: 20, cached_input: 1, cache_write: 12.5, cache_write_long: 20, over: { tokens: 1000, input: 100, output: 200 } };
  assert.equal(costOf({ input: 1000, output: 0, cached: 400, cacheWrite: 200, cacheWriteLong: 100 }, pricing), (400 * 10 + 400 * 1 + 100 * 12.5 + 100 * 20) / 1e6);
  assert.equal(costOf({ input: 1001, output: 1 }, pricing), (1001 * 100 + 200) / 1e6);
  assert.equal(costOf({ input: 1, output: 1 }, null), null);
  assert.equal(costOf({ input: 1, output: 1 }, { input: 1 }), null);
});

describe('gateway', () => {
  let upstream, app, person, answer;
  before(async () => {
    upstream = await fakeServer((request, response, body) => answer(request, response, body));
  });
  after(() => upstream.close());
  beforeEach(async context => {
    app = await startHub();
    context.after(() => app.stop());
    app.connection(upstream);
    app.connection(upstream, { id: 'anthropic', vendor: 'anthropic', models: { 'claude-test': { input: 10, output: 20, cached_input: 1, cache_write: 12.5 } } });
    person = app.person();
    upstream.seen.length = 0;
    answer = (request, response, body) => {
      const text = request.url.endsWith('/messages') ? MESSAGES : request.url.endsWith('/responses') ? RESPONSES : CHAT;
      if (!body.stream) return json(response, { choices: [{ message: { content: 'Hola' } }], usage: { prompt_tokens: 1000, completion_tokens: 500 } });
      response.writeHead(200, { 'content-type': 'text/event-stream' });
      // Cut in the middle of lines and characters.
      const bytes = Buffer.from(text), middle = Math.floor(bytes.length / 2) | 1;
      response.write(bytes.subarray(0, middle));
      setTimeout(() => response.end(bytes.subarray(middle)), 2);
    };
  });
  const usageRows = () => app.hub.db.all('SELECT * FROM usage ORDER BY id');
  const chat = (extra = {}, options = {}) => app.call('POST', '/v1/chat/completions', { token: person.token, body: { model: 'openai/gpt-test', stream: true, messages: [{ role: 'user', content: 'Hola' }], max_tokens: 100, ...extra }, ...options });

  test('passes the stream untouched, with the company key and the real model name', async () => {
    const result = await chat({}, { headers: { 'x-aster-feature': 'mission', 'x-aster-project': 'p-1', 'anthropic-beta': 'x', 'x-other': 'no', cookie: 'a=b' } });
    assert.equal(result.status, 200);
    assert.equal(result.body, CHAT);
    const [sent] = upstream.seen;
    assert.equal(sent.headers.authorization, 'Bearer sk-company-secret');
    assert.equal(sent.body.model, 'gpt-test');
    assert.deepEqual(sent.body.stream_options, { include_usage: true });
    assert.equal(sent.headers['anthropic-beta'], 'x');
    assert.equal(sent.headers['x-other'], undefined);
    assert.equal(sent.headers.cookie, undefined);
    const [row] = usageRows();
    assert.deepEqual([row.input, row.output, row.cached, row.status, row.feature, row.project, row.estimated], [1000, 500, 200, 'ok', 'mission', 'p-1', 0]);
    assert.equal(row.cost, (1000 * 10 + 500 * 20) / 1e6);
    assert.equal(app.hub.budgets.spent('user', person.id), row.cost);
  });

  test('messages and responses reach their own paths and are metered', async () => {
    const headers = { 'x-api-key': person.token, 'anthropic-version': '2026-10-21' };
    const one = await app.call('POST', '/v1/messages', { headers, body: { model: 'anthropic/claude-test', stream: true, max_tokens: 10, messages: [] } });
    assert.equal(one.body, MESSAGES);
    assert.equal(upstream.seen[0].url, '/v1/messages');
    assert.equal(upstream.seen[0].headers['x-api-key'], 'sk-company-secret');
    assert.equal(upstream.seen[0].headers['anthropic-version'], '2026-10-21');
    assert.equal(upstream.seen[0].headers.authorization, undefined);
    const two = await app.call('POST', '/v1/responses', { token: person.token, body: { model: 'openai/gpt-test', stream: true, input: 'Hola' } });
    assert.equal(two.body, RESPONSES);
    const rows = usageRows();
    assert.equal(rows[0].cost, (100 * 10 + 300 * 1 + 600 * 12.5 + 500 * 20) / 1e6);
    assert.equal(rows[1].input, 1000);
  });

  test('a protocol the connection does not speak says which one to use', async () => {
    const result = await app.call('POST', '/v1/chat/completions', { token: person.token, body: { model: 'anthropic/claude-test', messages: [] } });
    assert.equal(result.status, 400);
    assert.equal(result.body.error.code, 'unsupported');
    assert.match(result.body.error.message, /\/v1\/messages/);
  });

  test('plain JSON answers are metered too', async () => {
    const result = await chat({ stream: false });
    assert.equal(result.body.choices[0].message.content, 'Hola');
    assert.equal(upstream.seen[0].body.stream_options, undefined);
    assert.equal(usageRows()[0].output, 500);
  });

  test('when the client leaves, the vendor request stops and the cost is estimated', async () => {
    let closed = false;
    answer = (request, response) => {
      response.writeHead(200, { 'content-type': 'text/event-stream' });
      response.write(sse([{ choices: [{ delta: { content: 'x'.repeat(400) } }] }]));
      response.on('close', () => { closed = true; });
    };
    const abort = new AbortController();
    const response = await fetch(`${app.base}/v1/chat/completions`, { method: 'POST', signal: abort.signal, headers: { authorization: `Bearer ${person.token}`, 'content-type': 'application/json' }, body: JSON.stringify({ model: 'openai/gpt-test', stream: true, messages: [], max_tokens: 100 }) });
    await response.body.getReader().read();
    abort.abort();
    await until(() => closed);
    const [row] = await until(() => { const rows = usageRows(); return rows.length && rows; });
    assert.deepEqual([row.status, row.estimated, row.output], ['cancelled', 1, 100]);
    assert.ok(row.cost > 0);
    assert.equal(app.hub.budgets.running(), 0);
  });

  test('a vendor that cuts the answer leaves an error event, not a silent end', async () => {
    answer = (request, response) => { response.writeHead(200, { 'content-type': 'text/event-stream' }); response.write('data: {"choices":[{"delta":{"content":"a'); setTimeout(() => response.destroy(), 5); };
    const result = await chat();
    assert.match(result.body, /\n\nevent: error\ndata: \{"type":"error"/);
    assert.deepEqual([usageRows()[0].status, usageRows()[0].estimated], ['error', 1]);
  });

  test('retries only before the first byte and at most three times', async () => {
    let calls = 0;
    answer = (request, response) => { calls++; if (calls < 3) json(response, {}, 503); else response.writeHead(200, { 'content-type': 'text/event-stream' }).end(CHAT); };
    assert.equal((await chat()).status, 200);
    assert.equal(calls, 3);
    calls = -10;
    const failed = await chat();
    assert.equal(failed.status, 502);
    assert.equal(calls, -7);
    assert.deepEqual([usageRows()[1].status, usageRows()[1].cost], ['error', 0]);
  });

  test('vendor errors never show the key and ask for the right person', async () => {
    answer = (request, response) => json(response, { error: { message: 'Incorrect API key provided: sk-company-secret' } }, 401);
    const denied = await chat();
    assert.equal(denied.status, 502);
    assert.doesNotMatch(JSON.stringify(denied.body), /sk-company/);
    assert.equal(app.hub.connections.required('openai').health, 'failed');
    answer = (request, response) => json(response, { error: { message: 'slow down' } }, 429, { 'retry-after': '30' });
    const slow = await chat();
    assert.deepEqual([slow.status, slow.body.error.code, slow.body.error.retry_after, slow.headers.get('retry-after')], [429, 'rate_limited', 30, '30']);
    answer = (request, response) => json(response, { error: { message: 'This model’s maximum context length is 10 tokens' } }, 400);
    assert.equal((await chat()).body.error.code, 'context_too_long');
  });

  test('nothing said in a request or an answer is stored or logged', async () => {
    const lines = [], secret = 'palabra-irrepetible-7313', other = await startHub({ lines });
    try {
      other.connection(upstream);
      const who = other.person();
      answer = (request, response) => response.writeHead(200, { 'content-type': 'text/event-stream' }).end(sse([{ choices: [{ delta: { content: secret } }] }, '[DONE]']));
      await other.call('POST', `/v1/chat/completions?q=${secret}`, { token: who.token, body: { model: 'openai/gpt-test', stream: true, messages: [{ role: 'user', content: secret }] } });
      await tick();
      const tables = other.hub.db.all("SELECT name FROM sqlite_schema WHERE type = 'table'").map(row => row.name);
      const everything = tables.map(name => JSON.stringify(other.hub.db.all(`SELECT * FROM ${name}`))).join('\n') + lines.join('\n');
      assert.ok(lines.some(line => line.includes('/v1/chat/completions')));
      assert.doesNotMatch(everything, new RegExp(secret));
      assert.doesNotMatch(everything, new RegExp(`${who.token}|sk-company-secret`));
    } finally { await other.stop(); }
  });

  test('a slow reader holds the vendor back instead of filling memory', async () => {
    let sent = 0;
    answer = (request, response) => {
      response.writeHead(200, { 'content-type': 'text/event-stream' });
      const piece = `data: {"x":"${'y'.repeat(64 * 1024)}"}\n\n`;
      const more = () => { while (sent < 1000) { sent++; if (!response.write(piece)) return response.once('drain', more); } response.end(); };
      more();
    };
    const request = http.request(`${app.base}/v1/chat/completions`, { method: 'POST', headers: { authorization: `Bearer ${person.token}`, 'content-type': 'application/json' } });
    request.end(JSON.stringify({ model: 'openai/gpt-test', stream: true, messages: [] }));
    const response = await new Promise(resolve => request.on('response', resolve));
    await tick(300);
    assert.ok(sent < 1000, `${sent} pieces sent to a client that reads nothing`);
    let size = 0;
    for await (const chunk of response) size += chunk.length;
    assert.equal(size, 1000 * (64 * 1024 + 16));
  });

  test('refuses what would escape the meter or the policy', async () => {
    for (const extra of [{ background: true }, { service_tier: 'priority' }, { models: ['a', 'b'] }, { speed: 'fast' }]) {
      const result = await chat(extra);
      assert.deepEqual([result.status, result.body.error.code], [400, 'unsupported'], JSON.stringify(extra));
    }
    assert.equal(upstream.seen.length, 0);
  });

  describe('budgets', () => {
    test('100 requests at once cannot spend more than the limit', async () => {
      // Each may cost up to 100 tokens of output (0.002) plus a few of input, and really costs 0.02.
      answer = (request, response) => setTimeout(() => response.writeHead(200, { 'content-type': 'text/event-stream' }).end(sse([{ choices: [], usage: { prompt_tokens: 10, completion_tokens: 100 } }, '[DONE]'])), 10);
      const real = (10 * 10 + 100 * 20) / 1e6, limit = real * 12;
      app.hub.settings.set({ requestsPerMinute: 10_000, concurrentRequests: 1000 });
      app.hub.budgets.save('user', person.id, { usd: limit });
      const results = await Promise.all(Array.from({ length: 100 }, () => chat()));
      const accepted = results.filter(result => result.status === 200).length, spent = app.hub.budgets.spent('user', person.id);
      assert.ok(spent <= limit + 1e-9, `${spent} of ${limit}`);
      assert.ok(accepted >= 8 && accepted <= 12, `${accepted} accepted`);
      for (const result of results) if (result.status !== 200) { assert.equal(result.status, 429); assert.ok(result.body.error.retry_after >= 1); }
      assert.equal(app.hub.budgets.running(), 0);
      assert.equal(app.hub.db.get('SELECT COUNT(*) AS total FROM reservations').total, 0);
    });

    test('team, company and policy limits count as well, and the month starts again', async () => {
      const team = app.team('Ventas'), member = app.person('member', { team });
      app.hub.budgets.save('team', team, { usd: 0.03 });
      const ask = () => app.call('POST', '/v1/chat/completions', { token: member.token, body: { model: 'openai/gpt-test', stream: true, messages: [], max_tokens: 100 } });
      assert.equal((await ask()).status, 200); // 0.02
      assert.equal((await ask()).status, 200); // Only its expected cost fits: the one that may go over.
      const blocked = await ask();
      assert.deepEqual([blocked.status, blocked.body.error.code, blocked.headers.get('x-should-retry')], [429, 'budget_exceeded', 'false']);
      const quota = await app.call('GET', '/v1/quota', { token: member.token });
      assert.equal(quota.body.windows.find(window => window.label === 'Equipo').used, 1);
      app.clock.advance(32 * 86_400_000);
      assert.equal((await ask()).status, 200);
      app.hub.policy.save('', { monthlyBudgetUSD: 0 }, 0, { id: 'test', name: 'Test' }, 'company');
      assert.equal((await ask()).body.error.code, 'budget_exceeded');
    });

    test('an unknown price is recorded as unknown and blocks only where there is a budget', async () => {
      app.connection(upstream, { id: 'other', vendor: 'compatible', models: { mystery: null } });
      const ask = () => chat({ model: 'other/mystery' });
      assert.equal((await ask()).status, 200);
      assert.equal(usageRows()[0].cost, null);
      app.hub.budgets.save('org', '', { usd: 100 });
      assert.equal((await ask()).body.error.code, 'budget_exceeded');
      app.hub.settings.set({ unknownPrice: 'allow' });
      assert.equal((await ask()).status, 200);
      const report = app.hub.usage.report({}, 'model', { limit: 10, offset: 0 });
      assert.deepEqual([report.total.cost, report.total.unknown], [null, 2]);
    });

    test('alerts at 80 % and 100 % go out once', async () => {
      const hook = await fakeServer((request, response) => json(response, {}));
      try {
        app.hub.webhooks.create({ name: 'SIEM', url: hook.url, audit: false, alerts: true }, { id: 'test' });
        app.hub.budgets.save('user', person.id, { usd: 0.025 });
        await chat(); await chat(); await chat();
        await app.hub.scheduler.runDue();
        await until(() => hook.seen.length >= 2);
        assert.deepEqual(hook.seen.map(entry => [entry.body.type, entry.body.threshold]), [['budget.alert', 80], ['budget.alert', 100]]);
      } finally { await hook.close(); }
    });

    test('requests lost in a crash are charged at their expected cost', () => {
      const { budgets, usage, db } = app.hub;
      budgets.reserve(person.user, null, { worst: 1, expected: 0.25 }, { request: 'lost', date: Date.now(), user: person.id, team: null, connection: 'openai', vendor: 'openai', model: 'gpt-test', feature: 'chat', api: 'chat', input: 1, output: 1 });
      assert.equal(budgets.recover(record => usage.write(record)), 1);
      assert.equal(budgets.spent('user', person.id), 0.25);
      assert.deepEqual({ ...db.get('SELECT status, estimated FROM usage') }, { status: 'interrupted', estimated: 1 });
    });

    test('a rate per minute answers 429 with the wait', async () => {
      app.hub.budgets.save('user', person.id, { rpm: 20 });
      const results = await Promise.all(Array.from({ length: 10 }, () => chat()));
      const refused = results.filter(result => result.status === 429);
      assert.equal(refused.length, 5);
      assert.deepEqual([refused[0].body.error.code, refused[0].body.error.retry_after <= 3], ['rate_limited', true]);
    });
  });

  test('the model list shows only what this person may use, with prices or null', async () => {
    app.connection(upstream, { id: 'private', vendor: 'compatible', models: { mystery: null }, teams: [app.team('I+D')] });
    app.hub.policy.save('', { blockedModels: ['anthropic/*'] }, 0, { id: 'test', name: 'Test' }, 'company');
    const { body } = await app.call('GET', '/v1/models', { token: person.token });
    assert.deepEqual(body.data.map(model => model.id), ['openai/gpt-test']);
    assert.deepEqual(body.data[0].aster.pricing, { input: 10, output: 20, cached_input: null, cache_write: null });
    const blocked = await app.call('POST', '/v1/messages', { token: person.token, body: { model: 'anthropic/claude-test', messages: [] } });
    assert.deepEqual([blocked.status, blocked.body.error.code, blocked.body.type], [403, 'blocked_by_policy', 'error']);
    assert.equal((await chat({ model: 'private/mystery' })).body.error.code, 'model_unavailable');
    assert.equal(upstream.seen.length, 0);
  });
});
