import dns from 'node:dns';
import http from 'node:http';
import https from 'node:https';
import { BlockList, isIP } from 'node:net';
import { HubError } from './errors.mjs';

// Every outgoing request goes through here. The address is checked at the moment of connecting,
// not before, so a name that resolves to something else the second time gains nothing.

const RESERVED4 = ['0.0.0.0/8', '10.0.0.0/8', '100.64.0.0/10', '127.0.0.0/8', '169.254.0.0/16', '172.16.0.0/12', '192.0.0.0/24', '192.0.2.0/24', '192.88.99.0/24', '192.168.0.0/16', '198.18.0.0/15', '198.51.100.0/24', '203.0.113.0/24', '224.0.0.0/4', '240.0.0.0/4'];
/** Only 2000::/3 is public; inside it, these are not or hide another address. */
const RESERVED6 = ['2001::/23', '2001:db8::/32', '2002::/16', '3fff::/20'];
/** Cloud metadata and link-local: never reachable, whatever the settings say. */
const FORBIDDEN4 = ['169.254.0.0/16', '100.100.100.200/32', '0.0.0.0/8', '224.0.0.0/4', '240.0.0.0/4'];
const FORBIDDEN6 = ['fe80::/10', 'fd00:ec2::254/128', 'ff00::/8', '::/128'];

function blockList(four, six) {
  const list = new BlockList();
  for (const [ranges, family] of [[four, 'ipv4'], [six, 'ipv6']]) for (const range of ranges) { const [address, bits] = range.split('/'); list.addSubnet(address, Number(bits), family); }
  return list;
}
const reserved = blockList(RESERVED4, RESERVED6), forbidden = blockList(FORBIDDEN4, FORBIDDEN6);
const global6 = blockList([], ['2000::/3']);

/** An IPv4 address written inside an IPv6 one (::ffff:a.b.c.d, ::a.b.c.d, 64:ff9b::a.b.c.d) is judged as IPv4. */
function unwrap(address) {
  const canonical = new URL(`http://[${address.split('%')[0]}]/`).hostname.slice(1, -1);
  const match = /^(?:::ffff:|64:ff9b::|::)([0-9a-f]{1,4}):([0-9a-f]{1,4})$/.exec(canonical);
  if (!match) return { address: canonical, family: 'ipv6' };
  const high = parseInt(match[1], 16), low = parseInt(match[2], 16);
  return { address: `${high >> 8}.${high & 255}.${low >> 8}.${low & 255}`, family: 'ipv4' };
}

/** @returns {'public'|'private'|'forbidden'} */
export function classify(raw) {
  const { address, family } = isIP(raw) === 4 ? { address: raw, family: 'ipv4' } : unwrap(raw);
  if (forbidden.check(address, family)) return 'forbidden';
  if (reserved.check(address, family)) return 'private';
  return family === 'ipv4' || global6.check(address, 'ipv6') ? 'public' : 'private';
}

const blocked = host => new HubError('blocked_by_policy',
  `La dirección ${host} es interna y el Hub no la usa. Si es correcta, añádela a HUB_PRIVATE_HOSTS en el servidor.`,
  `The address ${host} is internal and the Hub will not use it. If it is right, add it to HUB_PRIVATE_HOSTS on the server.`);

/**
 * @param {{privateNames?: string[], privateRanges?: {address: string, bits: number, family: string}[], resolve?: typeof dns.lookup}} options
 */
export function createNetwork({ privateNames = [], privateRanges = [], resolve = dns.lookup } = {}) {
  const permitted = new BlockList();
  for (const range of privateRanges) permitted.addSubnet(range.address, range.bits, range.family);
  const nameAllowed = host => privateNames.some(name => name.startsWith('*.') ? host.endsWith(name.slice(1)) : host === name);

  function allowed(address, host, internal) {
    const kind = classify(address);
    if (kind === 'public') return true;
    if (kind === 'forbidden' || !internal) return false;
    return nameAllowed(host) || permitted.check(address, isIP(address) === 6 ? 'ipv6' : 'ipv4');
  }
  const lookups = [true, false].map(internal => (host, options, done) => {
    resolve(host, { all: true, family: options.family ?? 0 }, (error, found) => {
      if (error) return done(error);
      const usable = found.filter(entry => allowed(entry.address, host.toLowerCase(), internal));
      if (!usable.length) return done(blocked(host));
      if (options.all) done(null, usable); else done(null, usable[0].address, usable[0].family);
    });
  });
  const pools = [true, false].map(internal => {
    const options = { keepAlive: true, keepAliveMsecs: 30_000, maxFreeSockets: 64, scheduling: 'lifo', lookup: lookups[internal ? 0 : 1] };
    return { 'http:': new http.Agent(options), 'https:': new https.Agent(options) };
  });

  /** Checks an address written by a person, before storing it. */
  function parse(text, { internal = false } = {}) {
    let url;
    try { url = new URL(text); } catch { throw new HubError('invalid_input', 'Escribe una dirección completa, como https://api.ejemplo.com.', 'Write a full address, such as https://api.example.com.'); }
    if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password) throw new HubError('invalid_input', 'La dirección debe empezar por https:// y no llevar usuario ni contraseña.', 'The address must start with https:// and carry no user or password.');
    const literal = url.hostname.startsWith('[') ? url.hostname.slice(1, -1) : url.hostname;
    if (isIP(literal) && !allowed(literal, literal, internal)) throw blocked(url.hostname);
    return url;
  }

  return {
    parse,
    /** Whether the operator listed this host in HUB_PRIVATE_HOSTS. */
    isInternal(host) {
      const literal = host.replace(/^\[|\]$/g, '');
      return nameAllowed(host) || (isIP(literal) !== 0 && permitted.check(literal, isIP(literal) === 6 ? 'ipv6' : 'ipv4'));
    },
    /**
     * Opens a request and resolves with the response as soon as its headers arrive.
     * `internal` allows the addresses in HUB_PRIVATE_HOSTS; leave it out for anything a member can write.
     * @returns {Promise<http.IncomingMessage>}
     */
    open(target, { method = 'GET', headers = {}, body, signal, idle = 30_000, internal = false } = {}) {
      return new Promise((resolvePromise, reject) => {
        let url;
        try { url = parse(target, { internal }); } catch (error) { return reject(error); }
        const client = url.protocol === 'https:' ? https : http;
        const length = body === undefined ? {} : { 'content-length': Buffer.byteLength(body) };
        const request = client.request(url, { method, headers: { ...headers, ...length }, agent: pools[internal ? 0 : 1][url.protocol], signal });
        request.setTimeout(idle, () => request.destroy(new HubError('timeout', 'El servidor tardó demasiado en responder.', 'The server took too long to answer.')));
        request.on('response', resolvePromise).on('error', reject);
        request.end(body);
      });
    },
    /** A small JSON answer, with a size limit. Never follows redirects. */
    async json(target, { limit = 8 << 20, body, headers = {}, ...options } = {}) {
      const payload = body === undefined || typeof body === 'string' ? body : JSON.stringify(body);
      const response = await this.open(target, { headers: { accept: 'application/json', 'accept-encoding': 'identity', ...(payload && !headers['content-type'] && { 'content-type': 'application/json' }), ...headers }, body: payload, ...options });
      const bytes = await collect(response, limit);
      let value;
      try { value = JSON.parse(bytes.toString('utf8')); } catch { value = undefined; }
      return { status: response.statusCode, headers: response.headers, value };
    },
    close() { for (const pool of pools) for (const agent of Object.values(pool)) agent.destroy(); },
  };
}

/** The whole body, up to `limit` bytes. */
export async function collect(stream, limit) {
  const chunks = [];
  let size = 0;
  for await (const chunk of stream) {
    size += chunk.length;
    if (size > limit) { stream.destroy(); throw new HubError('invalid_response', 'La respuesta es demasiado grande.', 'The response is too large.'); }
    chunks.push(chunk);
  }
  return Buffer.concat(chunks, size);
}
