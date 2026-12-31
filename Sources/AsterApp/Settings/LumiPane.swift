import AsterKit
import AsterPulse
import SwiftUI

struct LumiPane: View {
    @Environment(AppCore.self) private var core
    var managed: ManagedPolicy
    var body: some View {
        let lumi = core.panels.lumi
        WithSetting(read: { (try? await lumi.currentPreferences()) ?? LumiPreferences() }, write: { try await lumi.update($0) }) { setting in
            PaneForm(problem: setting.problem) { if let value = setting.value { LumiForm(value: value, setting: setting, managed: managed) } }
        }
    }
}

private struct LumiForm: View {
    @Environment(AppCore.self) private var core
    var value: LumiPreferences
    var setting: Setting<LumiPreferences>
    var managed: ManagedPolicy

    var body: some View {
        Section {
            Managed(managed.allowLumi == false ? managed.managerName : nil) {
                Toggle(isOn: setting.binding(\.enabled, or: true)) { Explained(L("Lumi trabaja en segundo plano"), L("Mira lo que le encargas y duerme entre medias. No gasta nada mientras duerme.")) }
            }
            LabeledContent(L("Encargos")) { Button(L("Ver encargos")) { core.destination = .responsibilities }.buttonStyle(.secondary) }
        }
        Section(L("Cómo es")) {
            TextField(L("Nombre"), text: setting.binding(\.name, or: ""))
            TextField(L("Tono"), text: setting.binding(\.tone, or: ""), prompt: Text(L("Breve y directo")))
            TextField(L("Qué debe tener en cuenta"), text: setting.binding(\.guidance, or: ""), prompt: Text(L("Los viernes no trabajo. Marta decide las compras.")), axis: .vertical).lineLimit(1...4)
        }
        Section(L("Cuándo te interrumpe")) {
            Picker(selection: setting.binding(\.notifications, or: .balanced)) { ForEach(NotificationLevel.allCases, id: \.self) { Text($0.title).tag($0) } } label: { Explained(L("Avisos"), value.notifications.detail) }
            Toggle(L("Horas de silencio"), isOn: Binding { value.quietHours != nil } set: { on in setting.update { $0.quietHours = on ? QuietHours() : nil } })
            if let hours = value.quietHours {
                MinutePicker(title: L("Desde"), minute: Binding { hours.start } set: { new in setting.update { $0.quietHours?.start = new } })
                MinutePicker(title: L("Hasta"), minute: Binding { hours.end } set: { new in setting.update { $0.quietHours?.end = new } })
                Toggle(L("Lo urgente puede interrumpir"), isOn: Binding { hours.allowUrgent } set: { new in setting.update { $0.quietHours?.allowUrgent = new } })
            }
            brief(L("Resumen de la mañana"), \.morningBrief, start: 8 * 60)
            brief(L("Resumen de la tarde"), \.eveningBrief, start: 18 * 60)
        }
        Section {
            ForEach(LumiActionKind.allCases, id: \.self) { kind in
                Picker(kind.title, selection: Binding { value.actions[kind] } set: { new in setting.update { $0.actions[kind] = new } }) {
                    Text(L("Según el encargo")).tag(ActionRule?.none)
                    ForEach(ActionRule.allCases, id: \.self) { Text($0.title).tag(ActionRule?.some($0)) }
                }
            }
        } header: { Text(L("Qué puede hacer")) } footer: { Text(L("Enviar, pagar, publicar o borrar siempre te lo pregunta, elijas lo que elijas.")).font(Theme.caption).foregroundStyle(Theme.inkSoft) }
        Section(L("Qué puede mirar")) {
            ForEach(SignalKind.allCases, id: \.self) { kind in
                Toggle(kind.source, isOn: Binding { value.signals.contains(kind) } set: { on in setting.update { if on { $0.signals.insert(kind) } else { $0.signals.remove(kind) } } })
            }
        }
        Section(L("Límites")) {
            MoneyField(title: L("Gasto al día"), amount: setting.binding(\.dailyBudget, or: nil))
            Picker(L("Tiempo por encargo"), selection: setting.binding(\.maximumRunMinutes, or: 10)) { ForEach(Array(Set([5, 10, 20, 30, 60, value.maximumRunMinutes])).sorted(), id: \.self) { Text(verbatim: "\($0) min").tag($0) } }
            Toggle(isOn: setting.binding(\.suggestions, or: true)) { Explained(L("Proponer encargos"), L("Una idea a la semana como mucho, a partir de lo que repites.")) }
        }
    }
    @ViewBuilder private func brief(_ title: String, _ path: WritableKeyPath<LumiPreferences, BriefTime?> & Sendable, start: Int) -> some View {
        Toggle(title, isOn: Binding { value[keyPath: path] != nil } set: { on in setting.update { $0[keyPath: path] = on ? BriefTime(minute: start) : nil } })
        if let time = value[keyPath: path] {
            MinutePicker(title: L("A las"), minute: Binding { time.minute } set: { new in setting.update { $0[keyPath: path]?.minute = new } })
            LabeledContent(L("Días")) { WeekdayPicker(days: Binding { time.weekdays } set: { new in setting.update { $0[keyPath: path]?.weekdays = new } }) }
        }
    }
}

extension NotificationLevel {
    var title: String { switch self { case .none: L("Ninguno"); case .essential: L("Solo lo esencial"); case .balanced: L("Lo que importa"); case .all: L("Todo lo interesante") } }
    var detail: String {
        switch self {
        case .none: L("Todo espera en Hoy, sin avisos.")
        case .essential: L("Solo lo que no puede esperar.")
        case .balanced: L("Pocos avisos al día. El resto espera en Hoy.")
        case .all: L("Cualquier novedad con algo de interés.")
        }
    }
}
extension LumiActionKind {
    var title: String {
        switch self { case .mail: L("Correo"); case .calendar: L("Calendario"); case .reminders: L("Recordatorios"); case .files: L("Archivos"); case .web: L("Webs"); case .purchases: L("Compras"); case .mac: L("Apps del Mac"); case .other: L("Todo lo demás") }
    }
}
extension ActionRule {
    var title: String { switch self { case .allow: L("Puede hacerlo"); case .allowWhenRequested: L("Solo si se lo pido"); case .ask: L("Pregunta siempre"); case .handOff: L("Lo hago yo") } }
}
extension SignalKind {
    /// The source itself, for a switch: "Correo".
    var source: String {
        switch self { case .calendar: L("Calendario"); case .mail: L("Correo"); case .reminders: L("Recordatorios"); case .tasks: L("Tareas de Aster"); case .files: L("Archivos de tus carpetas"); case .missionFinished: L("Misiones terminadas"); case .web: L("Webs que vigila") }
    }
}
