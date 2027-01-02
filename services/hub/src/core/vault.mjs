import { createCipheriv, createDecipheriv, createHash, randomBytes, timingSafeEqual } from 'node:crypto';
import { ConfigError } from './config.mjs';

/** AES-256-GCM with the master key. `context` ties each secret to its row, so it cannot be moved to another. */
export function createVault({ current, previous = [] }) {
  const ring = new Map([current, ...previous].map(entry => [entry.id, entry.key]));
  return {
    keyID: current.id,
    seal(plain, context) {
      const iv = randomBytes(12);
      const cipher = createCipheriv('aes-256-gcm', current.key, iv).setAAD(Buffer.from(context));
      const sealed = Buffer.concat([cipher.update(plain), cipher.final(), cipher.getAuthTag()]);
      return `v1.${current.id}.${iv.toString('base64url')}.${sealed.toString('base64url')}`;
    },
    /** @returns {Buffer} */
    openBytes(sealed, context) {
      const [version, id, iv, body] = String(sealed).split('.');
      const key = ring.get(id);
      if (version !== 'v1' || !key) throw new ConfigError(`This database was sealed with another master key (${id}). Put that key in HUB_MASTER_KEY, or in HUB_MASTER_KEY_PREVIOUS if you are changing it.`);
      const bytes = Buffer.from(body, 'base64url');
      const decipher = createDecipheriv('aes-256-gcm', key, Buffer.from(iv, 'base64url')).setAAD(Buffer.from(context));
      decipher.setAuthTag(bytes.subarray(-16));
      return Buffer.concat([decipher.update(bytes.subarray(0, -16)), decipher.final()]);
    },
    open(sealed, context) { return this.openBytes(sealed, context).toString('utf8'); },
    isCurrent: sealed => String(sealed).split('.')[1] === current.id,
  };
}

/** A random secret for tokens, links and cookies: 256 bits, so a plain hash is enough to store it. */
export const newToken = prefix => `${prefix}_${randomBytes(32).toString('base64url')}`;
export const hashToken = token => createHash('sha256').update(String(token)).digest('base64url');
export const sameText = (a, b) => {
  const x = createHash('sha256').update(String(a)).digest(), y = createHash('sha256').update(String(b)).digest();
  return timingSafeEqual(x, y);
};
