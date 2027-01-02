import { randomBytes } from 'node:crypto';
import { HubError, fail } from '../core/errors.mjs';
import { MINUTE } from '../core/time.mjs';
import { hashToken } from '../core/vault.mjs';

const APP_REDIRECT = 'aster://enroll';

/** Company sign-in for the apps and the dashboard: OIDC plus this Hub's rules about who may come in. */
export function createSSO({ config, db, vault, settings, directory, identity, oidc, audit, log, now }) {
  const redirectURI = `${config.origin}/v1/sso/callback`;
  const cookie = config.secure ? '__Host-aster-sso' : 'aster_sso';
  const options = () => settings.all.sso?.enabled ? settings.all.sso : null;
  const client = sso => ({ issuer: sso.issuer, clientID: sso.client_id, scopes: sso.scopes, secret: sso.secret && vault.open(sso.secret, 'sso') });

  /** The company account behind the claims, created or linked when the rules allow it. */
  function person(claims, sso) {
    const subject = `${claims.iss}#${claims.sub}`;
    const known = db.get('SELECT id FROM users WHERE subject = ?', subject);
    const email = String(claims.email ?? (sso.trust_email ? claims.preferred_username : '') ?? '').trim().toLowerCase();
    let user = known && directory.user(known.id);
    if (!user) {
      // An address the provider has not verified could be anybody's, also the owner's.
      if (!email.includes('@') || !(claims.email_verified === true || (sso.trust_email && claims.email_verified !== false))) {
        fail('denied', 'Tu cuenta de empresa no tiene un correo verificado. Avisa a quien administra el Hub.', 'Your company account has no verified email. Tell whoever manages the Hub.');
      }
      if (sso.domains.length && !sso.domains.includes(email.split('@').pop())) fail('denied', `El dominio ${email.split('@').pop()} no tiene acceso a este Hub.`, `The domain ${email.split('@').pop()} has no access to this Hub.`);
      user = directory.byEmail(email);
      if (user?.subject) fail('denied', 'Ese correo ya está unido a otra cuenta de empresa. Avisa a quien administra el Hub.', 'That email is already linked to another company account. Tell whoever manages the Hub.');
      if (user) {
        db.tx(() => { db.run('UPDATE users SET subject = ? WHERE id = ?', subject, user.id); audit.record({ action: 'user.link', actor: 'hub', user: user.id, target: user.email, detail: { via: 'sso' } }); });
      } else {
        if (!sso.provision) fail('denied', 'Tu cuenta aún no tiene acceso. Pide una invitación a quien administra el Hub.', 'Your account has no access yet. Ask whoever manages the Hub for an invitation.');
        const name = String(claims.name ?? email.split('@')[0]).replace(/[\u0000-\u001f\u007f]/g, '').slice(0, 120) || email;
        user = directory.create({ name, email, team: directory.team(sso.default_team) ? sso.default_team : null, subject });
      }
    }
    if (user.status === 'disabled') fail('denied', 'Esta cuenta está desactivada. Habla con quien administra el Hub.', 'This account is deactivated. Talk to whoever manages the Hub.');
    const groups = [claims[sso.groups_claim]].flat().filter(group => typeof group === 'string');
    const team = Object.entries(sso.group_teams).find(([group, id]) => groups.includes(group) && directory.team(id))?.[1];
    return team && team !== user.team ? directory.update(user.id, { team }) : directory.user(user.id);
  }

  return {
    enabled: () => Boolean(options()),
    async start(ctx, { kind, challenge }) {
      const sso = options();
      if (!sso) fail('not_configured', 'Este Hub no tiene inicio de sesión de empresa.', 'This Hub has no company sign-in.');
      const { url, state, nonce, verifier } = await oidc.begin(client(sso), redirectURI);
      // The answer must come back to the browser that asked: a stolen link is worth nothing elsewhere.
      const browser = randomBytes(24).toString('base64url');
      db.run('INSERT INTO flows(hash, kind, browser, data, expires) VALUES(?, ?, ?, ?, ?)', hashToken(state), 'sso', hashToken(browser), JSON.stringify({ kind, challenge, nonce, verifier }), now() + 10 * MINUTE);
      ctx.cookie(`${cookie}=${browser}; Path=/; HttpOnly; SameSite=Lax; Max-Age=600${config.secure ? '; Secure' : ''}`);
      ctx.redirect(url);
    },
    async callback(ctx) {
      let flow = null;
      try {
        flow = identity.takeFlow('sso', ctx.query.get('state') ?? '');
        const sso = options();
        if (!sso || !flow || flow.browser !== hashToken(ctx.cookies[cookie] ?? '')) fail('unauthorized', 'El inicio de sesión ha caducado. Empieza otra vez.', 'The sign-in has expired. Start again.');
        if (!ctx.query.get('code')) fail('unauthorized', 'La cuenta de empresa no ha dado acceso.', 'The company account did not give access.');
        const claims = await oidc.finish(client(sso), { code: ctx.query.get('code'), nonce: flow.data.nonce, verifier: flow.data.verifier }, redirectURI);
        const user = person(claims, sso);
        if (flow.data.kind === 'app') {
          const { code } = identity.enrollmentCode(user.id, { lifetime: 5 * MINUTE, challenge: flow.data.challenge, sso: true });
          return ctx.redirect(`${APP_REDIRECT}?${new URLSearchParams({ hub: config.origin, code })}`);
        }
        identity.requireDashboard(user);
        identity.openSession(ctx, user, 'sso');
        return this.landing(ctx, '');
      } catch (error) {
        if (!(error instanceof HubError)) throw error;
        if (error.reason) log.warn('Company sign-in refused', { id: ctx.id, reason: error.reason });
        audit.record({ action: 'session.refused', actor: 'hub', target: 'sso', outcome: 'refused', detail: { reason: error.reason ?? error.code, address: ctx.ip } });
        const message = ctx.language === 'en' ? error.en : error.es;
        if (flow?.data.kind === 'app') return ctx.redirect(`${APP_REDIRECT}?${new URLSearchParams({ hub: config.origin, error: message })}`);
        return this.landing(ctx, `#/entrar?${new URLSearchParams({ error: message })}`);
      }
    },
    /**
     * A strict cookie is not sent while the browser is still following redirects that began on
     * another site, so a page of ours makes the last jump.
     */
    landing(ctx, fragment) {
      ctx.response.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8', Refresh: `0;url=/${fragment}` });
      ctx.response.end('<!doctype html><title>Aster Hub</title>');
    },
    APP_REDIRECT, redirectURI,
  };
}
