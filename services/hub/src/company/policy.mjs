import { createHash, randomUUID } from 'node:crypto';
import { HubError } from '../core/errors.mjs';
import { DAY, iso } from '../core/time.mjs';
import * as s from '../core/schema.mjs';
import { clean, hosts, hostTexts, intersection, matchesAny, minimal } from './glob.mjs';

// The fields of ManagedPolicy (Sources/AsterKit/Policy.swift) and how two values of each combine.
// Every rule keeps the strictest one, so a team can only tighten what the company decides.

const both = (a, b) => a === false || b === false ? false : a ?? b;
const either = (a, b) => a === true || b === true ? true : a ?? b;
const least = (a, b) => a === undefined ? b : b === undefined ? a : Math.min(a, b);
const AUTONOMY = ['observe', 'prepare', 'ask', 'act'];
const names = list => minimal(list.map(clean).filter(Boolean));
const allowedNames = (a, b) => a && b ? intersection(names(a), names(b)) : (a ?? b) && names(a ?? b);
const blockedNames = (a, b) => a || b ? names([...(a ?? []), ...(b ?? [])]) : undefined;
const allowedHosts = (a, b) => a && b ? hostTexts(intersection(hosts(a), hosts(b))) : (a ?? b) && hostTexts(hosts(a ?? b));
const blockedHosts = (a, b) => a || b ? hostTexts(hosts([...(a ?? []), ...(b ?? [])])) : undefined;

const RULES = {
  allowedProviders: allowedNames, allowedModels: allowedNames, blockedModels: blockedNames, allowPersonalKeys: both, allowPlans: both, localOnly: either,
  allowMacControl: both, allowedApps: allowedNames, blockedApps: blockedNames, allowedWebHosts: allowedHosts, blockedWebHosts: blockedHosts,
  allowMCPServers: both, allowedMCPServers: allowedNames, allowLumi: both, maximumAutonomy: (a, b) => a && b ? AUTONOMY[Math.min(AUTONOMY.indexOf(a), AUTONOMY.indexOf(b))] : a ?? b,
  alwaysAskForWrites: either, redactPersonalData: either, monthlyBudgetUSD: least, retentionDays: least, allowRemote: both,
};
const list = s.optional(s.array(s.string({ min: 1, max: 200 }), { max: 300 }));
const flag = s.optional(s.boolean());
/** `organization` and `hubURL` are filled in by the Hub and cannot be edited. */
export const policySchema = s.object({
  allowedProviders: list, allowedModels: list, blockedModels: list, allowPersonalKeys: flag, allowPlans: flag, localOnly: flag, allowMacControl: flag, allowedApps: list, blockedApps: list,
  allowedWebHosts: list, blockedWebHosts: list, allowMCPServers: flag, allowedMCPServers: list, allowLumi: flag, maximumAutonomy: s.optional(s.oneOf(...AUTONOMY)),
  alwaysAskForWrites: flag, redactPersonalData: flag, monthlyBudgetUSD: s.optional(s.number({ min: 0, max: 1e7 })), retentionDays: s.optional(s.number({ min: 1, max: 36_500, whole: true })), allowRemote: flag,
});

/** The strictest of both, field by field. */
export function merge(a, b) {
  const out = {};
  for (const [key, combine] of Object.entries(RULES)) { const value = combine(a[key] ?? undefined, b[key] ?? undefined); if (value !== undefined) out[key] = value; }
  return out;
}

const VALID_DAYS = 7;

export function createPolicy({ db, secrets, settings, config, audit, now }) {
  const organization = db.meta('organization') ?? (() => { const id = randomUUID(); db.setMeta('organization', id); return id; })();
  let cache = new Map();
  const stored = scope => { const row = db.get('SELECT * FROM policies WHERE scope = ? ORDER BY version DESC LIMIT 1', scope); return row ? { version: row.version, policy: JSON.parse(row.policy), created: iso(row.created), author: row.author } : { version: 0, policy: {}, created: null, author: null }; };
  const version = () => Number(db.meta('policy_version') ?? 0);
  /** Follows the clock, so it keeps growing after restoring an older backup. */
  function bump() { db.setMeta('policy_version', Math.max(version() + 1, Math.floor(now() / 1000))); cache = new Map(); }

  /** What applies to someone of this team. */
  function effective(team) {
    const key = team ?? '';
    let found = cache.get(key);
    if (!found) {
      const policy = merge(stored('').policy, key ? stored(key).policy : {});
      found = { policy, webAllowed: policy.allowedWebHosts && hosts(policy.allowedWebHosts), webBlocked: hosts(policy.blockedWebHosts ?? []) };
      cache.set(key, found);
    }
    return found;
  }

  return {
    organization, stored, version, bump, effective,
    /** The answer of GET /v1/policy and its tag. */
    signed(user) {
      const time = Math.floor(now() / DAY) * DAY, policy = { ...effective(user.team).policy, organization: settings.all.name || undefined, hubURL: config.origin };
      const body = { policy, issued: iso(time), expires: iso(time + VALID_DAYS * DAY), version: version(), user: user.id, organization: { id: organization, name: settings.all.name || 'Aster Hub' } };
      const payload = JSON.stringify(body);
      return { tag: `"${createHash('sha256').update(payload).digest('base64url').slice(0, 27)}"`, answer: { policy, issued: body.issued, expires: body.expires, version: body.version, payload, signature: secrets.signPolicy(payload) } };
    },
    save(scope, policy, base, actor, scopeName) {
      const current = stored(scope);
      if (base !== current.version) throw new HubError('invalid_input', 'Alguien ha cambiado la política mientras la editabas. Recarga y repite tus cambios.', 'Someone changed the policy while you were editing it. Reload and repeat your changes.', { status: 409 });
      const changed = [...new Set([...Object.keys(policy), ...Object.keys(current.policy)])].filter(key => JSON.stringify(policy[key]) !== JSON.stringify(current.policy[key]));
      if (!changed.length) return current;
      db.tx(() => {
        db.run('INSERT INTO policies(scope, policy, author, created) VALUES(?, ?, ?, ?)', scope, JSON.stringify(policy), actor.name, now());
        audit.record({ action: 'policy.update', user: actor.id, target: scopeName, detail: Object.fromEntries(changed.map(key => [key, JSON.stringify(policy[key]) ?? '—'])) });
        bump();
      });
      return stored(scope);
    },
    versions: scope => db.all('SELECT version, policy, author, created FROM policies WHERE scope = ? ORDER BY version DESC LIMIT 100', scope).map(row => ({ version: row.version, policy: JSON.parse(row.policy), author: row.author, created: iso(row.created) })),

    /** Throws when this person may not use the model. The same decision as CompiledPolicy.refusal on the Mac. */
    checkModel(user, connection, model, { local }) {
      const { policy } = effective(user.team), vendor = connection.vendor, name = `${connection.id}/${model.id}`.toLowerCase();
      const block = (es, en) => { throw new HubError('blocked_by_policy', es, en); };
      if (policy.allowedProviders && !matchesAny(policy.allowedProviders, vendor) && !matchesAny(policy.allowedProviders, 'hub')) block(`Tu organización no permite usar ${connection.name}. Elige otro modelo.`, `Your organization does not allow ${connection.name}. Choose another model.`);
      if (policy.localOnly && !local) block('Tu organización solo permite modelos que se ejecutan en sus propios equipos.', 'Your organization only allows models that run on its own machines.');
      if (matchesAny(policy.blockedModels ?? [], name) || matchesAny(policy.blockedModels ?? [], `${vendor}/${model.id}`.toLowerCase()) || matchesAny(policy.blockedModels ?? [], model.id.toLowerCase())) block(`Tu organización ha bloqueado el modelo ${model.name}. Elige otro.`, `Your organization has blocked the model ${model.name}. Choose another.`);
      if (policy.allowedModels && !matchesAny(policy.allowedModels, name)) block(`El modelo ${model.name} no está entre los que permite tu organización. Elige otro.`, `The model ${model.name} is not among the ones your organization allows. Choose another.`);
    },
    allowsHost(user, host) {
      const { webAllowed, webBlocked } = effective(user.team), name = host.toLowerCase();
      return !matchesAny(webBlocked, name) && (!webAllowed || matchesAny(webAllowed, name));
    },
    allowsMCP(user, name) {
      const { policy } = effective(user.team);
      return policy.allowMCPServers !== false && (!policy.allowedMCPServers || matchesAny(policy.allowedMCPServers, String(name).toLowerCase()));
    },
  };
}
