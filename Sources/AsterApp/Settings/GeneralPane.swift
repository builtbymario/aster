import AsterKit
import AsterMac
import SwiftUI

struct GeneralPane: View {
    @Environment(AppCore.self) private var core
    @State private var keys: [GlobalShortcut: HotKey] = [:]
    @State private var login: Bool?
    @State private var problem: String?

    var body: some View {
        @Bindable var preferences = core.preferences
        PaneForm(problem: problem) {
            Section {
                Picker(selection: $preferences.language) {
                    Text(L("El del sistema")).tag(String?.none)
                    ForEach(Languages.available, id: \.0) { Text(verbatim: $0.1).tag(String?.some($0.0)) }
                } label: { Explained(L("Idioma"), L("Cambia al volver a abrir Aster.")) }
                Picker(L("Aspecto"), selection: $preferences.appearance) {
                    Text(L("Como el sistema")).tag(Preferences.Appearance.system); Text(L("Claro")).tag(Preferences.Appearance.light); Text(L("Oscuro")).tag(Preferences.Appearance.dark)
                }
            }
            Section(L("Atajos en cualquier app")) {
                ShortcutField(title: L("Hablar o escribir a Estela"), key: keys[.estela]) { await save($0, .estela) }
                ShortcutField(title: L("Chat nuevo"), key: keys[.newChat]) { await save($0, .newChat) }
            }
            Section {
                Toggle(L("Abrir Aster al iniciar sesión"), isOn: Binding { login ?? false } set: { on in
                    login = on
                    Task { do { try await core.panels.system.setOpensAtLogin(on) } catch { problem = error.localizedDescription; login = await core.panels.system.opensAtLogin() } }
                }).disabled(login == nil)
                Toggle(L("Mostrar Aster en la barra de menús"), isOn: $preferences.menuBar)
                Toggle(isOn: $preferences.returnSends) { Explained(L("Enviar con ↩"), preferences.returnSends ? L("⇧↩ añade una línea.") : L("Se envía con ⌘↩.")) }
            }
            Section {
                LabeledContent(L("Bienvenida")) { Button(L("Ver de nuevo")) { core.welcomeOpen = true; NSApp.windows.first { $0.identifier?.rawValue.contains("main") == true }?.makeKeyAndOrderFront(nil) }.buttonStyle(.secondary) }
                LabeledContent(L("Versión"), value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")
            }
        }
        .task {
            for use in GlobalShortcut.allCases { keys[use] = await core.panels.system.shortcut(use) }
            login = await core.panels.system.opensAtLogin()
        }
    }
    private func save(_ key: HotKey?, _ use: GlobalShortcut) async -> String? {
        do { try await core.panels.system.setShortcut(key, for: use); keys[use] = key; return nil } catch { return error.localizedDescription }
    }
}
