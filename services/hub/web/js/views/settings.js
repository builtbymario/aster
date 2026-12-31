import { api, get, post } from '../api.js';
import { h } from '../dom.js';
import { area, button, check, confirm, dialog, doing, edit, empty, facts, field, form, input, page, say, secret, section, select, state, table } from '../parts.js';
import { ago, number, t } from '../text.js';

const zones = () => Intl.supportedValuesOf?.('timeZone') ?? [];
const whole = (value, min, max) => input({ type: 'number', min, max, step: 1, required: true, value });

function general({ settings }, owner, reload) {
  const controls = {
    name: input({ required: true, maxlength: 80, value: settings.name }), timeZone: input({ required: true, value: settings.timeZone, list: 'zones' }), sessionHours: whole(settings.sessionHours, 1, 72), inviteHours: whole(settings.inviteHours, 1, 720), deviceTokenDays: whole(settings.deviceTokenDays, 1, 365),
    requestsPerMinute: whole(settings.requestsPerMinute, 1, 100000), concurrentRequests: whole(settings.concurrentRequests, 1, 1000), unknownPrice: select([['block', t('No permitirlos a quien tenga un límite')], ['allow', t('Permitirlos sin contar su gasto')]], settings.unknownPrice),
    lumiModel: input({ value: settings.lumiModel, placeholder: 'openai/…', maxlength: 250, autocapitalize: 'off' }), lumiMinimumMinutes: whole(settings.lumiMinimumMinutes, 5, 10080), lumiPerPerson: whole(settings.lumiPerPerson, 1, 500), auditDays: whole(settings.auditDays, 30, 36500), usageDays: whole(settings.usageDays, 30, 36500),
  };
  const numbers = new Set(['sessionHours', 'inviteHours', 'deviceTokenDays', 'requestsPerMinute', 'concurrentRequests', 'lumiMinimumMinutes', 'lumiPerPerson', 'auditDays', 'usageDays']);
  if (!owner) for (const node of Object.values(controls)) node.disabled = true;
  const pair = (...nodes) => h('div', { className: 'pair' }, nodes), part = (title, ...nodes) => h('div', { className: 'section' }, h('h2', null, title), nodes);
  const body = [
    h('datalist', { id: 'zones' }, zones().map(zone => h('option', { value: zone }))),
    part(t('Empresa'), pair(field(t('Nombre'), controls.name), field(t('Zona horaria'), controls.timeZone, t('Decide cuándo empieza cada día y cada mes.')))),
    part(t('Acceso'), pair(field(t('Horas de sesión en el panel'), controls.sessionHours), field(t('Horas que dura un código de alta'), controls.inviteHours), field(t('Días de acceso de un dispositivo'), controls.deviceTokenDays, t('Se renueva solo mientras se usa.')))),
    part(t('Modelos'), pair(field(t('Peticiones por minuto y persona'), controls.requestsPerMinute), field(t('Peticiones a la vez por persona'), controls.concurrentRequests), field(t('Modelos sin precio conocido'), controls.unknownPrice))),
    part(t('Lumi en el Hub'), pair(field(t('Modelo'), controls.lumiModel, t('Uno pequeño basta para decidir si algo importa. Vacío: avisa de todo cambio sin valorarlo.')), field(t('Minutos entre revisiones, como mínimo'), controls.lumiMinimumMinutes), field(t('Encargos por persona'), controls.lumiPerPerson))),
    part(t('Registros'), pair(field(t('Días de auditoría'), controls.auditDays), field(t('Días de uso detallado'), controls.usageDays))),
  ];
  return owner ? form(body, { label: t('Guardar ajustes'), submit: async () => { await api('PATCH', '/settings', Object.fromEntries(Object.entries(controls).map(([key, node]) => [key, numbers.has(key) ? Number(node.value) : node.value.trim() || null]))); say(t('Ajustes guardados')); reload(); } }) : h('div', { className: 'form' }, body);
}

function ssoForm({ sso, redirect_uri: redirect }, teams, reload) {
  const issuer = input({ type: 'url', required: true, value: sso?.issuer, placeholder: 'https://', autocapitalize: 'off' }), client = input({ required: true, value: sso?.client_id, autocapitalize: 'off' }), password = input({ type: 'password', autocomplete: 'off' });
  const enabled = check(t('Activado'), sso?.enabled ?? true), domains = input({ value: sso?.domains?.join(', '), placeholder: 'empresa.com', autocapitalize: 'off' }), provision = check(t('Crear la cuenta al entrar por primera vez'), sso?.provision ?? false, { hint: t('Solo con un correo de esos dominios. Si no, hay que añadir antes a cada persona.') }), trust = check(t('Dar por buenos los correos sin verificar'), sso?.trust_email ?? false, { hint: t('Necesario en Microsoft Entra. Úsalo solo si la empresa controla todas las cuentas.') });
  const team = select([['', t('Sin equipo')], ...teams.map(item => [item.id, item.name])], sso?.default_team), claim = input({ value: sso?.groups_claim ?? 'groups', autocapitalize: 'off' }), groups = area({ rows: 3, placeholder: t('grupo = equipo'), value: Object.entries(sso?.group_teams ?? {}).map(([group, id]) => `${group} = ${teams.find(item => item.id === id)?.name ?? ''}`).join('\n') });
  edit(t('Acceso con cuenta de empresa'), [
    enabled, h('div', { className: 'field' }, h('span', { className: 'name' }, t('Dirección de vuelta para tu proveedor')), secret(redirect)), field(t('Emisor'), issuer, t('La dirección OpenID de tu proveedor, exactamente como la publica.')), h('div', { className: 'pair' }, field(t('ID de cliente'), client), field(t('Secreto'), password, sso?.has_secret ? t('Déjalo vacío para conservar el actual.') : null)),
    field(t('Dominios permitidos'), domains, t('Separados por comas.')), provision, trust, h('details', null, h('summary', null, t('Equipos')), h('div', { className: 'form' }, field(t('Equipo inicial'), team), field(t('Campo con los grupos'), claim), field(t('Grupo y equipo'), groups, t('Uno por línea.')))),
  ], { large: true, submit: async () => {
    const pairs = groups.value.split('\n').filter(line => line.trim()).map(line => { const at = line.lastIndexOf('='), found = teams.find(item => item.name.toLowerCase() === line.slice(at + 1).trim().toLowerCase()); if (at < 1 || !found) throw new Error(t('No encuentro el equipo de esta línea: %@', line)); return [line.slice(0, at).trim(), found.id]; });
    await api('PUT', '/settings/sso', { enabled: enabled.box.checked, issuer: issuer.value.trim(), client_id: client.value.trim(), ...(password.value && { secret: password.value }), domains: domains.value.split(/[\s,]+/).filter(Boolean), provision: provision.box.checked, trust_email: trust.box.checked, default_team: team.value || null, groups_claim: claim.value.trim() || 'groups', group_teams: Object.fromEntries(pairs) });
    say(t('Acceso guardado')); reload();
  } });
}

function hookForm(row, reload) {
  const name = input({ required: true, maxlength: 80, value: row?.name }), url = input({ type: 'url', required: true, value: row?.url, placeholder: 'https://', autocapitalize: 'off' }), audit = check(t('Toda la auditoría'), row?.audit ?? true), alerts = check(t('Avisos de presupuesto'), row?.alerts ?? true);
  edit(row ? t('Editar destino') : t('Añadir destino'), [field(t('Nombre'), name), field(t('Dirección'), url), h('div', null, audit, alerts)], { label: row ? t('Guardar') : t('Añadir'), submit: async () => {
    const body = { name: name.value, url: url.value.trim(), audit: audit.box.checked, alerts: alerts.box.checked };
    if (row) { await api('PATCH', `/webhooks/${row.id}`, body); return reload(); }
    const { secret: value } = await post('/webhooks', body);
    // After this dialog closes, so the secret is the only thing on screen.
    setTimeout(() => dialog(t('Secreto del destino'), close => h('div', { className: 'form' }, h('p', { className: 'soft' }, t('Sirve para comprobar que cada envío viene de este Hub. Guárdalo: no se vuelve a mostrar.')), secret(value), h('div', { className: 'actions' }, button(t('Hecho'), close, { kind: 'primary' }))), { onclose: reload }));
    return undefined;
  } });
}

export async function settings({ session, can, reload }) {
  const [data, { teams }] = await Promise.all([get('/settings'), get('/teams')]), owner = can('owner'), { sso, webhooks } = data;
  const hookState = row => !row.enabled ? state('paused', t('En pausa')) : row.failures ? [state('warning', t('No responde')), h('span', { className: 'second' }, row.last_status)] : row.last_date ? state('positive', t('Funciona')) : state('waiting', t('Sin envíos aún'));
  return page(t('Ajustes'), owner ? null : t('Solo la propiedad del Hub puede cambiarlos.'), null, general(data, owner, reload),
    section(t('Acceso con cuenta de empresa'), { intro: t('Con cualquier proveedor OpenID Connect: Google Workspace, Microsoft Entra, Okta, Keycloak…'), actions: [owner && button(sso ? t('Editar') : t('Configurar'), () => ssoForm(data, teams, reload))] }, sso ? facts([[t('Estado'), sso.enabled ? state('positive', t('Activado')) : state('paused', t('Desactivado'))], [t('Emisor'), sso.issuer], [t('Dominios permitidos'), sso.domains.join(', ')], [t('Cuentas nuevas'), sso.provision ? t('Se crean al entrar') : t('Solo personas añadidas')]]) : empty(t('Sin configurar: cada persona conecta su Mac con un código.'))),
    section(t('Envío a otros sistemas'), { intro: t('Manda la auditoría y los avisos a tu SIEM o a cualquier dirección, con firma y reintentos.'), actions: [owner && button(t('Añadir destino'), () => hookForm(null, reload), { mark: 'plus' })] }, webhooks.length ? table([
      { label: t('Destino'), cell: row => [row.name, h('span', { className: 'second' }, row.url)] }, { label: t('Estado'), cell: hookState }, { label: t('Pendientes'), end: true, extra: true, cell: row => number(row.pending) }, { label: t('Último envío'), extra: true, tight: true, cell: row => ago(row.last_date) },
      { label: '', end: true, cell: row => owner && [button(t('Probar'), doing(async () => { const { ok, detail } = await post(`/webhooks/${row.id}/test`); say(ok ? t('El destino ha respondido bien') : t('No ha funcionado: %@', detail)); }), { kind: 'plain' }), button(t('Editar'), () => hookForm(row, reload), { kind: 'plain' }), button(row.enabled ? t('Pausar') : t('Reanudar'), doing(async () => { await api('PATCH', `/webhooks/${row.id}`, { enabled: !row.enabled }); reload(); }), { kind: 'plain' }), button(t('Eliminar'), () => confirm(t('¿Eliminar «%@»?', row.name), t('Dejará de recibir la auditoría y los avisos.'), t('Eliminar'), async () => { await api('DELETE', `/webhooks/${row.id}`); reload(); }), { kind: 'plain' })] },
    ], webhooks, { caption: t('Envío a otros sistemas') }) : empty(t('No se envía nada fuera del Hub.'))),
    section(t('Servidor'), {}, facts([[t('Versión'), session.version], [t('Dirección'), session.origin], [t('Clave maestra en uso'), h('span', { className: 'mono' }, data.key_id)], [t('Clave pública de la política'), h('span', { className: 'mono' }, data.policy_key)]])));
}
