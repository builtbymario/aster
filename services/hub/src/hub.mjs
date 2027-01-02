import { join } from 'node:path';
import { readFileSync } from 'node:fs';
import { createAudit } from './company/audit.mjs';
import { createPolicy } from './company/policy.mjs';
import { createWebhooks } from './company/webhooks.mjs';
import { Database } from './core/database.mjs';
import { createLimiter } from './core/limiter.mjs';
import { createLog } from './core/log.mjs';
import { createMetrics } from './core/metrics.mjs';
import { createNetwork } from './core/network.mjs';
import { createScheduler } from './core/scheduler.mjs';
import { createSecrets } from './core/secrets.mjs';
import { createSettings } from './core/settings.mjs';
import { HOUR, iso } from './core/time.mjs';
import { createVault, sameText } from './core/vault.mjs';
import { createBudgets } from './gateway/budgets.mjs';
import { createGateway } from './gateway/gateway.mjs';
import { createUsage } from './gateway/usage.mjs';
import { deviceRoutes } from './http/device-routes.mjs';
import { createRouter } from './http/router.mjs';
import { createHTTP } from './http/server.mjs';
import { createStatic } from './http/static.mjs';
import { createDirectory } from './identity/directory.mjs';
import { createIdentity } from './identity/identity.mjs';
import { createOIDC } from './identity/oidc.mjs';
import { createSSO } from './identity/sso.mjs';
import { createThrottle } from './identity/throttle.mjs';
import { adminRoutes } from './admin/routes.mjs';
import { createFetcher } from './lumi/fetcher.mjs';
import { createLumi } from './lumi/lumi.mjs';
import { createTriage } from './lumi/triage.mjs';
import { createConnections } from './providers/connections.mjs';
import { HubError } from './core/errors.mjs';

export const version = JSON.parse(readFileSync(new URL('../package.json', import.meta.url), 'utf8')).version;
export const databasePath = config => join(config.dataDir, 'hub.sqlite');

/**
 * Builds the whole Hub. Tests replace the clock, the name resolver, the log, the pauses and the reader of pages.
 * @param {ReturnType<import('./core/config.mjs').readConfig>} config
 */
export function createHub(config, { now = Date.now, log = createLog({ level: config.logLevel }), resolve, pause, read, path = databasePath(config) } = {}) {
  const db = new Database(path);
  const migrated = db.migrate();
  const vault = createVault(config.keys);
  const secrets = createSecrets(db, vault), settings = createSettings(db), metrics = createMetrics(), limiter = createLimiter(now);
  const network = createNetwork({ privateNames: config.privateNames, privateRanges: config.privateRanges, resolve });
  const scheduler = createScheduler({ now, log });
  const poke = () => scheduler.poke();

  /** @type {ReturnType<typeof createWebhooks>} */
  let webhooks;
  const audit = createAudit({ db, secrets, now, settings, onRecord: () => webhooks?.recorded() });
  webhooks = createWebhooks({ db, vault, network, audit, settings, now, poke, log });
  const directory = createDirectory({ db, audit, now }), throttle = createThrottle(db, now);
  const identity = createIdentity({ config, db, vault, secrets, settings, directory, audit, throttle, now });
  const oidc = createOIDC({ network, now });
  const sso = createSSO({ config, db, vault, settings, directory, identity, oidc, audit, log, now });
  const policy = createPolicy({ db, secrets, settings, config, audit, now });
  const connections = createConnections({ db, vault, network, audit, log, now });
  const usage = createUsage({ db, settings, now });

  /** Tells once per month when a limit is at 80 % and when it is used up. */
  function watchBudgets(applied, month) {
    for (const { scope, target, usd } of applied) {
      if (!usd) continue;
      const spent = budgets.spent(scope, target, month);
      for (const threshold of [80, 100]) {
        if (spent < usd * threshold / 100 || !db.run('INSERT OR IGNORE INTO alerts(scope, target, month, threshold, created) VALUES(?, ?, ?, ?, ?)', scope, target, month, threshold, now()).changes) continue;
        const name = scope === 'user' ? directory.user(target)?.email : scope === 'team' ? directory.team(target)?.name : settings.all.name;
        audit.record({ action: 'budget.alert', actor: 'hub', target: name ?? scope, outcome: `${threshold}%`, detail: { scope, month, limit: usd, spent: spent.toFixed(4) } });
        webhooks.alert('budget.alert', { scope, name, month, threshold, limit_usd: usd, spent_usd: Number(spent.toFixed(4)) });
      }
    }
  }
  const budgets = createBudgets({ db, settings, now, limiter, onSpend: watchBudgets });
  const gateway = createGateway({ connections, policy, budgets, usage, network, audit, metrics, settings, config, now, pause });
  const lumi = createLumi({ db, settings, policy, read: read ?? createFetcher({ network }), triage: createTriage({ gateway }), network, audit, directory, now, poke, log });

  const router = createRouter();
  const hub = { config, db, vault, secrets, settings, network, scheduler, audit, webhooks, directory, identity, oidc, sso, policy, connections, usage, budgets, gateway, lumi, metrics, version, now };
  deviceRoutes(router, hub);
  adminRoutes(router, hub);

  let ready = false;
  router.add('GET', '/healthz', { access: 'public', unlimited: true }, () => ({ status: 'ok' }));
  router.add('GET', '/readyz', { access: 'public', unlimited: true }, ctx => {
    let works = ready;
    try { db.get('SELECT 1 AS one'); } catch { works = false; }
    ctx.json(works ? 200 : 503, { status: works ? 'ready' : 'not_ready' });
  });
  router.add('GET', '/metrics', { access: 'public', unlimited: true }, ctx => {
    const given = ctx.request.headers.authorization?.replace(/^Bearer /, '');
    if (!config.metricsToken || !given || !sameText(given, config.metricsToken)) throw new HubError('unauthorized', 'Las métricas necesitan HUB_METRICS_TOKEN.', 'Metrics need HUB_METRICS_TOKEN.');
    ctx.response.writeHead(200, { 'Content-Type': 'text/plain; version=0.0.4; charset=utf-8' }).end(metrics.render());
  });
  metrics.gauge('aster_requests_running', () => budgets.running());
  metrics.gauge('process_resident_memory_bytes', () => process.memoryUsage.rss());

  let tidied = 0;
  scheduler.add('tidy', {
    next: () => tidied + 6 * HOUR,
    run() {
      tidied = now();
      identity.sweep();
      const gone = { audit: audit.prune(), usage: usage.prune(), cards: lumi.prune() };
      if (gone.audit || gone.usage || gone.cards) log.info('Old records removed', gone);
      db.sqlite.exec('PRAGMA optimize');
    },
  });
  scheduler.add('models', { next: connections.nextSync, run: connections.syncDue });
  scheduler.add('lumi', { next: lumi.next, run: lumi.run });
  scheduler.add('webhooks', { next: webhooks.next, run: webhooks.run });

  const web = createHTTP({ config, log, router, statics: createStatic(new URL('../web/', import.meta.url)), identity, limiter, metrics });
  return {
    ...hub, log, router, web, migrated,
    async start() {
      const recovered = budgets.recover(record => usage.write(record));
      if (recovered) log.warn('Requests cut by the last stop were charged at their expected cost', { count: recovered });
      if (!db.meta('started')) { db.setMeta('started', iso(now())); audit.record({ action: 'hub.create', actor: 'hub', target: config.origin }); }
      // Apps refuse a policy older than theirs, so one from a restored copy must count as new.
      hub.policy.bump();
      const address = await web.listen();
      webhooks.start();
      scheduler.start();
      ready = true;
      log.info('Aster Hub is ready', { version, address: `${address.address}:${address.port}`, origin: config.origin });
      return address;
    },
    async stop() {
      ready = false;
      await scheduler.stop();
      await web.close(config.shutdownTimeout);
      network.close();
      db.close();
    },
  };
}
