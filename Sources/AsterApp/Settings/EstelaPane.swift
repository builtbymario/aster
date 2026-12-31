import AppKit
import AsterFlow
import AsterKit
import AsterMac
import SwiftUI

struct EstelaPane: View {
    @Environment(AppCore.self) private var core
    var managed: ManagedPolicy
    @State private var apps: [AppRef] = []
    @State private var recipes: [Recipe] = []
    @State private var key: HotKey?

    var body: some View {
        let estela = core.panels.estelaSettings
        WithSetting(read: { await estela.preferences() }, write: { try await estela.save($0) }) { setting in
            PaneForm(problem: setting.problem) {
                if let value = setting.value { form(value, setting) }
            }
        }
        .task {
            key = await core.panels.system.shortcut(.estela)
            apps = await estela.apps().sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            await loadRecipes()
        }
    }
    @ViewBuilder private func form(_ value: EstelaPreferences, _ setting: Setting<EstelaPreferences>) -> some View {
        Section {
            Managed(managed.allowMacControl == false ? managed.managerName : nil) {
                Toggle(isOn: setting.binding(\.enabled, or: true)) { Explained(L("Estela maneja tu Mac"), L("Hace clic y escribe por ti cuando se lo pides. Mueve el ratón y para; Esc dos veces lo detiene todo.")) }
            }
            LabeledContent(L("Para llamarla")) {
                HStack(spacing: Theme.Space.s) {
                    Text(key.map { LF("Toca %@ para escribir, mantén para hablar", $0.title) } ?? L("Sin atajo")).foregroundStyle(Theme.inkSoft)
                    Button(L("Cambiar")) { core.settingsPane = .general }.buttonStyle(.link)
                }
            }
        }
        Section(L("Permisos de macOS")) { AccessRow(kind: .accessibility); AccessRow(kind: .screenRecording) }
        Section(L("Cómo trabaja")) {
            Picker(selection: setting.binding(\.pace, or: .balanced)) { ForEach(EstelaPreferences.Pace.allCases, id: \.self) { Text($0.title).tag($0) } } label: { Explained(L("Ritmo"), value.pace.detail) }
        }
        Section {
            Picker(L("Puede usar"), selection: Binding { value.onlyApps != nil } set: { only in setting.update { $0.onlyApps = only ? apps.filter { !value.blockedApps.contains($0) } : nil } }) {
                Text(L("Todas las apps menos las que quites")).tag(false); Text(L("Solo las que elijas")).tag(true)
            }
            ForEach(apps, id: \.bundleID) { app in
                let blocked = managed.blockedApps?.contains(app.bundleID) == true || managed.allowedApps.map { !$0.contains(app.bundleID) } == true
                Toggle(isOn: Binding { !blocked && allows(app, value) } set: { on in setting.update { Self.set(app, on, in: &$0) } }) {
                    HStack(spacing: Theme.Space.s) {
                        AppIcon(bundleID: app.bundleID)
                        Text(app.name)
                        if blocked { StatusLabel(LF("Lo gestiona %@", managed.managerName), symbol: "lock") }
                    }
                }
                .disabled(blocked)
            }
        } header: { Text(L("Apps")) }
        Section {
            Toggle(isOn: setting.binding(\.learns, or: true)) { Explained(L("Aprender lo que repites"), L("Guarda los pasos que salieron bien para hacerlos al instante la próxima vez.")) }
            ForEach(recipes) { recipe in
                HStack(spacing: Theme.Space.s) {
                    Explained(recipe.title, recipe.standing)
                    Spacer(minLength: Theme.Space.s)
                    IconButton(LF("Olvidar «%@»", recipe.title), symbol: "trash") { Task { do { try await core.panels.estelaSettings.recipes.delete(recipe.id) } catch { setting.problem = error.localizedDescription }; await loadRecipes() } }
                }
            }
        } header: { Text(L("Lo que ha aprendido")) }
    }
    private func loadRecipes() async { recipes = ((try? await core.panels.estelaSettings.recipes.recipes()) ?? []).filter { $0.state != .retired }.sorted { $0.successes > $1.successes } }
    private func allows(_ app: AppRef, _ value: EstelaPreferences) -> Bool { value.onlyApps.map { list in list.contains { $0.bundleID == app.bundleID } } ?? !value.blockedApps.contains { $0.bundleID == app.bundleID } }
    static func set(_ app: AppRef, _ on: Bool, in value: inout EstelaPreferences) {
        if value.onlyApps != nil {
            value.onlyApps?.removeAll { $0.bundleID == app.bundleID }
            if on { value.onlyApps?.append(app) }
        } else {
            value.blockedApps.removeAll { $0.bundleID == app.bundleID }
            if !on { value.blockedApps.append(app) }
        }
    }
}

/// The icon of an installed app; nothing when it is not here.
struct AppIcon: View {
    var bundleID: String
    var size: CGFloat = 18
    var body: some View {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: size, height: size).accessibilityHidden(true)
        } else { Image(systemName: "app").foregroundStyle(Theme.inkSoft).frame(width: size, height: size).accessibilityHidden(true) }
    }
}

extension EstelaPreferences.Pace {
    var title: String { switch self { case .fast: L("Rápido"); case .balanced: L("Equilibrado"); case .careful: L("Con cuidado") } }
    var detail: String {
        switch self {
        case .fast: L("Comprueba solo los pasos que importan.")
        case .balanced: L("Comprueba cada cambio sin hacerte esperar.")
        case .careful: L("Espera a ver cada cambio y pregunta más.")
        }
    }
}
extension Recipe {
    var standing: String {
        let uses = successes == 1 ? L("Ha salido bien 1 vez") : LF("Ha salido bien %@ veces", "\(successes)")
        return state == .learning ? uses + " · " + L("Aprendiendo") : uses
    }
}
