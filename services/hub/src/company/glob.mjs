// Patterns where `*` stands for any run of characters. The same rules as AsterPolicy's Glob, so the
// Hub and the Mac always agree on what a list allows.

const FRESH = '\uffff'; // "Some character nobody wrote": only a star can match it.
export const clean = text => text.trim().toLowerCase().replace(/\*+/g, '*');

/** Greedy matching with one backtrack point: O(pattern × text) at worst. */
export function matches(pattern, text) {
  let p = 0, t = 0, star = -1, mark = 0;
  while (t < text.length) {
    if (pattern[p] === '*') { star = p++; mark = t; }
    else if (p < pattern.length && pattern[p] === text[t]) { p++; t++; }
    else if (star >= 0) { p = star + 1; t = ++mark; }
    else return false;
  }
  while (pattern[p] === '*') p++;
  return p === pattern.length;
}
export const matchesAny = (patterns, text) => patterns.some(pattern => matches(pattern, text));
const covers = (a, b) => matches(a, b.replaceAll('*', FRESH));

/** Drops the patterns another one already covers. */
export function minimal(patterns) {
  const kept = [];
  for (const pattern of new Set(patterns)) {
    if (kept.some(other => covers(other, pattern))) continue;
    kept.splice(0, kept.length, ...kept.filter(other => !covers(pattern, other)), pattern);
  }
  return kept.sort();
}
/** The patterns that together match exactly what both match. Running out of budget only makes them stricter. */
function meet(a, b, budget) {
  if (covers(a, b)) return [b];
  if (covers(b, a)) return [a];
  const found = new Set();
  (function walk(i, j, prefix) {
    if (budget.left-- <= 0) return;
    const x = a[i], y = b[j];
    if (x === '*' && y === '*') { walk(i + 1, j, `${prefix}*`); walk(i, j + 1, `${prefix}*`); }
    else if (x === '*') { walk(i + 1, j, prefix); if (y !== undefined) walk(i, j + 1, prefix + y); }
    else if (y === '*') { walk(i, j + 1, prefix); if (x !== undefined) walk(i + 1, j, prefix + x); }
    else if (x === undefined && y === undefined) found.add(clean(prefix));
    else if (x !== undefined && x === y) walk(i + 1, j + 1, prefix + x);
  })(0, 0, '');
  return [...found];
}
export function intersection(a, b) {
  const budget = { left: 20_000 };
  return minimal(a.flatMap(x => b.flatMap(y => meet(x, y, budget))));
}

/** `empresa.com` also means its subdomains; `=empresa.com` only itself; with `*`, as written. */
export function hostPatterns(text) {
  let host = text.trim().toLowerCase().replace(/^[a-z][a-z0-9+.-]*:\/\//, '').split(/[/?#]/)[0];
  const exact = host.startsWith('=');
  host = host.replace(/^=/, '').replace(/^\.+|\.+$/g, '');
  if (!host.startsWith('[') && host.split(':').length === 2) host = host.split(':')[0];
  if (!host) return [];
  if (/[^\x00-\x7f]/.test(host) && !host.includes('*')) try { host = new URL(`http://${host}`).hostname; } catch { /* Kept as written: it matches nothing. */ }
  return exact || host.includes('*') ? [clean(host)] : [host, `*.${host}`];
}
export const hosts = list => minimal(list.flatMap(hostPatterns));
/** Back to the way an administrator writes them. */
export function hostTexts(patterns) {
  return patterns.flatMap(pattern => {
    if (pattern.startsWith('*.') && !pattern.slice(2).includes('*') && patterns.includes(pattern.slice(2))) return [];
    if (pattern.includes('*')) return [pattern];
    return [patterns.some(other => covers(other, `*.${pattern}`)) ? pattern : `=${pattern}`];
  }).sort();
}
