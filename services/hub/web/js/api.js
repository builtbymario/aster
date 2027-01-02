import { language, t } from './text.js';

let csrf = null, onSignedOut = () => {};
export const setCSRF = value => { csrf = value; };
export const whenSignedOut = work => { onSignedOut = work; };

export class APIError extends Error {
  constructor(message, code, status) { super(message); Object.assign(this, { code, status }); }
}
/** One request to the Hub. Failures always carry a message for the person. */
export async function api(method, path, body) {
  let response;
  try {
    response = await fetch(`/admin/v1${path}`, { method, headers: { 'Accept-Language': language, ...(csrf && { 'X-Aster-CSRF': csrf }), ...(body !== undefined && { 'Content-Type': 'application/json' }) }, body: body === undefined ? undefined : JSON.stringify(body) });
  } catch { throw new APIError(t('No hay conexión con el Hub. Comprueba la red y prueba otra vez.'), 'network', 0); }
  const value = await response.json().catch(() => null);
  if (response.ok) return value;
  if (response.status === 401 && csrf) { csrf = null; onSignedOut(); }
  throw new APIError(value?.error?.message ?? t('El Hub no ha podido responder. Prueba otra vez.'), value?.error?.code ?? 'server', response.status);
}
export const get = path => api('GET', path);
export const post = (path, body = undefined) => api('POST', path, body);
/** Query text without the empty values. */
export const query = values => { const text = new URLSearchParams(Object.entries(values).filter(([, value]) => value !== undefined && value !== null && value !== '')).toString(); return text && `?${text}`; };
