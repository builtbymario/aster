import { post } from './api.js';

const bytes = text => Uint8Array.from(atob(text.replaceAll('-', '+').replaceAll('_', '/')), letter => letter.charCodeAt(0));
const text = buffer => btoa(String.fromCharCode(...new Uint8Array(buffer))).replaceAll('+', '-').replaceAll('/', '_').replaceAll('=', '');
export const available = () => Boolean(window.PublicKeyCredential && window.isSecureContext);
/** Closing the system's own window is not an error. */
const cancelled = error => { if (['NotAllowedError', 'AbortError'].includes(error.name)) return null; throw error; };

export async function createPasskey(name) {
  const start = await post('/account/passkeys/start', {});
  const made = await navigator.credentials.create({ publicKey: {
    challenge: bytes(start.challenge), rp: { id: start.host, name: `Aster Hub · ${start.organization}` }, user: { ...start.user, id: bytes(start.user.id) }, pubKeyCredParams: [-7, -8, -257].map(alg => ({ type: 'public-key', alg })),
    authenticatorSelection: { residentKey: 'required', userVerification: 'required' }, excludeCredentials: start.exclude.map(id => ({ type: 'public-key', id: bytes(id) })), attestation: 'none',
  } }).catch(cancelled);
  if (!made) return false;
  const { response } = made;
  await post('/account/passkeys', { ticket: start.ticket, name, id: text(made.rawId), clientData: text(response.clientDataJSON), authenticatorData: text(response.getAuthenticatorData()), publicKey: text(response.getPublicKey()), algorithm: response.getPublicKeyAlgorithm() });
  return true;
}
/** @returns {Promise<object|null>} The session, or null when the person closed the window. */
export async function usePasskey() {
  const start = await post('/login/passkey/start', {});
  const found = await navigator.credentials.get({ publicKey: { challenge: bytes(start.challenge), rpId: start.host, userVerification: 'required' } }).catch(cancelled);
  if (!found) return null;
  return post('/login/passkey', { ticket: start.ticket, id: text(found.rawId), clientData: text(found.response.clientDataJSON), authenticatorData: text(found.response.authenticatorData), signature: text(found.response.signature) });
}
