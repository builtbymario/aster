import AsterKit
import AsterPulse
import SwiftUI

/// What Lumi looks after: the list, and everything about the one selected.
struct ResponsibilitiesView: View {
    @Environment(AppCore.self) private var core
    @State private var model: ResponsibilitiesModel?
    @State private var draft: ResponsibilityDraft?
    /// Too narrow for two columns: the detail takes the place of the list.
    @State private var narrow = false
    @State private var showsDetail = false

    var body: some View {
        Group { if let model, model.loaded { content(model) } else { Theme.canvas } }
            .navigationTitle(L("Encargos"))
            .toolbar { ToolbarItem(placement: .primaryAction) { Button { draft = ResponsibilityDraft() } label: { Label(L("Encargo nuevo"), systemImage: "plus") }.help(L("Encargo nuevo")).disabled(model == nil) } }
            .sheet(item: $draft) { draft in if let model { ResponsibilitySheet(model: model, draft: draft) { showsDetail = true } } }
            .onGeometryChange(for: Bool.self) { $0.size.width < 620 } action: { narrow = $0 }
            .task {
                let current = model ?? ResponsibilitiesModel(store: core.services.store, lumi: core.panels.lumi)
                model = current
                review()
                await current.follow()
            }
            .onChange(of: core.reviewing) { review() }
            .onChange(of: model?.problem) { _, problem in if let problem { core.show(.init(text: problem)); model?.problem = nil } }
    }

    /// Opens what Lumi proposed somewhere else, once there is a model to save it with.
    private func review() {
        guard model != nil, let item = core.reviewing else { return }
        core.reviewing = nil
        draft = ResponsibilityDraft(item: item)
    }
    @ViewBuilder private func content(_ model: ResponsibilitiesModel) -> some View {
        if model.items.isEmpty, model.deleted == nil {
            VStack(spacing: 0) {
                FirstResponsibility(model: model) { draft = $0 }
                Divider().overlay(Theme.line)
                LumiFooter(model: model).frame(maxWidth: 420)
            }
        } else if narrow {
            if showsDetail, let item = model.selected {
                VStack(spacing: 0) {
                    HStack { Button { showsDetail = false } label: { Label(L("Encargos"), systemImage: "chevron.left") }.buttonStyle(.plain).foregroundStyle(Theme.accent).frame(height: 32); Spacer() }.padding(.horizontal, Theme.Space.l)
                    detail(item, model)
                }
            } else { list(model) }
        } else {
            HStack(spacing: 0) {
                list(model).frame(width: 272)
                Divider().overlay(Theme.line)
                if let item = model.selected { detail(item, model) } else { Spacer() }
            }
        }
    }
    private func list(_ model: ResponsibilitiesModel) -> some View {
        VStack(spacing: 0) {
            List(selection: Binding { model.selection } set: { if let new = $0 { model.selection = new; showsDetail = true } }) {
                ForEach(model.items) { ResponsibilityRow(item: $0, starting: model.starting.contains($0.id)).tag($0.id) }
            }
            .listStyle(.inset).scrollContentBackground(.hidden)
            .onDeleteCommand { if let id = model.selection { delete(id, model) } }
            .accessibilityLabel(L("Encargos"))
            Divider().overlay(Theme.line)
            if let gone = model.deleted {
                HStack(spacing: Theme.Space.s) {
                    Text(L("Encargo eliminado")).font(Theme.body).foregroundStyle(Theme.ink)
                    Spacer(minLength: 0)
                    Button(L("Deshacer")) { Task { await model.undoDeletion(gone.id) } }.buttonStyle(.link)
                }
                .padding(.horizontal, Theme.Space.l).frame(height: 40)
                Divider().overlay(Theme.line)
            }
            LumiFooter(model: model)
        }
    }
    private func detail(_ item: Responsibility, _ model: ResponsibilitiesModel) -> some View {
        ResponsibilityDetail(item: item, model: model) { delete(item.id, model) }.id(item.id)
    }
    private func delete(_ id: UUID, _ model: ResponsibilitiesModel) {
        model.delete(id); showsDetail = false
        core.undoManager?.registerUndo(withTarget: model) { model in Task { await model.undoDeletion(id) } }
        core.undoManager?.setActionName(L("Eliminar encargo"))
    }
}

private struct ResponsibilityRow: View {
    var item: Responsibility
    var starting: Bool
    var body: some View {
        HStack(spacing: Theme.Space.s) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).lineLimit(1)
                Text(item.enabled ? PanelFormat.trigger(item.trigger) : L("En pausa")).font(Theme.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if starting { Spinner() } else if let problem = item.problem {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.warning).help(problem).accessibilityLabel(problem)
            } else if !item.enabled { Image(systemName: "pause.circle").foregroundStyle(.secondary).accessibilityHidden(true) } else if item.hub == true {
                Image(systemName: "cloud").foregroundStyle(.secondary).help(L("Sigue con el Mac apagado")).accessibilityLabel(L("Sigue con el Mac apagado"))
            }
        }
        .frame(minHeight: 40)
        .accessibilityElement(children: .combine)
    }
}

/// How Lumi is, what it has spent today and the way to stop it.
struct LumiFooter: View {
    @Environment(AppCore.self) private var core
    var model: ResponsibilitiesModel
    var body: some View {
        if let status = model.status {
            HStack(spacing: Theme.Space.s) {
                VStack(alignment: .leading, spacing: 2) {
                    StatusLabel(status.sentence(), symbol: status.phase.symbol, tone: status.phase.tone).lineLimit(2)
                    Text(status.spending).font(Theme.caption).foregroundStyle(Theme.inkSoft).monospacedDigit()
                }
                Spacer(minLength: 0)
                if core.findLumi != nil, status.phase != .blocked { IconButton(L("Hablar con Lumi"), symbol: "bubble.left") { core.talkToLumi() } }
                switch status.phase {
                case .paused: IconButton(L("Reanudar a Lumi"), symbol: "play") { Task { await model.setPaused(false) } }
                case .resting, .working: IconButton(L("Pausar a Lumi"), symbol: "pause") { Task { await model.setPaused(true) } }
                case .off, .budgetReached: IconButton(L("Ajustes de Lumi"), symbol: "gearshape") { core.openSettings(.lumi) }
                case .stopped, .blocked: EmptyView()
                }
            }
            .padding(.horizontal, Theme.Space.l).padding(.vertical, Theme.Space.s).frame(minHeight: 48)
            .accessibilityElement(children: .contain)
        }
    }
}
extension LumiStatus {
    var spending: String { dailyBudget.map { LF("%@ de %@ hoy", Format.money(spentToday), Format.money($0)) } ?? LF("%@ hoy", Format.money(spentToday)) }
    /// What it does and why, in one line.
    func sentence(now: Date = Date(), zone: TimeZone = .current) -> String {
        switch phase {
        case .resting: nextWake.map { LF("Lumi duerme hasta %@", PanelFormat.limit($0, now: now, zone: zone)) } ?? L("Lumi espera a que cambie algo")
        case .working: running.count > 1 ? LF("Lumi trabaja en %@ encargos", "\(running.count)") : L("Lumi está trabajando")
        case .paused: pausedUntil.map { LF("En pausa hasta %@", PanelFormat.limit($0, now: now, zone: zone)) } ?? L("Lumi está en pausa")
        case .off: L("Lumi está apagada")
        case .blocked: LF("%@ no permite usar Lumi", organization ?? L("Tu empresa"))
        case .budgetReached: L("Ha gastado lo de hoy. Sigue mañana")
        case .stopped: L("Lumi se está preparando")
        }
    }
}
extension LumiStatus.Phase {
    var symbol: String { switch self { case .resting, .stopped: "moon"; case .working: "circle.dotted"; case .paused, .off: "pause.circle"; case .blocked: "lock"; case .budgetReached: "gauge.with.dots.needle.100percent" } }
    var tone: StatusLabel.Tone { switch self { case .resting, .stopped, .off, .blocked: .neutral; case .working: .active; case .paused, .budgetReached: .warning } }
}

/// The empty screen: what a responsibility is and three to start with.
private struct FirstResponsibility: View {
    var model: ResponsibilitiesModel
    var open: (ResponsibilityDraft) -> Void
    var body: some View {
        VStack(spacing: Theme.Space.xl) {
            EmptyState(symbol: "eye", title: L("Lumi cuida lo que le encargues"), message: L("Vigila tu correo, tu calendario o una web y te avisa solo cuando importa."), action: (L("Encargo nuevo"), { open(ResponsibilityDraft()) })).fixedSize(horizontal: false, vertical: true)
            ResponsibilitySuggestions(items: model.suggestions) { open(ResponsibilityDraft(item: $0)) }.frame(maxWidth: 440)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
struct ResponsibilitySuggestions: View {
    var items: [Responsibility]
    var pick: (Responsibility) -> Void
    var body: some View {
        VStack(spacing: 0) {
            ForEach(items) { item in
                Button { pick(item) } label: {
                    HStack(spacing: Theme.Space.m) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).foregroundStyle(Theme.ink)
                            Text(item.brief).font(Theme.caption).foregroundStyle(Theme.inkSoft).lineLimit(2).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: Theme.Space.s)
                        Image(systemName: "chevron.right").imageScale(.small).foregroundStyle(Theme.inkFaint).accessibilityHidden(true)
                    }
                    .font(Theme.body).padding(.horizontal, Theme.Space.m).padding(.vertical, Theme.Space.s).frame(minHeight: 48).row()
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: Detail

private struct ResponsibilityDetail: View {
    @Environment(AppCore.self) private var core
    var item: Responsibility
    var model: ResponsibilitiesModel
    var delete: () -> Void
    @State private var company: CompanyState?

    var body: some View {
        Form {
            Section { header }.listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            ResponsibilityFields(item: Binding { model.selected ?? item } set: { new in model.edit(item.id) { $0 = new } }, company: company)
            if !item.notes.isEmpty {
                Section {
                    Text(item.notes).foregroundStyle(Theme.ink).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                } header: {
                    HStack { Text(L("Notas de Lumi")); Spacer(); Button(L("Borrar notas")) { model.edit(item.id) { $0.notes = "" } }.buttonStyle(.link).font(Theme.caption) }
                }
            }
            // The steps of what the Hub does stay in the Hub.
            if item.hub != true || !model.history.isEmpty {
                Section(L("Historial")) {
                    if model.history.isEmpty { Text(L("Todavía no se ha ejecutado.")).foregroundStyle(Theme.inkSoft) }
                    ForEach(model.history) { RunRow(run: $0, compact: true) }
                }
            }
        }
        .formStyle(.grouped).scrollContentBackground(.hidden).frame(maxWidth: Theme.Width.reading).frame(maxWidth: .infinity)
        .task { company = await core.panels.company.state() }
    }
    private var header: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                SavedField(L("Nombre del encargo"), text: item.title) { new in if !new.isEmpty { model.edit(item.id) { $0.title = new } } }.font(Theme.title).foregroundStyle(Theme.ink)
                Text(summary).font(Theme.body).foregroundStyle(Theme.inkSoft)
                if let problem = item.problem { StatusLabel(problem, symbol: "exclamationmark.triangle", tone: .warning).fixedSize(horizontal: false, vertical: true) }
            }
            HStack(spacing: Theme.Space.s) {
                Button(L("Ejecutar ahora")) { Task { await model.run(item.id) } }.buttonStyle(.secondary).disabled(model.starting.contains(item.id))
                Button(item.enabled ? L("Pausar") : L("Reanudar")) { model.edit(item.id) { $0.enabled.toggle() } }.buttonStyle(.secondary)
                if model.starting.contains(item.id) { ProgressView().controlSize(.small).accessibilityLabel(L("En marcha")) }
                Spacer(minLength: 0)
                IconButton(L("Eliminar encargo"), symbol: "trash", action: delete)
            }
        }
        .padding(.bottom, Theme.Space.s)
    }
    private var summary: String {
        var parts: [String] = []
        if !item.enabled { parts.append(L("En pausa")) } else if let next = item.nextRun { parts.append(LF("Próxima vez: %@", PanelFormat.moment(next))) }
        parts.append(item.lastRun.map { LF("Última: %@", Format.ago($0)) } ?? L("Todavía no se ha ejecutado."))
        return parts.joined(separator: " · ")
    }
}

/// Everything a person can decide about a responsibility. Used to review a new one and to change it later.
struct ResponsibilityFields: View {
    @Environment(AppCore.self) private var core
    @Binding var item: Responsibility
    var company: CompanyState?
    private var policy: ManagedPolicy { company?.policy ?? ManagedPolicy() }
    private var inHub: Bool { item.hub == true }

    var body: some View {
        Section(L("Qué cuida")) {
            TextField(L("Qué cuida"), text: $item.brief, prompt: Text(L("Qué vigilar y qué es un buen resultado")), axis: .vertical).lineLimit(2...8).labelsHidden()
        }
        Section(L("Cuándo mira")) {
            Picker(L("Cuándo"), selection: Binding { TriggerKind(item.trigger) } set: { if $0 != TriggerKind(item.trigger) { item.trigger = $0.trigger() } }) { ForEach(TriggerKind.allCases.filter { !inHub || $0 != .signal }) { Text($0.title).tag($0) } }
            TriggerFields(trigger: $item.trigger)
            if inHub || company?.hub != nil {
                Toggle(isOn: Binding { inHub } set: { item.move(toHub: $0) }) {
                    Text(L("Seguir con el Mac apagado"))
                    Text(inHub && !item.namesPage ? L("Escribe arriba la dirección https:// de la página que debe mirar.") : LF("Lo hace el servidor de %@: lee las páginas web públicas que nombres arriba y te avisa de lo nuevo.", policy.managerName))
                        .foregroundStyle(inHub && !item.namesPage ? Theme.warning : Theme.inkSoft)
                }
            }
        }
        // The Hub only reads and tells, with the model its administrator chose.
        if !inHub { limits }
        Section {
            if !inHub { LabeledContent(L("Modelo")) { RouteMenu(route: $item.route) } }
            Picker(L("Proyecto"), selection: $item.project) {
                Text(L("Ninguno")).tag(UUID?.none)
                ForEach(core.library.projects) { Text($0.name).tag(UUID?.some($0.id)) }
            }
            Toggle(L("Termina un día"), isOn: Binding { item.ends != nil } set: { item.ends = $0 ? Calendar.current.date(byAdding: .month, value: 1, to: Date()) : nil })
            if let ends = item.ends { DatePicker(L("Último día"), selection: Binding { ends } set: { item.ends = $0 }, in: Date()..., displayedComponents: .date) }
        }
    }
    private var limits: some View {
        Section {
            ForEach(Autonomy.allCases, id: \.self) { level in
                let blocked = policy.maximumAutonomy.map { level > $0 } ?? false
                AutonomyRow(level: level, selected: item.autonomy == level, blockedBy: blocked ? policy.managerName : nil) { item.autonomy = level }
            }
        } header: { Text(L("Hasta dónde puede llegar")) }
    }
}
nonisolated extension Responsibility {
    /// What the Hub watches has to be written in the brief.
    var namesPage: Bool { brief.range(of: "https?://[^\\s/]", options: [.regularExpression, .caseInsensitive]) != nil }
    /// The Hub cannot see this Mac's mail or calendar, nor use its models.
    mutating func move(toHub: Bool) {
        hub = toHub ? true : nil
        guard toHub else { return }
        route = nil
        if case .signal = trigger { trigger = TriggerKind.adaptive.trigger() }
    }
}

private struct AutonomyRow: View {
    var level: Autonomy, selected: Bool, blockedBy: String?
    var pick: () -> Void
    var body: some View {
        Button(action: pick) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.m) {
                Image(systemName: blockedBy != nil ? "lock" : selected ? "largecircle.fill.circle" : "circle").foregroundStyle(selected ? Theme.accent : Theme.inkSoft).frame(width: 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text(level.title).foregroundStyle(Theme.ink)
                    Text(blockedBy.map { LF("Lo gestiona %@", $0) } ?? level.promise).font(Theme.caption).foregroundStyle(Theme.inkSoft).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain).disabled(blockedBy != nil)
        .accessibilityElement(children: .combine).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The details of each kind of trigger, in plain controls.
private struct TriggerFields: View {
    @Binding var trigger: Trigger
    private static let steps: [TimeInterval] = [900, 1800, 3600, 2 * 3600, 4 * 3600, 6 * 3600, 12 * 3600, 86_400, 2 * 86_400, 7 * 86_400]

    var body: some View {
        switch trigger {
        case .adaptive(let low, let high):
            interval(L("Como mucho cada"), low) { trigger = .adaptive(minimum: $0, maximum: max($0, high)) }
            interval(L("Como poco cada"), high) { trigger = .adaptive(minimum: min(low, $0), maximum: $0) }
        case .schedule(let hour, let minute, let weekdays, let zone):
            DatePicker(L("Hora"), selection: Binding { Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: Date()) ?? Date() } set: {
                let parts = Calendar.current.dateComponents([.hour, .minute], from: $0)
                trigger = .schedule(hour: parts.hour ?? hour, minute: parts.minute ?? minute, weekdays: weekdays, timeZone: zone)
            }, displayedComponents: .hourAndMinute)
            LabeledContent(L("Días")) { WeekdayPicker(days: Binding { weekdays } set: { trigger = .schedule(hour: hour, minute: minute, weekdays: $0, timeZone: zone) }) }
        case .interval(let step): interval(L("Cada"), step) { trigger = .interval($0) }
        case .signal(let kinds):
            LabeledContent(L("Cuando")) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(SignalKind.allCases, id: \.self) { kind in
                        Toggle(PanelFormat.signal(kind).capitalizedFirst, isOn: Binding { kinds.contains(kind) } set: { on in
                            trigger = .signal(SignalKind.allCases.filter { $0 == kind ? on : kinds.contains($0) })
                        }).toggleStyle(.checkbox)
                    }
                }
            }
        }
    }
    private func interval(_ title: String, _ value: TimeInterval, _ set: @escaping (TimeInterval) -> Void) -> some View {
        // A value chosen by Lumi or by the company stays in the list even if it is not one of ours.
        let options = Self.steps.contains(value) ? Self.steps : (Self.steps + [value]).sorted()
        return Picker(title, selection: Binding { value } set: { set($0) }) { ForEach(options, id: \.self) { Text(PanelFormat.interval($0)).tag($0) } }
    }
}

struct WeekdayPicker: View {
    @Binding var days: Set<Int>
    var body: some View {
        HStack(spacing: Theme.Space.xs) {
            ForEach(PanelFormat.weekOrder, id: \.self) { day in
                // Empty means every day.
                let on = days.isEmpty || days.contains(day)
                Button {
                    var next = days.isEmpty ? Set(1...7) : days
                    if on { next.remove(day) } else { next.insert(day) }
                    if !next.isEmpty { days = next.count == 7 ? [] : next }
                } label: {
                    Text(PanelFormat.weekday(day).prefix(2).capitalized).font(Theme.caption).foregroundStyle(on ? Theme.canvas : Theme.inkSoft).frame(width: 28, height: 24)
                        .background(on ? Theme.ink : .clear, in: .rect(cornerRadius: Theme.Radius.control)).overlay(RoundedRectangle(cornerRadius: Theme.Radius.control).strokeBorder(on ? .clear : Theme.line))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityLabel(PanelFormat.weekday(day)).accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}

/// A model or an automatic choice. nil follows Lumi's usual one.
struct RouteMenu: View {
    @Environment(AppCore.self) private var core
    @Binding var route: ModelRoute?
    var automatic = L("El que elija Lumi")
    var tiers = true
    var body: some View {
        Menu(route.map(core.models.name) ?? automatic) {
            Button(automatic) { route = nil }
            if tiers { Divider(); ForEach(ModelTier.allCases, id: \.self) { tier in Button(tier.name) { route = .automatic(tier) } } }
            Divider()
            ForEach(core.models.connections.filter { !$0.models.isEmpty }) { connection in
                Menu(connection.name) { ForEach(connection.models) { model in Button(model.name) { route = .exact(model.ref) } } }
            }
        }
        .menuStyle(.button).buttonStyle(.bordered).fixedSize()
    }
}

// MARK: New one

struct ResponsibilityDraft: Identifiable {
    let id = UUID()
    /// Already filled in, from a suggestion.
    var item: Responsibility?
}

/// One sentence first; then what Lumi understood, to review before it starts.
struct ResponsibilitySheet: View {
    @Environment(AppCore.self) private var core
    @Environment(\.dismiss) private var dismiss
    var model: ResponsibilitiesModel
    var draft: ResponsibilityDraft
    var created: () -> Void = {}
    @State private var sentence = ""
    @State private var item: Responsibility?
    @State private var reading = false
    @State private var problem: String?
    @State private var company: CompanyState?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let current = item { review(current) } else { ask }
        }
        .frame(width: 520).frame(minHeight: 300).background(Theme.canvas)
        .task { company = await core.panels.company.state(); if let ready = draft.item { var new = Responsibility(title: ready.title, brief: ready.brief, trigger: ready.trigger, autonomy: limited(ready.autonomy), scope: ready.scope); new.hub = ready.hub; item = new } else { focused = true } }
    }
    private var ask: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(L("¿Qué quieres que cuide Lumi?")).font(Theme.heading).foregroundStyle(Theme.ink)
                Text(L("Dilo en una frase. Después lo revisas antes de empezar.")).foregroundStyle(Theme.inkSoft)
            }
            TextField(L("Avísame si…"), text: $sentence, axis: .vertical).lineLimit(2...5).textFieldStyle(.plain).font(Theme.body).focused($focused).disabled(reading)
                .card(padding: Theme.Space.m).onSubmit(understand)
            if let problem { StatusLabel(problem, symbol: "exclamationmark.triangle", tone: .warning) }
            if !model.suggestions.isEmpty {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text(L("Sugerencias")).font(Theme.caption).foregroundStyle(Theme.inkSoft)
                    ResponsibilitySuggestions(items: model.suggestions) { item = $0 }.padding(.horizontal, -Theme.Space.m)
                }
            }
            HStack(spacing: Theme.Space.s) {
                if reading { ProgressView().controlSize(.small); Text(L("Leyendo tu frase…")).foregroundStyle(Theme.inkSoft) }
                Spacer()
                Button(L("Cancelar")) { dismiss() }.buttonStyle(.secondary).keyboardShortcut(.cancelAction)
                Button(L("Continuar"), action: understand).buttonStyle(.primary).keyboardShortcut(.defaultAction).disabled(clean.isEmpty || reading)
            }
        }
        .font(Theme.body).padding(Theme.Space.xl)
    }
    private func review(_ current: Responsibility) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                TextField(L("Nombre del encargo"), text: Binding { item?.title ?? "" } set: { item?.title = $0 }).textFieldStyle(.plain).font(Theme.heading).foregroundStyle(Theme.ink)
                Text(problem ?? L("Revisa lo que ha entendido Lumi y cambia lo que quieras.")).font(Theme.body).foregroundStyle(problem == nil ? Theme.inkSoft : Theme.warning)
            }
            .padding([.horizontal, .top], Theme.Space.xl)
            Form { ResponsibilityFields(item: Binding { item ?? current } set: { item = $0 }, company: company) }.formStyle(.grouped).scrollContentBackground(.hidden).frame(height: 440)
            HStack(spacing: Theme.Space.s) {
                if draft.item == nil { Button(L("Atrás")) { item = nil; problem = nil }.buttonStyle(.secondary) }
                Spacer()
                Button(L("Cancelar")) { dismiss() }.buttonStyle(.secondary).keyboardShortcut(.cancelAction)
                Button(L("Crear encargo")) { Task { if await model.create(current) { dismiss(); created() } } }.buttonStyle(.primary).keyboardShortcut(.defaultAction)
                    .disabled(current.title.allSatisfy(\.isWhitespace) || current.brief.allSatisfy(\.isWhitespace) || current.hub == true && !current.namesPage)
            }
            .padding(Theme.Space.l).overlay(alignment: .top) { Divider().overlay(Theme.line) }
        }
    }
    private var clean: String { sentence.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func limited(_ level: Autonomy) -> Autonomy { min(level, company?.policy.maximumAutonomy ?? .act) }
    private func understand() {
        guard !clean.isEmpty, !reading else { return }
        reading = true; problem = nil
        Task {
            do { var found = try await model.draft(from: clean); found.autonomy = limited(found.autonomy); item = found } catch {
                // Without a model the person can still fill it in by hand.
                problem = error.localizedDescription
                item = Responsibility(title: String(clean.prefix(48)), brief: clean, trigger: TriggerKind.adaptive.trigger(), autonomy: .observe)
            }
            reading = false
        }
    }
}

nonisolated extension ManagedPolicy {
    var managerName: String { organization ?? L("tu empresa") }
}
