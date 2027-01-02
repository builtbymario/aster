import { createHash, createPublicKey, verify } from 'node:crypto';
import { HubError } from '../core/errors.mjs';

// WebAuthn without attestation: the browser hands over the public key when it is created, inside a
// session that already proved who the person is; afterwards only signatures matter.

const refuse = () => new HubError('unauthorized', 'No se ha podido comprobar la llave de acceso. Prueba otra vez.', 'The passkey could not be checked. Try again.');
const ALGORITHMS = { '-7': 'ES256', '-257': 'RS256', '-8': 'EdDSA' };

function checkClient(clientData, type, challenge, origin) {
  let client;
  try { client = JSON.parse(Buffer.from(clientData, 'base64url').toString('utf8')); } catch { throw refuse(); }
  if (client.type !== type || client.challenge !== challenge || client.origin !== origin || client.crossOrigin === true) throw refuse();
}
/** The site and the flags for "someone is there" and "it is them" must be right. */
function checkAuthenticator(data, host) {
  if (data.length < 37 || !data.subarray(0, 32).equals(createHash('sha256').update(host).digest())) throw refuse();
  if ((data[32] & 0b101) !== 0b101) throw refuse();
  return data.readUInt32BE(33);
}

/** @returns {{algorithm: number, publicKey: string, counter: number}} */
export function readNewPasskey({ clientData, authenticatorData, publicKey, algorithm }, { challenge, origin }) {
  checkClient(clientData, 'webauthn.create', challenge, origin);
  const counter = checkAuthenticator(Buffer.from(authenticatorData, 'base64url'), new URL(origin).hostname);
  if (!ALGORITHMS[algorithm]) throw refuse();
  try { createPublicKey({ key: Buffer.from(publicKey, 'base64url'), format: 'der', type: 'spki' }); } catch { throw refuse(); }
  return { algorithm, publicKey, counter };
}

/** @returns {number} The new signature counter. */
export function checkPasskey({ clientData, authenticatorData, signature }, stored, { challenge, origin }) {
  checkClient(clientData, 'webauthn.get', challenge, origin);
  const data = Buffer.from(authenticatorData, 'base64url');
  const counter = checkAuthenticator(data, new URL(origin).hostname);
  const signed = Buffer.concat([data, createHash('sha256').update(Buffer.from(clientData, 'base64url')).digest()]);
  const key = createPublicKey({ key: Buffer.from(stored.public_key, 'base64url'), format: 'der', type: 'spki' });
  if (!verify(stored.algorithm === -8 ? null : 'sha256', signed, key, Buffer.from(signature, 'base64url'))) throw refuse();
  // A counter that does not advance means the key was copied. Many authenticators always report 0.
  if (stored.counter > 0 && counter <= stored.counter) throw refuse();
  return counter;
}
