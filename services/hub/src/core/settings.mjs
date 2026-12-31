/** What the company can adjust from the dashboard. Everything else is environment. */
const DEFAULTS = {
  name: '', timeZone: 'UTC',
  auditDays: 730, usageDays: 730,
  deviceTokenDays: 90, inviteHours: 72, sessionHours: 12,
  /** What to do with a paid model whose price nobody knows when a budget applies. */
  unknownPrice: 'block',
  requestsPerMinute: 120, concurrentRequests: 16,
  lumiModel: null, lumiMinimumMinutes: 30, lumiPerPerson: 20,
  sso: null,
};

export function createSettings(db) {
  const cache = { ...DEFAULTS };
  for (const { key, value } of db.all('SELECT key, value FROM settings')) if (key in DEFAULTS) cache[key] = JSON.parse(value);
  return {
    /** @type {Readonly<typeof DEFAULTS>} */
    get all() { return cache; },
    set(changes) {
      db.tx(() => {
        for (const [key, value] of Object.entries(changes)) db.run('INSERT INTO settings(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value', key, JSON.stringify(value));
      });
      Object.assign(cache, changes);
    },
  };
}
