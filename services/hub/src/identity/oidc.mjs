import { createHash, createPublicKey, randomBytes, verify } from 'node:crypto';
import { HubError } from '../core/errors.mjs';

const refuse = (es, en) => new HubError('unauthorized', es, en);
const badToken = detail => Object.assign(refuse('La respuesta del inicio de sesión de la empresa no es válida. Prueba otra vez o avisa a quien lo administra.', 'The answer of the company sign-in is not valid. Try again or tell whoever manages it.'), { reason: detail });
const SKEW = 60;

const decode = part => { try { return JSON.parse(Buffer.from(part, 'base64url').toString('utf8')); } catch { throw badToken('malformed token'); } };

/** OpenID Connect with the authorization code flow and PKCE. Knows nothing about users. */
export function createOIDC({ network, now }) {
  const discovered = new Map(), keySets = new Map();
  const remote = (url, options) => network.json(url, { internal: true, idle: 10_000, limit: 1 << 20, ...options });

  async function discover(issuer) {
    const cached = discovered.get(issuer);
    if (cached && cached.until > now()) return cached.value;
    const { status, value } = await remote(`${issuer.replace(/\/$/, '')}/.well-known/openid-configuration`);
    if (status !== 200 || typeof value !== 'object' || value === null) throw new HubError('server', 'No se encuentra la configuración OpenID en esa dirección.', 'No OpenID configuration was found at that address.');
    if (value.issuer !== issuer) throw new HubError('invalid_input', `El emisor debe escribirse exactamente así: ${String(value.issuer).slice(0, 200)}`, `The issuer must be written exactly as: ${String(value.issuer).slice(0, 200)}`);
    for (const key of ['authorization_endpoint', 'token_endpoint', 'jwks_uri']) network.parse(String(value[key]), { internal: true });
    discovered.set(issuer, { value, until: now() + 3_600_000 });
    return value;
  }

  async function signingKey(uri, kid, algorithm) {
    const pick = keys => keys.find(key => (kid === undefined ? keys.length === 1 : key.kid === kid) && (key.use ?? 'sig') === 'sig' && (key.alg ?? algorithm) === algorithm);
    let set = keySets.get(uri);
    const found = set && set.until > now() && pick(set.keys);
    if (found) return found;
    // The provider may have rotated its keys. Ask again, but not for every forged token.
    if (!set || set.until <= now() || now() - set.fetched > 60_000) {
      const { status, value } = await remote(uri);
      if (status !== 200 || !Array.isArray(value?.keys)) throw badToken('no keys');
      set = { keys: value.keys, fetched: now(), until: now() + 3_600_000 };
      keySets.set(uri, set);
    }
    return pick(set.keys);
  }

  async function verifyToken(token, { issuer, clientID, nonce, jwksURI }) {
    const parts = String(token).split('.');
    if (parts.length !== 3) throw badToken('malformed token');
    const header = decode(parts[0]), claims = decode(parts[1]);
    // Only these two, and the key must be of the matching type: no "none", no HMAC with a public key.
    if (!['RS256', 'ES256'].includes(header.alg) || header.crit) throw badToken('algorithm');
    const jwk = await signingKey(jwksURI, header.kid, header.alg);
    if (!jwk || (header.alg === 'RS256' ? jwk.kty !== 'RSA' : jwk.kty !== 'EC' || jwk.crv !== 'P-256')) throw badToken('unknown key');
    const key = createPublicKey({ key: jwk, format: 'jwk' });
    if (header.alg === 'RS256' && key.asymmetricKeyDetails.modulusLength < 2048) throw badToken('weak key');
    const signed = Buffer.from(`${parts[0]}.${parts[1]}`), signature = Buffer.from(parts[2], 'base64url');
    if (!verify('sha256', signed, header.alg === 'ES256' ? { key, dsaEncoding: 'ieee-p1363' } : key, signature)) throw badToken('signature');
    const time = now() / 1000, audience = [claims.aud].flat();
    if (claims.iss !== issuer) throw badToken('issuer');
    if (!audience.includes(clientID) || (audience.length > 1 && claims.azp !== clientID) || (claims.azp !== undefined && claims.azp !== clientID)) throw badToken('audience');
    if (typeof claims.exp !== 'number' || claims.exp < time - SKEW) throw badToken('expired');
    if (typeof claims.iat !== 'number' || claims.iat > time + SKEW || (claims.nbf ?? 0) > time + SKEW) throw badToken('not yet valid');
    if (claims.nonce !== nonce) throw badToken('nonce');
    if (typeof claims.sub !== 'string' || !claims.sub) throw badToken('subject');
    return claims;
  }

  return {
    discover,
    /** Where to send the browser, and what to remember until it comes back. */
    async begin({ issuer, clientID, scopes }, redirectURI) {
      const { authorization_endpoint: endpoint } = await discover(issuer);
      const state = randomBytes(24).toString('base64url'), nonce = randomBytes(24).toString('base64url'), verifier = randomBytes(48).toString('base64url');
      const url = new URL(endpoint);
      for (const [key, value] of Object.entries({
        response_type: 'code', client_id: clientID, redirect_uri: redirectURI, scope: scopes, state, nonce,
        code_challenge: createHash('sha256').update(verifier).digest('base64url'), code_challenge_method: 'S256',
      })) url.searchParams.set(key, value);
      return { url: url.href, state, nonce, verifier };
    },
    /** Exchanges the code and returns the verified claims of the person. */
    async finish({ issuer, clientID, secret }, { code, nonce, verifier }, redirectURI) {
      const provider = await discover(issuer);
      const form = new URLSearchParams({ grant_type: 'authorization_code', code, redirect_uri: redirectURI, code_verifier: verifier, client_id: clientID });
      const headers = { 'content-type': 'application/x-www-form-urlencoded' };
      const methods = provider.token_endpoint_auth_methods_supported ?? ['client_secret_basic'];
      if (secret && methods.includes('client_secret_basic')) {
        const quote = text => encodeURIComponent(text).replace(/%20/g, '+');
        headers.authorization = `Basic ${Buffer.from(`${quote(clientID)}:${quote(secret)}`).toString('base64')}`;
      } else if (secret) form.set('client_secret', secret);
      const { status, value } = await remote(provider.token_endpoint, { method: 'POST', headers, body: form.toString() });
      if (status !== 200 || typeof value?.id_token !== 'string') throw badToken(`token endpoint ${status}`);
      return verifyToken(value.id_token, { issuer, clientID, nonce, jwksURI: provider.jwks_uri });
    },
  };
}
