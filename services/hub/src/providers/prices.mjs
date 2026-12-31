import { readFileSync } from 'node:fs';

const catalog = JSON.parse(readFileSync(new URL('../../data/prices.json', import.meta.url), 'utf8'));
export const pricesChecked = catalog.checked;

/** What the catalog knows about a model, also when its name carries a date or "-latest". */
export function lookup(vendor, id) {
  const models = catalog.vendors[vendor];
  if (!models) return null;
  const base = id.replace(/-(?:latest|\d{8}|\d{4}-\d\d-\d\d)$/, '');
  for (const name of [id, base]) if (Object.hasOwn(models, name)) return models[name];
  return null;
}

/**
 * US dollars, or null when the price is unknown. `usage.input` includes cached and written tokens.
 * @param {{input: number, output: number, cached?: number, cacheWrite?: number, cacheWriteLong?: number, searches?: number}} usage
 */
export function costOf(usage, pricing) {
  if (!pricing || typeof pricing.input !== 'number' || typeof pricing.output !== 'number') return null;
  // Long prompts have their own price for the whole request.
  const rates = pricing.over && usage.input > pricing.over.tokens ? { ...pricing, ...Object.fromEntries(Object.entries(pricing.over).filter(([, value]) => value !== undefined)) } : pricing;
  const cached = usage.cached ?? 0, written = usage.cacheWrite ?? 0, long = Math.min(written, usage.cacheWriteLong ?? 0);
  const fresh = Math.max(0, usage.input - cached - written);
  const write = rates.cache_write ?? rates.input;
  return (fresh * rates.input + cached * (rates.cached_input ?? rates.input) + (written - long) * write + long * (rates.cache_write_long ?? write) + usage.output * rates.output) / 1e6
    + (usage.searches ?? 0) * 0.01;
}
