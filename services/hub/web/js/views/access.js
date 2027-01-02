import { get, post } from '../api.js';
import { h, svg } from '../dom.js';
import { button, field, form, input, secret, check } from '../parts.js';
import { available, usePasskey } from '../passkeys.js';
import { qr, qrPath } from '../qr.js';
import { language, setLanguage, t } from '../text.js';

const gate = (title, intro, wide, ...content) => h('div', { className: `gate ${wide ? 'wide' : ''}` }, h('main', null, h('header', null, h('h1', { tabindex: '-1' }, title), intro && h('p', { className: 'soft' }, intro)), content,
  h('div', { className: 'foot' }, button(language === 'en' ? 'Español' : 'English', () => setLanguage(language === 'en' ? 'es' : 'en'), { kind: 'plain', mark: 'globe', lang: language === 'en' ? 'es' : 'en' }))));
const codeInput = () => input({ inputmode: 'numeric', autocomplete: 'one-time-code', required: true, className: 'number' });

/** Password with the second step, a passkey or the company account. */
export async function signIn(problem, enter) {
  const { name, sso } = await get('/start').catch(() => ({ name: 'Aster Hub', sso: false }));
  const place = h('div', { className: 'form' }), alert = h('p', { className: 'alert', role: 'alert' }, problem);
  const email = input({ type: 'email', autocomplete: 'username webauthn', required: true }), password = input({ type: 'password', autocomplete: 'current-password', required: true });
  function askCode(ticket) {
    const code = codeInput();
    place.replaceChildren(form([field(t('Código de tu app de autenticación'), code, t('También sirve uno de tus códigos de recuperación.'))], { label: t('Entrar'), submit: async () => {
      try { await post('/login/code', { ticket, code: code.value.trim() }); } catch (error) { if (error.status === 401) code.value = ''; throw error; }
      await enter();
    }, extra: [button(t('Volver'), () => start())] }));
    code.focus();
  }
  function start() {
    const passkey = available() && button(t('Usar una llave de acceso'), async () => { alert.textContent = ''; try { if (await usePasskey()) await enter(); } catch (error) { alert.textContent = error.message; } }, { kind: 'wide' });
    place.replaceChildren(...[
      sso && h('a', { className: 'button primary wide', href: '/admin/v1/login/sso' }, t('Entrar con la cuenta de empresa')), passkey, (sso || passkey) && h('div', { className: 'or' }, t('o')),
      form([field(t('Correo'), email), field(t('Contraseña'), password)], { label: t('Continuar'), kind: sso ? '' : 'primary', submit: async () => { alert.textContent = ''; askCode((await post('/login', { email: email.value, password: password.value })).ticket); password.value = ''; } }),
    ].filter(Boolean));
  }
  start();
  return gate(t('Entrar en %@', name), null, false, alert, place);
}

/** The first visit from a one-time link: password, second step and recovery codes. */
export async function welcome(token, enter) {
  let person;
  try { person = await post('/welcome', { token }); } catch (error) { return gate(t('Este enlace no sirve'), error.message, false, h('a', { className: 'button', href: '#/entrar' }, t('Ir a la entrada'))); }
  const cells = qr(person.uri), password = input({ type: 'password', autocomplete: 'new-password', required: true, minlength: 12 }), code = codeInput(), place = h('div', { className: 'form' });
  const done = codes => {
    const saved = check(t('Los he guardado'), false), go = button(t('Entrar en el panel'), () => enter(), { kind: 'primary', disabled: true });
    saved.box.addEventListener('change', () => { go.disabled = !saved.box.checked; });
    place.replaceChildren(h('h2', { tabindex: '-1' }, t('Guarda tus códigos de recuperación')), h('p', { className: 'soft' }, t('Si pierdes el teléfono, cada uno te deja entrar una vez. No se vuelven a mostrar.')), h('div', { className: 'card' }, h('ul', { className: 'codes' }, codes.map(value => h('li', null, h('code', null, value))))), button(t('Copiar todos'), async () => { await navigator.clipboard.writeText(codes.join('\n')); }, { mark: 'copy' }), saved, go);
    place.querySelector('h2').focus();
  };
  place.append(form([
    h('input', { type: 'hidden', autocomplete: 'username', value: person.email }),
    field(t('Elige una contraseña'), password, t('Al menos 12 caracteres. Varias palabras seguidas funcionan bien.')),
    h('div', { className: 'field' }, h('span', { className: 'name' }, t('Escanea este código con tu app de autenticación')), h('div', { className: 'qr' }, svg('svg', { viewBox: `0 0 ${cells.length} ${cells.length}`, role: 'img', 'aria-label': t('Código QR con la clave que aparece debajo'), 'shape-rendering': 'crispEdges' }, svg('path', { d: qrPath(cells), fill: '#000' }))), h('details', null, h('summary', null, t('No puedo escanearlo')), secret(person.secret))),
    field(t('Escribe el código de 6 cifras que muestra'), code),
  ], { label: t('Guardar y seguir'), submit: async () => { done((await post('/welcome/finish', { token, password: password.value, code: code.value.trim() })).recovery_codes); } }));
  return gate(t('Hola, %@', person.name), t('Prepara tu acceso al panel: %@', person.email), true, place);
}
