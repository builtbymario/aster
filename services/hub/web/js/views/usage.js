import { api, get, query } from '../api.js';
import { bars, everyDay } from '../chart.js';
import { h } from '../dom.js';
import { button, confirm, edit, empty, field, input, live, meter, page, pager, select, share, table, tabs } from '../parts.js';
import { compact, dollars, number, t } from '../text.js';
import { feature } from '../words.js';

const GROUPS = [['model', 'Modelo'], ['user', 'Persona'], ['team', 'Equipo'], ['feature', 'Función'], ['project', 'Proyecto'], ['connection', 'Conexión']];
const shift = (day, days) => new Date(Date.parse(`${day}T00:00:00Z`) + days * 86_400_000).toISOString().slice(0, 10);

async function report({ session }) {
  const { teams } = await get('/teams'), today = session.today;
  const periods = { month: [`${today.slice(0, 7)}-01`, t('Este mes')], 7: [shift(today, -6), t('Últimos 7 días')], 30: [shift(today, -29), t('Últimos 30 días')], 90: [shift(today, -89), t('Últimos 90 días')], 365: [shift(today, -364), t('Último año')] };
  const filters = { from: periods.month[0], to: today, team: '' }, view = { group: 'model', offset: 0 };
  const file = h('a', { className: 'button', download: true }, t('Exportar CSV'));
  const summary = live(async () => {
    file.href = `/admin/v1/usage/export${query(filters)}`;
    const { total, rows, from, to } = await get(`/usage${query({ ...filters, group: 'day' })}`), days = everyDay(from, to, rows), priced = rows.some(row => row.cost > 0);
    if (!total.requests) return empty(t('No hay uso en este periodo.'));
    const chart = priced ? { value: row => row.requests ? row.cost ?? undefined : undefined, format: dollars, title: t('Gasto por día') } : { value: row => row.requests, format: compact, title: t('Peticiones por día') };
    return [h('dl', { className: 'stats' }, [[t('Gasto'), dollars(total.cost), total.unknown > 0 && t('%@ peticiones sin precio', number(total.unknown))], [t('Peticiones'), number(total.requests), total.errors > 0 && t('%@ con error', number(total.errors))], [t('Tokens de entrada'), compact(total.input), total.cached > 0 && t('%@ en caché', compact(total.cached))], [t('Tokens de salida'), compact(total.output)]].map(([label, value, detail]) => h('div', null, h('dt', null, label), h('dd', null, value, detail && h('small', null, detail))))), h('h2', null, chart.title), bars(days, chart)];
  });
  const name = row => view.group === 'feature' ? feature(row.key) : view.group === 'team' ? row.name ?? (row.key ? t('Equipo eliminado') : t('Sin equipo')) : view.group === 'project' ? row.key ?? t('Sin proyecto') : view.group === 'user' ? [row.name ?? t('Persona eliminada'), row.detail && h('span', { className: 'second' }, row.detail)] : row.key;
  const heading = h('div'), parts = live(async refresh => {
    heading.replaceChildren(tabs(GROUPS.map(([key, label]) => [key, t(label)]), view.group, key => { Object.assign(view, { group: key, offset: 0 }); refresh().then(() => heading.querySelector('[aria-selected=true]').focus()); }));
    const { rows, count, total } = await get(`/usage${query({ ...filters, ...view, limit: 25 })}`);
    if (!rows.length) return null;
    return [table([{ label: t(GROUPS.find(([key]) => key === view.group)[1]), cell: name }, { label: t('Gasto'), end: true, cell: row => [dollars(row.cost), row.cost !== null && total.cost > 0 && share(row.cost / total.cost)] }, { label: t('Peticiones'), end: true, cell: row => number(row.requests) }, { label: t('Entrada'), end: true, extra: true, cell: row => compact(row.input) }, { label: t('Salida'), end: true, extra: true, cell: row => compact(row.output) }], rows, { caption: t('Uso por grupo') }), pager({ total: count, limit: 25, offset: view.offset }, offset => { view.offset = offset; refresh(); })];
  });
  const change = () => { view.offset = 0; summary.refresh(); parts.refresh(); };
  return h('div', { className: 'page' }, h('div', { className: 'filters' }, select(Object.entries(periods).sort(([a]) => a === 'month' ? -1 : 0).map(([key, [, label]]) => [key, label]), 'month', { 'aria-label': t('Periodo'), onchange: event => { [filters.from] = periods[event.target.value]; change(); } }), teams.length > 0 && select([['', t('Todos los equipos')], ...teams.map(team => [team.id, team.name])], '', { 'aria-label': t('Equipo'), onchange: event => { filters.team = event.target.value; change(); } }), file), summary, heading, parts);
}

function limits({ can }) {
  const amount = value => value === null || value === undefined ? t('Sin límite') : dollars(value);
  return live(async refresh => {
    const [{ budgets }, { teams }, { users }] = await Promise.all([get('/budgets'), get('/teams'), can('admin') ? get('/users?limit=200') : { users: [] }]);
    const save = (row, body) => api('PUT', `/budgets/${row.scope}/${row.target || '-'}`, body);
    const change = row => { const usd = input({ type: 'number', min: 0, step: 'any', value: row.usd ?? undefined, placeholder: t('Sin límite') }), rpm = input({ type: 'number', min: 1, step: 1, value: row.rpm ?? undefined, placeholder: t('Sin límite') }); edit(row.label, [field(t('Gasto al mes, en dólares'), usd, t('Al llegar, las peticiones se rechazan hasta el día 1. Se avisa al 80 % y al 100 %.')), field(t('Peticiones por minuto'), rpm)], { submit: async () => { await save(row, { usd: usd.value === '' ? null : Number(usd.value), rpm: rpm.value === '' ? null : Number(rpm.value) }); refresh(); } }); };
    const find = (scope, target = '') => budgets.find(row => row.scope === scope && row.target === target);
    const general = [['org', t('Toda la empresa'), t('La suma de todas las personas')], ['each_team', t('Cada equipo'), t('Salvo los que tengan uno propio')], ['each_user', t('Cada persona'), t('Salvo quien tenga uno propio')]].map(([scope, label, detail]) => ({ spent: null, usd: null, rpm: null, ...find(scope), scope, target: '', label, detail }));
    const own = budgets.filter(row => ['team', 'user'].includes(row.scope)).map(row => ({ ...row, label: row.name ?? t('Eliminado'), detail: row.scope === 'team' ? t('Equipo') : t('Persona') }));
    const columns = remove => [{ label: t('Límite de'), cell: row => [row.label, h('span', { className: 'second' }, row.detail)] }, { label: t('Gastado este mes'), cell: row => row.spent === null ? '—' : [dollars(row.spent), row.usd !== null && meter(row.spent, row.usd)] }, { label: t('Máximo al mes'), end: true, cell: row => amount(row.usd) }, { label: t('Por minuto'), end: true, extra: true, cell: row => row.rpm ? number(row.rpm) : '—' },
      { label: '', end: true, cell: row => can('admin') && [button(t('Cambiar'), () => change(row), { kind: 'plain', 'aria-label': t('Cambiar el límite de %@', row.label) }), remove && button(t('Quitar'), () => confirm(t('¿Quitar el límite de %@?', row.label), t('Se le aplicará el límite general.'), t('Quitar'), async () => { await save(row, {}); refresh(); }), { kind: 'plain' })] }];
    const add = () => { const who = select([...teams.map(team => [`team ${team.id}`, `${t('Equipo')}: ${team.name}`]), ...users.map(user => [`user ${user.id}`, `${user.name} (${user.email})`])], '', { required: true }), usd = input({ type: 'number', min: 0, step: 'any', required: true }); who.selectedIndex = 0; edit(t('Añadir un límite propio'), [field(t('Para'), who), field(t('Gasto al mes, en dólares'), usd)], { label: t('Añadir'), submit: async () => { const [scope, target] = who.value.split(' '); await save({ scope, target }, { usd: Number(usd.value) }); refresh(); } }); };
    return [table(columns(false), general, { caption: t('Límites generales') }), h('header', { className: 'top' }, h('h2', null, t('Límites propios')), can('admin') && button(t('Añadir'), add, { mark: 'plus' })), own.length ? table(columns(true), own, { caption: t('Límites propios') }) : empty(t('Para dar a un equipo o a una persona más o menos que al resto.'))];
  });
}

export async function usage(context) {
  const onLimits = context.path[0] === 'limites';
  return page(t('Presupuestos y uso'), null, null, tabs([['', t('Uso')], ['limites', t('Límites')]], onLimits ? 'limites' : '', key => { location.hash = `#/uso${key && `/${key}`}`; }), onLimits ? limits(context) : await report(context));
}
