import { api, get, post } from '../api.js';
import { button, confirm, doing, edit, empty, facts, field, input, live, page, say, section, table } from '../parts.js';
import { available, createPasskey } from '../passkeys.js';
import { ago, t, when } from '../text.js';
import { role } from '../words.js';

const METHODS = { 'password+code': 'Contraseña y código', 'password+recovery': 'Código de recuperación', passkey: 'Llave de acceso', sso: 'Cuenta de empresa', link: 'Enlace de acceso' };
/** The browser and the system, from the long text browsers send. */
const browser = agent => { const name = /Edg\//.test(agent) ? 'Edge' : /Firefox\//.test(agent) ? 'Firefox' : /Chrome\//.test(agent) ? 'Chrome' : /Safari\//.test(agent) ? 'Safari' : null, system = /iPhone|iPad/.test(agent) ? 'iOS' : /Mac OS X/.test(agent) ? 'macOS' : /Windows/.test(agent) ? 'Windows' : /Android/.test(agent) ? 'Android' : /Linux/.test(agent) ? 'Linux' : null; return [name, system].filter(Boolean).join(' · ') || t('Desconocido'); };

export async function account({ session }) {
  const { user } = session;
  const content = live(async refresh => {
    const { sessions, passkeys } = await get('/account');
    const add = () => { const name = input({ required: true, maxlength: 80, value: browser(navigator.userAgent) }); edit(t('Añadir una llave de acceso'), [field(t('Nombre'), name, t('Para reconocerla después: por ejemplo, el nombre del equipo.'))], { label: t('Continuar'), submit: async () => { if (await createPasskey(name.value)) { say(t('Llave guardada')); refresh(); } } }); };
    return [
      section(t('Llaves de acceso'), { intro: t('Entra con la huella, la cara o el PIN del equipo, sin contraseña.'), actions: [available() && button(t('Añadir llave'), add, { mark: 'plus' })] },
        passkeys.length ? table([{ label: t('Nombre'), cell: row => row.name }, { label: t('Último uso'), cell: row => ago(row.used) }, { label: '', end: true, cell: row => button(t('Quitar'), () => confirm(t('¿Quitar «%@»?', row.name), t('Ya no podrás entrar con ella.'), t('Quitar'), async () => { await api('DELETE', `/account/passkeys/${encodeURIComponent(row.id)}`); refresh(); }), { kind: 'plain' }) }], passkeys, { caption: t('Llaves de acceso') }) : empty(t('Todavía no tienes ninguna.'))),
      section(t('Sesiones abiertas'), {}, table([{ label: t('Navegador'), cell: row => row.current ? `${browser(row.agent)} (${t('esta')})` : browser(row.agent) }, { label: t('Entró con'), extra: true, cell: row => t(METHODS[row.method] ?? row.method) }, { label: t('Abierta'), extra: true, cell: row => when(row.created) }, { label: t('Última actividad'), cell: row => ago(row.seen) }, { label: '', end: true, cell: row => row.current ? null : button(t('Cerrar'), doing(async () => { await api('DELETE', `/account/sessions/${row.id}`); refresh(); }, t('Sesión cerrada')), { kind: 'plain' }) }], sessions, { caption: t('Sesiones abiertas') })),
    ];
  });
  const change = () => {
    const current = input({ type: 'password', autocomplete: 'current-password', required: true }), next = input({ type: 'password', autocomplete: 'new-password', required: true, minlength: 12 });
    edit(t('Cambiar la contraseña'), [field(t('Contraseña actual'), current), field(t('Contraseña nueva'), next, t('Al menos 12 caracteres. Varias palabras seguidas funcionan bien.'))], { label: t('Cambiar'), submit: async () => { await post('/account/password', { current: current.value, password: next.value }); say(t('Contraseña cambiada. Las demás sesiones se han cerrado.')); content.refresh(); } });
  };
  return page(t('Mi cuenta'), null, [user.access.password && button(t('Cambiar la contraseña'), change)], facts([[t('Nombre'), user.name], [t('Correo'), user.email], [t('Permiso'), role(user.role)]]), content);
}
