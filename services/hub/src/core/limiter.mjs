/** Token buckets in memory: one process owns them all. */
export function createLimiter(now) {
  const buckets = new Map();
  let swept = now();
  return {
    /**
     * Takes one from the bucket. Returns 0 when there was room, or the seconds to wait.
     * @param {string} key @param {number} perMinute @param {number} [burst]
     */
    take(key, perMinute, burst = Math.max(5, Math.ceil(perMinute / 4))) {
      const time = now();
      if (time - swept > 300_000) { swept = time; for (const [name, bucket] of buckets) if (time - bucket.time > 300_000) buckets.delete(name); }
      const bucket = buckets.get(key) ?? { left: burst, time };
      bucket.left = Math.min(burst, bucket.left + (time - bucket.time) * perMinute / 60_000);
      bucket.time = time;
      buckets.set(key, bucket);
      if (bucket.left >= 1) { bucket.left -= 1; return 0; }
      return (1 - bucket.left) * 60 / perMinute;
    },
  };
}
