import { api, get, post, query } from '../api.js';
import { h } from '../dom.js';
import { button, check, confirm, doing, edit, empty, facts, field, input, live, page, pager, say, search, section, select, state, table } from '../parts.js';
import { ago, compact, date, dollars, number, t } from '../text.js';

const health = row => !row.enabled ? state('paused', t('Desactivada')) : row.health.state === 'ok' ? state('positive', t('Funciona')) : row.health.state === 'failed' ? state('danger', t('No responde')) : state('waiting', t('Sin comprobar'));
const price = value => value === null || value === undefined ? '—' : dollars(value);
const APIS = [['chat', 'Chat Completions'], ['responses', 'Responses'], ['messages', 'Messages']];

function connectionForm(row, vendors, teams, submit) {
  const vendor = select(vendors.map(item => [item.id, item.name]), row?.vendor ?? vendors[0].id), name = input({ required: true, maxlength: 80, value: row?.name }), id = input({ required: true, maxlength: 40, pattern: '[a-z0-9][a-z0-9\\-]*', title: t('Usa minúsculas, números y guiones.'), autocapitalize: 'off' }), base = input({ type: 'url', value: row?.base_url, placeholder: 'https://', autocapitalize: 'off' }), key = input({ type: 'password', autocomplete: 'off' });
  const metered = check(t('Cobra por uso'), row?.metered ?? true, { hint: t('Quítalo en servidores propios: su uso se registra sin gasto.') }), apis = APIS.map(([value, label]) => [value, check(label, row ? row.apis.includes(value) : value === 'chat')]);
  const everyone = check(t('Disponible para toda la empresa'), !row?.teams), chosen = teams.map(team => [team.id, check(team.name, row?.teams?.includes(team.id) ?? false)]);
  const baseField = field(t('Dirección'), base, t('Un servidor dentro de tu red debe estar en HUB_PRIVATE_HOSTS.')), keyField = field(t('Clave'), key, row?.has_key ? t('Déjala vacía para conservar la actual.') : t('Se guarda cifrada y no se vuelve a mostrar.')), choice = h('fieldset', { className: 'field' }, h('legend', { className: 'name' }, t('Qué entiende el servidor')), apis.map(([, node]) => node)), which = h('div', null, chosen.map(([, node]) => node));
  let touched = Boolean(row);
  const adapt = () => {
    const kind = vendors.find(item => item.id === vendor.value);
    if (!touched) { name.value = kind.name; id.value = kind.id; metered.box.checked = kind.metered; if (kind.editable) base.value = kind.base_url ?? ''; }
    baseField.hidden = !kind.editable; choice.hidden = !kind.choose; base.required = kind.editable; key.required = !row && !kind.keyless;
    which.hidden = everyone.box.checked;
  };
  for (const node of [name, id]) node.addEventListener('input', () => { touched = true; });
  vendor.addEventListener('change', () => { touched = Boolean(row); adapt(); });
  everyone.box.addEventListener('change', adapt);
  adapt();
  return edit(row ? t('Editar conexión') : t('Conectar un proveedor'), [
    !row && field(t('Proveedor'), vendor), baseField, keyField, field(t('Nombre'), name), !row && field(t('Identificador'), id, t('Va delante de cada modelo, como en openai/modelo. No se puede cambiar.')), choice, metered, teams.length > 0 && h('div', null, everyone, which),
  ], { label: row ? t('Guardar') : t('Conectar'), submit: () => {
    const kind = vendors.find(item => item.id === vendor.value), some = chosen.filter(([, node]) => node.box.checked).map(([team]) => team);
    if (!everyone.box.checked && !some.length) throw new Error(t('Elige al menos un equipo.'));
    return submit({ name: name.value, metered: metered.box.checked, teams: everyone.box.checked ? null : some, ...(kind.editable && { base_url: base.value }), ...(key.value && { key: key.value.trim() }), ...(kind.choose && { apis: apis.filter(([, node]) => node.box.checked).map(([value]) => value) }), ...(!row && { id: id.value, vendor: vendor.value }) });
  } });
}
const amount = value => input({ type: 'number', min: 0, max: 100000, step: 'any', inputmode: 'decimal', value: value ?? undefined });
function priceForm(connection, model, done) {
  const fields = { input: amount(model.pricing?.input), output: amount(model.pricing?.output), cached_input: amount(model.pricing?.cached_input), cache_write: amount(model.pricing?.cache_write) };
  fields.input.required = fields.output.required = true;
  const path = `/connections/${connection}/models/${encodeURIComponent(model.id)}`;
  edit(t('Precio de %@', model.name), [h('p', { className: 'soft' }, t('Dólares por millón de tokens.')), h('div', { className: 'pair' }, field(t('Entrada'), fields.input), field(t('Salida'), fields.output)), h('div', { className: 'pair' }, field(t('Entrada en caché'), fields.cached_input), field(t('Escritura en caché'), fields.cache_write)),
    model.price_source === 'manual' && button(t('Volver al precio conocido'), doing(async event => { const open = event.target.closest('dialog'); await api('PATCH', path, { pricing: null }); open.close(); done(); }))],
  { submit: async () => { await api('PATCH', path, { pricing: Object.fromEntries(Object.entries(fields).filter(([, node]) => node.value !== '').map(([key, node]) => [key, Number(node.value)])) }); say(t('Precio guardado')); done(); } });
}

async function detail(id, { can, reload }) {
  const [{ connections: all, vendors, prices_checked: checked }, { teams }] = await Promise.all([get('/connections'), get('/teams')]), row = all.find(item => item.id === id);
  if (!row) return page({ text: t('Esa conexión ya no existe'), back: '#/conexiones', backLabel: t('Conexiones') });
  const path = `/connections/${row.id}`, vendor = vendors.find(item => item.id === row.vendor), filters = { offset: 0 }, patch = body => api('PATCH', path, body);
  const models = live(async refresh => {
    const { models: found, total } = await get(`${path}/models${query({ ...filters, limit: 50 })}`);
    if (!found.length) return empty(filters.q || filters.only ? t('Ningún modelo coincide.') : vendor.manual ? t('Este proveedor no publica su lista. Añade los modelos a mano.') : t('Aún no hay modelos. Actualiza la lista o añádelos a mano.'));
    return [table([
      { label: t('Modelo'), cell: model => [model.name, model.name !== model.id && h('span', { className: 'second mono' }, model.id)] }, { label: t('Contexto'), end: true, extra: true, cell: model => model.context ? compact(model.context) : '—' },
      { label: t('Entrada / salida'), end: true, cell: model => !row.metered ? t('Sin gasto') : model.pricing ? `${price(model.pricing.input)} / ${price(model.pricing.output)}` : state('warning', t('Sin precio')) }, { label: '', end: true, extra: true, cell: model => can('admin') && row.metered && button(t('Precio'), () => priceForm(row.id, model, refresh), { kind: 'plain', 'aria-label': t('Precio de %@', model.name) }) },
      { label: t('Activo'), end: true, cell: model => { const box = check(h('span', { className: 'visually-hidden' }, t('Permitir %@', model.name)), model.enabled, { disabled: !can('admin') }).box; box.setAttribute('aria-label', t('Permitir %@', model.name)); box.addEventListener('change', async () => { try { await api('PATCH', `${path}/models/${encodeURIComponent(model.id)}`, { enabled: box.checked }); } catch (error) { box.checked = !box.checked; say(error.message); } }); return box; } },
    ], found, { caption: t('Modelos') }), pager({ total, limit: 50, offset: filters.offset }, offset => { filters.offset = offset; refresh(); })];
  });
  const change = key => value => { filters[key] = value; filters.offset = 0; models.refresh(); };
  const add = () => { const name = input({ required: true, maxlength: 200, autocapitalize: 'off' }), based = input({ maxlength: 200, autocapitalize: 'off' }), context = input({ type: 'number', min: 1 }); edit(t('Añadir modelo'), [field(t('Identificador'), name, vendor.id === 'azure' ? t('El nombre del despliegue.') : t('Como lo escribe el proveedor.')), field(t('Basado en'), based, t('El modelo original, si el nombre no lo dice: sirve para conocer su precio.')), field(t('Contexto'), context, t('En tokens. Opcional.'))], { label: t('Añadir'), submit: async () => { await post(`${path}/models`, { id: name.value.trim(), ...(based.value && { based_on: based.value.trim() }), ...(context.value && { context: Number(context.value) }) }); models.refresh(); } }); };
  return page({ text: row.name, back: '#/conexiones', backLabel: t('Conexiones') }, null, can('admin') && [!vendor.manual && button(t('Actualizar modelos'), doing(async () => { await post(`${path}/sync`); reload(); }, t('Lista actualizada'))), button(t('Editar'), () => connectionForm(row, vendors, teams, async body => { await patch(body); reload(); }))],
    facts([[t('Estado'), [health(row), row.health.state === 'failed' && h('div', { className: 'hint' }, row.health.detail)]], [t('Proveedor'), vendor.name], [t('Dirección'), h('span', { className: 'mono' }, row.base_url)], [t('Identificador'), h('span', { className: 'mono' }, row.id)], [t('Quién la usa'), row.teams ? row.teams.map(team => teams.find(item => item.id === team)?.name).filter(Boolean).join(', ') : t('Toda la empresa')], !vendor.manual && [t('Lista actualizada'), ago(row.synced)]]),
    section(t('Modelos'), { intro: row.metered && t('Precios en dólares por millón de tokens, comprobados el %@. Los que indiques a mano tienen prioridad.', date(checked)), actions: [can('admin') && button(t('Añadir modelo'), add, { mark: 'plus' })] }, h('div', { className: 'filters' }, search(t('Buscar un modelo'), change('q')), select([['', t('Todos')], ['enabled', t('Activos')], ['unpriced', t('Sin precio')]], '', { 'aria-label': t('Mostrar'), onchange: event => change('only')(event.target.value) })), models),
    can('admin') && h('div', { className: 'actions' }, button(row.enabled ? t('Desactivar') : t('Activar'), doing(async () => { await patch({ enabled: !row.enabled }); reload(); })), button(t('Eliminar'), () => confirm(t('¿Eliminar «%@»?', row.name), t('Nadie podrá usar sus modelos y la clave se borra. El uso registrado se conserva.'), t('Eliminar'), async () => { await api('DELETE', path); location.hash = '#/conexiones'; }), { kind: 'destructive' })));
}

export async function connections(context) {
  if (context.path[0]) return detail(context.path[0], context);
  const [{ connections: rows, vendors }, { teams }] = await Promise.all([get('/connections'), get('/teams')]);
  const add = label => button(label, () => connectionForm(null, vendors, teams, async body => { const { connection, problem } = await post('/connections', body); if (problem) say(problem); location.hash = `#/conexiones/${connection.id}`; }), { kind: 'primary', mark: 'plus' }), manage = context.can('admin');
  return page(t('Conexiones'), t('Los proveedores de modelos de la empresa. Nadie ve las claves: el Hub las usa por cada persona.'), [manage && rows.length > 0 && add(t('Conectar un proveedor'))],
    rows.length ? table([{ label: t('Conexión'), cell: row => [row.name, h('span', { className: 'second' }, vendors.find(item => item.id === row.vendor)?.name)] }, { label: t('Estado'), cell: health }, { label: t('Modelos activos'), end: true, extra: true, cell: row => t('%@ de %@', number(row.models.enabled), number(row.models.total)) }, { label: t('Quién la usa'), extra: true, cell: row => row.teams ? row.teams.map(team => teams.find(item => item.id === team)?.name).filter(Boolean).join(', ') : t('Toda la empresa') }], rows, { link: row => `#/conexiones/${row.id}`, caption: t('Conexiones') })
      : empty(t('Conecta el primer proveedor y sus modelos aparecerán en el Aster de cada persona.'), manage && add(t('Conectar un proveedor'))));
}
