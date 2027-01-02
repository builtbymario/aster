import AsterKit
import SwiftUI

/// Everything that can be done from the menu bar or the palette, defined once.
struct AppCommand: Identifiable {
    enum Group { case create, go, conversation, view }
    var id: String
    var title: String
    var symbol: String
    var group: Group
    var shortcut: KeyboardShortcut?
    /// Other words people use for it.
    var keywords = ""
    /// Estela works over the other apps; the rest happens in the window.
    var isOverApps = false
    var enabled: (AppCore) -> Bool = { _ in true }
    var run: (AppCore) -> Void

    static let all: [AppCommand] = [
        .init(id: "chat", title: L("Chat nuevo"), symbol: "square.and.pencil", group: .create, shortcut: .init("n"), keywords: "conversación new") { $0.newChat() },
        .init(id: "mission", title: L("Misión nueva"), symbol: "person.2", group: .create, shortcut: .init("n", modifiers: [.command, .shift]), keywords: "equipo agentes") { $0.newChat(kind: .mission) },
        .init(id: "project", title: L("Proyecto nuevo"), symbol: "folder.badge.plus", group: .create, shortcut: .init("n", modifiers: [.command, .option]), keywords: "carpeta") { $0.newProject() },
        .init(id: "estela", title: L("Pedir algo a Estela"), symbol: "cursorarrow.rays", group: .create, keywords: "mac ordenador control", isOverApps: true) { $0.toggleEstela() },
        .init(id: "today", title: L("Hoy"), symbol: "sun.max", group: .go, shortcut: .init("1"), keywords: "inicio portada") { $0.destination = .today },
        .init(id: "responsibilities", title: L("Encargos"), symbol: "eye", group: .go, shortcut: .init("2"), keywords: "lumi vigilar") { $0.destination = .responsibilities },
        .init(id: "activity", title: L("Actividad"), symbol: "chart.bar", group: .go, shortcut: .init("3"), keywords: "registro uso gasto auditoría") { $0.destination = .activity },
        .init(id: "previous", title: L("Conversación anterior"), symbol: "chevron.up", group: .go, shortcut: .init(.upArrow, modifiers: [.command, .option])) { $0.step(-1) },
        .init(id: "next", title: L("Conversación siguiente"), symbol: "chevron.down", group: .go, shortcut: .init(.downArrow, modifiers: [.command, .option])) { $0.step(1) },
        .init(id: "stop", title: L("Parar"), symbol: "stop", group: .conversation, shortcut: .init("."), enabled: { $0.currentChat?.isRunning == true }) { $0.currentChat?.stop() },
        .init(id: "retry", title: L("Responder de nuevo"), symbol: "arrow.clockwise", group: .conversation, shortcut: .init("r"), keywords: "reintentar", enabled: { $0.currentChat.map { !$0.isRunning && !$0.rows.isEmpty } ?? false }) { $0.currentChat?.retry() },
        .init(id: "model", title: L("Elegir modelo"), symbol: "cpu", group: .conversation, shortcut: .init("m", modifiers: [.command, .shift]), keywords: "esfuerzo", enabled: { $0.currentChat != nil }) { $0.currentChat?.composer.pickerOpen = true },
        .init(id: "pin", title: L("Fijar o soltar"), symbol: "pin", group: .conversation, shortcut: .init("p", modifiers: [.command, .shift]), enabled: { $0.currentChat != nil }) { core in if let id = core.currentChat?.id { core.library.change(id) { $0.pinned.toggle() } } },
        .init(id: "archive", title: L("Archivar"), symbol: "archivebox", group: .conversation, shortcut: .init("e", modifiers: [.command, .shift]), enabled: { $0.currentChat != nil }) { core in if let id = core.currentChat?.id { core.archive(id) } },
        .init(id: "delete", title: L("Eliminar conversación"), symbol: "trash", group: .conversation, shortcut: .init(.delete), enabled: { $0.currentChat != nil }) { core in if let id = core.currentChat?.id { core.delete(id) } },
        .init(id: "inspector", title: L("Mostrar u ocultar el inspector"), symbol: "sidebar.right", group: .view, shortcut: .init("i", modifiers: [.command, .option]), enabled: { $0.currentChat?.isMission == true }) { $0.toggleInspector() },
    ]
}

struct AppMenus: Commands {
    var launch: Launch
    @Environment(\.openWindow) private var openWindow
    var body: some Commands {
        let _ = offerWindow()
        CommandGroup(replacing: .newItem) { items(.create) }
        CommandGroup(after: .textEditing) {
            Button(L("Buscar y mandar")) { inWindow { $0.paletteOpen.toggle() } }.keyboardShortcut("k").disabled(core == nil)
            Button(L("Buscar en todo Aster")) { inWindow { $0.destination = .search } }.keyboardShortcut("f", modifiers: [.command, .shift]).disabled(core == nil)
        }
        SidebarCommands()
        CommandGroup(before: .toolbar) { items(.go); Divider(); items(.view); Divider() }
        CommandMenu(L("Conversación")) { items(.conversation) }
        CommandGroup(replacing: .help) {
            Button(L("Atajos de teclado")) { inWindow { $0.shortcutsOpen = true } }.keyboardShortcut("/").disabled(core == nil)
        }
    }
    private var core: AppCore? { launch.core }
    /// The menus exist from the first moment and without any window, unlike the views.
    private func offerWindow() { launch.openMain = { [openWindow] in openWindow(id: "main") } }
    /// The person may have closed the window, or be in Settings.
    private func inWindow(_ run: (AppCore) -> Void) {
        guard let core else { return }
        launch.openMain(); run(core)
    }
    @ViewBuilder private func items(_ group: AppCommand.Group) -> some View {
        ForEach(AppCommand.all.filter { $0.group == group }) { command in
            Button(command.title) { if command.isOverApps, let core { command.run(core) } else { inWindow(command.run) } }
                .keyboardShortcut(command.shortcut)
                .disabled(core.map { !command.enabled($0) } ?? true)
        }
    }
}

struct ShortcutsSheet: View {
    @Environment(\.dismiss) private var dismiss
    private let extra: [(String, String)] = [(L("Buscar y mandar"), "⌘K"), (L("Ajustes"), "⌘,"), (L("Línea nueva en el mensaje"), "⇧↩"), (L("Corregir el último mensaje"), "↑"), (L("Hablar o escribir a Estela"), L("⌥Espacio")), (L("Parar todo"), "Esc Esc")]
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            SectionTitle(L("Atajos de teclado"))
            Grid(alignment: .leading, horizontalSpacing: Theme.Space.xl, verticalSpacing: Theme.Space.s) {
                ForEach(AppCommand.all.filter { $0.shortcut != nil }) { row($0.title, $0.shortcut?.label ?? "") }
                ForEach(extra, id: \.0) { row($0.0, $0.1) }
            }
            HStack { Spacer(); Button(L("Cerrar")) { dismiss() }.buttonStyle(.primary).keyboardShortcut(.cancelAction) }
        }
        .padding(Theme.Space.xl).frame(width: 380).background(Theme.canvas)
    }
    private func row(_ title: String, _ keys: String) -> some View {
        GridRow {
            Text(title).font(Theme.body).foregroundStyle(Theme.ink)
            Text(keys).font(Theme.body).foregroundStyle(Theme.inkSoft).gridColumnAlignment(.trailing).frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

extension KeyboardShortcut {
    /// "⇧⌘N"
    var label: String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        let name = switch key { case .upArrow: "↑"; case .downArrow: "↓"; case .delete: "⌫"; case .return: "↩"; case .escape: "Esc"; default: String(key.character).uppercased() }
        return text + name
    }
}
