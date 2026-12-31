import { api, get, query } from '../api.js';
import { h } from '../dom.js';
import { button, doing, empty, live, page, pager, state, table } from '../parts.js';
import { ago, t, when } from '../text.js';

export async function assignments({ can }) {
  const view = { offset: 0, limit: 25 };
  return page(t('Encargos'), t('Lo que Lumi vigila en la web por cada persona, también con el Mac apagado. Las notas y el texto de cada encargo son personales y no se ven aquí.'), null, live(async refresh => {
    const { responsibilities, total } = await get(`/responsibilities${query(view)}`);
    if (!responsibilities.length) return empty(t('Nadie tiene encargos en el Hub. Se crean desde Aster, en el Mac de cada persona.'));
    return [table([
      { label: t('Encargo'), cell: row => [row.title, h('span', { className: 'second' }, row.person.name)] }, { label: t('Qué mira'), extra: true, cell: row => row.sources.join(', ') },
      { label: t('Estado'), cell: row => !row.enabled ? state('paused', t('En pausa')) : row.problem ? [state('warning', t('Con problemas')), h('span', { className: 'second' }, row.problem)] : state('positive', t('Activo')) },
      { label: t('Última vez'), extra: true, tight: true, cell: row => ago(row.last) }, { label: t('Próxima'), extra: true, tight: true, cell: row => when(row.next) },
      { label: '', end: true, cell: row => can('admin') && button(row.enabled ? t('Pausar') : t('Reanudar'), doing(async () => { await api('PATCH', `/responsibilities/${row.id}`, { enabled: !row.enabled }); refresh(); }), { kind: 'plain' }) },
    ], responsibilities, { caption: t('Encargos') }), pager({ total, ...view }, offset => { view.offset = offset; refresh(); })];
  }));
}
