import { HubError } from '../core/errors.mjs';
import { localDay, nextMonth } from '../core/time.mjs';

const money = (value, language) => new Intl.NumberFormat(language, { style: 'currency', currency: 'USD', currencyDisplay: 'narrowSymbol' }).format(value);

/**
 * Monthly limits in dollars for the company, each team and each person. Nothing is sent before its
 * worst cost is set aside, so requests at the same time cannot spend the same dollars.
 */
export function createBudgets({ db, settings, now, limiter, onSpend = () => {} }) {
  const held = new Map();
  const heldOf = key => held.get(key) ?? { usd: 0, count: 0 };
  const inFlight = new Map();
  let limits = null;
  const month = (time = now()) => localDay(time, settings.all.timeZone).slice(0, 7);

  function load() {
    if (limits) return limits;
    limits = new Map(db.all('SELECT * FROM budgets').map(row => [`${row.scope}:${row.target}`, { usd: row.usd, rpm: row.rpm }]));
    return limits;
  }
  /** The limits that apply to one person, from the widest to the narrowest. */
  function scopes(user, policyUSD = null) {
    const all = load(), own = all.get(`user:${user.id}`), each = all.get('each_user:');
    const personal = [own?.usd ?? each?.usd, policyUSD].filter(value => typeof value === 'number');
    const list = [{ scope: 'org', target: '', usd: all.get('org:')?.usd ?? null, rpm: all.get('org:')?.rpm ?? null }];
    if (user.team) {
      const team = all.get(`team:${user.team}`), every = all.get('each_team:');
      list.push({ scope: 'team', target: user.team, usd: team?.usd ?? every?.usd ?? null, rpm: team?.rpm ?? every?.rpm ?? null });
    }
    list.push({ scope: 'user', target: user.id, usd: personal.length ? Math.min(...personal) : null, rpm: own?.rpm ?? each?.rpm ?? settings.all.requestsPerMinute });
    return list;
  }
  const spent = (scope, target, at = month()) => db.get('SELECT usd FROM spend WHERE scope = ? AND target = ? AND month = ?', scope, target, at)?.usd ?? 0;

  const WHOSE = { org: ['El presupuesto mensual de la empresa', 'The company’s monthly budget'], team: ['El presupuesto mensual de tu equipo', 'Your team’s monthly budget'], user: ['Tu presupuesto mensual', 'Your monthly budget'] };

  function admit(user, policyUSD, { worst, expected }) {
    const applied = scopes(user, policyUSD);
    for (const { scope, target, usd } of applied) {
      if (usd === null) continue;
      const [es, en] = WHOSE[scope], key = `${scope}:${target}`, used = spent(scope, target), waiting = heldOf(key);
      const wait = (nextMonth(now(), settings.all.timeZone) - now()) / 1000;
      if (worst === null) {
        if (settings.all.unknownPrice === 'allow') continue;
        throw new HubError('budget_exceeded', 'No se conoce el precio de este modelo y tienes un presupuesto. Pide a quien administra el Hub que lo indique, o usa otro modelo.', 'The price of this model is unknown and you have a budget. Ask whoever manages the Hub to set it, or use another model.');
      }
      if (used + waiting.usd + worst <= usd + 1e-9) continue;
      // Near the limit the worst case rarely fits although the real cost would. One request at a
      // time may go through on its expected cost, so at most one can end over the limit.
      if (waiting.count === 0 && used + expected <= usd && used < usd) continue;
      if (waiting.count > 0 && used + expected <= usd && used < usd) throw new HubError('rate_limited', 'Queda poco presupuesto y hay otra petición en marcha. Espera a que termine.', 'There is little budget left and another request is running. Wait for it to finish.', { retryAfter: 5 });
      throw new HubError('budget_exceeded', `${es} (${money(usd, 'es')}) no alcanza para esta petición. Se renueva el día 1.`, `${en} (${money(usd, 'en')}) is not enough for this request. It renews on the 1st.`, { retryAfter: wait });
    }
    return applied;
  }

  function settleRow(record, at) {
    if (typeof record.cost !== 'number' || record.cost === 0) return;
    for (const [scope, target] of [['org', ''], ...(record.team ? [['team', record.team]] : []), ['user', record.user]]) {
      db.run('INSERT INTO spend(scope, target, month, usd) VALUES(?, ?, ?, ?) ON CONFLICT(scope, target, month) DO UPDATE SET usd = usd + excluded.usd', scope, target, at, record.cost);
    }
  }

  return {
    month, scopes, spent,
    /** Requests per minute and at the same time. Counts attempts, also the ones refused later. */
    pace(user) {
      for (const { scope, target, rpm } of scopes(user)) {
        const wait = rpm ? limiter.take(`${scope}:${target}`, rpm) : 0;
        if (wait) throw new HubError('rate_limited', 'Vas muy rápido. Espera unos segundos y sigue.', 'You are going too fast. Wait a few seconds and go on.', { retryAfter: wait });
      }
      if ((inFlight.get(user.id) ?? 0) >= settings.all.concurrentRequests) throw new HubError('rate_limited', 'Tienes demasiadas peticiones a la vez. Espera a que termine alguna.', 'You have too many requests at once. Wait for one to finish.', { retryAfter: 2 });
    },
    /**
     * Sets the worst cost aside. `expected` is kept on disk: if the Hub dies, that is what gets charged.
     * @param {{worst: number|null, expected: number|null}} cost US dollars, null when the price is unknown.
     */
    reserve(user, policyUSD, cost, record) {
      const applied = admit(user, policyUSD, cost), amount = cost.worst ?? 0, at = month();
      db.run('INSERT INTO reservations(id, record) VALUES(?, ?)', record.request, JSON.stringify({ ...record, cost: cost.expected, month: at }));
      for (const { scope, target } of applied) {
        const key = `${scope}:${target}`, value = heldOf(key);
        held.set(key, { usd: value.usd + amount, count: value.count + 1 });
      }
      inFlight.set(user.id, (inFlight.get(user.id) ?? 0) + 1);
      let open = true;
      return {
        /** Writes what it really cost and frees the rest, in one transaction with `also`. */
        settle(final, also = () => {}) {
          if (!open) return;
          open = false;
          for (const { scope, target } of applied) {
            const key = `${scope}:${target}`, value = heldOf(key);
            if (value.count <= 1) held.delete(key); else held.set(key, { usd: value.usd - amount, count: value.count - 1 });
          }
          const left = inFlight.get(user.id) - 1;
          if (left > 0) inFlight.set(user.id, left); else inFlight.delete(user.id);
          db.tx(() => { db.run('DELETE FROM reservations WHERE id = ?', record.request); settleRow(final, at); also(); });
          if (final.cost) onSpend(applied, at);
        },
      };
    },
    /** Requests the last run left unfinished: charged at their expected cost and marked as such. */
    recover(write) {
      const rows = db.all('SELECT * FROM reservations');
      db.tx(() => {
        for (const row of rows) {
          const { month: at, ...record } = JSON.parse(row.record);
          settleRow(record, at);
          write({ ...record, status: 'interrupted', estimated: true });
        }
        db.run('DELETE FROM reservations');
      });
      return rows.length;
    },
    running: () => [...inFlight.values()].reduce((sum, count) => sum + count, 0),
    list: () => db.all('SELECT scope, target, usd, rpm FROM budgets').map(row => ({ ...row, spent: ['org', 'team', 'user'].includes(row.scope) ? spent(row.scope, row.target) : null })),
    save(scope, target, { usd = null, rpm = null }) {
      if (usd === null && rpm === null) db.run('DELETE FROM budgets WHERE scope = ? AND target = ?', scope, target);
      else db.run('INSERT INTO budgets(scope, target, usd, rpm) VALUES(?, ?, ?, ?) ON CONFLICT(scope, target) DO UPDATE SET usd = excluded.usd, rpm = excluded.rpm', scope, target, usd, rpm);
      limits = null;
    },
    forget() { limits = null; },
  };
}
