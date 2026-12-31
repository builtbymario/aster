import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { isIP } from 'node:net';
import { resolve } from 'node:path';

/** A mistake in the environment. The message is shown as is and the process stops. */
export class ConfigError extends Error {}

const text = (env, name, fallback) => (env[name] ?? '').trim() || fallback;
const list = value => (value ?? '').split(/[\s,]+/).filter(Boolean);

function integer(env, name, fallback, minimum, maximum) {
  const raw = text(env, name);
  if (raw === undefined) return fallback;
  const value = Number(raw);
  if (!Number.isInteger(value) || value < minimum || value > maximum) throw new ConfigError(`${name} must be a whole number between ${minimum} and ${maximum}.`);
  return value;
}

/** A key's id is derived from the key, so nobody has to number them. */
export const keyID = key => createHash('sha256').update('aster-hub-key').update(key).digest('hex').slice(0, 8);

function masterKey(raw, name) {
  const key = Buffer.from(raw.trim(), 'base64');
  if (key.length !== 32) throw new ConfigError(`${name} must be 32 bytes in base64. Create one with: node server.mjs --generate-key`);
  return { id: keyID(key), key };
}

function secret(env, name) {
  const file = text(env, `${name}_FILE`);
  if (!file) return text(env, name);
  try { return readFileSync(file, 'utf8').trim(); } catch (error) { throw new ConfigError(`${name}_FILE cannot be read: ${error.code}.`); }
}

function ranges(values, name) {
  return values.map(value => {
    const [address, bits] = value.split('/');
    const family = isIP(address);
    const size = bits === undefined ? (family === 6 ? 128 : 32) : Number(bits);
    if (!family || !Number.isInteger(size) || size < 0 || size > (family === 6 ? 128 : 32)) throw new ConfigError(`${name}: "${value}" is not an address or a CIDR range.`);
    return { address, bits: size, family: family === 6 ? 'ipv6' : 'ipv4' };
  });
}

/** Reads and checks the whole environment once, before anything opens. */
export function readConfig(env = process.env) {
  const origin = text(env, 'HUB_PUBLIC_URL', 'http://localhost:8080');
  let url;
  try { url = new URL(origin); } catch { throw new ConfigError('HUB_PUBLIC_URL must be the full address people use, such as https://aster.example.com.'); }
  const loopback = ['localhost', '127.0.0.1', '[::1]'].includes(url.hostname);
  if (url.protocol !== 'https:' && !(url.protocol === 'http:' && loopback)) throw new ConfigError('HUB_PUBLIC_URL must use https. Plain http is accepted only for localhost.');
  if (url.pathname !== '/' || url.search || url.hash || url.username) throw new ConfigError('HUB_PUBLIC_URL must be only the origin, without a path.');

  const current = secret(env, 'HUB_MASTER_KEY');
  if (!current) throw new ConfigError('HUB_MASTER_KEY or HUB_MASTER_KEY_FILE is missing. Create a key with: node server.mjs --generate-key');
  const previous = list(secret(env, 'HUB_MASTER_KEY_PREVIOUS')).map(value => masterKey(value, 'HUB_MASTER_KEY_PREVIOUS'));

  const level = text(env, 'HUB_LOG_LEVEL', 'info');
  if (!['debug', 'info', 'warn', 'error', 'silent'].includes(level)) throw new ConfigError('HUB_LOG_LEVEL must be debug, info, warn, error or silent.');
  const metricsToken = secret(env, 'HUB_METRICS_TOKEN');
  if (metricsToken && metricsToken.length < 16) throw new ConfigError('HUB_METRICS_TOKEN must have at least 16 characters.');

  const privateHosts = list(env.HUB_PRIVATE_HOSTS);
  return {
    origin: url.origin, secure: url.protocol === 'https:',
    host: text(env, 'HUB_HOST', '127.0.0.1'), port: integer(env, 'HUB_PORT', 8080, 0, 65535),
    dataDir: resolve(text(env, 'HUB_DATA_DIR', './hub-data')),
    keys: { current: masterKey(current, 'HUB_MASTER_KEY'), previous },
    /** Addresses whose X-Forwarded-For is believed. */
    trustedProxies: ranges(list(env.HUB_TRUSTED_PROXIES), 'HUB_TRUSTED_PROXIES'),
    /** Names and ranges inside the company's network that connections may use. */
    privateNames: privateHosts.filter(value => !isIP(value.split('/')[0])).map(value => value.toLowerCase()),
    privateRanges: ranges(privateHosts.filter(value => isIP(value.split('/')[0])), 'HUB_PRIVATE_HOSTS'),
    metricsToken, logLevel: level,
    maxBody: integer(env, 'HUB_MAX_BODY_MB', 32, 1, 256) * 1024 * 1024,
    idleTimeout: integer(env, 'HUB_IDLE_TIMEOUT_SECONDS', 300, 10, 3600) * 1000,
    shutdownTimeout: integer(env, 'HUB_SHUTDOWN_SECONDS', 25, 0, 600) * 1000,
  };
}
