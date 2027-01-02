/** HTTP status for each `AsterError.Code`, in the wire's snake_case. */
const STATUS = {
  not_configured: 409, unauthorized: 401, quota_exceeded: 429, rate_limited: 429, budget_exceeded: 429, blocked_by_policy: 403, denied: 403,
  network: 502, server: 502, invalid_response: 502, model_unavailable: 404, context_too_long: 400, refused: 400,
  not_found: 404, invalid_input: 400, unsupported: 400, permission_missing: 403, timeout: 504, storage: 500, internal_error: 500,
};

/** An error a person may read, in both languages of the Hub. */
export class HubError extends Error {
  /**
   * @param {keyof typeof STATUS} code
   * @param {string} es
   * @param {string} en
   * @param {{status?: number, retryAfter?: number, detail?: object}} [options]
   */
  constructor(code, es, en, options = {}) {
    super(en);
    this.code = code; this.es = es; this.en = en;
    this.status = options.status ?? STATUS[code] ?? 500;
    this.retryAfter = options.retryAfter;
    this.detail = options.detail;
  }
  /** @param {'es'|'en'} language */
  body(language = 'es') {
    const error = { code: this.code, message: language === 'en' ? this.en : this.es, ...this.detail };
    if (this.retryAfter !== undefined) error.retry_after = Math.max(1, Math.ceil(this.retryAfter));
    return { error };
  }
}

export const fail = (code, es, en, options) => { throw new HubError(code, es, en, options); };
export const invalid = (es, en) => new HubError('invalid_input', es, en);
export const notFound = (es = 'No existe o ya no está disponible.', en = 'It does not exist or is no longer available.') => new HubError('not_found', es, en);
