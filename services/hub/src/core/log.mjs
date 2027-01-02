const LEVELS = { debug: 10, info: 20, warn: 30, error: 40, silent: 99 };

/**
 * One JSON object per line. Callers pass only names, ids, counts and durations: never request
 * bodies, headers, query strings, keys or tokens.
 * @param {{level?: keyof typeof LEVELS, write?: (line: string) => void, now?: () => number}} [options]
 */
export function createLog({ level = 'info', write = line => process.stdout.write(line), now = Date.now } = {}) {
  const minimum = LEVELS[level] ?? LEVELS.info;
  const at = name => (message, fields = {}) => {
    if (LEVELS[name] >= minimum) write(`${JSON.stringify({ time: new Date(now()).toISOString(), level: name, message, ...fields })}\n`);
  };
  return { debug: at('debug'), info: at('info'), warn: at('warn'), error: at('error') };
}

/** The part of an unexpected error that is safe to log: SQLite and network messages carry no content. */
export const reason = error => ({ error: error?.code ?? error?.name ?? 'Error', detail: String(error?.message ?? error).slice(0, 300) });
