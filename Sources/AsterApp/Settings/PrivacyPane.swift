import AppKit
import AsterKit
import AsterPolicy
import SwiftUI

struct PrivacyPane: View {
    @Environment(AppCore.self) private var core
    var managed: ManagedPolicy
    @State private var folders: [FolderGrant] = []
    @State private var rules: [SavedRule] = []
    @State private var problem: String?
    @State private var deleting = false
    @State private var busy = false

    var body: some View {
        @Bindable var core = core
        let privacy = core.panels.privacy
        WithSetting(read: { await privacy.preferences() }, write: { try await privacy.save($0) }) { setting in
            PaneForm(problem: problem ?? setting.problem) {
                Section(L("Permisos de macOS")) { ForEach(AccessKind.allCases) { AccessRow(kind: $0) } }
                folderList
                allowed
                if let value = setting.value { data(value, setting) }
                yours
            }
        }
        .task { await load() }
        .sheet(item: $core.kept) { list in
            switch list { case .memories: MemoriesSheet(store: core.services.store); case .archive: ArchiveSheet(core: core) }
        }
        .confirmationDialog(L("¿Borrar todo lo que Aster guarda en este Mac?"), isPresented: $deleting) {
            Button(L("Borrar todo"), role: .destructive) { perform { try await privacy.deleteEverything() } }
        } message: { Text(L("Se borran conversaciones, proyectos, encargos, recuerdos, ajustes y claves. No se puede deshacer. Si quieres conservar algo, exporta tus datos antes.")) }
    }
    private var folderList: some View {
        Section {
            ForEach(folders) { folder in
                HStack(spacing: Theme.Space.m) {
                    Image(systemName: "folder").foregroundStyle(Theme.inkSoft).frame(width: 20).accessibilityHidden(true)
                    Explained(folder.url.lastPathComponent, folder.missing ? L("Ya no está en su sitio.") : (folder.url.path as NSString).abbreviatingWithTildeInPath)
                    Spacer()
                    Text(folder.writable ? L("Leer y guardar") : L("Solo leer")).font(Theme.caption).foregroundStyle(Theme.inkSoft)
                    IconButton(LF("Quitar %@", folder.url.lastPathComponent), symbol: "minus.circle") { perform { try await core.panels.privacy.removeFolder(folder.id) } }
                }
            }
            HStack {
                if folders.isEmpty { Text(L("Aster no puede abrir ninguna carpeta todavía.")).foregroundStyle(Theme.inkSoft) }
                Spacer()
                Button(L("Añadir carpeta…"), action: pickFolder).buttonStyle(.secondary)
            }
        } header: { Text(L("Carpetas de Aster")) }
    }
    private var allowed: some View {
        Section {
            if managed.alwaysAskForWrites == true { StatusLabel(LF("%@ pide que Aster pregunte siempre", managed.managerName), symbol: "lock") }
            if rules.isEmpty { Text(L("Nada. Aparece aquí lo que apruebes con «Permitir siempre».")).foregroundStyle(Theme.inkSoft) }
            ForEach(rules) { rule in
                let title = rule.example.isEmpty ? rule.tool : rule.example
                HStack {
                    Explained(title, LF("Desde %@", PanelFormat.day(rule.created)))
                    Spacer()
                    Button(L("Revocar")) { perform { try await core.panels.privacy.revoke(rule.id) } }.buttonStyle(.secondary).accessibilityLabel(LF("Revocar: %@", title))
                }
            }
        } header: { Text(L("Lo que has permitido siempre")) }
    }
    private func data(_ value: PrivacyPreferences, _ setting: Setting<PrivacyPreferences>) -> some View {
        Section(L("Tus datos")) {
            Toggle(isOn: setting.binding(\.hideSecrets, or: true)) { Explained(L("Ocultar claves y contraseñas"), L("Las que Aster reconoce no salen de este Mac, tampoco dentro de una imagen o un PDF.")) }
            Managed(managed.redactPersonalData == true ? managed.managerName : nil) {
                Toggle(isOn: managed.redactPersonalData == true ? .constant(true) : setting.binding(\.hidePersonalData, or: false)) {
                    Explained(L("Ocultar datos personales"), L("Cambia correos, teléfonos y cuentas por etiquetas antes de enviar nada a una IA en la nube."))
                }
            }
            Managed(managed.lock(managed.retentionDays)) {
                Picker(selection: managed.retentionDays.map { .constant($0) } ?? setting.binding(\.retentionDays, or: nil)) {
                    Text(L("Siempre")).tag(Int?.none)
                    ForEach(Array(Set([30, 90, 365] + [managed.retentionDays, value.retentionDays].compactMap(\.self))).sorted(), id: \.self) { Text(LF("%@ días", "\($0)")).tag(Int?.some($0)) }
                } label: { Explained(L("Guardar las conversaciones"), L("Pasado ese tiempo se borran solas. Las fijadas se quedan.")) }
            }
        }
    }
    private var yours: some View {
        Section {
            LabeledContent { Button(L("Revisar…")) { core.kept = .memories }.buttonStyle(.secondary).accessibilityLabel(L("Revisar lo que Aster recuerda")) } label: { Explained(L("Lo que Aster recuerda"), L("Lo que sabe de ti. Corrígelo o haz que lo olvide.")) }
            LabeledContent { Button(L("Ver…")) { core.kept = .archive }.buttonStyle(.secondary).accessibilityLabel(L("Ver lo archivado")) } label: { Explained(L("Archivado"), L("Conversaciones y proyectos que has apartado.")) }
            LabeledContent { Button(L("Exportar…"), action: export).buttonStyle(.secondary).disabled(busy) } label: { Explained(L("Exportar mis datos"), L("Una carpeta con todo en formatos abiertos. Las claves no se incluyen.")) }
            LabeledContent { Button(L("Borrar todo…")) { deleting = true }.buttonStyle(.destructive).disabled(busy) } label: { Explained(L("Borrar todo"), L("Deja Aster como recién instalado.")) }
        }
    }

    private func load() async { folders = await core.panels.privacy.folders(); rules = await core.panels.privacy.rules() }
    private func perform(_ work: @escaping @MainActor () async throws -> Void) {
        problem = nil; busy = true
        Task { do { try await work() } catch { problem = error.localizedDescription }; busy = false; await load() }
    }
    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = true
        panel.prompt = L("Dar acceso")
        let writable = NSButton(checkboxWithTitle: L("Aster también puede guardar archivos en ella"), target: nil, action: nil)
        panel.accessoryView = writable; panel.isAccessoryViewDisclosed = true
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls, canWrite = writable.state == .on
        perform { for url in urls { try await core.panels.privacy.addFolder(url, writable: canWrite) } }
    }
    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = L("Datos de Aster")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        perform { try await core.panels.privacy.export(to: url); NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
}
