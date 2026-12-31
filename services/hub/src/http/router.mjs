/**
 * @typedef {object} Route
 * @property {string} method
 * @property {string} path Segments starting with ':' are parameters.
 * @property {'public'|'device'|'session'} access
 * @property {'auditor'|'admin'|'owner'} [role] Least role for a session route.
 * @property {(value: unknown, path?: string) => any} [body]
 * @property {number} [limit] Largest body in bytes.
 * @property {boolean} [unlimited] A public route without the allowance per address (health checks).
 * @property {boolean} [compatible] Errors in the shape OpenAI and Anthropic clients read.
 * @property {(ctx: object) => any} handler Returns a value for a JSON answer, or undefined when it answered by itself.
 */

export function createRouter() {
  /** @type {{route: Route, segments: string[]}[]} */
  const routes = [];
  return {
    routes,
    /** @param {Omit<Route, 'method'|'path'|'handler'>} options */
    add(method, path, options, handler) { routes.push({ route: { method, path, ...options, handler }, segments: path.split('/').slice(1) }); },
    /** @returns {{route: Route, params: Record<string, string>} | {allowed: string[]}} */
    match(method, path) {
      const parts = path.split('/').slice(1);
      const allowed = [];
      for (const { route, segments } of routes) {
        if (segments.length !== parts.length) continue;
        const params = {};
        const same = segments.every((segment, index) => {
          if (!segment.startsWith(':')) return segment === parts[index];
          try { params[segment.slice(1)] = decodeURIComponent(parts[index]); } catch { return false; }
          return parts[index] !== '';
        });
        if (!same) continue;
        if (route.method === method) return { route, params };
        allowed.push(route.method);
      }
      return { allowed };
    },
  };
}
