import { api, get } from '../api.js';
import { h, icon } from '../dom.js';
import { area, button, check, field, input, page, say, section, select } from '../parts.js';
import { number, t, when } from '../text.js';

/** `limits` is the value that restricts; the other one is the same as not deciding. */
const FLAGS = {
  allowPersonalKeys: ['Permitir claves personales', false, 'Cada persona puede conectar en su Mac un proveedor con su propia clave.'], allowPlans: ['Permitir planes personales', false, 'Como los que se usan con Codex o Claude Code.'], localOnly: ['Solo modelos en equipos propios', true, 'Nada sale hacia proveedores externos.'],
  allowMacControl: ['Permitir el control del Mac', false, 'Aster puede usar otras aplicaciones cuando se le pide.'], allowMCPServers: ['Permitir conectores (MCP)', false, 'Herramientas de otros servicios.'], allowLumi: ['Permitir Lumi', false, 'Encargos que se revisan solos.'],
  alwaysAskForWrites: ['Preguntar siempre antes de cambiar algo', true, 'Aunque la persona haya dado permiso para siempre.'], redactPersonalData: ['Ocultar datos personales', true, 'Correos, teléfonos y documentos se sustituyen antes de salir del Mac.'], allowRemote: ['Permitir el iPhone y el acceso remoto', false, 'Manejar el Mac desde otro dispositivo.'],
};
const LISTS = {
  allowedModels: ['Solo estos modelos', 'openai/*'], blockedModels: ['Modelos bloqueados', '*/modelo'], allowedProviders: ['Solo estos proveedores', 'hub'], allowedApps: ['Solo estas aplicaciones', 'com.apple.*'], blockedApps: ['Aplicaciones bloqueadas', 'com.empresa.nominas'],
  allowedWebHosts: ['Solo estos sitios web', 'empresa.com'], blockedWebHosts: ['Sitios web bloqueados', 'ejemplo.com'], allowedMCPServers: ['Solo estos conectores', 'github'],
};
const AUTONOMY = { observe: 'Solo observar', prepare: 'Preparar sin enviar', ask: 'Actuar preguntando', act: 'Actuar sin preguntar' };
const GROUPS = [
  ['Modelos', ['allowPersonalKeys', 'allowPlans', 'localOnly'], ['allowedModels', 'blockedModels', 'allowedProviders'], ['monthlyBudgetUSD']], ['Mac y permisos', ['allowMacControl', 'alwaysAskForWrites', 'allowRemote'], ['allowedApps', 'blockedApps'], []],
  ['Web y conectores', ['allowMCPServers'], ['allowedWebHosts', 'blockedWebHosts', 'allowedMCPServers'], []], ['Lumi', ['allowLumi'], [], ['maximumAutonomy']], ['Datos', ['redactPersonalData'], [], ['retentionDays']],
];
const lines = node => node.value.split('\n').map(line => line.trim()).filter(Boolean);
const sameText = value => JSON.stringify(Object.fromEntries(Object.entries(value).sort(([a], [b]) => a.localeCompare(b))));

export async function policy({ can, path, reload }) {
  const scope = path[0] ?? 'company', isTeam = scope !== 'company';
  const [data, company, { teams }] = await Promise.all([get(`/policy/${scope}`), isTeam ? get('/policy/company') : null, get('/teams')]);
  const editable = can('admin'), floor = company?.policy ?? {}, controls = {};
  /** Fills every control; the ones the company already restricts stay as it says. */
  function fill(value) {
    for (const [key, [, limits]] of Object.entries(FLAGS)) { const fixed = floor[key] === limits; controls[key].box.checked = fixed ? limits : value[key] === undefined ? !limits : value[key]; controls[key].box.disabled = !editable || fixed; }
    for (const key of Object.keys(LISTS)) controls[key].value = (value[key] ?? []).join('\n');
    controls.maximumAutonomy.value = value.maximumAutonomy ?? '';
    for (const key of ['monthlyBudgetUSD', 'retentionDays']) controls[key].value = value[key] ?? '';
    changed();
  }
  function read() {
    const value = {};
    for (const [key, [, limits]] of Object.entries(FLAGS)) if (floor[key] !== limits && controls[key].box.checked === limits) value[key] = limits;
    // An emptied "only these" list means everything again, never nothing.
    for (const key of Object.keys(LISTS)) { const list = lines(controls[key]); if (list.length) value[key] = list; }
    if (controls.maximumAutonomy.value) value.maximumAutonomy = controls.maximumAutonomy.value;
    for (const key of ['monthlyBudgetUSD', 'retentionDays']) if (controls[key].value !== '') value[key] = Number(controls[key].value);
    return value;
  }
  const bar = h('div', { className: 'savebar', hidden: true }, h('span', { className: 'soft' }, t('Hay cambios sin guardar')), h('div', { className: 'actions' }, button(t('Descartar'), () => fill(data.policy)), button(t('Guardar y publicar'), async event => {
    const target = event.currentTarget, wrong = [controls.monthlyBudgetUSD, controls.retentionDays].find(node => !node.checkValidity());
    if (wrong) { wrong.focus(); wrong.reportValidity(); return; }
    target.disabled = true;
    try { await api('PUT', `/policy/${scope}`, { policy: read(), base: data.version }); say(t('Política publicada. Cada Mac la aplica en unos minutos.')); reload(); } catch (error) { say(error.message); target.disabled = false; }
  }, { kind: 'primary' })));
  const known = Object.fromEntries(Object.entries(data.policy).filter(([key]) => !(key in FLAGS) || floor[key] !== FLAGS[key][1]).filter(([key, value]) => !(key in FLAGS) || value === FLAGS[key][1]));
  function changed() { bar.hidden = !editable || sameText(read()) === sameText(known); }

  for (const [key, [label, limits, hint]] of Object.entries(FLAGS)) controls[key] = check(t(label), false, { hint: floor[key] === limits ? [icon('lock', 12), ' ', t('Lo fija la empresa')] : t(hint), onchange: changed });
  for (const [key, [, example]] of Object.entries(LISTS)) controls[key] = area({ rows: 3, placeholder: example, disabled: !editable, oninput: changed });
  controls.maximumAutonomy = select([['', t('Sin límite')], ...Object.entries(AUTONOMY).map(([key, label]) => [key, t(label)])], '', { disabled: !editable, onchange: changed });
  controls.monthlyBudgetUSD = input({ type: 'number', min: 0, step: 'any', disabled: !editable, placeholder: t('Sin límite'), oninput: changed });
  controls.retentionDays = input({ type: 'number', min: 1, step: 1, disabled: !editable, placeholder: t('Sin límite'), oninput: changed });
  const NAMES = { maximumAutonomy: [t('Hasta dónde puede llegar'), null], monthlyBudgetUSD: [t('Gasto mensual por persona, en dólares'), t('Se suma a los límites de Presupuestos y uso: manda el más bajo.')], retentionDays: [t('Días que se conservan los chats'), t('Después se borran de cada Mac.')] };
  const companyValue = key => floor[key] === undefined ? null : t('Empresa: %@', Array.isArray(floor[key]) ? floor[key].join(', ') : key === 'maximumAutonomy' ? t(AUTONOMY[floor[key]]) : number(floor[key]));
  const listField = key => field(t(LISTS[key][0]), controls[key], companyValue(key));
  fill(data.policy);

  const ruled = teams.filter(team => data.teams.includes(team.id)).map(team => team.name).join(', ');
  const extra = !isTeam && h('p', { className: 'hint' }, t('Equipos con reglas propias: %@.', ruled || t('ninguno')));
  return page(t('Política'), isTeam ? t('Un equipo solo puede ser más estricto que la empresa.') : t('Qué puede hacer Aster en los Mac de la empresa. Va firmada: cada Mac comprueba que viene de este Hub.'), null,
    teams.length > 0 && h('div', { className: 'filters' }, field(t('Reglas de'), select([['company', t('Toda la empresa')], ...teams.map(team => [team.id, team.name])], scope, { onchange: event => { location.hash = `#/politica${event.target.value === 'company' ? '' : `/${event.target.value}`}`; } })), extra),
    GROUPS.map(([title, flags, lists, others]) => section(t(title), {}, h('div', null, flags.map(key => controls[key])), lists.length > 0 && h('div', { className: 'form' }, h('div', { className: 'pair' }, lists.map(listField)), h('p', { className: 'hint' }, t('Uno por línea. El asterisco vale por cualquier texto. Vacío: sin restricción.'))), others.length > 0 && h('div', { className: 'form' }, h('div', { className: 'pair' }, others.map(key => field(NAMES[key][0], controls[key], [NAMES[key][1], companyValue(key)].filter(Boolean).join(' '))))))),
    data.versions.length > 0 && section(t('Versiones'), {}, h('ul', { className: 'rows' }, data.versions.slice(0, 20).map((version, index) => h('li', null, h('div', null, when(version.created), h('div', { className: 'hint' }, version.author)), index === 0 ? h('span', { className: 'soft' }, t('Actual')) : editable && button(t('Recuperar'), () => { fill(version.policy); say(t('Revisa los cambios y guárdalos.')); scrollTo(0, 0); }, { kind: 'plain' }))))), bar);
}
