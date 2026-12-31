import AsterAI
import AsterKit
import SwiftUI

struct ModelsPane: View {
    @Environment(AppCore.self) private var core
    var managed: ManagedPolicy
    @State private var adding = false
    @State private var removing: ModelConnection?
    @State private var tiers: [ModelTier: ModelRef] = [:]
    @State private var spent: Double?
    @State private var problem: String?

    var body: some View {
        let service = core.panels.connections
        WithSetting(read: { await service.settings() }, write: { try await service.save($0) }) { spending in
            PaneForm(problem: problem ?? spending.problem) {
                connections
                choices
                favourites
                budget(spending)
            }
        }
        .task { tiers = await service.tiers(); spent = try? await service.spentThisMonth() }
        .sheet(isPresented: $adding, onDismiss: { Task { await core.models.refresh() } }) { AddConnectionSheet(managed: managed) }
        .confirmationDialog(LF("¿Quitar %@?", removing?.name ?? ""), isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } }, presenting: removing) { connection in
            Button(L("Quitar"), role: .destructive) { change { try await service.remove(connection.id) } }
        } message: { _ in Text(L("Su clave se borra de este Mac. Tus conversaciones se quedan.")) }
    }

    private var connections: some View {
        Section {
            ForEach(core.models.connections) { connection in
                HStack(spacing: Theme.Space.m) {
                    Image(systemName: connection.kind.symbol).foregroundStyle(Theme.inkSoft).frame(width: 20).accessibilityHidden(true)
                    Explained(connection.name, connection.summary)
                    Spacer(minLength: Theme.Space.s)
                    switch connection.status {
                    case .ready: StatusLabel(L("Lista"), symbol: "checkmark", tone: .positive)
                    case .checking: ProgressView().controlSize(.small)
                    case .failed: StatusLabel(L("No responde"), symbol: "exclamationmark.triangle", tone: .warning)
                    }
                    if connection.kind == .hub { Image(systemName: "lock").foregroundStyle(Theme.inkSoft).help(LF("Lo gestiona %@", managed.managerName)) } else {
                        IconButton(LF("Quitar %@", connection.name), symbol: "trash") { removing = connection }
                    }
                }
                .accessibilityElement(children: .contain)
            }
            HStack(spacing: Theme.Space.s) {
                if core.models.connections.isEmpty { Text(L("Todavía no hay ninguna IA conectada.")).foregroundStyle(Theme.inkSoft) }
                Spacer()
                if !core.models.connections.isEmpty { Button(L("Comprobar todas")) { Task { await core.models.refresh() } }.buttonStyle(.secondary).disabled(core.models.refreshing) }
                Button(L("Conectar una IA")) { adding = true }.buttonStyle(.primary)
            }
        } header: { Text(L("Conexiones")) }
    }
    private var choices: some View {
        Section {
            ForEach([ModelTier.fast, .balanced, .deep], id: \.self) { tier in
                LabeledContent {
                    RouteMenu(route: Binding { tiers[tier].map(ModelRoute.exact) } set: { route in
                        let ref: ModelRef? = if case .exact(let ref) = route { ref } else { nil }
                        tiers[tier] = ref
                        change { try await core.panels.connections.choose(ref, for: tier) }
                    }, automatic: L("El que elija Aster"), tiers: false)
                } label: { Explained(tier.name, tier.detail) }
            }
        } header: { Text(L("Elección automática")) }
    }
    private var favourites: some View {
        Section(L("Favoritos")) {
            let chosen = core.models.connections.flatMap(\.models).filter { core.preferences.favourites.contains($0.ref) }
            ForEach(chosen) { model in
                HStack {
                    Text(model.name)
                    Spacer()
                    IconButton(L("Quitar de favoritos"), symbol: "star.slash") { core.preferences.favourites.remove(model.ref) }
                }
            }
            LabeledContent(chosen.isEmpty ? L("Los favoritos salen primero al elegir modelo.") : "") {
                Menu(L("Añadir")) {
                    ForEach(core.models.connections.filter { !$0.models.isEmpty }) { connection in
                        Menu(connection.name) { ForEach(connection.models.filter { !core.preferences.favourites.contains($0.ref) }) { model in Button(model.name) { core.preferences.favourites.insert(model.ref) } } }
                    }
                }
                .menuStyle(.button).buttonStyle(.bordered).fixedSize()
            }
        }
    }
    private func budget(_ setting: Setting<ModelRouter.Settings>) -> some View {
        Section {
            if let value = setting.value {
                Managed(managed.lock(managed.monthlyBudgetUSD)) { MoneyField(title: L("Límite al mes"), amount: managed.monthlyBudgetUSD.map { .constant($0) } ?? setting.binding(\.monthlyBudgetUSD, or: nil)) }
                if let spent {
                    let limit = managed.monthlyBudgetUSD ?? value.monthlyBudgetUSD ?? 0
                    LabeledContent(L("Gastado este mes")) {
                        HStack(spacing: Theme.Space.m) {
                            if limit > 0 { Meter(value: spent / limit).frame(width: 120) }
                            Text(limit > 0 ? LF("%@ de %@", Format.money(spent), Format.money(limit)) : Format.money(spent)).monospacedDigit()
                        }
                    }
                }
                Toggle(isOn: setting.binding(\.allowsPaidFallback, or: false)) { Explained(L("Seguir con pago por uso si un plan se agota"), L("Si no, Aster espera a que tu plan vuelva.")) }
            }
        } header: { Text(L("Presupuesto")) } footer: { Text(L("El límite solo cuenta lo que se paga por uso. Al llegar, Aster se para y te avisa.")).font(Theme.caption).foregroundStyle(Theme.inkSoft) }
    }
    private func change(_ work: @escaping @MainActor () async throws -> Void) {
        problem = nil
        Task { do { try await work(); await core.models.refresh() } catch { problem = error.localizedDescription } }
    }
}

extension ConnectionKind {
    var symbol: String { switch self { case .apiKey: "key"; case .plan: "person.crop.circle.badge.checkmark"; case .local, .onDevice: "laptopcomputer"; case .hub: "building.2" } }
    var title: String { switch self { case .apiKey: L("Clave de API"); case .plan: L("Tu plan"); case .local, .onDevice: L("En este Mac"); case .hub: L("De tu empresa") } }
}
extension ModelConnection {
    /// "Clave de API · 14 modelos", or what is wrong and what to do.
    var summary: String {
        if case .failed(let reason) = status { return reason }
        var parts = [kind.title, models.count == 1 ? L("1 modelo") : LF("%@ modelos", "\(models.count)")]
        if let window = quota?.windows.max(by: { $0.used < $1.used }) { parts.append(LF("Queda %@", PanelFormat.percent(max(0, 1 - window.used)))) }
        return parts.joined(separator: " · ")
    }
}

// MARK: Add a connection

/// Pick a vendor, say how to pay for it, try it, and see what it brings.
struct AddConnectionSheet: View {
    enum Step: Hashable { case choose, key(ProviderPreset, Connection, key: String = ""), plan(PlanOffer), done(name: String, models: Int?) }
    @Environment(\.dismiss) private var dismiss
    var managed: ManagedPolicy
    @State var step = Step.choose
    var body: some View {
        VStack(spacing: 0) {
            switch step {
            case .choose: ProviderList(managed: managed) { step = $0 }
            case .key(let preset, let connection, let key): KeyForm(preset: preset, connection: connection, key: key, go: { step = $0 }).id(preset.id)
            case .plan(let offer): PlanForm(offer: offer) { step = $0 }
            case .done(let name, let models): done(name, models)
            }
        }
        .frame(width: 520, height: 500).background(Theme.canvas)
    }
    private func done(_ name: String, _ models: Int?) -> some View {
        VStack(spacing: 0) {
            VStack(spacing: Theme.Space.m) {
                Image(systemName: "checkmark.circle").font(.system(size: 26, weight: .light)).foregroundStyle(Theme.positive).accessibilityHidden(true)
                Text(LF("%@ está conectado", name)).font(Theme.heading).foregroundStyle(Theme.ink)
                Text(models.map { $0 == 1 ? L("Ya puedes usar 1 modelo.") : LF("Ya puedes usar %@ modelos.", "\($0)") } ?? L("Ya puedes usar sus modelos.")).font(Theme.body).foregroundStyle(Theme.inkSoft)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            SheetFooter { Button(L("Conectar otra")) { step = .choose }.buttonStyle(.secondary) } trailing: { Button(L("Listo")) { dismiss() }.buttonStyle(.primary).keyboardShortcut(.defaultAction) }
        }
    }
}

struct SheetFooter<Leading: View, Trailing: View>: View {
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(spacing: Theme.Space.s) { leading; Spacer(); trailing }.padding(Theme.Space.l).overlay(alignment: .top) { Divider().overlay(Theme.line) }
    }
}

private struct ProviderList: View {
    @Environment(AppCore.self) private var core
    @Environment(\.dismiss) private var dismiss
    var managed: ManagedPolicy
    var go: (AddConnectionSheet.Step) -> Void
    @State private var query = ""
    @State private var found: [FoundProvider] = []
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                Text(L("Conectar una IA")).font(Theme.heading).foregroundStyle(Theme.ink)
                HStack(spacing: Theme.Space.s) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Theme.inkSoft).accessibilityHidden(true)
                    TextField(L("Busca un proveedor o un plan"), text: $query).textFieldStyle(.plain).focused($focused)
                }
                .card(padding: Theme.Space.s)
            }
            .padding([.horizontal, .top], Theme.Space.xl).padding(.bottom, Theme.Space.s)
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.l) {
                    group(L("Encontrado en este Mac"), found) { item in
                        row(item.name, item.detail, "laptopcomputer") { open(item) }
                    }
                    if managed.allowPlans == false { StatusLabel(LF("%@ no permite usar planes personales", managed.managerName), symbol: "lock") } else {
                        group(L("Con un plan que ya pagas"), Fuzzy.rank(PlanOffer.known, query: query) { $0.name }) { offer in
                            row(offer.name, offer.allowed ? offer.how : L("Su fabricante no lo permite. Mira la alternativa."), offer.allowed ? "person.crop.circle.badge.checkmark" : "nosign") { go(.plan(offer)) }
                        }
                    }
                    if managed.allowPersonalKeys == false { StatusLabel(LF("%@ no permite claves personales", managed.managerName), symbol: "lock") } else {
                        group(L("Con una clave o un servidor"), presets) { preset in row(preset.name, L(preset.note), preset.kind.symbol) { go(.key(preset, Connection(preset: preset))) } }
                    }
                }
                .padding(.horizontal, Theme.Space.l).padding(.bottom, Theme.Space.l)
            }
            SheetFooter { EmptyView() } trailing: { Button(L("Cancelar")) { dismiss() }.buttonStyle(.secondary).keyboardShortcut(.cancelAction) }
        }
        .font(Theme.body)
        .task { focused = true; found = await core.panels.connections.discover() }
    }
    private var presets: [ProviderPreset] {
        let allowed = ProviderPreset.builtIn.filter { preset in
            guard preset.kind != .hub, preset.kind != .plan else { return false }
            return managed.allowedProviders?.contains(preset.id) ?? true
        }
        return Fuzzy.rank(allowed, query: query) { $0.name }
    }
    private func open(_ item: FoundProvider) {
        switch item.way {
        case .ready(let connection): if let preset = ProviderPreset.builtIn(connection.preset) { go(.key(preset, connection)) }
        case .plan(let id): if let offer = PlanOffer.known.first(where: { $0.id == id }) { go(.plan(offer)) }
        }
    }
    @ViewBuilder private func group<Item: Identifiable, Row: View>(_ title: String, _ items: [Item], @ViewBuilder row: @escaping (Item) -> Row) -> some View {
        if !items.isEmpty {
            LazyVStack(alignment: .leading, spacing: 0) {
                Text(title).font(Theme.caption).foregroundStyle(Theme.inkSoft).padding(.horizontal, Theme.Space.s).padding(.bottom, Theme.Space.xs).accessibilityAddTraits(.isHeader)
                ForEach(items, content: row)
            }
        }
    }
    private func row(_ name: String, _ detail: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Theme.Space.m) {
                Image(systemName: symbol).foregroundStyle(Theme.inkSoft).frame(width: 20).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).foregroundStyle(Theme.ink)
                    Text(detail).font(Theme.caption).foregroundStyle(Theme.inkSoft).lineLimit(1)
                }
                Spacer(minLength: Theme.Space.s)
                Image(systemName: "chevron.right").imageScale(.small).foregroundStyle(Theme.inkFaint).accessibilityHidden(true)
            }
            .padding(.horizontal, Theme.Space.s).frame(height: 48).row()
        }
        .buttonStyle(.plain).help(detail)
    }
}

/// The key, and whatever else the vendor needs in its address.
private struct KeyForm: View {
    @Environment(AppCore.self) private var core
    var preset: ProviderPreset
    var go: (AddConnectionSheet.Step) -> Void
    @State private var connection: Connection
    @State private var key: String
    @State private var address: String
    @State private var names = ""
    @State private var busy = false
    @State private var problem: String?
    @FocusState private var focused: Bool

    init(preset: ProviderPreset, connection: Connection, key: String, go: @escaping (AddConnectionSheet.Step) -> Void) {
        self.preset = preset; self.go = go
        var filled = connection
        for field in preset.fields where filled.fields[field.id] == nil { filled.fields[field.id] = field.value }
        _connection = State(initialValue: filled); _key = State(initialValue: key); _address = State(initialValue: connection.baseURL ?? preset.baseURL)
    }
    /// Its address is the person's to say: a server of theirs or a compatible one.
    private var asksAddress: Bool { preset.kind == .local || preset.baseURL.isEmpty || preset.baseURL.hasPrefix("http://localhost") }
    private var asksModels: Bool { if case .manual = preset.models { true } else { false } }
    private var ready: Bool {
        let filled = preset.fields.allSatisfy { !(connection.fields[$0.id] ?? "").isEmpty }
        return filled && !(preset.auth.needsKey && key.allSatisfy(\.isWhitespace)) && !(asksAddress && address.isEmpty) && !(asksModels && names.allSatisfy(\.isWhitespace))
    }
    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    if preset.auth.acceptsKey {
                        SecureField(preset.auth.needsKey ? L("Clave de API") : L("Clave (si la pide)"), text: $key, prompt: Text(L("Pégala aquí"))).focused($focused).onSubmit(connect)
                    }
                    if asksAddress { TextField(L("Dirección"), text: $address, prompt: Text(verbatim: "http://localhost:8080/v1")) }
                    ForEach(preset.fields) { field in
                        TextField(L(field.label), text: Binding { connection.fields[field.id] ?? "" } set: { connection.fields[field.id] = $0 }, prompt: field.example.isEmpty ? nil : Text(verbatim: field.example))
                    }
                    if asksModels { TextField(L("Modelos, separados por comas"), text: $names, axis: .vertical) }
                } header: {
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        Text(preset.name).font(Theme.heading).foregroundStyle(Theme.ink)
                        Text(L(preset.note)).font(Theme.body).foregroundStyle(Theme.inkSoft).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.bottom, Theme.Space.s)
                } footer: {
                    VStack(alignment: .leading, spacing: Theme.Space.s) {
                        if preset.auth.acceptsKey { Text(L("La clave se guarda en el Llavero de este Mac y solo se envía a este proveedor.")).font(Theme.caption).foregroundStyle(Theme.inkSoft) }
                        if let link = preset.keyURL.flatMap(SafeLink.url) { Link(LF("Conseguir una clave de %@", preset.name), destination: link).font(Theme.body) }
                        if let problem { StatusLabel(problem, symbol: "exclamationmark.triangle", tone: .warning) }
                    }
                }
            }
            .formStyle(.grouped).scrollContentBackground(.hidden).disabled(busy)
            SheetFooter { Button(L("Atrás")) { go(.choose) }.buttonStyle(.secondary).disabled(busy) } trailing: {
                if busy { ProgressView().controlSize(.small).accessibilityLabel(L("Probando la conexión")) }
                Button(L("Probar y conectar"), action: connect).buttonStyle(.primary).keyboardShortcut(.defaultAction).disabled(!ready || busy)
            }
        }
        .onAppear { focused = true }
    }
    private func connect() {
        guard ready, !busy else { return }
        busy = true; problem = nil
        var connection = connection
        if asksAddress, address != preset.baseURL { connection.baseURL = address.trimmingCharacters(in: .whitespaces) }
        connection.models = names.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let clean = key.trimmingCharacters(in: .whitespacesAndNewlines), service = core.panels.connections
        Task { [connection] in
            do {
                let models = try await service.check(connection, key: clean.isEmpty ? nil : clean)
                try await service.add(connection, key: clean.isEmpty ? nil : clean)
                go(.done(name: preset.name, models: models))
            } catch { problem = error.localizedDescription; busy = false }
        }
    }
}

private struct PlanForm: View {
    @Environment(AppCore.self) private var core
    var offer: PlanOffer
    var go: (AddConnectionSheet.Step) -> Void
    @State private var work: Task<Void, Never>?
    @State private var problem: String?
    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                Text(offer.name).font(Theme.heading).foregroundStyle(Theme.ink)
                if !offer.allowed { StatusLabel(L("Su fabricante no lo permite"), symbol: "nosign", tone: .warning) }
                Text(offer.how).foregroundStyle(Theme.ink)
                if !offer.quota.isEmpty { Text(offer.quota).foregroundStyle(Theme.inkSoft) }
                if work != nil { HStack(spacing: Theme.Space.s) { ProgressView().controlSize(.small); Text(L("Termina de iniciar sesión en la ventana que se ha abierto.")).foregroundStyle(Theme.inkSoft) } }
                if let problem { StatusLabel(problem, symbol: "exclamationmark.triangle", tone: .warning) }
                Spacer()
            }
            .font(Theme.body).fixedSize(horizontal: false, vertical: false).frame(maxWidth: .infinity, alignment: .leading).padding(Theme.Space.xl)
            SheetFooter { Button(L("Atrás")) { work?.cancel(); go(.choose) }.buttonStyle(.secondary) } trailing: {
                switch offer.way {
                case .signIn: Button(L("Iniciar sesión"), action: signIn).buttonStyle(.primary).keyboardShortcut(.defaultAction).disabled(work != nil)
                case .preset(let id): Button(L("Usar una clave del plan")) { open(id) }.buttonStyle(.primary).keyboardShortcut(.defaultAction)
                case .notAllowed(let id): Button(L("Usar una clave de API")) { open(id) }.buttonStyle(.primary).keyboardShortcut(.defaultAction)
                }
            }
        }
        .onDisappear { work?.cancel() }
    }
    private func open(_ id: String) { if let preset = ProviderPreset.builtIn(id) { go(.key(preset, Connection(preset: preset))) } }
    private func signIn() {
        problem = nil
        work = Task {
            do { try await core.panels.connections.signIn(plan: offer.id); if !Task.isCancelled { go(.done(name: offer.name, models: nil)) } } catch { if !Task.isCancelled { problem = error.localizedDescription } }
            work = nil
        }
    }
}
