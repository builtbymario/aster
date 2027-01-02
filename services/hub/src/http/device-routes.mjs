import * as s from '../core/schema.mjs';
import { invalid } from '../core/errors.mjs';
import { featureOf, projectOf } from '../gateway/requests.mjs';

const loose = { loose: true };
const enrollment = s.object({
  code: s.string({ min: 4, max: 200 }), verifier: s.optional(s.string({ min: 43, max: 128 })),
  device: s.object({ name: s.name(120), platform: s.string({ min: 1, max: 60 }), app_version: s.string({ min: 1, max: 40 }) }, loose),
}, loose);
const auditBatch = s.object({
  events: s.array(s.object({
    id: s.string({ min: 1, max: 200 }), date: s.date(), action: s.string({ min: 1, max: 200 }), actor: s.string({ min: 1, max: 200 }), target: s.string({ max: 20_000, lines: true }), outcome: s.string({ max: 2000, lines: true }),
    detail: s.optional(s.map(s.string({ max: 20_000, lines: true, trim: false }))),
  }, loose), { max: 500 }),
}, loose);

/** What the apps use (docs/hub-api.md). */
export function deviceRoutes(router, { config, settings, identity, sso, policy, secrets, gateway, audit, lumi, version }) {
  const device = { access: 'device' };
  router.add('GET', '/v1/info', { access: 'public' }, () => ({ name: settings.all.name || 'Aster Hub', version, sso: sso.enabled(), enrollment: sso.enabled() ? ['code', 'sso'] : ['code'] }));
  router.add('POST', '/v1/enroll', { access: 'public', body: enrollment }, ctx => {
    const { token, expires, user } = identity.enroll(ctx.body, ctx.ip);
    return { token, expires, user: { id: user.id, name: user.name, email: user.email, team: user.team_name ?? null }, organization: { id: policy.organization, name: settings.all.name || 'Aster Hub' }, policy_key: secrets.policyKey };
  });
  router.add('GET', '/v1/sso/start', { access: 'public' }, ctx => {
    if (ctx.query.get('redirect') !== sso.APP_REDIRECT) throw invalid(`redirect: solo se admite ${sso.APP_REDIRECT}.`, `redirect: only ${sso.APP_REDIRECT} is accepted.`);
    const challenge = ctx.query.get('challenge');
    if (challenge !== null && !/^[\w-]{43}$/.test(challenge)) throw invalid('challenge: debe ser SHA-256 en base64url.', 'challenge: must be SHA-256 in base64url.');
    return sso.start(ctx, { kind: 'app', challenge });
  });
  router.add('GET', '/v1/sso/callback', { access: 'public' }, ctx => sso.callback(ctx));
  router.add('POST', '/v1/token/refresh', device, ctx => identity.refresh(ctx));
  router.add('POST', '/v1/signout', device, ctx => { identity.removeDevice(ctx.device.id, ctx.user, 'device'); return {}; });

  router.add('GET', '/v1/policy', device, ctx => {
    const { tag, answer } = policy.signed(ctx.user);
    ctx.response.setHeader('ETag', tag);
    ctx.response.setHeader('Cache-Control', 'private, no-cache');
    if (ctx.request.headers['if-none-match'] === tag) { ctx.response.writeHead(304).end(); return undefined; }
    return answer;
  });
  router.add('GET', '/v1/models', device, ctx => gateway.models(ctx.user));
  router.add('GET', '/v1/quota', device, ctx => gateway.quota(ctx.user, ctx.language));
  for (const [path, api] of [['/v1/chat/completions', 'chat'], ['/v1/responses', 'responses'], ['/v1/messages', 'messages']]) {
    router.add('POST', path, { access: 'device', limit: config.maxBody, compatible: true }, ctx => {
      Object.assign(ctx, { feature: featureOf(ctx.request.headers), project: projectOf(ctx.request.headers) });
      return gateway.forward(ctx, api);
    });
  }

  router.add('POST', '/v1/audit', { access: 'device', body: auditBatch, limit: 8 << 20 }, ctx => audit.upload(ctx.user.id, ctx.device.id, ctx.body.events));

  router.add('GET', '/v1/responsibilities', device, ctx => ({ responsibilities: lumi.list(ctx.user) }));
  router.add('POST', '/v1/responsibilities', { access: 'device', limit: 64 * 1024 }, ctx => lumi.create(ctx.user, ctx.body));
  router.add('PATCH', '/v1/responsibilities/:id', { access: 'device', limit: 64 * 1024 }, ctx => lumi.update(ctx.user, ctx.params.id, ctx.body));
  router.add('DELETE', '/v1/responsibilities/:id', device, ctx => { lumi.remove(ctx.user, ctx.params.id); return {}; });
  router.add('POST', '/v1/responsibilities/:id/run', device, ctx => { lumi.runNow(ctx.user, ctx.params.id); return {}; });
  router.add('GET', '/v1/feed', device, ctx => {
    const since = ctx.query.get('since');
    return { cards: lumi.feed(ctx.user, since ? s.date()(since, 'since') : null) };
  });
  router.add('POST', '/v1/feed/:id', { access: 'device', body: s.object({ state: s.oneOf('open', 'done', 'dismissed') }, loose) }, ctx => { lumi.setCard(ctx.user, ctx.params.id, ctx.body.state); return {}; });
}
