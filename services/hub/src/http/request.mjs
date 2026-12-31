import { BlockList, isIP } from 'node:net';
import { HubError, invalid } from '../core/errors.mjs';

/** The caller's address. X-Forwarded-For counts only when a trusted proxy wrote it. */
export function createAddressReader(trustedProxies) {
  const trusted = new BlockList();
  for (const range of trustedProxies) trusted.addSubnet(range.address, range.bits, range.family);
  const isTrusted = address => trusted.check(address, isIP(address) === 6 ? 'ipv6' : 'ipv4');
  const plain = address => (address ?? '').replace(/^::ffff:(?=\d+\.)/, '');
  return request => {
    let address = plain(request.socket.remoteAddress);
    if (!isIP(address) || !isTrusted(address)) return address;
    for (const hop of (request.headers['x-forwarded-for'] ?? '').split(',').reverse()) {
      const next = plain(hop.trim());
      if (!isIP(next)) break;
      address = next;
      if (!isTrusted(address)) break;
    }
    return address;
  };
}

/** @returns {Promise<Buffer>} */
export async function readBody(request, limit) {
  const tooLarge = () => new HubError('invalid_input', `La petición supera el límite de ${Math.round(limit / 1024)} KB.`, `The request is over the limit of ${Math.round(limit / 1024)} KB.`, { status: 413 });
  if (Number(request.headers['content-length']) > limit) throw tooLarge();
  const encoding = request.headers['content-encoding'];
  if (encoding && encoding !== 'identity') throw new HubError('unsupported', 'Envía el cuerpo sin comprimir.', 'Send the body uncompressed.', { status: 415 });
  const chunks = [];
  let size = 0;
  try {
    for await (const chunk of request) {
      size += chunk.length;
      if (size > limit) throw tooLarge();
      chunks.push(chunk);
    }
  } catch (error) {
    if (error instanceof HubError) throw error;
    throw invalid('La petición se cortó antes de terminar.', 'The request ended before it was complete.');
  }
  return chunks.length === 1 ? chunks[0] : Buffer.concat(chunks, size);
}

export function parseJSON(request, bytes) {
  const type = (request.headers['content-type'] ?? '').split(';')[0].trim().toLowerCase();
  // Browsers cannot send this type to another site without asking first, which also stops forged forms.
  if (type !== 'application/json') throw new HubError('unsupported', 'Envía JSON con Content-Type: application/json.', 'Send JSON with Content-Type: application/json.', { status: 415 });
  try { return JSON.parse(bytes.toString('utf8')); } catch { throw invalid('El cuerpo no es JSON válido.', 'The body is not valid JSON.'); }
}

export function readCookies(request) {
  const out = {};
  for (const pair of (request.headers.cookie ?? '').split(';')) {
    const split = pair.indexOf('=');
    if (split > 0) out[pair.slice(0, split).trim()] ??= pair.slice(split + 1).trim();
  }
  return out;
}

/** Page size and offset from the query, within sane limits. */
export function paging(query, fallback = 50, maximum = 200) {
  const whole = (key, initial, max) => {
    const raw = query.get(key);
    if (raw === null || raw === '') return initial;
    if (!/^\d{1,9}$/.test(raw)) throw invalid(`${key}: debe ser un número entero.`, `${key}: must be a whole number.`);
    return Math.min(max, Number(raw));
  };
  return { limit: Math.max(1, whole('limit', fallback, maximum)), offset: whole('offset', 0, 1e9) };
}
