/** ISO 8601 UTC without fractions: Swift's `.iso8601` decoder does not accept them. */
export const iso = ms => ms === null || ms === undefined ? null : `${new Date(ms).toISOString().slice(0, 19)}Z`;

const formatters = new Map();
function parts(ms, timeZone) {
  let formatter = formatters.get(timeZone);
  if (!formatter) {
    formatter = new Intl.DateTimeFormat('en-US', { timeZone, hourCycle: 'h23', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', second: '2-digit', weekday: 'short' });
    formatters.set(timeZone, formatter);
  }
  return Object.fromEntries(formatter.formatToParts(ms).map(part => [part.type, part.value]));
}
export const isTimeZone = name => { try { parts(0, name); return typeof name === 'string'; } catch { return false; } };
/** YYYY-MM-DD in the company's time zone. */
export const localDay = (ms, timeZone) => { const p = parts(ms, timeZone); return `${p.year}-${p.month}-${p.day}`; };
/** The instant when a local date and time happen; a time skipped by daylight saving moves forward. */
export function instant(year, month, day, hour, minute, timeZone) {
  const wanted = Date.UTC(year, month - 1, day, hour, minute);
  let guess = wanted;
  for (let pass = 0; pass < 3; pass++) {
    const p = parts(guess, timeZone);
    const shown = Date.UTC(p.year, p.month - 1, p.day, p.hour, p.minute);
    if (shown === wanted) break;
    guess += wanted - shown;
  }
  return guess;
}
export function nextMonth(ms, timeZone) {
  const [year, month] = localDay(ms, timeZone).split('-').map(Number);
  return month === 12 ? instant(year + 1, 1, 1, 0, 0, timeZone) : instant(year, month + 1, 1, 0, 0, timeZone);
}
/** The next time a fixed schedule fires, strictly after `after`. `weekdays`: 1 = Sunday … 7 = Saturday; empty is every day. */
export function nextSchedule({ hour, minute, weekdays, timeZone }, after) {
  const [year, month, day] = localDay(after, timeZone).split('-').map(Number);
  for (let offset = 0; offset < 9; offset++) {
    const date = new Date(Date.UTC(year, month - 1, day + offset));
    if (weekdays.length && !weekdays.includes(date.getUTCDay() + 1)) continue;
    const at = instant(date.getUTCFullYear(), date.getUTCMonth() + 1, date.getUTCDate(), hour, minute, timeZone);
    if (at > after) return at;
  }
  return null;
}
export const MINUTE = 60_000, HOUR = 3_600_000, DAY = 86_400_000;
