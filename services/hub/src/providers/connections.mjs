import { HubError, fail, invalid, notFound } from '../core/errors.mjs';
import { DAY, HOUR, iso } from '../core/time.mjs';
import { lookup } from './prices.mjs';
import { authHeaders, endpoint, vendors } from './vendors.mjs';

/** The company's connections and the models each one offers. */
export function createConnections({ db, vault, network, audit, log, now }) {
  /** Read on every model request, so kept decoded; any change drops it. */
  let cache = null;
  const forget = () => { cache = null; };

  function load() {
    if (cache) return cache;
    cache = new Map();
    for (const row of db.all('SELECT * FROM connections ORDER BY name COLLATE NOCASE')) {
      const vendor = vendors[row.vendor], models = new Map();
      for (const model of db.all('SELECT * FROM models WHERE connection = ? ORDER BY name COLLATE NOCASE', row.id)) {
        const override = model.override && JSON.parse(model.override), listed = model.pricing && JSON.parse(model.pricing);
        models.set(model.id, {
          id: model.id, name: model.name, context: model.context, maxOutput: model.max_output, capabilities: JSON.parse(model.capabilities), enabled: Boolean(model.enabled), manual: Boolean(model.manual), override,
          // A connection that does not charge per token has a known price: zero.
          pricing: override ?? (row.metered ? listed : { input: 0, output: 0 }), source: override ? 'manual' : row.metered ? model.price_source : 'free',
        });
      }
      cache.set(row.id, {
        id: row.id, name: row.name, vendor: row.vendor, baseURL: row.base_url, apis: JSON.parse(row.apis), metered: Boolean(row.metered), teams: row.teams && JSON.parse(row.teams), enabled: Boolean(row.enabled),
        created: row.created, health: row.health, healthDetail: row.health_detail, checked: row.checked, synced: row.synced, hasKey: Boolean(row.key),
        auth: authHeaders(vendor.auth, row.key && vault.open(row.key, `connection:${row.id}`)), listAuth: authHeaders(vendor.listAuth ?? vendor.auth, row.key && vault.open(row.key, `connection:${row.id}`)), models,
      });
    }
    return cache;
  }
  const required = id => load().get(id) ?? (() => { throw notFound('Esa conexión no existe.', 'That connection does not exist.'); })();

  const present = connection => ({
    id: connection.id, name: connection.name, vendor: connection.vendor, base_url: connection.baseURL, apis: connection.apis, metered: connection.metered, teams: connection.teams, enabled: connection.enabled, has_key: connection.hasKey,
    health: { state: connection.health, detail: connection.healthDetail, checked: iso(connection.checked) }, synced: iso(connection.synced),
    models: { total: connection.models.size, enabled: [...connection.models.values()].filter(model => model.enabled).length, unpriced: [...connection.models.values()].filter(model => model.enabled && !model.pricing).length },
  });
  const presentModel = model => ({ id: model.id, name: model.name, context: model.context, max_output: model.maxOutput, capabilities: model.capabilities, enabled: model.enabled, manual: model.manual, pricing: model.pricing ?? null, price_source: model.source });

  function setHealth(id, state, detail = null) {
    const row = db.get('SELECT health, health_detail, checked FROM connections WHERE id = ?', id);
    // Only changes are written: this runs after every model request.
    if (!row || (row.health === state && row.health_detail === detail && now() - (row.checked ?? 0) < HOUR)) return;
    db.run('UPDATE connections SET health = ?, health_detail = ?, checked = ? WHERE id = ?', state, detail, now(), id);
    const cached = cache?.get(id);
    if (cached) Object.assign(cached, { health: state, healthDetail: detail, checked: now() });
  }

  async function ask(connection, path, options = {}) {
    const { status, value } = await network.json(endpoint(connection.baseURL, path), {
      internal: true, idle: 20_000, limit: 32 << 20, ...options,
      headers: { ...connection.listAuth, ...(connection.vendor === 'anthropic' && { 'anthropic-version': '2023-06-01' }) },
    });
    if (status === 401 || status === 403) throw new HubError('unauthorized', 'El proveedor no acepta la clave. Comprueba que está activa y cámbiala aquí.', 'The provider does not accept the key. Check that it is active and change it here.', { status: 400 });
    if (status < 200 || status > 299 || value === undefined) throw new HubError('server', `El proveedor ha respondido con el estado ${status}. Comprueba la dirección.`, `The provider answered with status ${status}. Check the address.`, { status: 400 });
    return value;
  }

  /** Asks the vendor which models exist now. What the company decided about each one is kept. */
  async function sync(id) {
    const connection = required(id), vendor = vendors[connection.vendor];
    if (!vendor.list) return { added: 0, removed: 0, total: connection.models.size };
    try {
      let found = [], path = vendor.list;
      for (let page = 0; path && page < 20; page++) {
        const body = await ask(connection, path);
        found.push(...vendor.read(body));
        const [key, cursor] = body.has_more && body.last_id ? [connection.vendor === 'anthropic' ? 'after_id' : 'after', body.last_id] : ['pageToken', body.nextPageToken];
        path = cursor ? `${vendor.list}${vendor.list.includes('?') ? '&' : '?'}${key}=${encodeURIComponent(cursor)}` : null;
      }
      if (vendor.detail) {
        found = (await Promise.all(found.slice(0, 200).map(async model => ({ ...model, ...vendor.detail.read(await ask(connection, vendor.detail.path, { method: 'POST', body: vendor.detail.body(model.id) }).catch(() => null)) })))).filter(model => model.chat !== false);
      }
      const result = store(id, found);
      setHealth(id, 'ok');
      return result;
    } catch (error) {
      setHealth(id, 'failed', error instanceof HubError ? error.es : `No se puede conectar (${error.code ?? 'red'}).`);
      if (error instanceof HubError) throw error;
      throw new HubError('network', 'No se puede conectar con el proveedor. Comprueba la dirección y la salida a Internet del servidor.', 'The provider cannot be reached. Check the address and the server’s way out to the Internet.');
    }
  }

  function store(id, found) {
    const connection = required(id), family = vendors[connection.vendor].prices ?? connection.vendor;
    let added = 0;
    const seen = new Set();
    const removed = db.tx(() => {
      for (const model of found) {
        if (typeof model.id !== 'string' || !model.id || model.id.length > 200 || seen.has(model.id)) continue;
        seen.add(model.id);
        save(connection, family, model, false);
        if (!connection.models.has(model.id)) added++;
      }
      let gone = 0;
      for (const model of connection.models.values()) if (!model.manual && !seen.has(model.id)) { db.run('DELETE FROM models WHERE connection = ? AND id = ?', id, model.id); gone++; }
      db.run('UPDATE connections SET synced = ? WHERE id = ?', now(), id);
      return gone;
    });
    forget();
    return { added, removed, total: required(id).models.size };
  }
  function save(connection, family, model, manual) {
    const known = lookup(family, model.id), pricing = model.pricing ?? known?.pricing;
    db.run(`INSERT INTO models(connection, id, name, context, max_output, capabilities, pricing, price_source, manual) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(connection, id) DO UPDATE SET name = excluded.name, context = excluded.context, max_output = excluded.max_output, capabilities = excluded.capabilities, pricing = excluded.pricing, price_source = excluded.price_source`,
    connection.id, model.id, (model.name ?? model.id).slice(0, 200), model.context ?? known?.context ?? null, model.max_output ?? known?.max_output ?? null,
    JSON.stringify(model.capabilities ?? known?.capabilities ?? []), pricing ? JSON.stringify(pricing) : null, model.pricing ? 'provider' : known ? 'catalog' : null, manual ? 1 : 0);
  }
  function check(input, vendor) {
    if (!vendor) throw invalid('vendor: ese proveedor no existe.', 'vendor: that provider does not exist.');
    if (!input.base_url) throw invalid('base_url: escribe la dirección de tu servidor.', 'base_url: write the address of your server.');
    const url = network.parse(input.base_url, { internal: true });
    if (url.search || url.hash) throw invalid('base_url: no puede llevar parámetros.', 'base_url: it cannot carry parameters.');
    // Outside the company's network, plain http can be read by anyone on the way.
    if (url.protocol === 'http:' && !network.isInternal(url.hostname)) throw invalid('base_url: usa https. Con http solo se admiten los servidores de HUB_PRIVATE_HOSTS.', 'base_url: use https. Plain http is only accepted for the servers in HUB_PRIVATE_HOSTS.');
    for (const team of input.teams ?? []) if (!db.get('SELECT 1 AS found FROM teams WHERE id = ?', team)) throw invalid('teams: uno de los equipos no existe.', 'teams: one of the teams does not exist.');
    return url.href.replace(/\/+$/, '');
  }

  return {
    all: () => load(), required, present, presentModel, sync, setHealth,
    vendors: () => Object.entries(vendors).map(([id, vendor]) => ({ id, name: vendor.name, base_url: vendor.base, apis: Object.keys(vendor.apis), editable: Boolean(vendor.editable), keyless: Boolean(vendor.keyless), choose: Boolean(vendor.choose), manual: !vendor.list, metered: vendor.metered !== false })),
    create(input, actor) {
      const vendor = vendors[input.vendor];
      const base = check({ ...input, base_url: input.base_url || vendor?.base }, vendor);
      if (!input.key && !vendor.keyless) throw invalid('key: escribe la clave del proveedor.', 'key: write the provider’s key.');
      if (load().has(input.id)) throw invalid('id: ya hay una conexión con ese identificador.', 'id: there is already a connection with that identifier.');
      const apis = vendor.choose && input.apis?.length ? input.apis : vendor.choose ? ['chat'] : Object.keys(vendor.apis);
      db.tx(() => {
        db.run('INSERT INTO connections(id, name, vendor, base_url, key, apis, metered, teams, enabled, created) VALUES(?, ?, ?, ?, ?, ?, ?, ?, 1, ?)', input.id, input.name, input.vendor, base,
          input.key ? vault.seal(input.key, `connection:${input.id}`) : null, JSON.stringify(apis), (input.metered ?? vendor.metered !== false) ? 1 : 0, input.teams ? JSON.stringify(input.teams) : null, now());
        audit.record({ action: 'connection.create', user: actor.id, target: input.id, detail: { vendor: input.vendor, address: base } });
      });
      forget();
      return present(required(input.id));
    },
    update(id, changes, actor) {
      const before = required(id), vendor = vendors[before.vendor];
      const base = check({ base_url: before.baseURL, key: before.hasKey, ...changes }, vendor);
      // Otherwise whoever changes the address could read the stored key on a server of their own.
      if (base !== before.baseURL && before.hasKey && !changes.key) throw invalid('key: al cambiar la dirección hay que escribir otra vez la clave.', 'key: when the address changes, the key has to be written again.');
      const next = { name: before.name, metered: before.metered, teams: before.teams, enabled: before.enabled, apis: before.apis, ...changes };
      db.tx(() => {
        db.run('UPDATE connections SET name = ?, base_url = ?, metered = ?, teams = ?, enabled = ?, apis = ? WHERE id = ?', next.name, base, next.metered ? 1 : 0, next.teams ? JSON.stringify(next.teams) : null, next.enabled ? 1 : 0, JSON.stringify(vendor.choose ? next.apis : before.apis), id);
        if (changes.key) db.run("UPDATE connections SET key = ?, health = 'unknown', health_detail = NULL WHERE id = ?", vault.seal(changes.key, `connection:${id}`), id);
        audit.record({ action: 'connection.update', user: actor.id, target: id, detail: { ...Object.fromEntries(Object.keys(changes).filter(key => key !== 'key').map(key => [key, JSON.stringify(changes[key])])), ...(changes.key && { key: 'changed' }) } });
      });
      forget();
      return present(required(id));
    },
    remove(id, actor) {
      required(id);
      db.tx(() => { db.run('DELETE FROM connections WHERE id = ?', id); audit.record({ action: 'connection.delete', user: actor.id, target: id }); });
      forget();
    },
    addModel(id, input, actor) {
      const connection = required(id);
      if (connection.models.has(input.id)) throw invalid('id: ese modelo ya está en la lista.', 'id: that model is already in the list.');
      const { based_on: source, pricing, ...model } = input;
      const family = vendors[connection.vendor].prices ?? connection.vendor, known = source && lookup(family, source);
      db.tx(() => {
        save(connection, family, { ...known, ...model }, true);
        if (pricing) db.run('UPDATE models SET override = ? WHERE connection = ? AND id = ?', JSON.stringify(pricing), id, input.id);
        audit.record({ action: 'model.add', user: actor.id, target: `${id}/${input.id}` });
      });
      forget();
      return presentModel(required(id).models.get(input.id));
    },
    /** `pricing: null` goes back to the known price. */
    updateModel(id, model, changes, actor) {
      const found = required(id).models.get(model);
      if (!found) throw notFound('Ese modelo no existe en esta conexión.', 'That model does not exist in this connection.');
      db.tx(() => {
        if (changes.enabled !== undefined) db.run('UPDATE models SET enabled = ? WHERE connection = ? AND id = ?', changes.enabled ? 1 : 0, id, model);
        if (changes.pricing !== undefined) db.run('UPDATE models SET override = ? WHERE connection = ? AND id = ?', changes.pricing && JSON.stringify(changes.pricing), id, model);
        audit.record({ action: 'model.update', user: actor.id, target: `${id}/${model}`, detail: { enabled: changes.enabled, price: changes.pricing === undefined ? undefined : JSON.stringify(changes.pricing) } });
      });
      forget();
      return presentModel(required(id).models.get(model));
    },
    removeModel(id, model, actor) {
      if (!required(id).models.get(model)?.manual) fail('invalid_input', 'Solo se quitan los modelos añadidos a mano. Desactiva este para que nadie lo use.', 'Only models added by hand can be removed. Turn this one off so nobody uses it.');
      db.tx(() => { db.run('DELETE FROM models WHERE connection = ? AND id = ?', id, model); audit.record({ action: 'model.remove', user: actor.id, target: `${id}/${model}` }); });
      forget();
    },
    /** For the scheduler: one refresh a day per connection. */
    nextSync: () => { const times = [...load().values()].filter(connection => connection.enabled && vendors[connection.vendor].list).map(connection => Math.max(connection.synced ?? 0, connection.checked ?? 0) + DAY); return times.length ? Math.min(...times) : null; },
    async syncDue() {
      for (const connection of [...load().values()]) {
        if (!connection.enabled || !vendors[connection.vendor].list || Math.max(connection.synced ?? 0, connection.checked ?? 0) + DAY > now()) continue;
        try { await sync(connection.id); } catch (error) { log.warn('Model list not refreshed', { connection: connection.id, code: error.code }); }
      }
    },
  };
}
