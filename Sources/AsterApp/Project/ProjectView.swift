import AsterKit
import QuickLook
import SwiftUI

/// What a project is for, how Aster should work in it and everything it holds.
struct ProjectView: View {
    @Environment(AppCore.self) private var core
    var id: UUID
    @State private var model: ProjectModel?
    @State private var preview: URL?
    @State private var dropping = false

    var body: some View {
        Group {
            if let project = core.library.project(id), let model {
                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.Space.xxl) {
                        ProjectHeader(project: project)
                        ProjectInstructions(project: project)
                        ProjectTasks(project: project)
                        ProjectConversations(project: project, conversations: model.conversations)
                        ProjectFiles(model: model, preview: $preview)
                    }
                    .readingColumn().padding(.horizontal, Theme.Space.xl).padding(.top, Theme.Space.xl).padding(.bottom, Theme.Space.xxxl)
                }
                .overlay { if dropping { DropHint() } }
                .dropDestination(for: URL.self) { urls, _ in
                    let files = urls.filter(\.isFileURL)
                    if !files.isEmpty { Task { await model.add(files) } }
                    return !files.isEmpty
                } isTargeted: { dropping = $0 }
                .navigationTitle(project.name)
                .toolbar { ToolbarItem(placement: .primaryAction) { Button { core.newChat(project: id) } label: { Label(L("Chat nuevo aquí"), systemImage: "square.and.pencil") }.help(L("Chat nuevo aquí")) } }
            } else if core.library.loaded, model != nil {
                EmptyState(symbol: "folder", title: L("Este proyecto ya no está"), message: L("Puede que lo hayas archivado."), action: (L("Ver lo archivado"), { core.open(.archive) }))
            } else {
                // Without any view in the group, the task below would never start.
                Color.clear
            }
        }
        .quickLookPreview($preview)
        .task(id: core.library.conversations) {
            let current = model ?? ProjectModel(id: id, core: core)
            model = current
            await current.load()
        }
    }
}

@Observable final class ProjectModel {
    let id: UUID
    private(set) var conversations: [Conversation] = []
    private(set) var files: [FileEntry] = []
    @ObservationIgnored private let core: AppCore
    init(id: UUID, core: AppCore) { self.id = id; self.core = core }

    func load() async {
        do { conversations = try await core.services.store.conversations(kind: nil, project: id, archived: false, limit: 50, before: nil) } catch { core.library.report(error) }
        files = await core.services.files.files(project: id)
    }
    func add(_ urls: [URL]) async {
        do { try await core.services.files.add(urls, project: id) } catch { core.library.report(error) }
        files = await core.services.files.files(project: id)
    }
    func remove(_ file: FileEntry) async {
        do { try await core.services.files.remove(file, project: id) } catch { core.library.report(error) }
        files = await core.services.files.files(project: id)
    }
}

private struct ProjectHeader: View {
    @Environment(AppCore.self) private var core
    var project: Project
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            SavedField(L("Nombre del proyecto"), text: project.name) { new in if !new.allSatisfy(\.isWhitespace) { var copy = project; copy.name = new; core.library.save(copy) } }
                .font(Theme.title).accessibilityAddTraits(.isHeader)
            SavedField(L("¿Qué quieres conseguir?"), text: project.goal) { var copy = project; copy.goal = $0; core.library.save(copy) }
                .font(Theme.reading).foregroundStyle(Theme.inkSoft)
        }
    }
}
private struct ProjectInstructions: View {
    @Environment(AppCore.self) private var core
    var project: Project
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            SectionTitle(L("Instrucciones"))
            SavedField(L("Cómo quieres que trabaje Aster aquí: tono, datos fijos, límites…"), text: project.instructions) { var copy = project; copy.instructions = $0; core.library.save(copy) }
                .font(Theme.body).lineSpacing(3).card(padding: Theme.Space.m)
        }
    }
}

/// Text that is edited in place and saved when the person leaves it.
struct SavedField: View {
    var prompt: String, text: String
    var save: (String) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool
    init(_ prompt: String, text: String, save: @escaping (String) -> Void) { self.prompt = prompt; self.text = text; self.save = save }
    var body: some View {
        // In a form, a field shows its title beside the text unless it is hidden; the prompt stays.
        TextField(prompt, text: $draft, prompt: Text(prompt), axis: .vertical).labelsHidden().textFieldStyle(.plain).focused($focused)
            .onAppear { draft = text }
            .onChange(of: text) { _, new in if !focused { draft = new } }
            .onChange(of: focused) { _, has in if !has { commit() } }
            .onSubmit { commit(); focused = false }
            .onDisappear { commit() }
            .accessibilityLabel(prompt)
    }
    private func commit() { let clean = draft.trimmingCharacters(in: .whitespacesAndNewlines); if clean != text { save(clean) } }
}

private struct ProjectTasks: View {
    @Environment(AppCore.self) private var core
    var project: Project
    @State private var title = ""
    @FocusState private var adding: Bool
    var body: some View {
        let tasks = core.library.tasks.filter { $0.project == project.id }.sorted { ($0.done ? 1 : 0, $0.due ?? .distantFuture, $0.created) < ($1.done ? 1 : 0, $1.due ?? .distantFuture, $1.created) }
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            SectionTitle(L("Tareas"))
            VStack(alignment: .leading, spacing: 0) {
                ForEach(tasks) { task in
                    HStack(spacing: Theme.Space.xs) {
                        TaskToggle(task: task)
                        Text(task.title).foregroundStyle(task.done ? Theme.inkSoft : Theme.ink).strikethrough(task.done, color: Theme.inkSoft).lineLimit(1)
                        Spacer(minLength: Theme.Space.s)
                        if let due = task.due, !task.done { Text(Format.until(due).capitalizedFirst).font(Theme.caption).foregroundStyle(due < Date() ? Theme.warning : Theme.inkSoft).monospacedDigit() }
                    }
                    .frame(height: 32).padding(.horizontal, Theme.Space.s).row().padding(.horizontal, -Theme.Space.s)
                    .contextMenu { Button(L("Eliminar"), role: .destructive) { core.library.deleteTask(task.id) } }
                }
                HStack(spacing: Theme.Space.xs) {
                    Image(systemName: "plus").foregroundStyle(Theme.inkSoft).frame(width: 24, height: 24).accessibilityHidden(true)
                    TextField(L("Añadir una tarea"), text: $title).textFieldStyle(.plain).focused($adding).onSubmit(add)
                }
                .frame(height: 32)
            }
            .font(Theme.body)
        }
    }
    private func add() {
        let clean = title.trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty else { return }
        core.library.save(TaskItem(title: clean, project: project.id))
        title = ""; adding = true
    }
}

private struct ProjectConversations: View {
    @Environment(AppCore.self) private var core
    var project: Project, conversations: [Conversation]
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            SectionTitle(L("Conversaciones"))
            if conversations.isEmpty { Text(L("Las conversaciones de este proyecto comparten sus instrucciones y archivos.")).font(Theme.body).foregroundStyle(Theme.inkSoft) }
            VStack(spacing: 0) {
                ForEach(conversations) { item in
                    Button { core.destination = .conversation(item.id) } label: {
                        HStack(spacing: Theme.Space.s) {
                            Image(systemName: item.kind == .mission ? "person.2" : "bubble.left").foregroundStyle(Theme.inkSoft).frame(width: 18)
                            Text(item.title.isEmpty ? L("Sin título") : item.title).foregroundStyle(Theme.ink).lineLimit(1)
                            Spacer(minLength: Theme.Space.s)
                            Text(Format.ago(item.updated)).font(Theme.caption).foregroundStyle(Theme.inkSoft).monospacedDigit()
                        }
                        .font(Theme.body).padding(.horizontal, Theme.Space.s).frame(height: 32).row()
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, -Theme.Space.s)
        }
    }
}

private struct ProjectFiles: View {
    var model: ProjectModel
    @Binding var preview: URL?
    @State private var choosing = false
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            SectionTitle(L("Archivos")) { IconButton(L("Añadir archivos"), symbol: "plus", size: 24) { choosing = true } }
            if model.files.isEmpty { Text(L("Arrastra aquí los archivos que Aster debe tener a mano.")).font(Theme.body).foregroundStyle(Theme.inkSoft) }
            VStack(spacing: 0) {
                ForEach(model.files) { file in
                    Button { preview = file.url } label: { FileLine(file: file) }.buttonStyle(.plain)
                        .contextMenu {
                            Button(L("Mostrar en el Finder")) { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
                            Button(L("Quitar del proyecto"), role: .destructive) { Task { await model.remove(file) } }
                        }
                }
            }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.item], allowsMultipleSelection: true) { if case .success(let urls) = $0 { Task { await model.add(urls) } } }
    }
}
