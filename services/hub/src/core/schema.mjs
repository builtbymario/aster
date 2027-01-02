import { invalid } from './errors.mjs';

// Small validators. Each one takes a value and its path and returns the clean value or throws an
// error that names the field.

const problem = (path, es, en) => { throw invalid(`${path || 'cuerpo'}: ${es}.`, `${path || 'body'}: ${en}.`); };

export const string = ({ min = 0, max = 500, pattern, hint, trim = true, lines = false } = {}) => (value, path) => {
  if (typeof value !== 'string') problem(path, 'debe ser texto', 'must be text');
  const clean = trim ? value.trim() : value;
  if (clean.length < min) problem(path, min === 1 ? 'no puede estar vacío' : `necesita al menos ${min} caracteres`, min === 1 ? 'cannot be empty' : `needs at least ${min} characters`);
  if (clean.length > max) problem(path, `admite como mucho ${max} caracteres`, `accepts at most ${max} characters`);
  // Control characters have no place in names and break logs and CSV files.
  if ((lines ? /[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/ : /[\u0000-\u001f\u007f]/).test(clean)) problem(path, 'contiene caracteres no válidos', 'contains invalid characters');
  if (pattern && !pattern.test(clean)) problem(path, hint?.[0] ?? 'no tiene el formato correcto', hint?.[1] ?? 'has the wrong format');
  return clean;
};
export const number = ({ min = -Infinity, max = Infinity, whole = false } = {}) => (value, path) => {
  if (typeof value !== 'number' || !Number.isFinite(value) || (whole && !Number.isInteger(value))) problem(path, whole ? 'debe ser un número entero' : 'debe ser un número', whole ? 'must be a whole number' : 'must be a number');
  if (value < min || value > max) problem(path, max === Infinity ? `debe ser ${min} o más` : `debe estar entre ${min} y ${max}`, max === Infinity ? `must be ${min} or more` : `must be between ${min} and ${max}`);
  return value;
};
export const boolean = () => (value, path) => typeof value === 'boolean' ? value : problem(path, 'debe ser verdadero o falso', 'must be true or false');
export const oneOf = (...values) => (value, path) => values.includes(value) ? value : problem(path, `debe ser uno de: ${values.join(', ')}`, `must be one of: ${values.join(', ')}`);
export const array = (item, { max = 500, min = 0 } = {}) => (value, path) => {
  if (!Array.isArray(value)) problem(path, 'debe ser una lista', 'must be a list');
  if (value.length > max) problem(path, `admite como mucho ${max} elementos`, `accepts at most ${max} items`);
  if (value.length < min) problem(path, `necesita al menos ${min}`, `needs at least ${min}`);
  return value.map((entry, index) => item(entry, `${path}[${index}]`));
};
export const optional = item => Object.assign((value, path) => value === undefined ? undefined : item(value, path), { optional: true });
export const nullable = item => Object.assign((value, path) => value === null || value === undefined ? value : item(value, path), { optional: item.optional });
export const date = () => (value, path) => {
  const ms = typeof value === 'string' && /^\d{4}-\d\d-\d\d(T|$)/.test(value) ? Date.parse(value) : NaN;
  return Number.isNaN(ms) ? problem(path, 'debe ser una fecha ISO 8601', 'must be an ISO 8601 date') : ms;
};
export const map = (item, { max = 200 } = {}) => (value, path) => {
  if (value === null || typeof value !== 'object' || Array.isArray(value)) problem(path, 'debe ser un objeto', 'must be an object');
  const entries = Object.entries(value);
  if (entries.length > max) problem(path, `admite como mucho ${max} elementos`, `accepts at most ${max} items`);
  return Object.fromEntries(entries.map(([key, entry]) => [key, item(entry, path ? `${path}.${key}` : key)]));
};
/** Unknown fields are refused, or dropped when `loose` (for apps newer than the Hub). */
export const object = (fields, { loose = false } = {}) => (value, path = '') => {
  if (value === null || typeof value !== 'object' || Array.isArray(value)) problem(path, 'debe ser un objeto', 'must be an object');
  const at = key => path ? `${path}.${key}` : key;
  if (!loose) for (const key of Object.keys(value)) if (!Object.hasOwn(fields, key)) problem(at(key), 'no es un campo conocido', 'is not a known field');
  const out = {};
  for (const [key, check] of Object.entries(fields)) {
    if (!Object.hasOwn(value, key)) { if (check.optional) continue; problem(at(key), 'falta', 'is missing'); }
    const clean = check(value[key], at(key));
    if (clean !== undefined) out[key] = clean;
  }
  return out;
};

export const email = () => string({ min: 3, max: 254, pattern: /^[^\s@<>"',;:\\()[\]]+@[^\s@<>"',;:\\()[\]]+\.[^\s@<>"',;:\\()[\]]+$/, hint: ['debe ser un correo válido', 'must be a valid email'] });
export const name = (max = 120) => string({ min: 1, max });
