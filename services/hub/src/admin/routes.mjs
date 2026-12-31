import { sendFile } from '../core/csv.mjs';
import { invalid } from '../core/errors.mjs';
import * as s from '../core/schema.mjs';
import { DAY, isTimeZone, localDay } from '../core/time.mjs';
import { paging } from '../http/request.mjs';
import { policySchema } from '../company/policy.mjs';
import { pricesChecked } from '../providers/prices.mjs';

const maybe = item => s.optional(s.nullable(item));
const id = s.string({ min: 1, max: 64 });
const price = s.object({ input: s.number({ min: 0, max: 1e5 }), output: s.number({ min: 0, max: 1e5 }), cached_input: s.optional(s.number({ min: 0, max: 1e5 })), cache_write: s.optional(s.number({ min: 0, max: 1e5 })) });
const url = s.string({ min: 1, max: 500 });
const code = s.string({ min: 6, max: 30 }), secret = s.string({ min: 1, max: 1000, trim: false });
const encoded = s.string({ min: 1, max: 8192, pattern: /^[\w-]+$/ });
const role = s.oneOf('member', 'auditor', 'admin', 'owner');
const API = s.oneOf('chat', 'responses', 'messages');
const connectionFields = {
  name: s.name(80), base_url: s.optional(s.string({ max: 500 })), key: s.optional(s.string({ min: 1, max: 4000 })), teams: maybe(s.array(id, { max: 200, min: 1 })), metered: s.optional(s.boolean()), apis: s.optional(s.array(API, { min: 1, max: 3 })),
};
const passkeyFields = { ticket: encoded, id: encoded, clientData: encoded, authenticatorData: encoded };

const auditFilters = query => {
  const day = (key, extra) => { const value = query.get(key); return value ? s.date()(value, key) + extra : undefined; };
  const text = key => query.get(key)?.slice(0, 200) || undefined;
  return { from: day('from', 0), to: day('to', DAY), user: text('user'), source: text('source'), action: text('action'), outcome: text('outcome'), search: text('q') };
};
const usageFilters = query => Object.fromEntries(['from', 'to', 'user', 'team', 'connection', 'model', 'feature'].map(key => [key, query.get(key) || undefined]));

/** The dashboard's API. Each route says the least role it needs; the server checks it before calling. */
export function adminRoutes(router, hub) {
  const { config, db, settings, identity, sso, directory, connections, policy, budgets, usage, audit, webhooks, lumi, oidc, vault, version, now } = hub;
  const open = (method, path, body, handler) => router.add(method, `/admin/v1${path}`, { access: 'public', ...(body && { body }) }, handler);
  const at = least => (method, path, body, handler) => router.add(method, `/admin/v1${path}`, { access: 'session', role: least, ...(body && { body }) }, handler);
  const auditor = at('auditor'), admin = at('admin'), owner = at('owner');
  const ok = work => ctx => { work(ctx); return {}; };

  // MARK: signing in

  open('GET', '/start', null, () => ({ name: settings.all.name || 'Aster Hub', sso: sso.enabled() }));
  open('POST', '/login', s.object({ email: s.string({ min: 1, max: 254 }), password: secret }), ctx => identity.login(ctx, ctx.body));
  open('POST', '/login/code', s.object({ ticket: encoded, code }), ctx => identity.loginCode(ctx, ctx.body));
  open('POST', '/login/passkey/start', s.object({}), () => ({ ...identity.beginPasskeyLogin(), host: new URL(config.origin).hostname }));
  open('POST', '/login/passkey', s.object({ ...passkeyFields, signature: encoded }), ctx => identity.loginPasskey(ctx, ctx.body));
  open('GET', '/login/sso', null, ctx => sso.start(ctx, { kind: 'panel' }));
  open('POST', '/welcome', s.object({ token: encoded }), ctx => identity.readAccountLink(ctx.body.token).view);
  open('POST', '/welcome/finish', s.object({ token: encoded, password: secret, code }), ctx => identity.finishAccountLink(ctx, ctx.body));

  // MARK: my account

  auditor('GET', '/session', null, ctx => ({ user: directory.present(ctx.user), csrf: ctx.session.csrf, name: settings.all.name || 'Aster Hub', version, origin: config.origin, timeZone: settings.all.timeZone, today: localDay(now(), settings.all.timeZone) }));
  auditor('POST', '/logout', null, ok(ctx => identity.closeSession(ctx)));
  auditor('GET', '/account', null, ctx => ({ sessions: identity.sessions(ctx), passkeys: identity.passkeys(ctx.user.id), devices: identity.devices(ctx.user.id) }));
  auditor('DELETE', '/account/sessions/:id', null, ok(ctx => identity.removeSession(ctx, ctx.params.id)));
  auditor('POST', '/account/password', s.object({ current: secret, password: secret }), async ctx => { await identity.changePassword(ctx, ctx.body); return {}; });
  auditor('POST', '/account/passkeys/start', s.object({}), ctx => ({ ...identity.beginPasskey(ctx.user), host: new URL(config.origin).hostname, organization: settings.all.name || 'Aster Hub' }));
  auditor('POST', '/account/passkeys', s.object({ ...passkeyFields, name: s.name(80), publicKey: encoded, algorithm: s.number({ whole: true }) }), ok(ctx => identity.addPasskey(ctx.user, ctx.body)));
  auditor('DELETE', '/account/passkeys/:id', null, ok(ctx => identity.removePasskey(ctx.user, ctx.params.id)));

  // MARK: summary

  auditor('GET', '/overview', null, () => {
    const today = localDay(now(), settings.all.timeZone), from = localDay(now() - 29 * DAY, settings.all.timeZone);
    const total = sql => db.get(`SELECT COUNT(*) AS total FROM ${sql}`).total;
    const month = usage.report({}, 'model', { limit: 5, offset: 0 });
    return {
      people: { active: total("users WHERE status = 'active'"), invited: total("users WHERE status = 'invited'"), devices: total('devices') },
      month: month.total, models: month.rows, days: usage.report({ from, to: today }, 'day', { limit: 31, offset: 0 }).rows, from, to: today,
      budget: budgets.list().find(row => row.scope === 'org') ?? null,
      over: budgets.list().filter(row => row.spent !== null && row.usd !== null && row.spent >= row.usd * 0.8).map(row => ({ ...row, name: row.scope === 'user' ? directory.user(row.target)?.name : row.scope === 'team' ? directory.team(row.target)?.name : settings.all.name })),
      connections: [...connections.all().values()].map(connections.present),
      lumi: { active: total('responsibilities WHERE enabled = 1'), problems: total('responsibilities WHERE enabled = 1 AND problem IS NOT NULL') },
      policy: policy.stored('').version > 0,
      recent: audit.recent(6),
    };
  });

  // MARK: people and teams

  auditor('GET', '/users', null, ctx => directory.list({ search: ctx.query.get('q') || undefined, team: ctx.query.get('team') || undefined, role: ctx.query.get('role') || undefined, status: ctx.query.get('status') || undefined }, paging(ctx.query)));
  auditor('GET', '/users/:id', null, ctx => {
    const user = directory.required(ctx.params.id);
    return { user: directory.present(user), devices: identity.devices(user.id), limits: budgets.scopes(user, policy.effective(user.team).policy.monthlyBudgetUSD).map(scope => ({ ...scope, spent: budgets.spent(scope.scope, scope.target) })) };
  });
  admin('POST', '/users', s.object({ name: s.name(), email: s.email(), role: s.optional(role), team: maybe(id) }), ctx => {
    const user = directory.create(ctx.body, ctx.user);
    return { user: directory.present(user), ...access(user, ctx.user) };
  });
  admin('PATCH', '/users/:id', s.object({ name: s.optional(s.name()), email: s.optional(s.email()), role: s.optional(role), team: maybe(id), status: s.optional(s.oneOf('active', 'disabled')) }), ctx => ({ user: directory.present(directory.update(ctx.params.id, ctx.body, ctx.user)) }));
  admin('DELETE', '/users/:id', null, ok(ctx => { directory.remove(ctx.params.id, ctx.user); budgets.forget(); }));
  /** A new code for a device and, for those with a role, a link to the dashboard. */
  function access(user, actor) {
    if (user.id !== actor.id) directory.mayManage(actor, user.role);
    const enrollment = identity.enrollmentCode(user.id);
    audit.record({ action: 'device.code', user: actor.id, target: user.email });
    return { code: enrollment.code, expires: enrollment.expires, link: `aster://enroll?${new URLSearchParams({ hub: config.origin, code: enrollment.code })}` };
  }
  admin('POST', '/users/:id/code', null, ctx => {
    const user = directory.required(ctx.params.id);
    if (user.status === 'disabled') throw invalid('Esta cuenta está desactivada. Actívala antes.', 'This account is deactivated. Activate it first.');
    return access(user, ctx.user);
  });
  admin('POST', '/users/:id/link', null, ctx => identity.accountLink(directory.required(ctx.params.id), ctx.user));
  admin('DELETE', '/devices/:id', null, ok(ctx => identity.removeDevice(ctx.params.id, ctx.user)));

  auditor('GET', '/teams', null, () => ({ teams: directory.teams() }));
  const teamBody = s.object({ name: s.name(80) });
  admin('POST', '/teams', teamBody, ctx => directory.saveTeam(null, ctx.body.name, ctx.user));
  admin('PATCH', '/teams/:id', teamBody, ctx => directory.saveTeam(ctx.params.id, ctx.body.name, ctx.user));
  admin('DELETE', '/teams/:id', null, ok(ctx => { directory.removeTeam(ctx.params.id, ctx.user); budgets.forget(); policy.bump(); }));

  // MARK: connections

  auditor('GET', '/connections', null, () => ({ connections: [...connections.all().values()].map(connections.present), vendors: connections.vendors(), prices_checked: pricesChecked }));
  admin('POST', '/connections', s.object({ id: s.string({ pattern: /^[a-z0-9][a-z0-9-]{0,39}$/, hint: ['usa minúsculas, números y guiones', 'use lowercase letters, numbers and hyphens'] }), vendor: s.string({ max: 40 }), ...connectionFields }), async ctx => {
    const created = connections.create(ctx.body, ctx.user);
    // The connection stays even if the list fails: its page says why and lets them fix it.
    try { return { connection: created, sync: await connections.sync(created.id) }; } catch (error) { return { connection: connections.present(connections.required(created.id)), problem: ctx.language === 'en' ? error.en ?? error.message : error.es ?? error.message }; } finally { hub.scheduler.poke(); }
  });
  admin('PATCH', '/connections/:id', s.object({ ...connectionFields, name: s.optional(connectionFields.name), enabled: s.optional(s.boolean()) }), ctx => ({ connection: connections.update(ctx.params.id, ctx.body, ctx.user) }));
  admin('DELETE', '/connections/:id', null, ok(ctx => connections.remove(ctx.params.id, ctx.user)));
  admin('POST', '/connections/:id/sync', null, ctx => connections.sync(ctx.params.id));
  auditor('GET', '/connections/:id/models', null, ctx => {
    const { limit, offset } = paging(ctx.query), q = (ctx.query.get('q') ?? '').toLowerCase(), only = ctx.query.get('only');
    const all = [...connections.required(ctx.params.id).models.values()].filter(model => (!q || model.id.toLowerCase().includes(q) || model.name.toLowerCase().includes(q)) && (only !== 'enabled' || model.enabled) && (only !== 'unpriced' || !model.pricing));
    return { total: all.length, models: all.slice(offset, offset + limit).map(connections.presentModel) };
  });
  const model = s.string({ min: 1, max: 200 });
  admin('POST', '/connections/:id/models', s.object({ id: model, name: s.optional(s.name(200)), based_on: s.optional(model), context: s.optional(s.number({ min: 1, max: 1e9, whole: true })), max_output: s.optional(s.number({ min: 1, max: 1e9, whole: true })), pricing: s.optional(price) }), ctx => ({ model: connections.addModel(ctx.params.id, ctx.body, ctx.user) }));
  admin('PATCH', '/connections/:id/models/:model', s.object({ enabled: s.optional(s.boolean()), pricing: maybe(price) }), ctx => ({ model: connections.updateModel(ctx.params.id, ctx.params.model, ctx.body, ctx.user) }));
  admin('DELETE', '/connections/:id/models/:model', null, ok(ctx => connections.removeModel(ctx.params.id, ctx.params.model, ctx.user)));

  // MARK: policy

  const scopeOf = ctx => { if (ctx.params.scope === 'company') return ''; if (!directory.team(ctx.params.scope)) throw invalid('Ese equipo no existe.', 'That team does not exist.'); return ctx.params.scope; };
  auditor('GET', '/policy/:scope', null, ctx => { const scope = scopeOf(ctx); return { ...policy.stored(scope), effective: policy.effective(scope || null).policy, versions: policy.versions(scope), teams: db.all("SELECT DISTINCT scope FROM policies WHERE scope <> ''").map(row => row.scope) }; });
  admin('PUT', '/policy/:scope', s.object({ policy: policySchema, base: s.number({ min: 0, whole: true }) }), ctx => { const scope = scopeOf(ctx); return policy.save(scope, ctx.body.policy, ctx.body.base, ctx.user, scope ? directory.team(scope).name : 'company'); });

  // MARK: budgets and usage

  auditor('GET', '/budgets', null, () => ({ month: budgets.month(), budgets: budgets.list().map(row => ({ ...row, name: row.scope === 'user' ? directory.user(row.target)?.name : row.scope === 'team' ? directory.team(row.target)?.name : null })) }));
  admin('PUT', '/budgets/:scope/:target', s.object({ usd: maybe(s.number({ min: 0, max: 1e7 })), rpm: maybe(s.number({ min: 1, max: 100_000, whole: true })) }), ctx => {
    const scope = s.oneOf('org', 'each_team', 'each_user', 'team', 'user')(ctx.params.scope, 'scope'), target = ['team', 'user'].includes(scope) ? ctx.params.target : '';
    const name = scope === 'user' ? directory.required(target).email : scope === 'team' ? directory.team(target)?.name : scope;
    if (!name) throw invalid('Ese equipo no existe.', 'That team does not exist.');
    budgets.save(scope, target, ctx.body);
    audit.record({ action: 'budget.update', user: ctx.user.id, target: name, detail: { usd: ctx.body.usd ?? 'none', rpm: ctx.body.rpm ?? 'none' } });
    return {};
  });
  auditor('GET', '/usage', null, ctx => usage.report(usageFilters(ctx.query), ctx.query.get('group') ?? 'day', paging(ctx.query)));
  auditor('GET', '/usage/export', null, async ctx => { audit.record({ action: 'usage.export', user: ctx.user.id, target: 'usage' }); await sendFile(ctx, `uso-${localDay(now(), settings.all.timeZone)}.csv`, 'text/csv; charset=utf-8', usage.export(usageFilters(ctx.query))); });

  // MARK: audit

  auditor('GET', '/audit', null, ctx => ({ ...audit.search(auditFilters(ctx.query), paging(ctx.query)), actions: audit.actions() }));
  auditor('POST', '/audit/verify', null, () => audit.verify());
  auditor('GET', '/audit/export', null, async ctx => {
    const format = s.oneOf('jsonl', 'csv')(ctx.query.get('format') ?? 'jsonl', 'format');
    audit.record({ action: 'audit.export', user: ctx.user.id, target: format });
    await sendFile(ctx, `auditoria-${localDay(now(), settings.all.timeZone)}.${format}`, format === 'csv' ? 'text/csv; charset=utf-8' : 'application/x-ndjson; charset=utf-8', audit.export(auditFilters(ctx.query), format));
  });

  // MARK: assignments

  auditor('GET', '/responsibilities', null, ctx => lumi.overview(paging(ctx.query)));
  admin('PATCH', '/responsibilities/:id', s.object({ enabled: s.boolean() }), ok(ctx => lumi.setEnabled(ctx.params.id, ctx.body.enabled, ctx.user)));

  // MARK: settings

  const EDITABLE = ['name', 'timeZone', 'auditDays', 'usageDays', 'deviceTokenDays', 'inviteHours', 'sessionHours', 'unknownPrice', 'requestsPerMinute', 'concurrentRequests', 'lumiModel', 'lumiMinimumMinutes', 'lumiPerPerson'];
  const visible = () => Object.fromEntries(EDITABLE.map(key => [key, settings.all[key]]));
  auditor('GET', '/settings', null, () => { const { secret: hidden, ...rest } = settings.all.sso ?? {}; return { settings: visible(), sso: settings.all.sso && { ...rest, has_secret: Boolean(hidden) }, redirect_uri: sso.redirectURI, webhooks: webhooks.list(), key_id: vault.keyID, policy_key: hub.secrets.policyKey }; });
  const whole = (min, max) => s.optional(s.number({ min, max, whole: true }));
  owner('PATCH', '/settings', s.object({
    name: s.optional(s.name(80)), timeZone: s.optional(s.string({ min: 1, max: 64 })), auditDays: whole(30, 36_500), usageDays: whole(30, 36_500), deviceTokenDays: whole(1, 365), inviteHours: whole(1, 720), sessionHours: whole(1, 72),
    unknownPrice: s.optional(s.oneOf('block', 'allow')), requestsPerMinute: whole(1, 100_000), concurrentRequests: whole(1, 1000), lumiModel: maybe(s.string({ min: 3, max: 250 })), lumiMinimumMinutes: whole(5, 10_080), lumiPerPerson: whole(1, 500),
  }), ctx => {
    if (ctx.body.timeZone && !isTimeZone(ctx.body.timeZone)) throw invalid('timeZone: usa un nombre como Europe/Madrid.', 'timeZone: use a name such as Europe/Madrid.');
    const [connection] = ctx.body.lumiModel?.split('/') ?? [];
    if (ctx.body.lumiModel && !connections.all().get(connection)?.models.has(ctx.body.lumiModel.slice(connection.length + 1))) throw invalid('lumiModel: ese modelo no está en ninguna conexión.', 'lumiModel: that model is not in any connection.');
    const before = visible();
    settings.set(ctx.body);
    const changed = Object.keys(ctx.body).filter(key => before[key] !== ctx.body[key]);
    if (changed.length) audit.record({ action: 'settings.update', user: ctx.user.id, target: 'settings', detail: Object.fromEntries(changed.map(key => [key, `${before[key] ?? '—'} → ${ctx.body[key] ?? '—'}`])) });
    if (changed.includes('name')) policy.bump();
    return { settings: visible() };
  });
  owner('PUT', '/settings/sso', s.object({
    enabled: s.boolean(), issuer: url, client_id: s.string({ min: 1, max: 300 }), secret: s.optional(s.string({ min: 1, max: 2000 })), scopes: s.optional(s.string({ min: 6, max: 300, pattern: /\bopenid\b/, hint: ['debe incluir openid', 'must include openid'] })),
    domains: s.array(s.string({ min: 3, max: 200, pattern: /^[a-z0-9.-]+\.[a-z0-9-]+$/i, hint: ['escribe dominios como empresa.com', 'write domains such as company.com'] }), { max: 50 }), provision: s.boolean(), trust_email: s.boolean(), default_team: maybe(id),
    groups_claim: s.optional(s.string({ min: 1, max: 200 })), group_teams: s.optional(s.map(id)),
  }), async ctx => {
    const input = ctx.body, before = settings.all.sso;
    if (input.provision && !input.domains.length) throw invalid('domains: escribe al menos un dominio para crear cuentas automáticamente.', 'domains: write at least one domain to create accounts automatically.');
    // The stored secret belongs to the issuer it was written for.
    if (before?.secret && before.issuer !== input.issuer && !input.secret) throw invalid('secret: al cambiar el emisor hay que escribir otra vez el secreto.', 'secret: when the issuer changes, the secret has to be written again.');
    if (input.enabled) await oidc.discover(input.issuer);
    const sealed = input.secret ? vault.seal(input.secret, 'sso') : before?.secret ?? null;
    settings.set({ sso: { ...input, secret: sealed, scopes: input.scopes ?? 'openid email profile', domains: input.domains.map(domain => domain.toLowerCase()), default_team: input.default_team ?? null, groups_claim: input.groups_claim ?? 'groups', group_teams: input.group_teams ?? {} } });
    audit.record({ action: 'sso.update', user: ctx.user.id, target: input.issuer, detail: { enabled: input.enabled, domains: input.domains.join(', '), provision: input.provision, trust_email: input.trust_email, secret: input.secret ? 'changed' : undefined } });
    return {};
  });
  const hook = { name: s.name(80), url, audit: s.boolean(), alerts: s.boolean() };
  owner('POST', '/webhooks', s.object(hook), ctx => webhooks.create(ctx.body, ctx.user));
  owner('PATCH', '/webhooks/:id', s.object({ ...Object.fromEntries(Object.entries(hook).map(([key, check]) => [key, s.optional(check)])), enabled: s.optional(s.boolean()) }), ctx => ({ webhook: webhooks.update(ctx.params.id, ctx.body, ctx.user) }));
  owner('DELETE', '/webhooks/:id', null, ok(ctx => webhooks.remove(ctx.params.id, ctx.user)));
  owner('POST', '/webhooks/:id/test', null, ctx => webhooks.test(ctx.params.id));
}
