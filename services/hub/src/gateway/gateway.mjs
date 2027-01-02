import { setTimeout as wait } from 'node:timers/promises';
import { HubError } from '../core/errors.mjs';
import { collect } from '../core/network.mjs';
import { iso, nextMonth } from '../core/time.mjs';
import { costOf } from '../providers/prices.mjs';
import { LOCAL, endpoint, vendors } from '../providers/vendors.mjs';
import { documentMeter, streamMeter } from './meter.mjs';
import { checkRequest, estimate, outgoing, splitModel } from './requests.mjs';

const RETRYABLE = new Set([408, 429, 500, 502, 503, 504, 529]);
const ATTEMPTS = 3;
const BYTES_PER_OUTPUT_TOKEN = 4;
const PASSED = ['anthropic-version', 'anthropic-beta', 'openai-beta', 'idempotency-key'];
const isLocal = connection => LOCAL.has(connection.vendor) || (connection.vendor === 'compatible' && !connection.metered);

/** Forwards model requests with the company's key, within its policy and budgets. Contents only pass through. */
export function createGateway({ connections, policy, budgets, usage, network, audit, metrics, settings, config, now, pause = wait }) {
  function find(user, name) {
    const [id, modelID] = splitModel(name);
    const connection = connections.all().get(id), model = connection?.models.get(modelID);
    if (!connection?.enabled || !model?.enabled || (connection.teams && !connection.teams.includes(user.team))) {
      throw new HubError('model_unavailable', `El modelo ${String(name).slice(0, 120)} no está disponible para ti. Elige otro de la lista.`, `The model ${String(name).slice(0, 120)} is not available to you. Choose another from the list.`);
    }
    policy.checkModel(user, connection, model, { local: isLocal(connection) });
    return { connection, model };
  }

  /** Before the first byte arrives a request can be repeated without anyone noticing; after it, never. */
  async function send(connection, path, headers, body, signal) {
    for (let attempt = 1; ; attempt++) {
      let response, problem;
      try {
        response = await network.open(endpoint(connection.baseURL, path), { method: 'POST', headers, body, signal, internal: true, idle: config.idleTimeout });
        if (!RETRYABLE.has(response.statusCode)) return response;
      } catch (error) {
        if (signal.aborted || error instanceof HubError) throw error;
        problem = error;
      }
      const asked = Number(response?.headers['retry-after']) * 1000 || 0;
      if (attempt === ATTEMPTS || asked > 5000 || response?.headers['x-should-retry'] === 'false') {
        if (response) return response;
        connections.setHealth(connection.id, 'failed', `No se puede conectar (${problem.code ?? 'red'}).`);
        throw new HubError('network', `No se puede conectar con ${connection.name}. Prueba otra vez en un momento.`, `${connection.name} cannot be reached. Try again in a moment.`);
      }
      response?.resume();
      await pause(Math.max(asked, 250 * 2 ** (attempt - 1) * (0.5 + Math.random() / 2)), undefined, { signal });
    }
  }

  /** The vendor's error in the Hub's words. Its message is kept only when it is about the request. */
  async function refusal(connection, response) {
    const status = response.statusCode;
    let value = null;
    try { value = JSON.parse((await collect(response, 256 * 1024)).toString('utf8')); } catch { /* Not JSON: the status is enough. */ }
    const told = [value?.error?.message, value?.message, value?.error].find(text => typeof text === 'string')?.replace(/[\u0000-\u001f\u007f]+/g, ' ').slice(0, 500) ?? '';
    if (status === 401 || status === 403) {
      connections.setHealth(connection.id, 'failed', 'El proveedor no acepta la clave.');
      return new HubError('server', `${connection.name} no acepta la clave de la empresa. Avisa a quien administra el Hub.`, `${connection.name} does not accept the company’s key. Tell whoever manages the Hub.`);
    }
    if (status === 402 || /insufficient_quota|billing|credit balance/i.test(`${value?.error?.code} ${value?.error?.type} ${told}`)) return new HubError('quota_exceeded', `La cuenta de la empresa en ${connection.name} se ha quedado sin saldo. Avisa a quien administra el Hub.`, `The company’s account at ${connection.name} has run out of credit. Tell whoever manages the Hub.`);
    const retryAfter = Number(response.headers['retry-after']) || undefined;
    if (status === 429) return new HubError('rate_limited', `${connection.name} pide ir más despacio. Espera un poco o usa otro modelo.`, `${connection.name} asks to slow down. Wait a little or use another model.`, { retryAfter: retryAfter ?? 20 });
    if (status >= 500 || status === 408) return new HubError('server', `${connection.name} está fallando (${status}). Prueba otra vez o usa otro modelo.`, `${connection.name} is failing (${status}). Try again or use another model.`, { retryAfter });
    if (status === 404) return new HubError('model_unavailable', `${connection.name} ya no ofrece este modelo. Elige otro.`, `${connection.name} no longer offers this model. Choose another.`);
    const long = /context|too long|maximum.*tokens|prompt is too/i.test(told);
    return new HubError(long ? 'context_too_long' : 'invalid_input', `${connection.name} no acepta la petición: ${told || status}`, `${connection.name} does not accept the request: ${told || status}`, { status: status >= 400 && status < 500 ? status : 400 });
  }

  /**
   * Checks, reserves and opens one request. The caller must pass every chunk to `push` and call
   * `finish` exactly once, whatever happens.
   */
  async function open({ user, device = null, api, body, size, headers = {}, feature, project = null, request, signal, started = performance.now() }) {
    checkRequest(api, body, { allowsMCP: name => policy.allowsMCP(user, name) });
    let found;
    try { found = find(user, body.model); } catch (error) {
      if (error.code === 'blocked_by_policy') audit.record({ action: 'policy.block', actor: 'hub', user: user.id, device, target: String(body.model), outcome: 'blocked', detail: { feature } });
      throw error;
    }
    const { connection, model } = found, vendor = vendors[connection.vendor];
    if (!connection.apis.includes(api)) {
      const list = connection.apis.map(name => ({ chat: '/v1/chat/completions', responses: '/v1/responses', messages: '/v1/messages' })[name]).join(', ');
      throw new HubError('unsupported', `${connection.name} se usa con ${list}.`, `${connection.name} works with ${list}.`);
    }
    budgets.pace(user);
    const guess = estimate(body, size, model), price = tokens => costOf(tokens, model.pricing);
    const usual = price({ input: guess.input, output: guess.usual });
    // Writing to the vendor's cache may cost more than plain input, and the whole prompt may do it.
    const worst = usual === null ? null : Math.max(price({ input: guess.input, output: guess.output }), price({ input: guess.input, output: guess.output, cacheWrite: guess.input, cacheWriteLong: guess.input }));
    const record = { request, date: now(), user: user.id, team: user.team, device, connection: connection.id, vendor: connection.vendor, model: model.id, feature, project, api, input: guess.input, output: guess.usual };
    let hold;
    try { hold = budgets.reserve(user, policy.effective(user.team).policy.monthlyBudgetUSD, { worst, expected: usual }, record); } catch (error) {
      if (error.code === 'budget_exceeded') audit.record({ action: 'budget.block', actor: 'hub', user: user.id, device, target: `${connection.id}/${model.id}`, outcome: 'blocked', detail: { feature } });
      throw error;
    }

    let first = null, meter = null;
    /** @param {'ok'|'error'|'cancelled'} status */
    function finish(status, { charged = true } = {}) {
      const read = meter?.finish(), total = Math.round(performance.now() - started);
      const final = { ...record, status: status === 'ok' && read?.failed ? 'error' : status, first_ms: first, total_ms: total, estimated: false, cached: null, cacheWrite: null };
      if (!charged) Object.assign(final, { input: 0, output: 0, cost: 0 });
      else if (read?.usage && (read.ended || status === 'ok')) Object.assign(final, read.usage, { cost: read.usage.reported ?? costOf(read.usage, model.pricing) });
      else {
        // Cut halfway: the vendor still charges, so what was seen is estimated and marked as such.
        const partial = { input: read?.usage?.input || guess.input, output: Math.max(read?.usage?.output ?? 0, Math.ceil((read?.letters ?? 0) / BYTES_PER_OUTPUT_TOKEN)), cached: read?.usage?.cached ?? 0, cacheWrite: read?.usage?.cacheWrite ?? 0 };
        Object.assign(final, partial, { cost: costOf(partial, model.pricing), estimated: true });
      }
      hold.settle(final, () => {
        usage.write(final);
        audit.record({ action: 'model.request', actor: feature === 'lumi' ? 'lumi' : 'user', user: user.id, device, target: `${connection.id}/${model.id}`, outcome: final.status, detail: { feature, project, input: final.input, output: final.output, cost: final.cost === null ? 'unknown' : final.cost.toFixed(6), estimated: final.estimated || undefined, ms: total } });
      });
      metrics.model({ connection: connection.id, model: model.id, status: final.status, input: final.input, output: final.output, cost: final.cost, firstMS: first });
      return final;
    }

    try {
      const extra = Object.fromEntries(PASSED.filter(name => typeof headers[name] === 'string').map(name => [name, headers[name]]));
      if (api === 'messages') extra['anthropic-version'] ??= '2023-06-01';
      const response = await send(connection, vendor.apis[api], { 'content-type': 'application/json', accept: body.stream ? 'text/event-stream' : 'application/json', 'accept-encoding': 'identity', 'user-agent': 'aster-hub/1.0', ...extra, ...connection.auth }, outgoing(api, body, model.id), signal);
      if (response.statusCode < 200 || response.statusCode > 299) throw await refusal(connection, response);
      connections.setHealth(connection.id, 'ok');
      const streams = String(response.headers['content-type'] ?? '').includes('text/event-stream');
      meter = streams ? streamMeter(api) : documentMeter(api);
      return {
        response, streams, connection, model, finish,
        push(chunk) { first ??= Math.round(performance.now() - started); meter.push(chunk); },
      };
    } catch (error) {
      finish(signal.aborted ? 'cancelled' : 'error', { charged: false });
      throw error;
    }
  }

  /** Copies the answer to the client as it comes: nothing piles up when the client is slow. */
  async function forward(ctx, api) {
    const abort = new AbortController(), { response: client, request } = ctx;
    const gone = () => abort.abort();
    client.on('close', gone);
    let call;
    try {
      call = await open({
        user: ctx.user, device: ctx.device.id, api, body: ctx.body, size: ctx.bytes.length, headers: request.headers, feature: ctx.feature, project: ctx.project, request: ctx.id, signal: abort.signal, started: ctx.started,
      });
    } catch (error) {
      client.off('close', gone);
      if (abort.signal.aborted) { ctx.failure = 'cancelled'; return; }
      throw error;
    }
    ctx.body = ctx.bytes = null;
    const { response, streams } = call, id = response.headers['request-id'] ?? response.headers['x-request-id'];
    if (id) client.setHeader('X-Upstream-Request-Id', String(id).slice(0, 200));
    client.writeHead(response.statusCode, { 'Content-Type': String(response.headers['content-type'] ?? 'application/json'), ...(streams && { 'X-Accel-Buffering': 'no' }) });
    client.flushHeaders();
    await new Promise(resolve => {
      let done = false, lastByte = 10;
      const end = status => {
        if (done) return;
        done = true;
        client.off('close', gone); client.off('close', left);
        call.finish(status);
        resolve();
      };
      const left = () => { response.destroy(); ctx.failure = 'cancelled'; end('cancelled'); };
      const broken = () => {
        if (done) return;
        // The status is already sent: a last event says it, in the shape both families read.
        if (streams && !client.destroyed) client.write(`${lastByte === 10 ? '' : '\n'}\nevent: error\ndata: ${JSON.stringify({ type: 'error', error: { type: 'server', code: 'server', message: ctx.language === 'en' ? 'The provider cut the answer. Try again.' : 'El proveedor ha cortado la respuesta. Prueba otra vez.' } })}\n\n`);
        ctx.failure = 'server';
        end('error');
        if (streams) client.end(); else client.destroy();
      };
      client.on('close', left);
      response.on('data', chunk => {
        call.push(chunk);
        lastByte = chunk[chunk.length - 1];
        if (!client.write(chunk)) { response.pause(); client.once('drain', () => response.resume()); }
      });
      response.on('end', () => { if (response.complete) { end('ok'); client.end(); } else broken(); });
      response.on('error', broken);
      response.on('close', () => { if (!response.complete) broken(); });
    });
  }

  return {
    forward, open, find,
    models(user) {
      const data = [];
      for (const connection of connections.all().values()) {
        for (const model of connection.models.values()) {
          try { find(user, `${connection.id}/${model.id}`); } catch { continue; }
          data.push({
            id: `${connection.id}/${model.id}`, object: 'model', created: Math.floor(connection.created / 1000), owned_by: connection.vendor,
            aster: {
              name: model.name, vendor: connection.vendor, connection: connection.name, context: model.context, max_output: model.maxOutput, capabilities: model.capabilities, apis: connection.apis, local: isLocal(connection),
              pricing: model.pricing ? { input: model.pricing.input, output: model.pricing.output, cached_input: model.pricing.cached_input ?? null, cache_write: model.pricing.cache_write ?? null } : null,
            },
          });
        }
      }
      return { object: 'list', data };
    },
    quota(user, language) {
      const resets = iso(nextMonth(now(), settings.all.timeZone)), names = language === 'en' ? { org: 'Company', team: 'Team', user: 'This month' } : { org: 'Empresa', team: 'Equipo', user: 'Este mes' };
      const limits = budgets.scopes(user, policy.effective(user.team).policy.monthlyBudgetUSD).filter(scope => scope.usd !== null && scope.scope !== 'org');
      const own = limits.find(scope => scope.scope === 'user');
      return {
        plan: settings.all.name || 'Aster Hub',
        windows: limits.reverse().map(({ scope, target, usd }) => ({ label: names[scope], used: usd > 0 ? Math.min(1, Number((budgets.spent(scope, target) / usd).toFixed(4))) : 1, resets })),
        balance: own ? Math.max(0, Number((own.usd - budgets.spent('user', user.id)).toFixed(4))) : null,
      };
    },
  };
}
