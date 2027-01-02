import AsterKit
import SwiftUI
import UniformTypeIdentifiers

struct Sidebar: View {
    @Environment(AppCore.self) private var core
    @AppStorage("projectsOpen") private var projectsOpen = true
    @State private var renaming: UUID?

    var body: some View {
        // Selecting nothing (a click on empty space) keeps the current screen.
        let selection = Binding<Destination?> { core.destination } set: { if let new = $0 { core.destination = new } }
        List(selection: selection) {
            Section {
                SidebarAction(title: L("Chat nuevo"), symbol: "square.and.pencil", hint: "⌘N") { core.newChat() }
                SidebarAction(title: L("Buscar"), symbol: "magnifyingglass", hint: "⌘K") { core.paletteOpen = true }
            }
            Section {
                SidebarLink(title: L("Hoy"), symbol: "sun.max", badge: core.needsYou).tag(Destination.today)
                SidebarLink(title: L("Encargos"), symbol: "eye").tag(Destination.responsibilities)
                SidebarLink(title: L("Actividad"), symbol: "chart.bar").tag(Destination.activity)
            }
            Section(isExpanded: $projectsOpen) {
                ForEach(core.library.projects) { ProjectRow(project: $0) }
            } header: {
                HStack {
                    Text(L("Proyectos"))
                    Spacer()
                    IconButton(L("Proyecto nuevo"), symbol: "plus", size: 20) { core.newProject() }
                }
            }
            conversations(L("Fijadas"), core.library.pinned)
            conversations(L("Recientes"), core.library.recent)
            if core.library.hasMore { Button(L("Mostrar más")) { core.library.loadMore() }.buttonStyle(.plain).foregroundStyle(Theme.inkSoft) }
        }
        .listStyle(.sidebar)
        .onDeleteCommand { if case .conversation(let id) = core.destination { core.delete(id) } }
        .accessibilityLabel(L("Barra lateral"))
        .sidebarColumn { SidebarFooter() }
    }
    @ViewBuilder private func conversations(_ title: String, _ list: [Conversation]) -> some View {
        if !list.isEmpty {
            Section(title) {
                ForEach(list) { ConversationRow(conversation: $0, renaming: $renaming) }
            }
        }
    }
}

extension View {
    /// A list in a column of one color, from the title bar to the bottom, with something fixed below.
    /// The list never touches the edges: macOS would let its rows slide under them.
    func sidebarColumn(@ViewBuilder footer: () -> some View) -> some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: 1)
            scrollContentBackground(.hidden)
            footer()
        }
        .background(Theme.raised)
    }
}

/// A row that does something instead of opening a screen.
private struct SidebarAction: View {
    var title: String, symbol: String, hint: String
    var run: () -> Void
    var body: some View {
        Button(action: run) {
            HStack {
                Label(title, systemImage: symbol)
                Spacer()
                Text(hint).font(Theme.caption).foregroundStyle(Theme.inkFaint).accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
private struct SidebarLink: View {
    var title: String, symbol: String
    var badge = 0
    var body: some View {
        Label(title, systemImage: symbol)
            .badge(badge > 0 ? Text(verbatim: "\(badge)").monospacedDigit() : nil)
            .accessibilityLabel(badge > 0 ? LF("%@, %@ pendientes", title, "\(badge)") : title)
    }
}

private struct ProjectRow: View {
    @Environment(AppCore.self) private var core
    var project: Project
    @State private var targeted = false
    var body: some View {
        Label(project.name, systemImage: project.symbol).lineLimit(1)
            .tag(Destination.project(project.id))
            .listRowBackground(targeted ? RoundedRectangle(cornerRadius: Theme.Radius.control).fill(Theme.selected) : nil)
            .dropDestination(for: String.self) { items, _ in
                let ids = items.compactMap(UUID.init)
                for id in ids { core.library.change(id) { $0.project = project.id } }
                if !ids.isEmpty { core.show(.init(text: LF("Movida a «%@»", project.name))) }
                return !ids.isEmpty
            } isTargeted: { targeted = $0 }
            .contextMenu {
                Button(L("Chat nuevo aquí")) { core.newChat(project: project.id) }
                Button(L("Archivar")) { var copy = project; copy.archived = true; core.library.save(copy); if core.destination == .project(project.id) { core.destination = .today } }
            }
    }
}

private struct ConversationRow: View {
    @Environment(AppCore.self) private var core
    var conversation: Conversation
    @Binding var renaming: UUID?
    @State private var name = ""
    @FocusState private var focused: Bool

    private var title: String { conversation.title.isEmpty ? L("Sin título") : conversation.title }
    var body: some View {
        HStack(spacing: Theme.Space.s) {
            if renaming == conversation.id {
                TextField(L("Nombre"), text: $name).textFieldStyle(.plain).focused($focused)
                    .onSubmit { core.library.rename(conversation.id, to: name); renaming = nil }
                    .onExitCommand { renaming = nil }
                    .onChange(of: focused) { _, has in if !has { renaming = nil } }
                    .onAppear { name = conversation.title; focused = true }
            } else {
                Text(title).lineLimit(1).help(title)
                Spacer(minLength: 0)
                state
            }
        }
        .tag(Destination.conversation(conversation.id))
        .draggable(conversation.id.uuidString) { Label(title, systemImage: "bubble.left").padding(Theme.Space.s) }
        .contextMenu { ConversationMenu(conversation: conversation, rename: { renaming = conversation.id }) }
        .accessibilityElement(children: .combine)
    }
    @ViewBuilder private var state: some View {
        switch conversation.status {
        case .running: ProgressView().controlSize(.mini).accessibilityLabel(L("En marcha"))
        case .waitingForUser: Image(systemName: "hand.raised").imageScale(.small).foregroundStyle(Theme.accent).help(L("Te necesita")).accessibilityLabel(L("Te necesita"))
        default: if conversation.unread { Circle().fill(Theme.accent).frame(width: 7, height: 7).accessibilityLabel(L("Sin leer")) }
        }
    }
}

/// The same actions in the sidebar, the project and the title of the conversation.
struct ConversationMenu: View {
    @Environment(AppCore.self) private var core
    var conversation: Conversation
    var rename: () -> Void
    var body: some View {
        let id = conversation.id
        Button(L("Cambiar nombre"), action: rename)
        Button(conversation.pinned ? L("Dejar de fijar") : L("Fijar")) { core.library.change(id) { $0.pinned.toggle() } }
        Menu(L("Mover a")) {
            ForEach(core.library.projects) { project in
                Button(project.name) { core.library.change(id) { $0.project = project.id } }.disabled(conversation.project == project.id)
            }
            if conversation.project != nil { Divider(); Button(L("Ningún proyecto")) { core.library.change(id) { $0.project = nil } } }
        }
        Divider()
        Button(L("Archivar")) { core.archive(id) }
        Button(L("Eliminar"), role: .destructive) { core.delete(id) }
    }
}

/// One line that says how Aster is: ready, working or waiting.
private struct SidebarFooter: View {
    @Environment(AppCore.self) private var core
    var body: some View {
        HStack(spacing: Theme.Space.s) {
            if core.isWorking { ProgressView().controlSize(.mini) } else { Image(systemName: "checkmark.circle").imageScale(.small).foregroundStyle(Theme.positive) }
            Text(core.isWorking ? L("Trabajando") : L("Listo")).font(Theme.caption).foregroundStyle(Theme.inkSoft)
            Spacer()
            IconButton(L("Ajustes"), symbol: "gearshape", size: 24) { core.showSettings() }
        }
        .padding(.leading, Theme.Space.l).padding(.trailing, Theme.Space.m).frame(height: 40)
    }
}
