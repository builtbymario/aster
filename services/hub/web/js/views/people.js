import { api, get, post, query } from '../api.js';
import { h } from '../dom.js';
import { button, confirm, dialog, doing, edit, empty, facts, field, input, live, meter, page, pager, say, search, secret, section, select, state, table, tabs } from '../parts.js';
import { ago, dollars, number, t, when } from '../text.js';
import { role, roles } from '../words.js';

const status = person => person.status === 'active' ? state('positive', t('Activa')) : person.status === 'invited' ? state('waiting', t('Sin entrar')) : state('paused', t('Desactivada'));
const teamOptions = teams => [['', t('Sin equipo')], ...teams.map(team => [team.id, team.name])];
/** Only an owner gives or takes roles that manage. */
const allowedRoles = can => can('owner') ? roles : roles.filter(([key]) => ['member', 'auditor'].includes(key));

function showAccess(person, access) {
  dialog(t('Alta de %@', person.name), close => [
    h('div', { className: 'form' }, h('p', { className: 'soft' }, t('Envíale el enlace o el código por un canal seguro. Sirve una vez y caduca el %@.', when(access.expires))),
      h('div', { className: 'field' }, h('span', { className: 'name' }, t('Enlace: se abre en el Mac con Aster instalado')), secret(access.link)), h('div', { className: 'field' }, h('span', { className: 'name' }, t('Código: se escribe en Ajustes → Empresa')), secret(access.code)),
      h('div', { className: 'actions' }, button(t('Hecho'), close, { kind: 'primary' }))),
  ]);
}
function personForm(person, teams, can, submit) {
  const name = input({ required: true, maxlength: 120, value: person?.name }), email = input({ type: 'email', required: true, value: person?.email }), team = select(teamOptions(teams), person?.team?.id), level = select(allowedRoles(can), person?.role ?? 'member');
  edit(person ? t('Editar persona') : t('Añadir persona'), [field(t('Nombre'), name), field(t('Correo'), email), field(t('Equipo'), team), field(t('Permiso'), level, t('Auditoría ve el panel sin cambiar nada. Administración gestiona personas, conexiones, política y límites. Propiedad, además, los ajustes del Hub.'))],
    { label: person ? t('Guardar') : t('Añadir'), submit: () => submit({ name: name.value, email: email.value, team: team.value || null, role: level.value }) });
}

function list(can, teams) {
  const filters = { offset: 0 };
  const rows = live(async refresh => {
    const { users, total } = await get(`/users${query({ ...filters, limit: 25 })}`);
    if (!users.length) return empty(filters.q || filters.team || filters.role || filters.status ? t('Nadie coincide con ese filtro.') : t('Añade a las personas que usarán Aster. Cada una recibe un código para conectar su Mac.'));
    return [table([
      { label: t('Persona'), cell: row => [row.name, h('span', { className: 'second' }, row.email)] }, { label: t('Equipo'), extra: true, cell: row => row.team?.name ?? '—' }, { label: t('Permiso'), extra: true, cell: row => role(row.role) },
      { label: t('Estado'), cell: status }, { label: t('Dispositivos'), end: true, extra: true, cell: row => number(row.devices ?? 0) }, { label: t('Última actividad'), extra: true, tight: true, cell: row => ago(row.seen) },
    ], users, { link: row => `#/personas/${row.id}`, caption: t('Personas') }), pager({ total, limit: 25, offset: filters.offset }, offset => { filters.offset = offset; refresh(); })];
  });
  const change = key => value => { filters[key] = value; filters.offset = 0; rows.refresh(); };
  const pick = (key, label, options) => select([['', label], ...options], '', { 'aria-label': label, onchange: event => change(key)(event.target.value) });
  return Object.assign(h('div', { className: 'section' }, h('div', { className: 'filters' }, search(t('Buscar por nombre o correo'), change('q')), pick('team', t('Todos los equipos'), teams.map(team => [team.id, team.name])), pick('role', t('Todos los permisos'), roles), pick('status', t('Todos los estados'), [['active', t('Activa')], ['invited', t('Sin entrar')], ['disabled', t('Desactivada')]])), rows), { refresh: rows.refresh });
}

async function person(id, { can, session, reload }) {
  const [{ user, devices, limits }, { teams }] = await Promise.all([get(`/users/${encodeURIComponent(id)}`), get('/teams')]);
  const manage = can('owner') || (can('admin') && ['member', 'auditor'].includes(user.role)), mine = user.id === session.user.id;
  const path = `/users/${user.id}`, patch = body => api('PATCH', path, body);
  const remove = () => confirm(t('¿Eliminar a %@?', user.name), t('Sus dispositivos se desconectan ahora mismo y sus encargos se borran. La auditoría y el uso se conservan.'), t('Eliminar'), async () => { await api('DELETE', path); location.hash = '#/personas'; });
  const disable = () => confirm(t('¿Desactivar a %@?', user.name), t('Sus dispositivos se desconectan ahora mismo. Podrás activar la cuenta otra vez.'), t('Desactivar'), async () => { await patch({ status: 'disabled' }); reload(); });
  const link = doing(async () => { const { url, expires } = await post(`${path}/link`); dialog(t('Enlace al panel'), close => h('div', { className: 'form' }, h('p', { className: 'soft' }, t('Con él, %@ elige contraseña y segundo paso. Sirve una vez y caduca el %@.', user.name, when(expires))), secret(url), h('div', { className: 'actions' }, button(t('Hecho'), close, { kind: 'primary' })))); });
  const LIMITS = { org: t('Empresa'), team: t('Equipo'), user: t('Persona') };
  return page({ text: user.name, back: '#/personas', backLabel: t('Personas y equipos') }, user.email, manage && [
    user.status !== 'disabled' && button(t('Crear código de alta'), doing(async () => showAccess(user, await post(`${path}/code`))), { kind: 'primary' }), user.status !== 'disabled' && user.role !== 'member' && button(t('Crear enlace al panel'), link),
    button(t('Editar'), () => personForm(user, teams, can, async body => { await patch(body); reload(); })),
  ],
  facts([[t('Estado'), status(user)], [t('Equipo'), user.team?.name], [t('Permiso'), role(user.role)], [t('Entra con'), [user.access.password && t('Contraseña y código'), user.access.sso && t('Cuenta de empresa')].filter(Boolean).join(', ') || '—'], [t('Alta'), when(user.created)], [t('Última actividad'), ago(user.seen)]]),
  section(t('Dispositivos'), {}, devices.length ? table([{ label: t('Nombre'), cell: row => [row.name, h('span', { className: 'second' }, `${row.platform} · Aster ${row.app_version}`)] }, { label: t('Alta'), extra: true, cell: row => when(row.created) }, { label: t('Última actividad'), cell: row => ago(row.seen) },
    { label: '', end: true, cell: row => manage && button(t('Desconectar'), () => confirm(t('¿Desconectar «%@»?', row.name), t('Dejará de usar los modelos y la política de la empresa. Para volver necesitará otro código.'), t('Desconectar'), async () => { await api('DELETE', `/devices/${row.id}`); reload(); }), { kind: 'plain' }) }], devices, { caption: t('Dispositivos') }) : empty(t('Aún no ha conectado ningún dispositivo.'))),
  section(t('Límites que le afectan'), {}, table([{ label: t('Límite'), cell: row => LIMITS[row.scope] }, { label: t('Gastado este mes'), cell: row => [dollars(row.spent), row.usd !== null && meter(row.spent, row.usd)] }, { label: t('Máximo'), end: true, cell: row => row.usd === null ? t('Sin límite') : dollars(row.usd) }, { label: t('Peticiones por minuto'), end: true, extra: true, cell: row => row.rpm ? number(row.rpm) : t('Sin límite') }], limits, { caption: t('Límites que le afectan') })),
  manage && !mine && h('div', { className: 'actions' }, user.status === 'disabled' ? button(t('Activar'), doing(async () => { await patch({ status: 'active' }); reload(); })) : button(t('Desactivar'), disable), button(t('Eliminar'), remove, { kind: 'destructive' })));
}

function teamsList(can) {
  const node = live(async refresh => {
    const { teams } = await get('/teams');
    if (!teams.length) return empty(t('Los equipos sirven para dar límites, conexiones y reglas distintas a cada grupo.'));
    return table([{ label: t('Equipo'), cell: row => row.name }, { label: t('Personas'), end: true, cell: row => number(row.members) }, { label: '', end: true, cell: row => can('admin') && [button(t('Cambiar nombre'), () => rename(row, refresh), { kind: 'plain' }), button(t('Eliminar'), () => confirm(t('¿Eliminar «%@»?', row.name), t('Sus personas se quedan sin equipo, y se borran su política y sus límites.'), t('Eliminar'), async () => { await api('DELETE', `/teams/${row.id}`); refresh(); }), { kind: 'plain' })] }], teams, { caption: t('Equipos') });
  });
  return node;
}
function rename(team, done) {
  const name = input({ required: true, maxlength: 80, value: team?.name });
  edit(team ? t('Cambiar nombre') : t('Añadir equipo'), [field(t('Nombre'), name)], { label: team ? t('Guardar') : t('Añadir'), submit: async () => { await (team ? api('PATCH', `/teams/${team.id}`, { name: name.value }) : post('/teams', { name: name.value })); done(); } });
}

export async function people(context) {
  const { can, path } = context, onTeams = path[0] === 'equipos';
  if (path[0] && !onTeams) return person(path[0], context);
  const { teams } = await get('/teams'), content = onTeams ? teamsList(can) : list(can, teams);
  const add = onTeams ? button(t('Añadir equipo'), () => rename(null, content.refresh), { kind: 'primary', mark: 'plus' }) : button(t('Añadir persona'), () => personForm(null, teams, can, async body => { const { user, ...access } = await post('/users', body); say(t('Persona añadida')); content.refresh(); showAccess(user, access); }), { kind: 'primary', mark: 'plus' });
  return page(t('Personas y equipos'), null, [can('admin') && add], tabs([['', t('Personas')], ['equipos', t('Equipos')]], onTeams ? 'equipos' : '', key => { location.hash = `#/personas${key && `/${key}`}`; }), content);
}
