import { t } from './text.js';

const ACTIONS = {
  'access.link': 'Enlace de acceso creado', 'access.passkey_add': 'Llave de acceso añadida', 'access.passkey_remove': 'Llave de acceso quitada', 'access.password': 'Contraseña cambiada', 'access.reset': 'Acceso al panel configurado', 'audit.export': 'Auditoría exportada',
  'budget.alert': 'Aviso de presupuesto', 'budget.block': 'Petición sin presupuesto', 'budget.update': 'Límite cambiado', 'connection.create': 'Conexión añadida', 'connection.delete': 'Conexión eliminada', 'connection.update': 'Conexión cambiada', 'device.code': 'Código de alta creado',
  'device.enroll': 'Dispositivo dado de alta', 'device.refresh': 'Acceso del dispositivo renovado', 'device.remove': 'Dispositivo desconectado', 'hub.create': 'Hub creado', 'lumi.create': 'Encargo creado', 'lumi.delete': 'Encargo eliminado', 'lumi.pause': 'Encargo en pausa', 'lumi.resume': 'Encargo reanudado',
  'lumi.run': 'Encargo revisado', 'lumi.update': 'Encargo cambiado', 'model.add': 'Modelo añadido', 'model.remove': 'Modelo quitado', 'model.request': 'Petición a un modelo', 'model.update': 'Modelo cambiado', 'policy.block': 'Petición bloqueada', 'policy.update': 'Política cambiada',
  'session.open': 'Sesión abierta', 'session.refused': 'Acceso rechazado', 'settings.update': 'Ajustes cambiados', 'sso.update': 'Acceso con cuenta de empresa cambiado', 'team.create': 'Equipo creado', 'team.update': 'Equipo cambiado', 'team.delete': 'Equipo eliminado', 'usage.export': 'Uso exportado',
  'user.create': 'Persona añadida', 'user.delete': 'Persona eliminada', 'user.link': 'Cuenta de empresa unida', 'user.update': 'Persona cambiada', 'webhook.create': 'Destino añadido', 'webhook.delete': 'Destino eliminado', 'webhook.update': 'Destino cambiado',
};
const FEATURES = { chat: 'Chat', lumi: 'Lumi', mission: 'Misiones', flow: 'Voz y dictado', system: 'Sistema', bench: 'Pruebas', other: 'Otros' };
const ROLES = { member: 'Miembro', auditor: 'Auditoría', admin: 'Administración', owner: 'Propiedad' };
const known = (list, key) => Object.hasOwn(list, key) ? t(list[key]) : key;
export const action = key => known(ACTIONS, key);
export const feature = key => known(FEATURES, key);
export const role = key => known(ROLES, key);
export const roles = Object.keys(ROLES).map(key => [key, t(ROLES[key])]);
