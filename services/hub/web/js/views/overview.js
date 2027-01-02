import { get } from '../api.js';
import { bars, everyDay } from '../chart.js';
import { h, icon } from '../dom.js';
import { empty, meter, page, section, state } from '../parts.js';
import { ago, compact, dollars, number, percent, t } from '../text.js';
import { action } from '../words.js';

const stat = (label, value, detail) => [h('div', null, h('dt', null, label), h('dd', null, value, detail && h('small', null, detail)))];

/** What needs somebody's attention, each with where to solve it. */
function pending(data) {
  const list = [];
  for (const connection of data.connections) if (connection.enabled && connection.health.state === 'failed') list.push(['danger', t('%@ no responde', connection.name), connection.health.detail, `#/conexiones/${connection.id}`]);
  for (const row of data.over) list.push([row.spent >= row.usd ? 'danger' : 'warning', row.spent >= row.usd ? t('%@ ha agotado su límite', row.name ?? '') : t('%@ se acerca a su límite', row.name ?? ''), t('%@ de %@ este mes', dollars(row.spent), dollars(row.usd)), '#/uso/limites']);
  const unpriced = data.connections.filter(connection => connection.enabled && connection.metered).reduce((sum, connection) => sum + connection.models.unpriced, 0);
  if (unpriced) list.push(['warning', unpriced === 1 ? t('Hay un modelo sin precio') : t('Hay %@ modelos sin precio', number(unpriced)), t('Su gasto aparece como desconocido y no cuenta en los límites.'), '#/conexiones']);
  if (data.lumi.problems) list.push(['warning', data.lumi.problems === 1 ? t('Un encargo no puede leer su página') : t('%@ encargos no pueden leer su página', number(data.lumi.problems)), null, '#/encargos']);
  return list;
}

export async function overview() {
  const data = await get('/overview');
  const steps = [[data.connections.length > 0, 'Conecta un proveedor de modelos', '#/conexiones'], [data.people.active + data.people.invited > 1, 'Añade a las personas de tu empresa', '#/personas'], [data.policy, 'Decide qué se puede hacer', '#/politica'], [data.budget?.usd != null, 'Pon un límite de gasto', '#/uso/limites']];
  const attention = pending(data), days = everyDay(data.from, data.to, data.days), priced = data.days.some(row => row.cost > 0);
  return page(t('Resumen'), null, null,
    steps.some(([done]) => !done) && section(t('Primeros pasos'), {}, h('ul', { className: 'rows' }, steps.map(([done, label, href]) => h('li', null, done ? h('span', { className: 'soft' }, state('positive', t(label))) : h('a', { href }, t(label)), done ? h('span', { className: 'visually-hidden' }, t('Hecho')) : icon('next', 14))))),
    attention.length > 0 && section(t('Requiere atención'), {}, h('ul', { className: 'rows' }, attention.map(([kind, title, detail, href]) => h('li', null, h('div', null, state(kind, title), detail && h('div', { className: 'hint' }, detail)), h('a', { href }, t('Ver')))))),
    h('dl', { className: 'stats' },
      stat(t('Gasto este mes'), dollars(data.month.cost), data.budget?.usd ? [t('%@ de %@', percent(data.budget.spent / data.budget.usd), dollars(data.budget.usd)), meter(data.budget.spent, data.budget.usd)] : data.month.unknown > 0 && t('%@ peticiones sin precio', number(data.month.unknown))),
      stat(t('Peticiones este mes'), number(data.month.requests), t('%@ tokens', compact(data.month.input + data.month.output))), stat(t('Personas'), number(data.people.active), data.people.invited > 0 && t('%@ sin entrar aún', number(data.people.invited))), stat(t('Dispositivos'), number(data.people.devices)), stat(t('Encargos activos'), number(data.lumi.active))),
    section(priced ? t('Gasto por día') : t('Peticiones por día'), { intro: t('Últimos 30 días'), actions: [h('a', { href: '#/uso' }, t('Ver el uso'))] }, data.days.length ? bars(days, priced ? { value: row => row.requests ? row.cost ?? undefined : undefined, format: dollars, title: t('Gasto por día') } : { value: row => row.requests, format: compact, title: t('Peticiones por día') }) : empty(t('Aquí verás el gasto en cuanto alguien use un modelo a través del Hub.'))),
    section(t('Últimos cambios'), { actions: [h('a', { href: '#/auditoria' }, t('Ver la auditoría'))] }, h('ul', { className: 'rows' }, data.recent.map(event => h('li', null, h('div', null, action(event.action), h('div', { className: 'hint' }, [event.user?.name, event.target].filter(Boolean).join(' · '))), h('span', { className: 'soft' }, ago(event.date)))))));
}
