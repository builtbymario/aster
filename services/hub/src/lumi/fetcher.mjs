import zlib from 'node:zlib';
import { HubError } from '../core/errors.mjs';
import { collect } from '../core/network.mjs';

const LIMIT = 3 << 20, JUMPS = 5;
const UNPACK = { gzip: zlib.gunzip, 'x-gzip': zlib.gunzip, deflate: zlib.inflate, br: zlib.brotliDecompress };
const unpack = (kind, bytes) => new Promise((resolve, reject) => UNPACK[kind](bytes, { maxOutputLength: LIMIT * 3 }, (error, result) => error ? reject(new HubError('invalid_response', 'La página no se puede leer.', 'The page cannot be read.')) : resolve(result)));

/**
 * Reads public pages for Lumi. Members write these addresses, so nothing inside the company's
 * network is reachable, and every redirect is checked again like the first address.
 */
export function createFetcher({ network }) {
  return async function read(address, { etag, modified, allows, signal } = {}) {
    let url = address;
    for (let jump = 0; jump <= JUMPS; jump++) {
      const target = network.parse(url);
      if (target.port && !['80', '443'].includes(target.port)) throw new HubError('blocked_by_policy', `Lumi solo lee páginas en los puertos habituales: ${target.host}.`, `Lumi only reads pages on the usual ports: ${target.host}.`);
      if (!allows(target.hostname)) throw new HubError('blocked_by_policy', `Tu organización no permite leer ${target.hostname}.`, `Your organization does not allow reading ${target.hostname}.`);
      const response = await network.open(target.href, { signal, idle: 20_000, headers: {
        'user-agent': 'AsterHub/1.0', accept: 'text/html,application/xhtml+xml,application/rss+xml,application/atom+xml,application/xml;q=0.9,text/plain;q=0.8', 'accept-language': 'es,en;q=0.8', 'accept-encoding': 'gzip, deflate, br',
        ...(etag && { 'if-none-match': etag }), ...(modified && { 'if-modified-since': modified }),
      } });
      const status = response.statusCode, headers = response.headers;
      if ([301, 302, 303, 307, 308].includes(status) && headers.location) { response.resume(); url = new URL(headers.location, target).href; continue; }
      if (status === 304) { response.resume(); return { unchanged: true }; }
      if (status !== 200) { response.resume(); throw new HubError('server', `${target.hostname} ha respondido con el estado ${status}.`, `${target.hostname} answered with status ${status}.`); }
      const type = String(headers['content-type'] ?? 'text/html').toLowerCase();
      if (!/^(?:text\/|application\/(?:[\w.-]+\+)?xml|application\/xhtml)/.test(type)) { response.destroy(); throw new HubError('unsupported', `${target.hostname} no es una página de texto ni un canal RSS.`, `${target.hostname} is neither a text page nor an RSS feed.`); }
      let bytes = await collect(response, LIMIT);
      const encoding = String(headers['content-encoding'] ?? '').toLowerCase();
      if (UNPACK[encoding]) bytes = await unpack(encoding, bytes);
      let decoder;
      try { decoder = new TextDecoder(/charset=["']?([\w-]+)/.exec(type)?.[1] ?? /<meta[^>]+charset=["']?([\w-]+)/i.exec(bytes.subarray(0, 2048).toString('latin1'))?.[1] ?? 'utf-8'); } catch { decoder = new TextDecoder(); }
      return { url: target.href, type, text: decoder.decode(bytes), etag: headers.etag, modified: headers['last-modified'] };
    }
    throw new HubError('invalid_response', 'La dirección redirige demasiadas veces.', 'The address redirects too many times.');
  };
}
