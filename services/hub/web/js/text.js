import { english } from './english.js';

const stored = (() => { try { return localStorage.getItem('aster-language'); } catch { return null; } })();
export const language = stored === 'en' || stored === 'es' ? stored : 'es';
document.documentElement.lang = language;

export function setLanguage(next) {
  try { localStorage.setItem('aster-language', next); } catch { /* Private windows: it lasts until reloading. */ }
  location.reload();
}
/** Spanish is the source text and the key; `%@` marks where values go, in order. */
export function t(text, ...values) {
  let index = 0;
  return (language === 'en' ? english[text] ?? text : text).replace(/%@/g, () => String(values[index++] ?? ''));
}

const locale = language === 'en' ? 'en-GB' : 'es-ES';
const figures = language === 'en' ? 'en-US' : 'es-ES';
export const number = value => new Intl.NumberFormat(figures).format(value);
export const compact = value => new Intl.NumberFormat(figures, { notation: 'compact', maximumFractionDigits: 1 }).format(value);
/** Small amounts keep the digits that make them different from zero. */
export function dollars(value) {
  if (value === null || value === undefined) return t('Desconocido');
  const text = new Intl.NumberFormat(figures, { minimumFractionDigits: 2, maximumFractionDigits: value !== 0 && Math.abs(value) < 0.1 ? 4 : 2 }).format(value);
  return language === 'en' ? `$${text}` : `${text} $`;
}
export const percent = value => new Intl.NumberFormat(figures, { style: 'percent', maximumFractionDigits: 0 }).format(value);
export const when = value => value ? new Intl.DateTimeFormat(locale, { dateStyle: 'medium', timeStyle: 'short' }).format(new Date(value)) : '—';
export const day = value => new Intl.DateTimeFormat(locale, { day: 'numeric', month: 'short', timeZone: 'UTC' }).format(new Date(`${value}T00:00:00Z`));
export const date = value => new Intl.DateTimeFormat(locale, { dateStyle: 'long', timeZone: 'UTC' }).format(new Date(value));
export function ago(value) {
  if (!value) return t('Nunca');
  const seconds = (Date.parse(value) - Date.now()) / 1000, format = new Intl.RelativeTimeFormat(locale, { numeric: 'auto' });
  for (const [unit, size] of [['day', 86_400], ['hour', 3600], ['minute', 60]]) if (Math.abs(seconds) >= size) return Math.abs(seconds) > 30 * 86_400 ? when(value) : format.format(Math.round(seconds / size), unit);
  return t('Ahora');
}
