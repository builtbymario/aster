import { get, post, query } from '../api.js';
import { h } from '../dom.js';
import { button, dialog, doing, empty, facts, input, live, page, pager, search, select, state, table } from '../parts.js';
import { number, t, when } from '../text.js';
import { action } from '../words.js';

const ACTORS = { user: 'La persona', model: 'El modelo', lumi: 'Lumi', hub: 'El Hub', device: 'El dispositivo' };
const OUTCOMES = { ok: 'Hecho', refused: 'Rechazado', error: 'Con error', cancelled: 'Cancelado', blocked: 'Bloqueado' };
const outcome = value => value === 'ok' ? state('positive', t('Hecho')) : state(['error', 'refused', 'blocked'].includes(value) ? 'warning' : 'plain', t(OUTCOMES[value] ?? value));

const show = event => dialog(action(event.action), close => h('div', { className: 'form' }, facts([
  [t('Fecha'), when(event.date)], [t('Persona'), event.user && `${event.user.name ?? t('Persona eliminada')}${event.user.email ? ` (${event.user.email})` : ''}`], [t('Quién lo hizo'), t(ACTORS[event.actor] ?? event.actor)], [t('Sobre qué'), event.target], [t('Resultado'), outcome(event.outcome)], [t('Origen'), event.source === 'device' ? t('Un dispositivo') : t('El Hub')],
  ...Object.entries(event.detail).map(([key, value]) => [h('span', { className: 'mono' }, key), value]), [t('Número'), number(event.seq)], [t('Huella'), h('span', { className: 'mono' }, event.hash)],
]), h('div', { className: 'actions' }, button(t('Cerrar'), close))), { large: true });

export async function audit({ session }) {
  const filters = { offset: 0 }, limit = 50, files = ['csv', 'jsonl'].map(format => h('a', { className: 'button', download: true }, t('Exportar %@', format.toUpperCase())));
  const actions = select([['', t('Todas las acciones')]], '', { 'aria-label': t('Acción') });
  const rows = live(async refresh => {
    files.forEach((node, index) => { node.href = `/admin/v1/audit/export${query({ ...filters, offset: undefined, format: ['csv', 'jsonl'][index] })}`; });
    const { events, total, actions: known } = await get(`/audit${query({ ...filters, limit })}`);
    if (actions.options.length === 1) actions.append(...known.map(key => [action(key), key]).sort(([a], [b]) => a.localeCompare(b)).map(([label, key]) => h('option', { value: key }, label)));
    if (!events.length) return empty(t('Nada coincide con ese filtro.'));
    return [table([
      { label: t('Fecha'), tight: true, cell: row => h('button', { type: 'button', className: 'linkish', onclick: () => show(row) }, when(row.date)) }, { label: t('Qué'), cell: row => [action(row.action), h('span', { className: 'second' }, row.target)] },
      { label: t('Persona'), extra: true, cell: row => row.user?.name ?? '—' }, { label: t('Resultado'), extra: true, cell: row => outcome(row.outcome) },
    ], events, { caption: t('Auditoría') }), pager({ total, limit, offset: filters.offset }, offset => { filters.offset = offset; refresh(); })];
  });
  const change = key => value => { filters[key] = value; filters.offset = 0; rows.refresh(); };
  actions.addEventListener('change', () => change('action')(actions.value));
  const date = (key, label) => h('label', { className: 'field' }, h('span', { className: 'hint' }, label), input({ type: 'date', max: session.today, onchange: event => change(key)(event.target.value) }));
  const verify = doing(async () => { const result = await post('/audit/verify'); dialog(result.valid ? t('El registro está intacto') : t('El registro se ha alterado'), close => h('div', { className: 'form' }, h('p', null, result.valid ? state('positive', t('%@ entradas comprobadas, una a una.', number(result.checked))) : state('danger', t('La entrada %@ no encaja con la anterior.', number(result.broken)))), !result.valid && h('p', { className: 'soft' }, t('Alguien ha cambiado o borrado datos en el archivo. Compara con lo enviado a tu sistema de registros o con una copia.')), h('div', { className: 'actions' }, button(t('Cerrar'), close)))); });
  return page(t('Auditoría'), t('Quién hizo qué y cuándo. Cada entrada va encadenada a la anterior, así que un cambio se nota. Nunca guarda lo que se escribe a los modelos.'), [button(t('Comprobar el registro'), verify), files],
    h('div', { className: 'filters' }, search(t('Buscar'), change('q')), actions, select([['', t('Todos los orígenes')], ['hub', t('El Hub')], ['device', t('Dispositivos')]], '', { 'aria-label': t('Origen'), onchange: event => change('source')(event.target.value) }), date('from', t('Desde')), date('to', t('Hasta'))), rows);
}
