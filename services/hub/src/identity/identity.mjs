import { createHash, randomBytes, randomInt, randomUUID } from 'node:crypto';
import { HubError, fail, invalid, notFound } from '../core/errors.mjs';
import { DAY, HOUR, MINUTE, iso } from '../core/time.mjs';
import { hashToken, newToken, sameText } from '../core/vault.mjs';
import { checkPasskey, readNewPasskey } from './passkey.mjs';
import { checkPassword, hashPassword, requireStrong } from './password.mjs';
import { checkTOTP, newTOTPSecret, totpURI } from './totp.mjs';

const LETTERS = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; // Without 0, O, 1 and I.
const randomCode = () => Array.from({ length: 3 }, () => Array.from({ length: 4 }, () => LETTERS[randomInt(LETTERS.length)]).join('')).join('-');
const plainCode = code => /^(?:sso|web)_/.test(code) ? code : code.toUpperCase().replace(/[^A-Z0-9]/g, '');
const challengeOf = verifier => createHash('sha256').update(verifier).digest('base64url');
const LONGEST_SESSION = 7 * DAY;

const wrongLogin = () => new HubError('unauthorized', 'El correo, la contraseña o el código no son correctos.', 'The email, the password or the code is not right.');
const badLink = () => new HubError('not_found', 'Este enlace ya se ha usado o ha caducado. Pide uno nuevo.', 'This link was already used or has expired. Ask for a new one.');

/** Devices, dashboard sessions and every way of proving who someone is. */
export function createIdentity({ config, db, vault, secrets, settings, directory, audit, throttle, now }) {
  const cookie = config.secure ? '__Host-aster' : 'aster_session';
  const attributes = `Path=/; HttpOnly; SameSite=Strict${config.secure ? '; Secure' : ''}`;

  // MARK: one-time links and codes

  function createLink(kind, user, { code, lifetime, challenge = null }) {
    db.run('INSERT INTO links(hash, kind, user, created, expires, challenge) VALUES(?, ?, ?, ?, ?, ?)', secrets.hashCode(plainCode(code)), kind, user, now(), now() + lifetime, challenge);
    return { code, expires: iso(now() + lifetime) };
  }
  const readLink = (kind, code) => db.get('SELECT * FROM links WHERE hash = ? AND kind = ? AND expires > ?', secrets.hashCode(plainCode(code)), kind, now());

  // MARK: sessions

  function openSession(ctx, user, method) {
    const token = newToken('ahs'), csrf = randomBytes(24).toString('base64url');
    db.tx(() => {
      db.run('INSERT INTO sessions(hash, id, user, csrf, created, seen, expires, method, agent) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?)',
        hashToken(token), randomUUID(), user.id, csrf, now(), now(), now() + settings.all.sessionHours * HOUR, method, (ctx.request.headers['user-agent'] ?? '').slice(0, 200));
      db.run("UPDATE users SET seen = ?, status = 'active' WHERE id = ?", now(), user.id);
      audit.record({ action: 'session.open', user: user.id, target: user.email, detail: { method, address: ctx.ip } });
    });
    ctx.cookie(`${cookie}=${token}; ${attributes}`);
    return { user: directory.present(directory.user(user.id)), csrf };
  }

  function requireDashboard(user) {
    if (user.role === 'member') fail('denied', 'Tu cuenta no tiene acceso al panel. Conecta Aster con un código o con tu cuenta de empresa.', 'Your account has no access to the dashboard. Connect Aster with a code or your company account.');
    if (user.status === 'disabled') fail('denied', 'Esta cuenta está desactivada. Habla con quien administra el Hub.', 'This account is deactivated. Talk to whoever manages the Hub.');
  }

  // MARK: short-lived steps between two requests

  function startFlow(kind, data, lifetime = 5 * MINUTE, browser = null) {
    const token = newToken('flow');
    db.run('INSERT INTO flows(hash, kind, browser, data, expires) VALUES(?, ?, ?, ?, ?)', hashToken(token), kind, browser, JSON.stringify(data), now() + lifetime);
    return token;
  }
  function takeFlow(kind, token) {
    const row = db.get('DELETE FROM flows WHERE hash = ? AND kind = ? RETURNING *', hashToken(token), kind);
    return row && row.expires > now() ? { ...row, data: JSON.parse(row.data) } : null;
  }

  /** The second step: a code from the app or one of the recovery codes. */
  function secondFactor(user, code) {
    const digits = code.replace(/\s/g, '');
    const step = user.totp && checkTOTP(vault.open(user.totp, `totp:${user.id}`), digits, now(), user.totp_step);
    if (step) { db.run('UPDATE users SET totp_step = ? WHERE id = ?', step, user.id); return 'code'; }
    const used = db.run('DELETE FROM recovery_codes WHERE user = ? AND hash = ?', user.id, secrets.hashCode(plainCode(code)));
    return used.changes ? 'recovery' : null;
  }
  function newRecoveryCodes(user) {
    const codes = Array.from({ length: 10 }, randomCode);
    db.run('DELETE FROM recovery_codes WHERE user = ?', user);
    for (const code of codes) db.run('INSERT INTO recovery_codes(user, hash) VALUES(?, ?)', user, secrets.hashCode(plainCode(code)));
    return codes;
  }

  return {
    cookie, startFlow, takeFlow, openSession, requireDashboard,

    // MARK: devices

    device(token) {
      const row = db.get('SELECT d.id AS device_id, d.name AS device_name, d.seen AS device_seen, u.* FROM tokens t JOIN devices d ON d.id = t.device JOIN users u ON u.id = d.user WHERE t.hash = ? AND t.expires > ?', hashToken(token), now());
      if (!row || row.status !== 'active') return null;
      if (now() - (row.device_seen ?? 0) > 300_000) db.run('UPDATE devices SET seen = ? WHERE id = ?', now(), row.device_id);
      directory.touch(row);
      return { user: row, device: { id: row.device_id, name: row.device_name } };
    },
    /** A code to connect one more device, for the person to type or open. */
    enrollmentCode(user, { lifetime = settings.all.inviteHours * HOUR, challenge, sso = false } = {}) {
      return createLink('enroll', user, { code: sso ? newToken('sso') : randomCode(), lifetime, challenge });
    },
    enroll({ code, verifier, device }, ip) {
      throttle.check(`enroll:${ip}`);
      const link = readLink('enroll', code), user = link && directory.user(link.user);
      if (!link || user.status === 'disabled' || (link.challenge && link.challenge !== challengeOf(verifier ?? ''))) {
        throttle.failed(`enroll:${ip}`, 10);
        fail('unauthorized', 'El código no es válido o ha caducado. Pide uno nuevo a quien administra el Hub.', 'The code is not valid or has expired. Ask whoever manages the Hub for a new one.');
      }
      const id = randomUUID(), token = newToken('ahd'), expires = now() + settings.all.deviceTokenDays * DAY;
      db.tx(() => {
        db.run('DELETE FROM links WHERE hash = ?', link.hash);
        db.run('INSERT INTO devices(id, user, name, platform, app_version, created, seen) VALUES(?, ?, ?, ?, ?, ?, ?)', id, user.id, device.name, device.platform, device.app_version, now(), now());
        db.run('INSERT INTO tokens(hash, device, expires) VALUES(?, ?, ?)', hashToken(token), id, expires);
        db.run("UPDATE users SET status = 'active', seen = ? WHERE id = ?", now(), user.id);
        audit.record({ action: 'device.enroll', user: user.id, device: id, target: device.name, detail: { platform: device.platform, version: device.app_version } });
      });
      return { token, expires: iso(expires), user, device: id };
    },
    refresh({ token, device, user }) {
      const next = newToken('ahd'), expires = now() + settings.all.deviceTokenDays * DAY;
      db.tx(() => {
        // Five minutes for requests already on their way, and for an app that never got this answer.
        db.run('UPDATE tokens SET expires = MIN(expires, ?) WHERE hash = ?', now() + 5 * MINUTE, hashToken(token));
        db.run('DELETE FROM tokens WHERE device = ? AND hash <> ? AND expires > ?', device.id, hashToken(token), now() + 5 * MINUTE);
        db.run('INSERT INTO tokens(hash, device, expires) VALUES(?, ?, ?)', hashToken(next), device.id, expires);
        audit.record({ action: 'device.refresh', user: user.id, device: device.id, target: device.name });
      });
      return { token: next, expires: iso(expires) };
    },
    devices: user => db.all('SELECT id, name, platform, app_version, created, seen FROM devices WHERE user = ? ORDER BY seen DESC', user).map(row => ({ ...row, created: iso(row.created), seen: iso(row.seen) })),
    removeDevice(id, actor, by = 'user') {
      const row = db.get('SELECT d.*, u.email, u.role FROM devices d JOIN users u ON u.id = d.user WHERE d.id = ?', id);
      if (!row) throw notFound('Ese equipo ya no está conectado.', 'That device is no longer connected.');
      if (row.user !== actor.id) directory.mayManage(actor, row.role);
      db.tx(() => {
        db.run('DELETE FROM devices WHERE id = ?', id);
        audit.record({ action: by === 'device' ? 'device.signout' : 'device.revoke', user: actor.id, device: id, target: row.name, detail: { owner: row.email } });
      });
    },

    // MARK: dashboard

    session(token) {
      if (!token) return null;
      const row = db.get('SELECT * FROM sessions WHERE hash = ? AND expires > ? AND created > ?', hashToken(token), now(), now() - LONGEST_SESSION);
      const user = row && directory.user(row.user);
      if (!user || user.status !== 'active' || user.role === 'member') return null;
      if (now() - row.seen > MINUTE) db.run('UPDATE sessions SET seen = ?, expires = ? WHERE hash = ?', now(), now() + settings.all.sessionHours * HOUR, row.hash);
      return { ...row, user };
    },
    validCSRF: (session, header) => typeof header === 'string' && sameText(header, session.csrf),
    closeSession(ctx) {
      db.run('DELETE FROM sessions WHERE hash = ?', ctx.session.hash);
      ctx.cookie(`${cookie}=; ${attributes}; Max-Age=0`);
    },
    sessions: ctx => db.all('SELECT id, created, seen, method, agent, hash FROM sessions WHERE user = ? AND expires > ? ORDER BY seen DESC', ctx.user.id, now())
      .map(({ hash, ...row }) => ({ ...row, created: iso(row.created), seen: iso(row.seen), current: hash === ctx.session.hash })),
    removeSession(ctx, id) {
      if (!db.run('DELETE FROM sessions WHERE id = ? AND user = ?', id, ctx.user.id).changes) throw notFound('Esa sesión ya estaba cerrada.', 'That session was already closed.');
    },

    async login(ctx, { email, password }) {
      // Per account and address, plus a wider limit per account so changing address does not help.
      const near = `login:${email.toLowerCase()}:${ctx.ip}`, wide = `login:${email.toLowerCase()}`;
      throttle.check(near, wide);
      const user = directory.byEmail(email);
      const right = await checkPassword(password, user?.password);
      if (!right || user.status === 'disabled') {
        throttle.failed(near); throttle.failed(wide, 25);
        audit.record({ action: 'session.refused', actor: 'hub', user: user?.id, target: user ? user.email : 'unknown', outcome: 'refused', detail: { step: 'password', address: ctx.ip } });
        throw wrongLogin();
      }
      throttle.clear(near);
      requireDashboard(user);
      return { next: 'code', ticket: startFlow('code', { user: user.id }) };
    },
    loginCode(ctx, { ticket, code }) {
      const flow = takeFlow('code', ticket);
      if (!flow) throw new HubError('unauthorized', 'Ha pasado demasiado tiempo. Escribe otra vez tu contraseña.', 'Too much time has passed. Write your password again.');
      const user = directory.required(flow.data.user), key = `code:${user.id}`;
      throttle.check(key);
      const method = secondFactor(user, code);
      if (!method) {
        throttle.failed(key);
        audit.record({ action: 'session.refused', actor: 'hub', user: user.id, target: user.email, outcome: 'refused', detail: { step: 'code', address: ctx.ip } });
        throw new HubError('unauthorized', 'Ese código no es correcto. Escribe tu contraseña y prueba con el siguiente.', 'That code is not right. Write your password and try the next one.');
      }
      throttle.clear(key, `login:${user.email.toLowerCase()}`);
      requireDashboard(user);
      return openSession(ctx, user, method === 'recovery' ? 'password+recovery' : 'password+code');
    },

    /** A one-time link to set or reset the password and the second step. */
    accountLink(user, actor) {
      directory.mayManage(actor, user.role);
      if (user.role === 'member') throw invalid('Esta persona no tiene acceso al panel.', 'This person has no access to the dashboard.');
      return this.newAccountLink(user, actor);
    },
    newAccountLink(user, actor) {
      const token = newToken('web');
      db.tx(() => {
        db.run("DELETE FROM links WHERE user = ? AND kind = 'web'", user.id);
        createLink('web', user.id, { code: token, lifetime: 24 * HOUR });
        audit.record({ action: 'access.link', actor: actor ? 'user' : 'hub', user: actor?.id, target: user.email });
      });
      // After '#', so it never reaches a server log or a Referer header.
      return { url: `${config.origin}/#/bienvenida/${token}`, expires: iso(now() + 24 * HOUR) };
    },
    readAccountLink(token) {
      const link = readLink('web', token);
      if (!link) throw badLink();
      const user = directory.required(link.user), context = `link:${link.hash}`;
      const secret = link.totp ? vault.open(link.totp, context) : newTOTPSecret();
      if (!link.totp) db.run('UPDATE links SET totp = ? WHERE hash = ?', vault.seal(secret, context), link.hash);
      return { link, user, secret, view: { name: user.name, email: user.email, secret, uri: totpURI(secret, user.email, settings.all.name ? `Aster Hub (${settings.all.name})` : 'Aster Hub') } };
    },
    async finishAccountLink(ctx, { token, password, code }) {
      const { user, secret } = this.readAccountLink(token);
      requireDashboard(user);
      requireStrong(password, user);
      const key = `code:${user.id}`;
      throttle.check(key);
      const step = checkTOTP(secret, code.replace(/\s/g, ''), now());
      if (!step) { throttle.failed(key); throw invalid('El código de la app no es correcto. Comprueba la hora del teléfono y prueba con el siguiente.', 'The code from the app is not right. Check the time on your phone and try the next one.'); }
      const hash = await hashPassword(password);
      const codes = db.tx(() => {
        // Checked again because hashing takes a while and the link is for one use only.
        if (!db.run("DELETE FROM links WHERE hash = ? AND kind = 'web'", secrets.hashCode(plainCode(token))).changes) throw badLink();
        db.run('UPDATE users SET password = ?, totp = ?, totp_step = ? WHERE id = ?', hash, vault.seal(secret, `totp:${user.id}`), step, user.id);
        db.run('DELETE FROM sessions WHERE user = ?', user.id);
        db.run('DELETE FROM passkeys WHERE user = ?', user.id);
        audit.record({ action: 'access.reset', user: user.id, target: user.email, detail: { address: ctx.ip } });
        return newRecoveryCodes(user.id);
      });
      throttle.clear(key);
      return { ...openSession(ctx, user, 'link'), recovery_codes: codes };
    },
    async changePassword(ctx, { current, password }) {
      const user = ctx.user, key = `password:${user.id}`;
      throttle.check(key);
      if (!await checkPassword(current, user.password)) { throttle.failed(key); throw invalid('current: la contraseña actual no es correcta.', 'current: the current password is not right.'); }
      requireStrong(password, user);
      const hash = await hashPassword(password);
      db.tx(() => {
        db.run('UPDATE users SET password = ? WHERE id = ?', hash, user.id);
        db.run('DELETE FROM sessions WHERE user = ? AND hash <> ?', user.id, ctx.session.hash);
        audit.record({ action: 'access.password', user: user.id, target: user.email });
      });
    },

    // MARK: passkeys

    passkeys: user => db.all('SELECT id, name, created, used FROM passkeys WHERE user = ? ORDER BY created', user).map(row => ({ ...row, created: iso(row.created), used: iso(row.used) })),
    beginPasskey(user) {
      const challenge = randomBytes(32).toString('base64url');
      return { ticket: startFlow('passkey-new', { user: user.id, challenge }), challenge, user: { id: Buffer.from(user.id).toString('base64url'), name: user.email, displayName: user.name }, exclude: db.all('SELECT id FROM passkeys WHERE user = ?', user.id).map(row => row.id) };
    },
    addPasskey(user, { ticket, name, id, ...response }) {
      const flow = takeFlow('passkey-new', ticket);
      if (flow?.data.user !== user.id) throw badLink();
      const key = readNewPasskey(response, { challenge: flow.data.challenge, origin: config.origin });
      if (db.get('SELECT 1 AS found FROM passkeys WHERE id = ?', id)) throw invalid('Esa llave ya está guardada.', 'That passkey is already saved.');
      db.tx(() => {
        db.run('INSERT INTO passkeys(id, user, name, public_key, algorithm, counter, created) VALUES(?, ?, ?, ?, ?, ?, ?)', id, user.id, name, key.publicKey, key.algorithm, key.counter, now());
        audit.record({ action: 'access.passkey_add', user: user.id, target: name });
      });
    },
    removePasskey(user, id) {
      db.tx(() => {
        const row = db.get('DELETE FROM passkeys WHERE id = ? AND user = ? RETURNING name', id, user.id);
        if (!row) throw notFound('Esa llave ya no existe.', 'That passkey no longer exists.');
        audit.record({ action: 'access.passkey_remove', user: user.id, target: row.name });
      });
    },
    beginPasskeyLogin() {
      const challenge = randomBytes(32).toString('base64url');
      return { ticket: startFlow('passkey', { challenge }), challenge };
    },
    loginPasskey(ctx, { ticket, id, ...response }) {
      const flow = takeFlow('passkey', ticket), stored = db.get('SELECT * FROM passkeys WHERE id = ?', id);
      if (!flow || !stored) throw new HubError('unauthorized', 'Esa llave no está registrada en este Hub. Entra con tu contraseña.', 'That passkey is not registered in this Hub. Sign in with your password.');
      const counter = checkPasskey(response, stored, { challenge: flow.data.challenge, origin: config.origin });
      const user = directory.required(stored.user);
      requireDashboard(user);
      db.run('UPDATE passkeys SET counter = ?, used = ? WHERE id = ?', counter, now(), id);
      return openSession(ctx, user, 'passkey');
    },

    sweep() {
      for (const table of ['links', 'tokens', 'sessions', 'flows']) db.run(`DELETE FROM ${table} WHERE expires < ?`, now());
      throttle.sweep();
    },
  };
}
