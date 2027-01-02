import AsterKit
import Observation
import SwiftUI

/// The two lists that open from Privacy, or from a search result.
nonisolated enum KeptList: String, Identifiable {
    case memories, archive
    var id: String { rawValue }
}

// MARK: Memories

@Observable final class MemoriesModel {
    /// The general ones and those of every project, newest first.
    private(set) var memories: [Memory] = []
    private(set) var loaded = false
    var query = ""
    var problem: String?
    private var projects: [UUID: String] = [:]
    @ObservationIgnored private let store: any WorkspaceStore
    init(store: any WorkspaceStore) { self.store = store }

    var shown: [Memory] {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty ? memories : memories.filter { $0.text.localizedStandardContains(words) || place($0).localizedStandardContains(words) }
    }
    func place(_ memory: Memory) -> String { memory.project.map { projects[$0] ?? L("Un proyecto") } ?? L("Para todo") }

    func load() async {
        do {
            let all = try await store.projects(archived: false) + store.projects(archived: true)
            var found = try await store.memories(project: nil)
            // The store gives those of a project together with the general ones.
            for project in all { found += try await store.memories(project: project.id).filter { $0.project == project.id } }
            projects = Dictionary(all.map { ($0.id, $0.name) }) { first, _ in first }
            memories = found.sorted { $0.updated > $1.updated }
        } catch { problem = error.localizedDescription }
        loaded = true
    }
    func add(_ text: String) async {
        let text = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(600))
        guard !text.isEmpty else { return }
        await perform { try await self.store.save(Memory(text: text, source: .user)) }
    }
    /// Leaving it empty forgets it.
    func correct(_ memory: Memory, to text: String) async {
        // A field that goes away with its row says its text once more.
        guard var now = memories.first(where: { $0.id == memory.id }), now.text != text else { return }
        guard !text.isEmpty else { return await forget(memory) }
        now.text = String(text.prefix(600)); now.source = .user; now.updated = Date()
        await perform { try await self.store.save(now) }
    }
    func forget(_ memory: Memory) async {
        memories.removeAll { $0.id == memory.id }
        await perform { try await self.store.deleteMemory(memory.id) }
    }
    private func perform(_ work: () async throws -> Void) async {
        problem = nil
        do { try await work() } catch { problem = error.localizedDescription }
        await load()
    }
}

/// What Aster remembers of the person, to check it, correct it or make it forget.
struct MemoriesSheet: View {
    @State private var model: MemoriesModel
    @State private var new = ""
    init(store: any WorkspaceStore) { _model = State(initialValue: MemoriesModel(store: store)) }

    var body: some View {
        KeptFrame(title: L("Lo que Aster recuerda"), detail: L("Lo tiene en cuenta al responderte. Corrige una frase o bórrala y dejará de usarla."), problem: model.problem) {
            if model.memories.count > 8 { SearchLine(prompt: L("Buscar en los recuerdos"), text: $model.query).padding(.horizontal, Theme.Space.xl).padding(.top, Theme.Space.m) }
            Form {
                Section {
                    HStack {
                        TextField(L("Añadir un recuerdo"), text: $new, prompt: Text(L("Por ejemplo: los importes, siempre sin IVA"))).labelsHidden().onSubmit(add)
                        Button(L("Añadir"), action: add).buttonStyle(.secondary).disabled(new.allSatisfy(\.isWhitespace))
                    }
                }
                Section {
                    if model.loaded, model.shown.isEmpty { Text(model.memories.isEmpty ? L("Todavía no recuerda nada.") : L("Ningún recuerdo coincide.")).foregroundStyle(Theme.inkSoft) }
                    ForEach(model.shown) { row($0) }
                }
            }
            .formStyle(.grouped).scrollContentBackground(.hidden)
        }
        .task { await model.load() }
    }
    private func row(_ memory: Memory) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
            VStack(alignment: .leading, spacing: 2) {
                SavedField(L("Recuerdo"), text: memory.text) { text in Task { await model.correct(memory, to: text) } }.foregroundStyle(Theme.ink)
                Text([model.place(memory), memory.source.title, PanelFormat.day(memory.updated)].joined(separator: " · ")).font(Theme.caption).foregroundStyle(Theme.inkSoft)
            }
            Spacer(minLength: Theme.Space.s)
            IconButton(LF("Olvidar «%@»", memory.text), symbol: "trash") { Task { await model.forget(memory) } }
        }
    }
    private func add() { let text = new; new = ""; Task { await model.add(text) } }
}

extension Memory.Source {
    var title: String {
        switch self { case .user: L("lo escribiste tú"); case .learned: L("lo aprendió hablando contigo"); case .lumi: L("lo anotó Lumi") }
    }
}

// MARK: Archive

@Observable final class ArchiveModel {
    private(set) var conversations: [Conversation] = []
    private(set) var projects: [Project] = []
    private(set) var loaded = false
    var problem: String?
    @ObservationIgnored private let core: AppCore
    init(core: AppCore) { self.core = core }
    private var store: any WorkspaceStore { core.services.store }

    func load() async {
        do {
            projects = try await store.projects(archived: true)
            // The rest are of agents and of Lumi: they were never in a list.
            conversations = try await store.conversations(kind: nil, project: nil, archived: true, limit: 500, before: nil).filter { $0.kind == .chat || $0.kind == .mission }
        } catch { problem = error.localizedDescription }
        loaded = true
    }
    func restore(_ conversation: Conversation) async { await perform { var back = conversation; back.archived = false; try await self.store.save(back) } }
    func restore(_ project: Project) async { await perform { var back = project; back.archived = false; try await self.store.save(back) } }

    func delete(_ conversation: Conversation) async {
        await perform {
            try await self.store.deleteConversation(conversation.id)
            await self.core.forget(conversation.id)
        }
    }
    /// What was done in it stays, without a project. Its files go to the Trash, where the person can still find them.
    func delete(_ project: Project) async {
        await perform {
            for file in await self.core.services.files.files(project: project.id) { try await self.core.services.files.remove(file, project: project.id) }
            try await self.store.deleteProject(project.id)
        }
    }
    private func perform(_ work: () async throws -> Void) async {
        problem = nil
        do { try await work() } catch { problem = error.localizedDescription }
        await load()
    }
}

/// What the person put aside, to bring it back or to delete it for good.
struct ArchiveSheet: View {
    @State private var model: ArchiveModel
    @State private var deleting: Item?
    init(core: AppCore) { _model = State(initialValue: ArchiveModel(core: core)) }

    private enum Item: Identifiable {
        case project(Project), conversation(Conversation)
        var id: UUID { switch self { case .project(let project): project.id; case .conversation(let conversation): conversation.id } }
        var title: String { switch self { case .project(let project): project.name; case .conversation(let conversation): conversation.title.isEmpty ? L("Sin título") : conversation.title } }
        var detail: String {
            switch self { case .project(let project): LF("Creado: %@", PanelFormat.day(project.created)); case .conversation(let conversation): LF("Último cambio: %@", PanelFormat.day(conversation.updated)) }
        }
        var warning: String {
            switch self {
            case .project: L("Sus conversaciones, tareas y encargos se quedan, sin proyecto. Sus recuerdos se borran y sus archivos van a la Papelera. No se puede deshacer.")
            case .conversation: L("No se puede deshacer.")
            }
        }
    }
    var body: some View {
        KeptFrame(title: L("Archivado"), detail: L("No sale en la barra lateral, pero el buscador lo encuentra."), problem: model.problem) {
            if model.loaded, model.projects.isEmpty, model.conversations.isEmpty {
                EmptyState(symbol: "archivebox", title: L("No hay nada archivado"), message: L("Archiva una conversación o un proyecto con un clic secundario en la barra lateral."))
            } else {
                Form {
                    section(L("Proyectos"), model.projects.map(Item.project))
                    section(L("Conversaciones"), model.conversations.map(Item.conversation))
                }
                .formStyle(.grouped).scrollContentBackground(.hidden)
            }
        }
        .task { await model.load() }
        .confirmationDialog(LF("¿Eliminar «%@»?", deleting?.title ?? ""), isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } }, presenting: deleting) { item in
            Button(L("Eliminar"), role: .destructive) { Task { await delete(item) } }
        } message: { Text($0.warning) }
    }
    @ViewBuilder private func section(_ title: String, _ items: [Item]) -> some View {
        if !items.isEmpty {
            Section(title) {
                ForEach(items) { item in
                    HStack(spacing: Theme.Space.s) {
                        Explained(item.title, item.detail)
                        Spacer(minLength: Theme.Space.s)
                        Button(L("Recuperar")) { Task { await restore(item) } }.buttonStyle(.secondary).accessibilityLabel(LF("Recuperar «%@»", item.title))
                        IconButton(LF("Eliminar «%@»", item.title), symbol: "trash") { deleting = item }
                    }
                }
            }
        }
    }
    private func restore(_ item: Item) async { switch item { case .project(let project): await model.restore(project); case .conversation(let conversation): await model.restore(conversation) } }
    private func delete(_ item: Item) async { switch item { case .project(let project): await model.delete(project); case .conversation(let conversation): await model.delete(conversation) } }
}

// MARK: Parts

/// The same frame for both: what it is, the list and one way out.
private struct KeptFrame<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    var title: String, detail: String
    var problem: String?
    @ViewBuilder var content: Content
    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(title).font(Theme.heading).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
                Text(detail).foregroundStyle(Theme.inkSoft).fixedSize(horizontal: false, vertical: true)
                if let problem { StatusLabel(problem, symbol: "exclamationmark.triangle", tone: .warning) }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding([.horizontal, .top], Theme.Space.xl)
            content.frame(maxHeight: .infinity)
            SheetFooter { EmptyView() } trailing: { Button(L("Listo")) { dismiss() }.buttonStyle(.primary).keyboardShortcut(.cancelAction) }
        }
        .font(Theme.body).frame(width: 560, height: 500).background(Theme.canvas)
    }
}
private struct SearchLine: View {
    var prompt: String
    @Binding var text: String
    var body: some View {
        HStack(spacing: Theme.Space.s) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.inkSoft).accessibilityHidden(true)
            TextField(prompt, text: $text).textFieldStyle(.plain)
        }
        .card(padding: Theme.Space.s)
    }
}
