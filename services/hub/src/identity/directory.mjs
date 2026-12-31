import { randomUUID } from 'node:crypto';
import { fail, invalid, notFound } from '../core/errors.mjs';
import { iso } from '../core/time.mjs';

const ROW = 'SELECT u.*, t.name AS team_name FROM users u LEFT JOIN teams t ON t.id = u.team';

/** People, teams and who may change whom. */
export function createDirectory({ db, audit, now }) {
  const present = row => ({
    id: row.id, name: row.name, email: row.email, role: row.role, status: row.status, team: row.team && { id: row.team, name: row.team_name },
    created: iso(row.created), seen: iso(row.seen), devices: row.devices ?? undefined, access: { password: Boolean(row.password), sso: Boolean(row.subject) },
  });
  const user = id => db.get(`${ROW} WHERE u.id = ?`, id) ?? null;
  const required = id => user(id) ?? (() => { throw notFound('Esa persona no existe.', 'That person does not exist.'); })();
  const byEmail = email => db.get(`${ROW} WHERE u.email = ?`, email) ?? null;
  const owners = () => db.get("SELECT COUNT(*) AS total FROM users WHERE role = 'owner' AND status = 'active'").total;

  /** An admin looks after members and auditors; only an owner touches admins and owners. */
  function mayManage(actor, ...roles) {
    if (actor.role === 'owner' || (actor.role === 'admin' && roles.every(role => ['member', 'auditor'].includes(role)))) return;
    fail('denied', 'Solo una persona propietaria puede cambiar a administradores y propietarios.', 'Only an owner can change admins and owners.');
  }
  function checkTeam(id) {
    if (id && !db.get('SELECT 1 AS found FROM teams WHERE id = ?', id)) throw invalid('team: ese equipo no existe.', 'team: that team does not exist.');
  }
  function signOut(id) {
    db.run('DELETE FROM sessions WHERE user = ?', id);
    db.run('DELETE FROM devices WHERE user = ?', id);
    db.run('DELETE FROM links WHERE user = ?', id);
  }

  return {
    present, user, required, byEmail, mayManage, owners,
    touch(row) { if (now() - (row.seen ?? 0) > 300_000) db.run('UPDATE users SET seen = ? WHERE id = ?', now(), row.id); },
    list({ search, team, role, status }, { limit, offset }) {
      const clauses = [], values = [];
      const add = (sql, ...bound) => { clauses.push(sql); values.push(...bound); };
      if (search) { const like = `%${search.replace(/[\\%_]/g, '\\$&')}%`; add("(u.name LIKE ? ESCAPE '\\' OR u.email LIKE ? ESCAPE '\\')", like, like); }
      if (team === 'none') add('u.team IS NULL'); else if (team) add('u.team = ?', team);
      if (role) add('u.role = ?', role);
      if (status) add('u.status = ?', status);
      const where = clauses.length ? `WHERE ${clauses.join(' AND ')}` : '';
      return {
        total: db.get(`SELECT COUNT(*) AS total FROM users u ${where}`, ...values).total,
        users: db.all(`SELECT u.*, t.name AS team_name, (SELECT COUNT(*) FROM devices d WHERE d.user = u.id) AS devices FROM users u LEFT JOIN teams t ON t.id = u.team ${where} ORDER BY u.name COLLATE NOCASE, u.id LIMIT ? OFFSET ?`, ...values, limit, offset).map(present),
      };
    },
    /** @param {{name: string, email: string, role?: string, team?: string|null, subject?: string, status?: string}} person */
    create({ name, email, role = 'member', team = null, subject = null, status = 'invited' }, actor) {
      if (actor) mayManage(actor, role);
      if (byEmail(email)) throw invalid('email: ya hay una persona con ese correo.', 'email: there is already a person with that email.');
      checkTeam(team);
      const id = randomUUID();
      db.tx(() => {
        db.run('INSERT INTO users(id, email, name, role, team, status, created, subject) VALUES(?, ?, ?, ?, ?, ?, ?, ?)', id, email, name, role, team || null, status, now(), subject);
        audit.record({ action: 'user.create', actor: actor ? 'user' : 'hub', user: actor?.id, target: email, detail: { role, via: actor ? 'invitation' : subject ? 'sso' : 'setup' } });
      });
      return user(id);
    },
    update(id, changes, actor) {
      const row = required(id);
      if (actor) mayManage(actor, row.role, changes.role ?? row.role);
      const losesOwner = row.role === 'owner' && row.status === 'active' && ((changes.role ?? 'owner') !== 'owner' || (changes.status ?? 'active') !== 'active');
      if (losesOwner && owners() === 1) throw invalid('Tiene que quedar al menos una persona propietaria.', 'At least one owner has to remain.');
      if (actor?.id === id && changes.status === 'disabled') throw invalid('No puedes desactivar tu propia cuenta.', 'You cannot deactivate your own account.');
      checkTeam(changes.team);
      if (changes.email && byEmail(changes.email) && byEmail(changes.email).id !== id) throw invalid('email: ya hay una persona con ese correo.', 'email: there is already a person with that email.');
      const next = { ...row, ...changes, team: changes.team === undefined ? row.team : changes.team || null };
      // Someone who never finished joining goes back to "invited", not to "active".
      if (changes.status === 'active' && row.status === 'disabled') next.status = row.seen ? 'active' : 'invited';
      db.tx(() => {
        db.run('UPDATE users SET email = ?, name = ?, role = ?, team = ?, status = ? WHERE id = ?', next.email, next.name, next.role, next.team, next.status, id);
        if (next.status === 'disabled') signOut(id);
        else if (next.role !== row.role) db.run('DELETE FROM sessions WHERE user = ?', id);
        const changed = Object.keys(changes).filter(key => (row[key] ?? null) !== (next[key] ?? null));
        if (changed.length) audit.record({ action: 'user.update', actor: actor ? 'user' : 'hub', user: actor?.id, target: row.email, detail: Object.fromEntries(changed.map(key => [key, `${row[key] ?? '—'} → ${next[key] ?? '—'}`])) });
      });
      return user(id);
    },
    remove(id, actor) {
      const row = required(id);
      mayManage(actor, row.role);
      if (actor.id === id) throw invalid('No puedes eliminar tu propia cuenta.', 'You cannot delete your own account.');
      if (row.role === 'owner' && row.status === 'active' && owners() === 1) throw invalid('Tiene que quedar al menos una persona propietaria.', 'At least one owner has to remain.');
      db.tx(() => {
        db.run('DELETE FROM users WHERE id = ?', id);
        db.run("DELETE FROM budgets WHERE scope = 'user' AND target = ?", id);
        audit.record({ action: 'user.delete', user: actor.id, target: row.email });
      });
    },
    teams: () => db.all('SELECT t.id, t.name, t.created, COUNT(u.id) AS members FROM teams t LEFT JOIN users u ON u.team = t.id GROUP BY t.id ORDER BY t.name COLLATE NOCASE').map(row => ({ ...row, created: iso(row.created) })),
    team: id => db.get('SELECT * FROM teams WHERE id = ?', id) ?? null,
    saveTeam(id, name, actor) {
      const same = db.get('SELECT id FROM teams WHERE name = ?', name);
      if (same && same.id !== id) throw invalid('name: ya hay un equipo con ese nombre.', 'name: there is already a team with that name.');
      const before = id && db.get('SELECT * FROM teams WHERE id = ?', id);
      if (id && !before) throw notFound('Ese equipo no existe.', 'That team does not exist.');
      const team = id ?? randomUUID();
      db.tx(() => {
        db.run('INSERT INTO teams(id, name, created) VALUES(?, ?, ?) ON CONFLICT(id) DO UPDATE SET name = excluded.name', team, name, now());
        audit.record({ action: before ? 'team.update' : 'team.create', user: actor.id, target: name, detail: before ? { name: `${before.name} → ${name}` } : {} });
      });
      return { id: team, name };
    },
    removeTeam(id, actor) {
      const row = db.get('SELECT * FROM teams WHERE id = ?', id);
      if (!row) throw notFound('Ese equipo no existe.', 'That team does not exist.');
      // A connection limited to this team would otherwise be left open to nobody without saying so.
      const used = db.all('SELECT name, teams FROM connections WHERE teams IS NOT NULL').filter(connection => JSON.parse(connection.teams).includes(id));
      if (used.length) throw invalid(`Este equipo tiene acceso exclusivo a ${used.map(connection => connection.name).join(', ')}. Cambia antes esas conexiones.`, `This team has exclusive access to ${used.map(connection => connection.name).join(', ')}. Change those connections first.`);
      db.tx(() => {
        db.run('DELETE FROM teams WHERE id = ?', id);
        db.run('DELETE FROM policies WHERE scope = ?', id);
        db.run("DELETE FROM budgets WHERE scope = 'team' AND target = ?", id);
        audit.record({ action: 'team.delete', user: actor.id, target: row.name });
      });
    },
  };
}
