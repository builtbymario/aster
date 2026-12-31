import { randomUUID } from 'node:crypto';
import http from 'node:http';
import { HubError, notFound } from '../core/errors.mjs';
import { reason } from '../core/log.mjs';
import { createAddressReader, parseJSON, readBody, readCookies } from './request.mjs';

const RANK = { member: 0, auditor: 1, admin: 2, owner: 3 };
export const hasRole = (user, role) => RANK[user.role] >= RANK[role];

/** Turns requests into route calls: identity, role, forged-request checks, body and errors in one place. */
export function createHTTP({ config, log, router, statics, identity, limiter, metrics }) {
  const addressOf = createAddressReader(config.trustedProxies);
  const active = new Set();

  function secure(response, id) {
    response.setHeader('X-Request-Id', id);
    response.setHeader('X-Content-Type-Options', 'nosniff');
    response.setHeader('Referrer-Policy', 'no-referrer');
    response.setHeader('Cross-Origin-Resource-Policy', 'same-origin');
    response.setHeader('Cross-Origin-Opener-Policy', 'same-origin');
    response.setHeader('Cache-Control', 'no-store');
    response.setHeader('Content-Security-Policy', "default-src 'none'; frame-ancestors 'none'");
    if (config.secure) response.setHeader('Strict-Transport-Security', 'max-age=31536000; includeSubDomains');
  }

  /** Requests without a valid credential share a small allowance per address, so guessing is slow. */
  function slowDown(ip, perMinute) {
    const wait = limiter.take(`ip:${ip}`, perMinute, perMinute);
    if (wait) throw new HubError('rate_limited', 'Demasiados intentos. Espera un momento y prueba otra vez.', 'Too many attempts. Wait a moment and try again.', { retryAfter: wait });
  }

  function sameOrigin(ctx) {
    const site = ctx.request.headers['sec-fetch-site'], origin = ctx.request.headers.origin;
    if ((origin && origin !== config.origin) || (site && !['same-origin', 'none'].includes(site))) {
      throw new HubError('denied', 'La petición viene de otro sitio y se ha rechazado.', 'The request comes from another site and was refused.');
    }
  }

  function authorize(ctx) {
    const { route, request } = ctx;
    const unsafe = !['GET', 'HEAD'].includes(request.method);
    if (route.access === 'public') {
      if (!route.unlimited) slowDown(ctx.ip, 60);
      if (unsafe && route.path.startsWith('/admin/')) sameOrigin(ctx);
      return;
    }
    if (route.access === 'device') {
      const header = request.headers.authorization;
      const token = header?.startsWith('Bearer ') ? header.slice(7) : request.headers['x-api-key'];
      const found = token && identity.device(token);
      if (!found) {
        slowDown(ctx.ip, 60);
        throw new HubError('unauthorized', 'Este equipo no está conectado al Hub. Vuelve a conectarlo con un código nuevo.', 'This device is not connected to the Hub. Connect it again with a new code.');
      }
      ctx.user = found.user; ctx.device = found.device; ctx.token = token;
      return;
    }
    const session = identity.session(ctx.cookies[identity.cookie]);
    if (!session) { slowDown(ctx.ip, 120); throw new HubError('unauthorized', 'La sesión ha caducado. Entra otra vez.', 'The session has expired. Sign in again.'); }
    ctx.user = session.user; ctx.session = session;
    if (unsafe) {
      sameOrigin(ctx);
      if (!identity.validCSRF(session, request.headers['x-aster-csrf'])) throw new HubError('denied', 'Falta la comprobación de seguridad. Recarga la página.', 'The security check is missing. Reload the page.');
    }
    if (!hasRole(ctx.user, route.role ?? 'auditor')) throw new HubError('denied', 'Tu función no permite hacer esto.', 'Your role does not allow this.');
  }

  function sendError(ctx, error) {
    const { response } = ctx;
    let known = error;
    if (!(error instanceof HubError)) {
      if (ctx.request.destroyed && !ctx.request.complete) return response.destroy();
      log.error('Unexpected error', { id: ctx.id, route: ctx.route?.path, ...reason(error), stack: error?.stack?.split('\n').slice(1, 4).map(line => line.trim()) });
      known = new HubError('internal_error', `Algo ha fallado en el Hub. Referencia: ${ctx.id}.`, `Something failed in the Hub. Reference: ${ctx.id}.`);
    }
    ctx.failure = known.code;
    if (response.headersSent) return response.destroy();
    const body = known.body(ctx.language);
    if (ctx.route?.compatible) { body.type = 'error'; body.error.type = known.code; }
    if (known.retryAfter !== undefined) response.setHeader('Retry-After', String(Math.max(1, Math.ceil(known.retryAfter))));
    // Official SDKs retry 429 and 5xx on their own; an exhausted budget will not get better by insisting.
    if (['budget_exceeded', 'blocked_by_policy'].includes(known.code)) response.setHeader('X-Should-Retry', 'false');
    if (!ctx.request.complete) response.setHeader('Connection', 'close');
    ctx.json(known.status, body);
  }

  async function handle(request, response) {
    const started = performance.now(), id = randomUUID();
    secure(response, id);
    const [path, search = ''] = request.url.split(/\?(.*)/s);
    const ctx = {
      id, request, response, path, ip: addressOf(request), query: new URLSearchParams(search), params: {}, route: null, user: null, device: null, session: null, failure: null,
      cookies: readCookies(request), language: /^en\b/i.test(request.headers['accept-language'] ?? '') ? 'en' : 'es',
      json(status, value) {
        const text = JSON.stringify(value);
        response.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8', 'Content-Length': Buffer.byteLength(text) }).end(text);
      },
      cookie(text) { response.appendHeader('Set-Cookie', text); },
      redirect(location) { response.writeHead(302, { Location: location }).end(); },
    };
    active.add(ctx);
    response.on('close', () => {
      active.delete(ctx);
      const route = ctx.route?.path ?? (path.startsWith('/v1/') || path.startsWith('/admin/') ? 'unknown' : 'static'), ms = Math.round(performance.now() - started);
      metrics.request(route, request.method, response.statusCode, ms);
      if (route === 'static' || route === '/healthz' || route === '/readyz' || route === '/metrics') return;
      log.info('request', { id, method: request.method, route, status: response.statusCode, ms, ...(ctx.user && { user: ctx.user.id }), ...(ctx.failure && { code: ctx.failure }) });
    });
    try {
      const { route, params, allowed } = router.match(request.method, path);
      if (!route) {
        if (statics(request, response, path)) return;
        if (allowed.length) { response.setHeader('Allow', allowed.join(', ')); throw new HubError('unsupported', 'Esa dirección no admite este método.', 'That address does not accept this method.', { status: 405 }); }
        throw notFound('Esa dirección no existe en el Hub.', 'That address does not exist in the Hub.');
      }
      ctx.route = route; ctx.params = params;
      authorize(ctx);
      if (route.limit !== undefined || route.body) {
        ctx.bytes = await readBody(request, route.limit ?? 256 * 1024);
        const value = parseJSON(request, ctx.bytes);
        ctx.body = route.body ? route.body(value) : value;
      }
      const result = await route.handler(ctx);
      if (result !== undefined && !response.headersSent) ctx.json(200, result);
    } catch (error) { sendError(ctx, error); }
  }

  const server = http.createServer({ requestTimeout: 120_000, headersTimeout: 15_000, keepAliveTimeout: 65_000, maxHeaderSize: 16 * 1024 }, handle);
  server.on('clientError', (error, socket) => { if (socket.writable) socket.end('HTTP/1.1 400 Bad Request\r\nConnection: close\r\nContent-Length: 0\r\n\r\n'); });
  return {
    server, active,
    listen: () => new Promise((resolve, reject) => server.once('error', reject).listen(config.port, config.host, () => { server.off('error', reject); resolve(server.address()); })),
    /** Stops accepting, lets answers in progress finish, and cuts what is left after the deadline. */
    async close(deadline) {
      const closed = new Promise(resolve => server.close(resolve));
      server.closeIdleConnections();
      const timer = setTimeout(() => server.closeAllConnections(), deadline);
      await closed;
      clearTimeout(timer);
    },
  };
}
