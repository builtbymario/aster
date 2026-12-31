const BUCKETS = [5, 10, 25, 50, 100, 250, 500, 1000, 2500, 5000, 10_000, 30_000, 60_000];
const escape = value => String(value).replace(/\\/g, '\\\\').replace(/\n/g, '\\n').replace(/"/g, '\\"');
const labels = values => { const text = Object.entries(values).map(([key, value]) => `${key}="${escape(value)}"`).join(','); return text && `{${text}}`; };

/** Counters and histograms in memory, printed in the Prometheus text format. Labels are routes, models and codes, never people. */
export function createMetrics() {
  const counters = new Map(), histograms = new Map(), gauges = [];
  function add(name, values, amount = 1) {
    const family = counters.get(name) ?? counters.set(name, new Map()).get(name);
    const key = labels(values);
    family.set(key, (family.get(key) ?? 0) + amount);
  }
  function observe(name, values, ms) {
    const family = histograms.get(name) ?? histograms.set(name, new Map()).get(name);
    const key = JSON.stringify(values);
    const entry = family.get(key) ?? family.set(key, { counts: new Array(BUCKETS.length).fill(0), sum: 0, count: 0 }).get(key);
    const index = BUCKETS.findIndex(limit => ms <= limit);
    if (index >= 0) entry.counts[index]++;
    entry.sum += ms; entry.count++;
  }
  return {
    request(route, method, status, ms) { add('aster_http_requests_total', { route, method, status }); observe('aster_http_request_ms', { route }, ms); },
    model({ connection, model, status, input, output, cost, firstMS }) {
      const at = { connection, model };
      add('aster_model_requests_total', { ...at, status });
      if (input) add('aster_model_tokens_total', { ...at, kind: 'input' }, input);
      if (output) add('aster_model_tokens_total', { ...at, kind: 'output' }, output);
      if (cost === null) add('aster_model_unknown_cost_total', at); else add('aster_model_cost_usd_total', at, cost);
      if (firstMS !== null) observe('aster_model_first_byte_ms', { connection }, firstMS);
    },
    gauge(name, read) { gauges.push([name, read]); },
    render() {
      const lines = [];
      for (const [name, read] of gauges) lines.push(`# TYPE ${name} gauge`, `${name} ${read()}`);
      for (const [name, family] of counters) { lines.push(`# TYPE ${name} counter`); for (const [key, value] of family) lines.push(`${name}${key} ${value}`); }
      for (const [name, family] of histograms) {
        lines.push(`# TYPE ${name} histogram`);
        for (const [key, entry] of family) {
          const values = JSON.parse(key);
          let total = 0;
          BUCKETS.forEach((limit, index) => { total += entry.counts[index]; lines.push(`${name}_bucket${labels({ ...values, le: limit })} ${total}`); });
          lines.push(`${name}_bucket${labels({ ...values, le: '+Inf' })} ${entry.count}`, `${name}_sum${labels(values)} ${entry.sum}`, `${name}_count${labels(values)} ${entry.count}`);
        }
      }
      return `${lines.join('\n')}\n`;
    },
  };
}
