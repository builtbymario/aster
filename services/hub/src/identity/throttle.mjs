import { HubError } from '../core/errors.mjs';

/** Failed attempts, kept in the database so restarting the Hub does not forgive them. */
export function createThrottle(db, now) {
  return {
    check(...keys) {
      for (const key of keys) {
        const row = db.get('SELECT until FROM throttle WHERE key = ?', key);
        if (row && row.until > now()) throw new HubError('rate_limited', 'Demasiados intentos fallidos. Espera un poco y prueba otra vez.', 'Too many failed attempts. Wait a little and try again.', { retryAfter: (row.until - now()) / 1000 });
      }
    },
    /** After `free` failures each new one doubles the wait, from 30 seconds up to an hour. */
    failed(key, free = 5) {
      const failures = (db.get('SELECT failures FROM throttle WHERE key = ?', key)?.failures ?? 0) + 1;
      const wait = failures < free ? 0 : Math.min(3_600_000, 30_000 * 2 ** Math.min(10, failures - free));
      db.run('INSERT INTO throttle(key, failures, until) VALUES(?, ?, ?) ON CONFLICT(key) DO UPDATE SET failures = excluded.failures, until = excluded.until', key, failures, now() + wait);
    },
    clear(...keys) { for (const key of keys) db.run('DELETE FROM throttle WHERE key = ?', key); },
    sweep() { db.run('DELETE FROM throttle WHERE until < ?', now() - 86_400_000); },
  };
}
