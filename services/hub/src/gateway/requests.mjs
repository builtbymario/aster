import { HubError, invalid } from '../core/errors.mjs';

// What a model request asks for, before it leaves: which model, how much it could cost at most, and
// the few options that would escape the company's control.

const unsupported = (es, en) => new HubError('unsupported', es, en);
const TIERS = new Set([undefined, null, 'auto', 'default', 'standard', 'standard_only', 'flex']);

/** `connection/model`, where the model may contain more slashes. */
export function splitModel(value) {
  const slash = typeof value === 'string' ? value.indexOf('/') : -1;
  if (slash < 1 || slash === value.length - 1) throw invalid('model: escribe conexión/modelo, como aparece en la lista de modelos.', 'model: write connection/model, as it appears in the model list.');
  return [value.slice(0, slash), value.slice(slash + 1)];
}

/** Refuses what the Hub cannot meter or the policy cannot see. */
export function checkRequest(api, body, { allowsMCP }) {
  if (body === null || typeof body !== 'object' || Array.isArray(body)) throw invalid('El cuerpo debe ser un objeto JSON.', 'The body must be a JSON object.');
  if (body.stream !== undefined && typeof body.stream !== 'boolean') throw invalid('stream: debe ser verdadero o falso.', 'stream: must be true or false.');
  // Runs after the answer has ended, so nobody would count it.
  if (body.background) throw unsupported('El Hub no admite respuestas en segundo plano. Quita «background».', 'The Hub does not accept background responses. Remove "background".');
  if (!TIERS.has(body.service_tier) || (body.speed !== undefined && body.speed !== 'standard')) throw unsupported('El Hub no conoce el precio de ese nivel de servicio. Usa el normal.', 'The Hub does not know the price of that service tier. Use the standard one.');
  // Router options that would answer with a model nobody approved.
  if (body.models !== undefined || body.route !== undefined || body.fallbacks !== undefined) throw unsupported('Elige un solo modelo: el Hub no admite listas de alternativas.', 'Choose a single model: the Hub does not accept lists of alternatives.');
  const servers = [...(Array.isArray(body.mcp_servers) ? body.mcp_servers : []), ...(Array.isArray(body.tools) ? body.tools : []).filter(tool => tool?.type === 'mcp')];
  for (const server of servers) {
    const name = server?.name ?? server?.server_label ?? '', address = server?.url ?? server?.server_url ?? '';
    if (!allowsMCP(String(name)) && !(address && allowsMCP(String(address)))) throw new HubError('blocked_by_policy', `Tu organización no permite el conector ${String(name).slice(0, 80)}.`, `Your organization does not allow the connector ${String(name).slice(0, 80)}.`);
  }
}

const BYTES_PER_TOKEN = 3; // Fewer than the usual four, so the guess errs on the high side.
const IMAGE_TOKENS = 3000;

/** Characters of long base64 strings, which are not text, and how many there are. */
function attachments(value, found = { bytes: 0, count: 0 }) {
  if (typeof value === 'string') {
    if (value.length > 1024 && !/\s/.test(value.slice(0, 256)) && /^(?:data:[^,]{1,100},)?[A-Za-z0-9+/_-]{200}/.test(value)) { found.bytes += value.length; found.count++; }
  } else if (Array.isArray(value)) for (const item of value) attachments(item, found);
  else if (value !== null && typeof value === 'object') for (const key in value) attachments(value[key], found);
  return found;
}

/**
 * Tokens this request can use. The output is the limit asked for or, without one, all the model can write.
 * @returns {{input: number, output: number, usual: number}}
 */
export function estimate(body, size, model) {
  const files = attachments(body);
  const input = Math.ceil((size - files.bytes) / BYTES_PER_TOKEN) + files.count * IMAGE_TOKENS + Math.ceil(files.bytes / 60);
  const asked = [body.max_tokens, body.max_completion_tokens, body.max_output_tokens].filter(value => Number.isFinite(value) && value > 0);
  const limit = asked.length ? Math.max(...asked) : model.maxOutput ?? 32_768;
  const output = Math.min(limit, model.maxOutput ?? limit) * (Number.isInteger(body.n) && body.n > 1 ? Math.min(body.n, 128) : 1);
  return { input, output, usual: Math.min(output, 1000) };
}

/** The body as the vendor expects it: its own model name, and usage at the end of the stream. */
export function outgoing(api, body, model) {
  const out = { ...body, model };
  if (api === 'chat' && body.stream) out.stream_options = { ...body.stream_options, include_usage: true };
  return JSON.stringify(out);
}

const label = (value, fallback) => typeof value === 'string' && /^[\w.:-]{1,64}$/.test(value) ? value : fallback;
export const featureOf = headers => label(headers['x-aster-feature'], 'other');
export const projectOf = headers => label(headers['x-aster-project'], null);
