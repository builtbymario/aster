import { reason } from './log.mjs';

const LONGEST = 2_147_483_000; // setTimeout overflows above 2^31 ms.

/**
 * One timer for everything that has to happen later. Each job says when it is next due and what to
 * do; the scheduler sleeps until the earliest and never polls.
 */
export function createScheduler({ now, log, timers = { set: setTimeout, clear: clearTimeout } }) {
  const jobs = new Map();
  const running = new Set();
  const held = new Map();
  /** A job that failed rests a minute, whatever its own `next` says. */
  const dueAt = (name, job) => { const next = job.next(); return next === null || next === undefined ? Infinity : Math.max(next, held.get(name) ?? 0); };
  let timer = null, stopped = true;

  function arm() {
    if (timer) timers.clear(timer);
    timer = null;
    if (stopped) return;
    let earliest = Infinity;
    for (const [name, job] of jobs) if (!running.has(name)) earliest = Math.min(earliest, dueAt(name, job));
    if (earliest === Infinity) return;
    timer = timers.set(tick, Math.min(LONGEST, Math.max(0, earliest - now())));
    timer?.unref?.();
  }
  async function runDue() {
    const due = [...jobs].filter(([name, job]) => !running.has(name) && dueAt(name, job) <= now());
    await Promise.all(due.map(async ([name, job]) => {
      running.add(name);
      try { await job.run(); held.delete(name); } catch (error) { held.set(name, now() + 60_000); log.error('A scheduled job failed', { job: name, ...reason(error) }); } finally { running.delete(name); arm(); }
    }));
  }
  function tick() { timer = null; runDue(); arm(); }

  return {
    /** `next` returns when the job is due (or null) and must move forward after `run`. */
    add(name, job) { jobs.set(name, job); arm(); },
    /** Call after changing anything a job's `next` depends on. */
    poke: arm,
    start() { stopped = false; arm(); },
    async stop() { stopped = true; arm(); },
    runDue,
  };
}
