/**
 * What is particular to each vendor. Paths are appended to the connection's base address.
 * @typedef {object} Vendor
 * @property {string} name
 * @property {string} base
 * @property {Partial<Record<'chat'|'responses'|'messages', string>>} apis
 * @property {'bearer'|'x-api-key'|'api-key'} auth
 * @property {string|null} list Path of the model list, or null when models are added by hand.
 * @property {(body: any) => object[]} [read]
 * @property {boolean} [metered] Charges per token. Defaults to true.
 * @property {boolean} [keyless] Works without a key.
 * @property {boolean} [editable] The person writes the base address.
 */

const text = value => typeof value === 'string' && value ? value : undefined;
const whole = value => Number.isFinite(value) && value > 0 ? Math.floor(value) : undefined;
const flags = pairs => Object.entries(pairs).filter(([, on]) => on).map(([name]) => name);
const rows = body => Array.isArray(body) ? body : Array.isArray(body?.data) ? body.data : Array.isArray(body?.models) ? body.models : [];
const price = (input, output, cached, write) => {
  const [a, b] = [Number(input), Number(output)];
  if (input === undefined || output === undefined || input === null || output === null || !(a >= 0) || !(b >= 0)) return undefined;
  const clean = value => value === undefined || value === null || !(Number(value) >= 0) ? undefined : Number(Number(value).toPrecision(8));
  return { input: clean(a), output: clean(b), cached_input: clean(cached), cache_write: clean(write) };
};
/** Lists mix chat models with others that cannot answer a conversation. */
const NOT_CHAT = /embed|whisper|tts|dall-e|image|moderation|rerank|transcri|speech|realtime|audio|sora|veo|imagen|lyria|guard|ocr|babbage|davinci|instruct-0914|aqa/i;
const plain = body => rows(body).filter(model => text(model.id) && !NOT_CHAT.test(model.id)).map(model => ({
  id: model.id, name: text(model.name) ?? model.id, context: whole(model.context_length ?? model.context_window ?? model.max_context_length ?? model.max_model_len), max_output: whole(model.max_output_tokens),
}));

const million = value => value === undefined || value === null ? undefined : Number(value) * 1e6;

/** @type {Record<string, Vendor>} */
export const vendors = {
  anthropic: {
    name: 'Anthropic', base: 'https://api.anthropic.com', apis: { messages: '/v1/messages' }, auth: 'x-api-key', list: '/v1/models?limit=1000',
    read: body => rows(body).filter(model => model.lifecycle !== 'retired').map(model => ({
      id: model.id, name: text(model.display_name) ?? model.id, context: whole(model.max_input_tokens), max_output: whole(model.max_tokens),
      capabilities: model.capabilities && ['tools', ...flags({
        vision: model.capabilities.image_input?.supported, files: model.capabilities.pdf_input?.supported, reasoning: model.capabilities.thinking?.supported,
        structured_output: model.capabilities.structured_outputs?.supported, web_search: model.capabilities.server_tools?.web_search?.supported,
      })],
    })),
  },
  openai: { name: 'OpenAI', base: 'https://api.openai.com/v1', apis: { responses: '/responses', chat: '/chat/completions' }, auth: 'bearer', list: '/models', read: plain },
  gemini: {
    name: 'Google Gemini', base: 'https://generativelanguage.googleapis.com/v1beta/openai', apis: { chat: '/chat/completions' }, auth: 'bearer', list: '/../models?pageSize=1000', listAuth: 'x-goog-api-key',
    read: body => rows(body).filter(model => text(model.name) && (model.supportedGenerationMethods ?? ['generateContent']).includes('generateContent') && !NOT_CHAT.test(model.name)).map(model => ({
      id: model.name.replace(/^models\//, ''), name: text(model.displayName) ?? model.name, context: whole(model.inputTokenLimit), max_output: whole(model.outputTokenLimit),
    })),
  },
  mistral: {
    name: 'Mistral', base: 'https://api.mistral.ai/v1', apis: { chat: '/chat/completions' }, auth: 'bearer', list: '/models',
    read: body => rows(body).filter(model => model.capabilities?.completion_chat !== false && !NOT_CHAT.test(model.id)).map(model => ({
      id: model.id, name: text(model.name) ?? model.id, context: whole(model.max_context_length),
      capabilities: flags({ tools: model.capabilities?.function_calling, vision: model.capabilities?.vision, reasoning: model.capabilities?.reasoning, audio: model.capabilities?.audio, structured_output: true }),
    })),
  },
  groq: { name: 'Groq', base: 'https://api.groq.com/openai/v1', apis: { chat: '/chat/completions', responses: '/responses' }, auth: 'bearer', list: '/models', read: plain },
  xai: {
    name: 'xAI', base: 'https://api.grok.com/v1', apis: { responses: '/responses', chat: '/chat/completions' }, auth: 'bearer', list: '/models',
    read: body => rows(body).filter(model => !NOT_CHAT.test(model.id)).map(model => ({
      id: model.id, name: model.id, context: whole(model.context_length),
      // Integers in ten-thousandths of a dollar per million tokens.
      pricing: model.prompt_text_token_price > 0 ? {
        ...price(model.prompt_text_token_price / 10_000, model.completion_text_token_price / 10_000, model.cached_prompt_text_token_price && model.cached_prompt_text_token_price / 10_000),
        ...(model.long_context_threshold > 0 && model.prompt_text_token_price_long_context > 0 && { over: { tokens: model.long_context_threshold, ...price(model.prompt_text_token_price_long_context / 10_000, model.completion_text_token_price_long_context / 10_000, model.cached_prompt_text_token_price_long_context && model.cached_prompt_text_token_price_long_context / 10_000) } }),
      } : undefined,
    })),
  },
  deepseek: {
    name: 'DeepSeek', base: 'https://api.deepseek.com', apis: { chat: '/chat/completions', responses: '/responses', messages: '/anthropic/v1/messages' }, auth: 'bearer', list: '/models',
    read: body => rows(body).map(model => ({ id: model.id, name: text(model.name) ?? model.id, context: whole(model.context_window), max_output: whole(model.max_output_tokens) })),
  },
  openrouter: {
    name: 'OpenRouter', base: 'https://openrouter.ai/api/v1', apis: { chat: '/chat/completions', responses: '/responses' }, auth: 'bearer', list: '/models',
    read: body => rows(body).map(model => {
      const inputs = model.architecture?.input_modalities ?? [], features = model.supported_parameters ?? [];
      return {
        id: model.id, name: text(model.name) ?? model.id, context: whole(model.context_length), max_output: whole(model.top_provider?.max_completion_tokens),
        capabilities: flags({ tools: features.includes('tools'), vision: inputs.includes('image'), files: inputs.includes('file'), audio: inputs.includes('audio'), reasoning: features.includes('reasoning'), structured_output: features.includes('structured_outputs') }),
        pricing: price(million(model.pricing?.prompt), million(model.pricing?.completion), million(model.pricing?.input_cache_read), million(model.pricing?.input_cache_write)),
      };
    }),
  },
  azure: { name: 'Azure OpenAI', base: '', apis: { responses: '/responses', chat: '/chat/completions' }, auth: 'api-key', list: null, editable: true, prices: 'openai' },
  ollama: {
    name: 'Ollama', base: 'http://localhost:11434', apis: { chat: '/v1/chat/completions', responses: '/v1/responses' }, auth: 'bearer', list: '/api/tags', editable: true, keyless: true, metered: false,
    read: body => (body?.models ?? []).map(model => ({ id: model.name, name: model.name })),
    /** Context and abilities come one model at a time. */
    detail: { path: '/api/show', body: id => ({ model: id }), read: body => ({
      context: whole(Object.entries(body?.model_info ?? {}).find(([key]) => key.endsWith('.context_length'))?.[1]),
      capabilities: flags({ tools: body?.capabilities?.includes('tools'), vision: body?.capabilities?.includes('vision'), reasoning: body?.capabilities?.includes('thinking'), structured_output: true }),
      chat: !body?.capabilities || body.capabilities.includes('completion'),
    }) },
  },
  lmstudio: {
    name: 'LM Studio', base: 'http://localhost:1234', apis: { chat: '/v1/chat/completions', responses: '/v1/responses', messages: '/v1/messages' }, auth: 'bearer', list: '/api/v1/models', editable: true, keyless: true, metered: false,
    read: body => (body?.models ?? []).filter(model => (model.type ?? 'llm') === 'llm').map(model => ({
      id: model.key, name: text(model.display_name) ?? model.key, context: whole(model.max_context_length),
      capabilities: flags({ tools: model.capabilities?.trained_for_tool_use, vision: model.capabilities?.vision, reasoning: Boolean(model.capabilities?.reasoning), structured_output: true }),
    })),
  },
  vllm: { name: 'vLLM', base: 'http://localhost:8000/v1', apis: { chat: '/chat/completions', responses: '/responses', messages: '/messages' }, auth: 'bearer', list: '/models', read: plain, editable: true, keyless: true, metered: false },
  compatible: { name: 'Compatible con OpenAI', base: '', apis: { chat: '/chat/completions', responses: '/responses', messages: '/messages' }, auth: 'bearer', list: '/models', read: plain, editable: true, keyless: true, choose: true },
};

export const LOCAL = new Set(['ollama', 'lmstudio', 'vllm']);

/** @param {string|null} key */
export function authHeaders(kind, key) {
  if (!key) return {};
  return kind === 'bearer' ? { authorization: `Bearer ${key}` } : { [kind]: key };
}
/** Joins without losing the base's path; `/../` goes up one level. */
export function endpoint(base, path) {
  const url = new URL(base.replace(/\/+$/, '') + path);
  return url.href;
}
