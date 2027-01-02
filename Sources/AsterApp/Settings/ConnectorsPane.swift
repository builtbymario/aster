import AsterAgent
import AsterKit
import SwiftUI

struct ConnectorsPane: View {
    @Environment(AppCore.self) private var core
    var managed: ManagedPolicy
    @State private var items: [ConnectorInfo] = []
    @State private var adding = false
    @State private var open: Set<UUID> = []
    @State private var reviewing: ConnectorInfo?
    @State private var problem: String?

    var body: some View {
        PaneForm(problem: problem) {
            if managed.allowMCPServers == false {
                Section { StatusLabel(LF("%@ no permite añadir conectores", managed.managerName), symbol: "lock") }
            }
            Section {
                ForEach(items) { item in ConnectorRow(item: item, open: open.contains(item.id), toggle: { if open.remove(item.id) == nil { open.insert(item.id) } }, review: { reviewing = item }, perform: perform) }
                HStack(spacing: Theme.Space.m) {
                    Text(L("Dan a Aster acceso a otros servicios. Lo que leen se trata como información, nunca como órdenes.")).font(Theme.caption).foregroundStyle(Theme.inkSoft).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(L("Añadir conector")) { adding = true }.buttonStyle(.primary).disabled(managed.allowMCPServers == false)
                }
            }
            SearchSection()
            SkillsSection()
        }
        .task { await load() }
        .sheet(item: $reviewing) { item in ReviewSheet(item: item, perform: perform) }
        .sheet(isPresented: $adding, onDismiss: { Task { await load() } }) { AddConnectorSheet(known: Set(items.compactMap(\.server.address))) }
    }
    private func load() async { items = await core.panels.connectors.connectors() }
    private func perform(_ work: @escaping @MainActor (any ConnectorManaging) async throws -> Void) {
        problem = nil
        Task { do { try await work(core.panels.connectors) } catch { problem = error.localizedDescription }; await load() }
    }
}

private struct ConnectorRow: View {
    typealias Work = @MainActor (any ConnectorManaging) async throws -> Void
    var item: ConnectorInfo
    var open: Bool
    var toggle: () -> Void
    var review: () -> Void
    var perform: (@escaping Work) -> Void
    var body: some View {
        HStack(spacing: Theme.Space.m) {
            Button(action: toggle) {
                HStack(spacing: Theme.Space.s) {
                    Image(systemName: "chevron.right").imageScale(.small).foregroundStyle(Theme.inkSoft).rotationEffect(.degrees(open ? 90 : 0)).frame(width: 16).accessibilityHidden(true)
                    Explained(item.server.name, detail)
                    Spacer(minLength: Theme.Space.s)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityHint(open ? L("Ocultar los detalles") : L("Mostrar los detalles"))
            if item.server.enabled {
                switch item.status {
                case .needsSignIn: Button(L("Iniciar sesión")) { perform { try await $0.signIn(item.id) } }.buttonStyle(.secondary)
                case .failed: Button(L("Reintentar")) { change { _ in } }.buttonStyle(.secondary)
                case .ready: if !item.toReview.isEmpty { Button(L("Revisar"), action: review).buttonStyle(.secondary).accessibilityLabel(LF("Revisar %@", item.server.name)) }
                }
            }
            Toggle(LF("Usar %@", item.server.name), isOn: Binding { item.server.enabled } set: { on in change { $0.enabled = on } }).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
        if open {
            LabeledContent(L("Dirección")) { Text(verbatim: address).font(Theme.code).foregroundStyle(Theme.inkSoft).lineLimit(1).truncationMode(.middle).textSelection(.enabled) }.padding(.leading, Theme.Space.xl)
            Toggle(isOn: Binding { item.server.trusted } set: { on in change { $0.trusted = on } }) { Explained(L("Confiar en este conector"), L("Lee sin preguntarte. Lo que cambie algo te lo sigue preguntando.")) }.padding(.leading, Theme.Space.xl)
            ForEach(item.tools) { tool in
                Toggle(isOn: Binding { !item.server.disabledTools.contains(tool.name) } set: { on in change { if on { $0.disabledTools.remove(tool.name) } else { $0.disabledTools.insert(tool.name) } } }) {
                    HStack(spacing: Theme.Space.s) { Explained(tool.summary.isEmpty ? tool.name : tool.summary, tool.name); Spacer(minLength: 0); StatusLabel(tool.effect.title, symbol: tool.effect.symbol) }
                }
                .padding(.leading, Theme.Space.xl)
            }
            HStack { Spacer(); Button(L("Quitar conector")) { perform { try await $0.remove(item.id) } }.buttonStyle(.destructive) }
        }
    }
    private func change(_ edit: (inout MCPServer) -> Void) { var server = item.server; edit(&server); perform { [server] in try await $0.save(server) } }
    private var address: String {
        switch item.server.connection { case .web(let url): url.absoluteString; case .process(let command, let arguments, _): ([command] + arguments).joined(separator: " ") }
    }
    private var detail: String {
        switch item.status {
        case _ where !item.server.enabled: L("Apagado")
        case .failed(let reason): reason
        case .needsSignIn: L("Falta iniciar sesión")
        case .ready where !item.toReview.isEmpty: item.toReview.count == 1 ? L("1 herramienta apagada hasta que la revises") : LF("%@ herramientas apagadas hasta que las revises", "\(item.toReview.count)")
        case .ready: item.tools.count == 1 ? L("1 herramienta") : LF("%@ herramientas", "\(item.tools.count)")
        }
    }
}
extension ToolEffect {
    var title: String {
        switch self {
        case .readLocal, .readExternal: L("Lee"); case .writeLocal: L("Cambia algo en Aster"); case .writeExternal: L("Cambia algo fuera"); case .irreversible: L("No se puede deshacer"); case .control: L("Maneja el Mac")
        }
    }
    var symbol: String { switch self { case .readLocal, .readExternal: "eye"; case .writeLocal, .writeExternal: "pencil"; case .irreversible: "exclamationmark.triangle"; case .control: "cursorarrow" } }
}

/// The catalogue first; an address, a command or the JSON of another app for the rest.
struct AddConnectorSheet: View {
    private enum Way: CaseIterable { case catalogue, url, command, json
        var title: String { switch self { case .catalogue: L("Catálogo"); case .url: L("Dirección"); case .command: L("Comando"); case .json: "JSON" } }
    }
    @Environment(AppCore.self) private var core
    @Environment(\.dismiss) private var dismiss
    var known: Set<URL>
    @State private var way = Way.catalogue
    @State private var offers: [ConnectorOffer] = []
    @State private var chosen: ConnectorOffer?
    @State private var clientID = ""
    @State private var secret = ""
    @State private var query = ""
    @State private var name = ""
    @State private var text = ""
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                Text(L("Añadir conector")).font(Theme.heading).foregroundStyle(Theme.ink)
                if chosen == nil { Picker(L("Cómo"), selection: $way) { ForEach(Way.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.segmented).labelsHidden() }
                if way != .catalogue { manual } else if let chosen { credentials(chosen) } else { catalogue }
                if let problem { StatusLabel(problem, symbol: "exclamationmark.triangle", tone: .warning) }
                Spacer(minLength: 0)
            }
            .font(Theme.body).padding([.horizontal, .top], Theme.Space.xl)
            SheetFooter { if chosen != nil { Button(L("Atrás")) { chosen = nil; secret = ""; clientID = ""; problem = nil }.buttonStyle(.secondary).disabled(busy) } } trailing: {
                if busy { ProgressView().controlSize(.small) }
                Button(L("Cancelar")) { dismiss() }.buttonStyle(.secondary).keyboardShortcut(.cancelAction)
                if way != .catalogue { Button(L("Añadir"), action: addManual).buttonStyle(.primary).keyboardShortcut(.defaultAction).disabled(!ready || busy) }
                if let chosen { Button(L("Conectar")) { connect(chosen) }.buttonStyle(.primary).keyboardShortcut(.defaultAction).disabled(busy || clean(secret).isEmpty || (chosen.needs == .clientID && clean(clientID).isEmpty)) }
            }
        }
        .frame(width: 520, height: 460).background(Theme.canvas)
        .task { offers = await core.panels.connectors.catalogue() }
        .onChange(of: way) { problem = nil }
    }
    private func clean(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var ready: Bool { way != .catalogue && !clean(text).isEmpty && (way == .json || !name.allSatisfy(\.isWhitespace)) }
    private var catalogue: some View {
        VStack(spacing: Theme.Space.s) {
            TextField(L("Buscar un servicio"), text: $query).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Fuzzy.rank(offers, query: query) { $0.name + " " + $0.summary }) { offer in
                        HStack(spacing: Theme.Space.m) {
                            Explained(offer.name, offer.summary)
                            Spacer()
                            if known.contains(offer.address) { StatusLabel(L("Añadido"), symbol: "checkmark", tone: .positive) } else { Button(L("Añadir")) { if offer.needs == .browser { connect(offer) } else { problem = nil; chosen = offer } }.buttonStyle(.secondary).disabled(busy).accessibilityLabel(LF("Añadir %@", offer.name)) }
                        }
                        .frame(height: 48)
                    }
                }
            }
        }
    }
    private func credentials(_ offer: ConnectorOffer) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(offer.name).foregroundStyle(Theme.ink)
                if let note = offer.note { Text(note).foregroundStyle(Theme.inkSoft).fixedSize(horizontal: false, vertical: true) }
                if let page = offer.documentation { Link(L("Cómo se hace"), destination: page) }
            }
            if offer.needs == .clientID { TextField(L("Identificador de la aplicación"), text: $clientID).textFieldStyle(.roundedBorder) }
            SecureField(offer.needs == .token ? L("Token personal") : L("Secreto de la aplicación"), text: $secret).textFieldStyle(.roundedBorder).onSubmit { if !clean(secret).isEmpty { connect(offer) } }
            Text(LF("Se guarda en el Llavero de este Mac y solo se envía a %@.", offer.name)).font(Theme.caption).foregroundStyle(Theme.inkSoft)
        }
    }
    private func connect(_ offer: ConnectorOffer) {
        let secret = clean(secret), id = clean(clientID)
        add { try await $0.connect(offer, secret: secret.isEmpty ? nil : secret, clientID: id.isEmpty ? nil : id) }
    }
    @ViewBuilder private var manual: some View {
        if way != .json { TextField(L("Nombre"), text: $name).textFieldStyle(.roundedBorder) }
        TextField(way == .url ? "https://ejemplo.com/mcp" : way == .command ? "npx -y @empresa/servidor" : "{ \"mcpServers\": { … } }", text: $text, axis: .vertical).textFieldStyle(.roundedBorder).font(Theme.code).lineLimit(way == .json ? 8...12 : 1...3)
            .accessibilityLabel(way.title)
        Text(way == .command ? L("Un comando se ejecuta en tu Mac con tus permisos. Añade solo los de confianza.") : way == .json ? L("Pega la configuración de otra app. Las claves van al Llavero.") : L("Si pide iniciar sesión, se abrirá en tu navegador.")).font(Theme.caption).foregroundStyle(Theme.inkSoft)
    }
    private func addManual() {
        let name = name.trimmingCharacters(in: .whitespaces), text = clean(text)
        switch way {
        case .catalogue: break
        case .json: add { _ = try await $0.add(json: text) }
        case .url:
            guard let url = URL(string: text), url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1"].contains(url.host())) else { problem = L("Escribe una dirección que empiece por https://."); return }
            add { try await $0.save(MCPServer(name: name, connection: .web(url))) }
        case .command:
            let words = CommandWords.split(text)
            guard let command = words.first else { return }
            add { try await $0.save(MCPServer(name: name, connection: .process(command: command, arguments: Array(words.dropFirst()), folder: nil))) }
        }
    }
    private func add(_ work: @escaping @MainActor (any ConnectorManaging) async throws -> Void) {
        busy = true; problem = nil
        Task { do { try await work(core.panels.connectors); dismiss() } catch { problem = error.localizedDescription; busy = false } }
    }
}

/// A command as it is typed in a terminal, with quotes and nothing else: no variables, no pipes.
nonisolated enum CommandWords {
    static func split(_ line: String) -> [String] {
        var words: [String] = [], word = "", quote: Character?, inside = false
        for letter in line {
            if let open = quote { if letter == open { quote = nil } else { word.append(letter) } }
            else if letter == "\"" || letter == "'" { quote = letter; inside = true }
            else if letter.isWhitespace { if inside || !word.isEmpty { words.append(word) }; word = ""; inside = false }
            else { word.append(letter) }
        }
        if inside || !word.isEmpty { words.append(word) }
        return words
    }
}
