import { get, post, setCSRF, whenSignedOut } from './api.js';
import { h, icon } from './dom.js';
import { button, empty, page, say } from './parts.js';
import { language, setLanguage, t } from './text.js';
import { signIn, welcome } from './views/access.js';
import { account } from './views/account.js';
import { assignments } from './views/assignments.js';
import { audit } from './views/audit.js';
import { connections } from './views/connections.js';
import { overview } from './views/overview.js';
import { people } from './views/people.js';
import { policy } from './views/policy.js';
import { settings } from './views/settings.js';
import { usage } from './views/usage.js';

const SECTIONS = [
  ['resumen', 'home', 'Resumen', overview], ['personas', 'people', 'Personas y equipos', people], ['conexiones', 'plug', 'Conexiones', connections], ['politica', 'shield', 'Política', policy],
  ['uso', 'chart', 'Presupuestos y uso', usage], ['auditoria', 'list', 'Auditoría', audit], ['encargos', 'eye', 'Encargos', assignments], ['ajustes', 'gear', 'Ajustes', settings], ['cuenta', 'person', 'Mi cuenta', account],
];
const RANK = { auditor: 1, admin: 2, owner: 3 };
const app = document.getElementById('app');
let session = null, turn = 0;

function navigation(current) {
  const link = ([key, mark, label]) => h('a', { href: `#/${key}`, 'aria-current': key === current && 'page' }, icon(mark), t(label));
  const side = h('div', { className: 'side' },
    h('div', { className: 'bar' }, h('div', { className: 'brand' }, session.name), h('button', { type: 'button', className: 'button plain menu-button', 'aria-expanded': 'false', onclick: event => event.currentTarget.setAttribute('aria-expanded', String(side.classList.toggle('open'))) }, icon('menu'), t('Menú'))),
    h('nav', { 'aria-label': t('Secciones') }, SECTIONS.slice(0, -1).map(link)),
    h('div', { className: 'foot' }, link(SECTIONS.at(-1)),
      h('button', { type: 'button', className: 'item', lang: language === 'en' ? 'es' : 'en', onclick: () => setLanguage(language === 'en' ? 'es' : 'en') }, icon('globe'), language === 'en' ? 'Español' : 'English'),
      h('button', { type: 'button', className: 'item', onclick: () => post('/logout').catch(error => say(error.message)).finally(signedOut) }, icon('exit'), t('Cerrar sesión'))));
  return side;
}
function signedOut() { session = null; setCSRF(null); location.hash = '#/entrar'; route(); }
whenSignedOut(() => { say(t('Tu sesión ha terminado. Entra otra vez.')); signedOut(); });
async function enter(next = '#/resumen') {
  session = await get('/session');
  setCSRF(session.csrf);
  if (location.hash === next) route(); else location.hash = next;
}

async function route() {
  const mine = ++turn, [path, search] = location.hash.replace(/^#\/?/, '').split('?'), [key, ...rest] = path.split('/').map(decodeURIComponent);
  for (const open of document.querySelectorAll('dialog')) open.close();
  const show = node => { if (mine !== turn) return; app.replaceChildren(node); const title = node.querySelector('h1'); document.title = `${title?.textContent ?? ''} · Aster Hub`; title?.focus({ preventScroll: true }); scrollTo(0, 0); };
  if (key === 'bienvenida') return show(await welcome(rest[0], enter));
  if (!session) {
    try { session = await get('/session'); setCSRF(session.csrf); } catch { return show(await signIn(new URLSearchParams(search).get('error'), () => enter(SECTIONS.some(([name]) => name === key) ? location.hash : '#/resumen'))); }
  }
  const found = SECTIONS.find(([name]) => name === key) ?? SECTIONS[0], can = least => RANK[session.user.role] >= RANK[least];
  let content;
  try { content = await found[3]({ session, can, path: rest, reload: route }); } catch (error) { content = page(t(found[2]), null, null, empty(error.message, button(t('Probar otra vez'), route))); }
  show(h('div', { className: 'shell' }, navigation(found[0]), h('main', { className: 'content' }, content)));
}
addEventListener('hashchange', route);
route();
