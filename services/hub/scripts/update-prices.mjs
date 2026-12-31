// Rebuilds data/prices.json from LiteLLM's public price list (MIT, see data/NOTICE).
// usage: node scripts/update-prices.mjs [downloaded-file.json]
import { readFile, writeFile } from 'node:fs/promises';

const SOURCE = 'https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json';
const VENDORS = { anthropic: 'anthropic', openai: 'openai', gemini: 'gemini', mistral: 'mistral', groq: 'groq', xai: 'xai', deepseek: 'deepseek' };
const perMillion = value => typeof value === 'number' ? Number((value * 1e6).toPrecision(8)) : undefined;

const text = process.argv[2] ? await readFile(process.argv[2], 'utf8') : await (await fetch(SOURCE)).text();
const out = {};
for (const [key, entry] of Object.entries(JSON.parse(text)).sort(([a], [b]) => a < b ? -1 : 1)) {
  const vendor = VENDORS[entry.litellm_provider];
  if (!vendor || !['chat', 'responses'].includes(entry.mode) || typeof entry.input_cost_per_token !== 'number') continue;
  const rates = suffix => ({
    input: perMillion(entry[`input_cost_per_token${suffix}`]), output: perMillion(entry[`output_cost_per_token${suffix}`]),
    cached_input: perMillion(entry[`cache_read_input_token_cost${suffix}`]), cache_write: perMillion(entry[`cache_creation_input_token_cost${suffix}`]),
    cache_write_long: perMillion(entry[`cache_creation_input_token_cost_above_1hr${suffix}`]),
  });
  const tier = Object.keys(entry).map(name => /^input_cost_per_token_above_(\d+)k_tokens$/.exec(name)).find(Boolean);
  const pricing = rates('');
  if (tier) pricing.over = { tokens: Number(tier[1]) * 1000, ...rates(`_above_${tier[1]}k_tokens`) };
  const flags = { tools: 'supports_function_calling', vision: 'supports_vision', reasoning: 'supports_reasoning', web_search: 'supports_web_search', structured_output: 'supports_response_schema', files: 'supports_pdf_input', audio: 'supports_audio_input' };
  const id = key.startsWith(`${entry.litellm_provider}/`) ? key.slice(entry.litellm_provider.length + 1) : key;
  const number = value => Number.isInteger(value) ? value : undefined;
  (out[vendor] ??= {})[id] = {
    context: number(entry.max_input_tokens), max_output: number(entry.max_output_tokens),
    capabilities: Object.entries(flags).filter(([, flag]) => entry[flag] === true).map(([name]) => name), pricing,
  };
}
const file = new URL('../data/prices.json', import.meta.url);
const body = Object.entries(out).map(([vendor, models]) =>
  `${JSON.stringify(vendor)}:{\n${Object.entries(models).map(([id, model]) => `${JSON.stringify(id)}:${JSON.stringify(model)}`).join(',\n')}\n}`).join(',\n');
await writeFile(file, `{"checked":"${new Date().toISOString().slice(0, 10)}","source":"${SOURCE}","vendors":{\n${body}\n}}\n`);
console.log(Object.entries(out).map(([vendor, models]) => `${vendor} ${Object.keys(models).length}`).join(', '));
