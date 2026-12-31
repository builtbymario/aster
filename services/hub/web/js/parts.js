import { h, icon, svg } from './dom.js';
import { number, t } from './text.js';

/** A short message at the bottom, also read aloud. */
let fading;
export function say(text) {
  const status = document.getElementById('status');
  status.textContent = text;
  clearTimeout(fading);
  fading = setTimeout(() => { status.textContent = ''; }, 4000);
}
export const button = (label, onclick, { kind = '', mark, ...props } = {}) => h('button', { type: 'button', className: `button ${kind}`, onclick, ...props }, mark && icon(mark, 14), label);
/** Runs something that may fail and says so; the button waits meanwhile. */
export const doing = (work, done) => async event => {
  const target = event?.currentTarget;
  if (target) target.disabled = true;
  try { await work(event); if (done) say(done); } catch (error) { say(error.message); } finally { if (target) target.disabled = false; }
};

const STATES = { positive: 'check', warning: 'alert', danger: 'cross', paused: 'pause', waiting: 'clock', plain: 'dot' };
/** A state is always an icon and a word, never only a color. */
export const state = (kind, label) => h('span', { className: `state ${{ positive: 'positive', warning: 'warning', danger: 'danger' }[kind] ?? 'soft'}` }, icon(STATES[kind], 13), label);

export function field(label, control, hint) {
  const note = hint && h('span', { className: 'hint' }, hint);
  return h('label', { className: 'field' }, h('span', { className: 'name' }, label), control, note);
}
export const input = props => h('input', { type: 'text', autocomplete: 'off', ...props });
export const area = ({ value = '', ...props }) => h('textarea', { spellcheck: 'false', autocapitalize: 'off', value, ...props });
export function select(options, value, props) {
  const node = h('select', props, options.map(([key, label]) => h('option', { value: key }, label)));
  node.value = value ?? '';
  return node;
}
export const check = (label, checked, { hint, ...props } = {}) => {
  const box = h('input', { type: 'checkbox', ...props });
  box.checked = checked;
  return Object.assign(h('label', { className: 'check' }, box, h('span', null, label, hint && h('span', { className: 'hint' }, hint))), { box });
};

/** Why a field is not valid, in the language of the dashboard and not the browser's. */
function problem(control) {
  const { validity } = control;
  if (validity.valueMissing) return t('Rellena «%@».', control.closest('.field')?.querySelector('.name')?.textContent ?? '');
  if (validity.tooShort) return t('Escribe al menos %@ caracteres.', control.minLength);
  if (validity.typeMismatch) return control.type === 'email' ? t('Escribe un correo completo, como ana@empresa.com.') : t('Escribe una dirección completa, que empiece por https://.');
  if (validity.rangeUnderflow || validity.rangeOverflow) return control.max ? t('Escribe un número entre %@ y %@.', number(control.min), number(control.max)) : t('Escribe %@ o más.', number(control.min));
  return control.title || control.validationMessage;
}
/** A form that sends itself: shows the error next to the button and waits while it works. */
export function form(controls, { submit, label, destructive = false, extra = [], kind = 'primary' }) {
  const alert = h('p', { className: 'alert', role: 'alert' }), send = h('button', { type: 'submit', className: `button ${kind} ${destructive ? 'destructive' : ''}` }, label);
  return h('form', { className: 'form', novalidate: true, async onsubmit(event) {
    event.preventDefault();
    alert.textContent = '';
    const missing = [...event.target.elements].find(control => !control.checkValidity());
    if (missing) { alert.textContent = problem(missing); missing.focus(); return; }
    send.disabled = true;
    try { await submit(); } catch (error) { alert.textContent = error.message; } finally { send.disabled = false; }
  } }, controls, alert, h('div', { className: 'actions' }, extra, send));
}

/** Opens a dialog; `content(close)` builds it. Escape and the backdrop close it and focus goes back. */
export function dialog(title, content, { large = false, onclose } = {}) {
  const id = `dialog-${Math.random().toString(36).slice(2)}`;
  const node = h('dialog', { className: large ? 'large' : '', 'aria-labelledby': id });
  const close = () => node.close();
  node.append(h('h2', { id }, title), ...[content(close)].flat().filter(Boolean));
  node.addEventListener('close', () => { node.remove(); onclose?.(); });
  let pressed = null;
  node.addEventListener('pointerdown', event => { pressed = event.target; });
  // Only when the press also began outside: selecting text must not close it.
  node.addEventListener('click', event => { if (event.target === node && pressed === node && event.detail > 0) { const box = node.getBoundingClientRect(); if (event.clientX < box.left || event.clientX > box.right || event.clientY < box.top || event.clientY > box.bottom) close(); } });
  document.body.append(node);
  node.showModal();
  return close;
}
export const edit = (title, controls, { submit, label = t('Guardar'), large }) => dialog(title, close => form(controls, { label, submit: async () => { await submit(); close(); }, extra: [button(t('Cancelar'), close)] }), { large });
/** Asks before something that cannot be undone, saying what will happen. */
export const confirm = (title, text, label, submit) => dialog(title, close => [h('p', { className: 'soft' }, text), form([], { label, destructive: true, submit: async () => { await submit(); close(); }, extra: [button(t('Cancelar'), close, { autofocus: true })] })]);

export function secret(text, label = t('Copiar')) {
  return h('div', { className: 'secret' }, h('code', null, text), button(label, doing(() => navigator.clipboard.writeText(text), t('Copiado')), { kind: 'plain', mark: 'copy' }));
}
export const empty = (text, action) => h('div', { className: 'empty' }, h('p', null, text), action);
export const page = (title, intro, actions, ...content) => h('div', { className: 'page' }, h('header', { className: 'top' }, h('div', null, title.back && h('a', { className: 'back', href: title.back }, icon('back', 13), title.backLabel), h('h1', { tabindex: '-1' }, title.text ?? title), intro && h('p', null, intro)), actions?.some(Boolean) && h('div', { className: 'actions' }, actions)), content);
export const section = (title, { intro, actions } = {}, ...content) => h('section', { className: 'section' }, h('header', null, h('h2', null, title), actions && h('div', { className: 'actions' }, actions), intro && h('p', null, intro)), content);
export const facts = entries => h('dl', { className: 'facts' }, entries.filter(Boolean).map(([name, value]) => [h('dt', null, name), h('dd', null, value ?? '—')]));

/**
 * @param {{label: string, end?: boolean, extra?: boolean, tight?: boolean, cell: (row: any) => any}[]} columns `extra` ones hide on phones.
 * @param {{link?: (row: any) => string|null, caption: string}} options With `link`, the first cell is a link and the whole row follows it.
 */
export function table(columns, rows, { link, caption }) {
  const kind = column => [column.end && 'end', column.extra && 'extra', column.tight && 'tight'].filter(Boolean).join(' ') || undefined;
  return h('div', { className: 'table' }, h('table', null, h('caption', { className: 'visually-hidden' }, caption),
    h('thead', null, h('tr', null, columns.map(column => h('th', { scope: 'col', className: kind(column) }, column.label || h('span', { className: 'visually-hidden' }, t('Acciones')))))),
    h('tbody', null, rows.map(row => {
      const href = link?.(row);
      return h('tr', { className: href && 'link', onclick: href && (event => { if (!event.target.closest('a, button, input')) location.hash = href; }) }, columns.map((column, index) => h('td', { className: kind(column) }, index === 0 && href ? h('a', { href }, column.cell(row)) : column.cell(row))));
    }))));
}
export function pager({ total, limit, offset }, go) {
  if (total <= limit && offset === 0) return null;
  return h('div', { className: 'pager' }, h('span', { className: 'number' }, t('%@–%@ de %@', number(Math.min(offset + 1, total)), number(Math.min(offset + limit, total)), number(total))),
    h('button', { type: 'button', className: 'button icon', 'aria-label': t('Página anterior'), disabled: offset === 0, onclick: () => go(Math.max(0, offset - limit)) }, icon('back', 14)),
    h('button', { type: 'button', className: 'button icon', 'aria-label': t('Página siguiente'), disabled: offset + limit >= total, onclick: () => go(offset + limit) }, icon('next', 14)));
}
export function tabs(options, current, choose) {
  const nodes = options.map(([key, label]) => h('button', { type: 'button', role: 'tab', 'aria-selected': String(key === current), tabindex: key === current ? 0 : -1, onclick: () => choose(key) }, label));
  return h('div', { className: 'tabs', role: 'tablist', onkeydown(event) {
    const step = { ArrowRight: 1, ArrowLeft: -1 }[event.key], index = nodes.indexOf(document.activeElement);
    if (step && index >= 0) { event.preventDefault(); nodes[(index + step + nodes.length) % nodes.length].focus(); }
  } }, nodes);
}
/** Part of a limit, with its words next to it. */
export const meter = (used, limit) => { const part = limit > 0 ? used / limit : 1; return share(part, part >= 1 ? 'danger' : part >= 0.8 ? 'warning' : 'soft'); };
/** Part of a whole. */
export function share(amount, kind = 'soft') {
  const part = Math.max(0, Math.min(1, amount));
  return h('span', { className: `meter ${kind}`, 'aria-hidden': 'true' }, svg('svg', { viewBox: '0 0 100 4', preserveAspectRatio: 'none' }, svg('rect', { width: part * 100, height: 4, fill: 'currentColor' })));
}
/** A piece of the page that loads its own data and can load it again, keeping the old one meanwhile. */
export function live(load) {
  const node = h('div', { className: 'section' });
  let turn = 0;
  const refresh = async () => {
    const mine = ++turn;
    node.setAttribute('aria-busy', 'true');
    let content;
    try { content = await load(refresh); } catch (error) { content = empty(error.message, button(t('Probar otra vez'), refresh)); }
    // A slower earlier answer must not replace a newer one.
    if (mine === turn) { node.replaceChildren(...[content].flat().filter(Boolean)); node.removeAttribute('aria-busy'); }
  };
  refresh();
  return Object.assign(node, { refresh });
}
export const search = (label, change) => { let waiting; return input({ type: 'search', className: 'search', placeholder: label, 'aria-label': label, oninput: event => { clearTimeout(waiting); const { value } = event.target; waiting = setTimeout(() => change(value), 200); } }); };
