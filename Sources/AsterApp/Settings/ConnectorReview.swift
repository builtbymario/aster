import AsterAgent
import AsterKit
import SwiftUI

/// What the person decides about the new and the changed tools of a connector.
nonisolated enum ToolReview {
    /// Only what reads and is new starts on: the rest is for the person to choose.
    static func suggested(_ tools: [ConnectorTool]) -> Set<String> {
        Set(tools.filter { $0.previous == nil && [.readLocal, .readExternal].contains($0.effect) }.map(\.name))
    }
}

/// Nothing here works before the person has read it: the connector writes these descriptions, not Aster.
struct ReviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    var item: ConnectorInfo
    var perform: (@escaping @MainActor (any ConnectorManaging) async throws -> Void) -> Void
    @State private var on: Set<String>

    init(item: ConnectorInfo, perform: @escaping (@escaping @MainActor (any ConnectorManaging) async throws -> Void) -> Void) {
        self.item = item; self.perform = perform; _on = State(initialValue: ToolReview.suggested(item.toReview))
    }
    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(LF("Revisar %@", item.server.name)).font(Theme.heading).foregroundStyle(Theme.ink)
                Text(L("Enciende solo lo que quieras usar. Estas descripciones las escribe el conector, no Aster.")).foregroundStyle(Theme.inkSoft).fixedSize(horizontal: false, vertical: true)
            }
            .font(Theme.body).frame(maxWidth: .infinity, alignment: .leading).padding([.horizontal, .top], Theme.Space.xl)
            Form { ForEach(item.toReview) { row($0) } }.formStyle(.grouped).scrollContentBackground(.hidden)
            SheetFooter { EmptyView() } trailing: {
                Button(L("Ahora no")) { dismiss() }.buttonStyle(.secondary).keyboardShortcut(.cancelAction)
                Button(L("Guardar"), action: save).buttonStyle(.primary).keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 520, height: 460).background(Theme.canvas)
    }
    private func row(_ tool: ConnectorTool) -> some View {
        Toggle(isOn: Binding { on.contains(tool.name) } set: { if $0 { on.insert(tool.name) } else { on.remove(tool.name) } }) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                HStack(spacing: Theme.Space.s) {
                    Text(tool.name).foregroundStyle(Theme.ink)
                    StatusLabel(tool.effect.title, symbol: tool.effect.symbol)
                    if tool.previous != nil { StatusLabel(L("Ha cambiado"), symbol: "arrow.triangle.2.circlepath", tone: .warning) }
                }
                Text(tool.summary).font(Theme.caption).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                if let previous = tool.previous { Text(LF("Antes decía: %@", previous)).font(Theme.caption).foregroundStyle(Theme.inkSoft).fixedSize(horizontal: false, vertical: true) }
            }
        }
        .toggleStyle(.switch).controlSize(.small)
    }
    private func save() {
        let names = Set(item.toReview.map(\.name)), off = names.subtracting(on), original = item.server
        var server = original
        server.disabledTools.subtract(on); server.disabledTools.formUnion(off)
        perform { [server] in
            // Off first: a tool the person refused must not work even for a moment.
            if server != original { try await $0.save(server) }
            try await $0.approve(server.id, tools: names)
        }
        dismiss()
    }
}

/// Which service searches for the models that cannot do it themselves.
struct SearchSection: View {
    @Environment(AppCore.self) private var core
    @State private var saved: WebSearchService?
    @State private var choice = SearchChoice.none
    @State private var text = ""
    @State private var problem: String?
    @State private var loaded = false

    var body: some View {
        Section {
            Picker(selection: $choice) { ForEach(SearchChoice.allCases, id: \.self) { Text($0.title).tag($0) } } label: {
                Explained(L("Buscador"), L("Para los modelos que no saben buscar por su cuenta. Lo que busquen se envía a este servicio."))
            }
            if choice != .none {
                LabeledContent(choice == .searxng ? L("Dirección") : L("Clave")) {
                    HStack(spacing: Theme.Space.s) {
                        if choice == .searxng { TextField(L("Dirección"), text: $text, prompt: Text(verbatim: "https://buscador.ejemplo.com")).labelsHidden().onSubmit(save) } else {
                            SecureField(L("Clave"), text: $text, prompt: Text(isSaved ? L("Guardada en el Llavero") : L("Pégala aquí"))).labelsHidden().onSubmit(save)
                        }
                        Button(L("Guardar"), action: save).buttonStyle(.secondary).disabled(!canSave)
                    }
                }
            }
            if let problem { StatusLabel(problem, symbol: "exclamationmark.triangle", tone: .warning) }
        } header: { Text(L("Búsqueda en la web")) }
        .task { saved = await core.panels.search.service(); choice = SearchChoice(saved); text = address; loaded = true }
        .onChange(of: choice) {
            guard loaded else { return }
            problem = nil; text = isSaved ? address : ""
            if choice == .none, saved != nil { store(nil, key: nil) }
        }
    }
    private var isSaved: Bool { SearchChoice(saved) == choice }
    /// A key can always be replaced; an address, only by another.
    private var canSave: Bool { choice.service(text).map { $0.needsKey || $0 != saved } ?? false }
    private var address: String { if case .searxng(let url) = saved { url.absoluteString } else { "" } }
    private func save() {
        guard canSave, let service = choice.service(text) else { return }
        store(service, key: service.needsKey ? text.trimmingCharacters(in: .whitespacesAndNewlines) : nil)
    }
    private func store(_ service: WebSearchService?, key: String?) {
        problem = nil
        Task {
            do { try await core.panels.search.save(service, key: key); saved = service; text = address } catch { problem = error.localizedDescription }
        }
    }
}

nonisolated enum SearchChoice: CaseIterable, Hashable, Sendable {
    case none, brave, tavily, exa, searxng
    init(_ service: WebSearchService?) {
        self = switch service { case nil: .none; case .brave: .brave; case .tavily: .tavily; case .exa: .exa; case .searxng: .searxng }
    }
    /// The service with what the person wrote, a key or an address; nil while it is not enough.
    func service(_ text: String) -> WebSearchService? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        switch self {
        case .none: return nil
        case .brave: return .brave
        case .tavily: return .tavily
        case .exa: return .exa
        case .searxng:
            guard let url = URL(string: text), ["http", "https"].contains(url.scheme), url.host()?.isEmpty == false else { return nil }
            return .searxng(url)
        }
    }
    @MainActor var title: String { switch self { case .none: L("Ninguno"); case .brave: "Brave Search"; case .tavily: "Tavily"; case .exa: "Exa"; case .searxng: "SearXNG" } }
}
