import { randomBytes, scrypt, timingSafeEqual } from 'node:crypto';
import { invalid } from '../core/errors.mjs';

const COST = { N: 2 ** 16, r: 8, p: 2, maxmem: 128 * 1024 * 1024 };
const derive = (password, salt, { N, r, p }) => new Promise((resolve, reject) =>
  scrypt(password.normalize('NFKC'), salt, 32, { N, r, p, maxmem: COST.maxmem }, (error, key) => error ? reject(error) : resolve(key)));

// Each check takes 64 MB, so only two run at a time and the rest wait their turn.
let running = 0;
const waiting = [];
async function turn(work) {
  if (running >= 2) await new Promise(resolve => waiting.push(resolve)); else running++;
  try { return await work(); } finally { const next = waiting.shift(); if (next) next(); else running--; }
}

export async function hashPassword(password) {
  const salt = randomBytes(16);
  const key = await turn(() => derive(password, salt, COST));
  return `scrypt.${COST.N}.${COST.r}.${COST.p}.${salt.toString('base64url')}.${key.toString('base64url')}`;
}
const DECOY = `scrypt.${COST.N}.${COST.r}.${COST.p}.${randomBytes(16).toString('base64url')}.${randomBytes(32).toString('base64url')}`;
/** Takes the same time when the account does not exist, so the answer does not reveal who has one. */
export async function checkPassword(password, stored) {
  const [, N, r, p, salt, key] = (stored ?? DECOY).split('.');
  const found = await turn(() => derive(password, Buffer.from(salt, 'base64url'), { N: Number(N), r: Number(r), p: Number(p) }));
  return timingSafeEqual(found, Buffer.from(key, 'base64url')) && Boolean(stored);
}

export function requireStrong(password, { email = '', name = '' } = {}) {
  if (password.length < 12) throw invalid('La contraseña necesita al menos 12 caracteres.', 'The password needs at least 12 characters.');
  if (password.length > 256) throw invalid('La contraseña admite como mucho 256 caracteres.', 'The password accepts at most 256 characters.');
  const plain = password.toLowerCase(), words = [email.split('@')[0], ...name.split(/\s+/)].map(word => word.toLowerCase()).filter(word => word.length >= 4);
  if (new Set(plain).size < 5 || /^(?:1234567890|qwerty|password|contraseña)/.test(plain) || words.some(word => plain.includes(word))) {
    throw invalid('Esa contraseña es fácil de adivinar. Usa varias palabras sin relación, y sin tu nombre.', 'That password is easy to guess. Use several unrelated words, without your name.');
  }
}
