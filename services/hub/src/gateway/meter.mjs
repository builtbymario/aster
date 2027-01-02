// Reads tokens out of an answer while it passes, without keeping it.

const count = value => Number.isFinite(value) && value > 0 ? Math.floor(value) : 0;

/** Each family's `usage` object as one shape. `input` is everything that went in, cached or not. */
export const readUsage = {
  chat(usage) {
    if (typeof usage?.prompt_tokens !== 'number' && typeof usage?.completion_tokens !== 'number') return null;
    const detail = usage.prompt_tokens_details ?? {};
    return { input: count(usage.prompt_tokens), output: count(usage.completion_tokens), cached: count(detail.cached_tokens ?? usage.prompt_cache_hit_tokens), cacheWrite: count(detail.cache_write_tokens), ...(typeof usage.cost === 'number' && { reported: usage.cost }) };
  },
  responses(usage) {
    if (typeof usage?.input_tokens !== 'number') return null;
    const detail = usage.input_tokens_details ?? {};
    return { input: count(usage.input_tokens), output: count(usage.output_tokens), cached: count(detail.cached_tokens), cacheWrite: count(detail.cache_write_tokens), ...(typeof usage.cost === 'number' && { reported: usage.cost }) };
  },
  messages(usage) {
    if (typeof usage?.input_tokens !== 'number' && typeof usage?.output_tokens !== 'number') return null;
    const cached = count(usage.cache_read_input_tokens), cacheWrite = count(usage.cache_creation_input_tokens);
    return { input: count(usage.input_tokens) + cached + cacheWrite, output: count(usage.output_tokens), cached, cacheWrite, cacheWriteLong: count(usage.cache_creation?.ephemeral_1h_input_tokens), searches: count(usage.server_tool_use?.web_search_requests) };
  },
};

const LONGEST_LINE = 8 << 20;
const size = value => typeof value === 'string' ? value.length : 0;

/**
 * Follows a server-sent event stream chunk by chunk. Lines may be cut anywhere, also inside a
 * multi-byte character, so only whole lines are decoded.
 * @param {'chat'|'responses'|'messages'} api
 */
export function streamMeter(api) {
  let rest = null, usage = null, raw = {}, letters = 0, failed = false, ended = false, skipping = false, searches = 0;

  function event(data) {
    if (data === '[DONE]') { ended = true; return; }
    let value;
    try { value = JSON.parse(data); } catch { return; }
    if (value === null || typeof value !== 'object') return;
    if (value.error && value.type !== 'response.completed') failed = true;
    if (api === 'chat') {
      for (const choice of Array.isArray(value.choices) ? value.choices : []) {
        const delta = choice?.delta;
        if (delta) { letters += size(delta.content) + size(delta.reasoning_content ?? delta.reasoning); for (const call of delta.tool_calls ?? []) letters += size(call?.function?.arguments); }
      }
      usage = readUsage.chat(value.usage ?? value.x_groq?.usage) ?? usage;
    } else if (api === 'responses') {
      if (typeof value.type === 'string' && value.type.endsWith('.delta')) letters += size(value.delta);
      if (value.type === 'response.web_search_call.completed') searches++;
      if (['response.completed', 'response.incomplete', 'response.failed'].includes(value.type)) { ended = true; failed ||= value.type === 'response.failed'; usage = readUsage.responses(value.response?.usage) ?? usage; }
    } else {
      if (value.type === 'content_block_delta') letters += size(value.delta?.text) + size(value.delta?.thinking) + size(value.delta?.partial_json);
      // The start carries the input and the end the final output; both use the same names.
      const found = value.type === 'message_start' ? value.message?.usage : value.type === 'message_delta' ? value.usage : null;
      if (found) { for (const [key, entry] of Object.entries(found)) if (entry !== null) raw[key] = entry; usage = readUsage.messages(raw) ?? usage; }
      if (value.type === 'message_stop') ended = true;
      if (value.type === 'error') failed = true;
    }
  }
  function line(bytes) {
    // "data:" is all that matters; events, ids and comments carry nothing to count.
    if (bytes.length < 6 || bytes[0] !== 100 || bytes[1] !== 97 || bytes[2] !== 116 || bytes[3] !== 97 || bytes[4] !== 58) return;
    event(bytes.toString('utf8', bytes[5] === 32 ? 6 : 5).trimEnd());
  }

  return {
    /** @param {Buffer} chunk */
    push(chunk) {
      let start = 0;
      for (let end = chunk.indexOf(10); end !== -1; end = chunk.indexOf(10, start)) {
        if (skipping) skipping = false;
        else if (rest) { rest.push(chunk.subarray(start, end)); line(Buffer.concat(rest)); }
        else line(chunk.subarray(start, end));
        rest = null; start = end + 1;
      }
      if (start < chunk.length && !skipping) {
        // Copied, because a view would keep the whole network buffer alive.
        (rest ??= []).push(Buffer.from(chunk.subarray(start)));
        if (rest.reduce((sum, part) => sum + part.length, 0) > LONGEST_LINE) { rest = null; skipping = true; }
      }
    },
    /** @returns {{usage: object|null, letters: number, failed: boolean, ended: boolean}} */
    finish() {
      if (rest) { line(Buffer.concat(rest)); rest = null; }
      return { usage: usage && searches ? { ...usage, searches } : usage, letters, failed, ended };
    },
  };
}

/** For a plain JSON answer: collected up to a limit only to read its `usage` at the end. */
export function documentMeter(api) {
  let chunks = [], length = 0;
  return {
    push(chunk) { length += chunk.length; if (length <= LONGEST_LINE * 4) chunks.push(chunk); else chunks = []; },
    finish() {
      let value = null;
      if (length <= LONGEST_LINE * 4) try { value = JSON.parse(Buffer.concat(chunks).toString('utf8')); } catch { /* Not JSON: nothing to read. */ }
      const searches = Array.isArray(value?.output) ? value.output.filter(item => item?.type === 'web_search_call').length : 0;
      const usage = readUsage[api](value?.usage);
      return { usage: usage && searches ? { ...usage, searches } : usage, letters: length, failed: Boolean(value?.error), ended: value !== null };
    },
  };
}
