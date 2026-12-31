import { h, svg } from './dom.js';
import { day, t } from './text.js';

const nice = top => { if (!(top > 0)) return 1; const unit = 10 ** Math.floor(Math.log10(top)); return [1, 2, 2.5, 5, 10].map(step => step * unit).find(step => step >= top); };
const HEIGHT = 180, LEFT = 52, BOTTOM = 20, TOP = 18;

/** Every day from `from` to `to`, also the ones without requests: a gap is information. */
export function everyDay(from, to, rows) {
  const known = new Map(rows.map(row => [row.key, row])), days = [];
  for (let at = Date.parse(`${from}T00:00:00Z`); at <= Date.parse(`${to}T00:00:00Z`) && days.length < 400; at += 86_400_000) { const key = new Date(at).toISOString().slice(0, 10); days.push({ key, ...known.get(key) }); }
  return days;
}

/**
 * Bars for one measure. The table with the same numbers goes next to it; arrows move through the days.
 * @param {{key: string}[]} days
 */
export function bars(days, { value, format, title }) {
  const node = h('div', { className: 'chart' }), tip = h('div', { className: 'tip', hidden: true });
  const top = nice(Math.max(...days.map(row => value(row) ?? 0), 0));
  let chosen = -1, hits = [];
  function show(index) {
    hits[chosen]?.classList.remove('on');
    chosen = index;
    tip.hidden = index < 0;
    if (index < 0) return;
    hits[index].classList.add('on');
    const row = days[index], amount = value(row);
    tip.replaceChildren(h('b', null, amount === undefined ? format(0) : format(amount)), day(row.key));
    const middle = LEFT + (index + 0.5) / days.length * (node.clientWidth - LEFT);
    tip.style.left = `${Math.max(0, Math.min(node.clientWidth - tip.offsetWidth, middle - tip.offsetWidth / 2))}px`;
  }
  function draw() {
    const width = node.clientWidth;
    if (!width) return;
    const plot = HEIGHT - BOTTOM - TOP, step = (width - LEFT) / days.length, thick = Math.max(1, Math.min(24, step - 2)), y = amount => TOP + plot * (1 - amount / top);
    const lines = [0, 0.5, 1].map(part => [svg('line', { className: 'grid', x1: LEFT, x2: width, y1: y(top * part), y2: y(top * part) }), part > 0 && svg('text', { x: 0, y: y(top * part) + 4 }, format(top * part))]);
    const marks = days.map((row, index) => {
      const amount = value(row) ?? 0, x = LEFT + index * step + (step - thick) / 2, tall = amount > 0 ? Math.max(2, plot * amount / top) : 0, round = Math.min(4, thick / 2, tall), base = TOP + plot;
      return tall ? svg('path', { className: 'bar', d: `M${x} ${base}V${base - tall + round}q0 ${-round} ${round} ${-round}h${thick - 2 * round}q${round} 0 ${round} ${round}V${base}z` }) : null;
    });
    hits = days.map((row, index) => svg('rect', { className: 'hit', x: LEFT + index * step, y: TOP, width: step, height: plot, onpointerenter: () => show(index) }));
    // As many dates as fit without touching.
    const every = Math.max(1, Math.ceil(days.length / Math.max(2, Math.floor(width / 90))));
    const dates = days.map((row, index) => index % every === 0 && svg('text', { x: Math.min(LEFT + index * step + step / 2, width - 18), y: HEIGHT - 4, 'text-anchor': 'middle' }, day(row.key)));
    node.replaceChildren(svg('svg', { viewBox: `0 0 ${width} ${HEIGHT}`, role: 'img', tabindex: 0, 'aria-label': t('%@. Usa las flechas para recorrer los días.', title), onpointerleave: () => show(-1), onblur: () => show(-1), onkeydown(event) {
      const move = { ArrowRight: 1, ArrowLeft: -1 }[event.key];
      if (move) { event.preventDefault(); show(Math.max(0, Math.min(days.length - 1, chosen < 0 ? days.length - 1 : chosen + move))); announce.textContent = tip.textContent && `${tip.lastChild.textContent}: ${tip.firstChild.textContent}`; }
    } }, lines, hits, marks, dates), tip, announce);
    for (const mark of node.querySelectorAll('.bar')) mark.setAttribute('pointer-events', 'none');
  }
  const announce = h('span', { className: 'visually-hidden', 'aria-live': 'polite' });
  new ResizeObserver(draw).observe(node);
  return node;
}
