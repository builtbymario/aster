import AsterAI
import AsterKit
import AsterStore
import Charts
import SwiftUI

/// What was done, what it cost and the record nobody can edit.
struct ActivityView: View {
    enum Tab: String, CaseIterable { case log, usage, audit
        var title: String { switch self { case .log: L("Registro"); case .usage: L("Uso"); case .audit: L("Auditoría") } }
    }
    @AppStorage("activityTab") private var tab = Tab.log
    var body: some View {
        VStack(spacing: 0) {
            Picker(L("Sección"), selection: $tab) { ForEach(Tab.allCases, id: \.self) { Text($0.title).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().fixedSize().padding(.vertical, Theme.Space.m)
            switch tab {
            case .log: ActivityLogView()
            case .usage: UsageView()
            case .audit: AuditView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .navigationTitle(L("Actividad"))
    }
}

/// Column, margins and a row of filters shared by the three tabs.
private struct ActivityPage<Filters: View, Content: View>: View {
    @ViewBuilder var filters: Filters
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.xl) {
                HStack(spacing: Theme.Space.s) { filters }.frame(minHeight: 28)
                content
            }
            .readingColumn().padding(.horizontal, Theme.Space.xl).padding(.top, Theme.Space.s).padding(.bottom, Theme.Space.xxxl)
        }
    }
}

// MARK: Registro

private struct ActivityLogView: View {
    @Environment(AppCore.self) private var core
    @State private var log: ActivityLog?
    var body: some View {
        ActivityPage {
            if let log {
                Picker(L("Mostrar"), selection: Binding { log.feature } set: { log.feature = $0; Task { await log.reload() } }) {
                    ForEach(ActivityLog.Feature.allCases) { Text($0 == .all ? L("Todo") : RunRecord.featureName($0.rawValue)).tag($0) }
                }
                .labelsHidden().fixedSize().accessibilityLabel(L("Filtrar por tipo"))
            }
            Spacer()
        } content: {
            if let log {
                if let problem = log.problem { StatusLabel(problem, symbol: "exclamationmark.triangle", tone: .warning) }
                if log.loaded, log.days.isEmpty {
                    EmptyState(symbol: "list.bullet.rectangle", title: L("Nada por aquí todavía"), message: L("Las misiones, los encargos y lo que Estela haga en tu Mac quedan aquí, paso a paso.")).frame(minHeight: 280)
                }
                LazyVStack(alignment: .leading, spacing: Theme.Space.xl) {
                    ForEach(log.days) { day in
                        VStack(alignment: .leading, spacing: 0) {
                            SectionTitle(PanelFormat.day(day.id).capitalizedFirst).padding(.bottom, Theme.Space.xs)
                            ForEach(day.runs) { RunRow(run: $0) }
                        }
                    }
                }
                if log.hasMore { Button(L("Mostrar más")) { Task { await log.loadMore() } }.buttonStyle(.secondary).frame(maxWidth: .infinity) }
            }
        }
        .task {
            let current = log ?? ActivityLog(store: core.services.store)
            log = current
            await current.follow()
        }
    }
}

// MARK: Uso

private struct UsageView: View {
    @Environment(AppCore.self) private var core
    @State private var model: UsageModel?
    @State private var measure = Measure.cost
    @State private var hovered: Date?
    @State private var budget: (spent: Double, limit: Double)?
    @State private var saving = false
    private enum Measure: CaseIterable { case cost, tokens; var title: String { self == .cost ? L("Coste") : L("Tokens") } }

    var body: some View {
        ActivityPage {
            if let model {
                Picker(L("Periodo"), selection: Binding { model.period } set: { model.period = $0; reload(model) }) { ForEach(UsagePeriod.allCases) { Text(LF("Últimos %@ días", "\($0.days)")).tag($0) } }.labelsHidden().fixedSize()
                Spacer()
                Button(L("Exportar CSV")) { saving = true }.buttonStyle(.secondary).disabled(model.points.isEmpty)
                    .fileExporter(isPresented: $saving, document: TextFile(text: model.csv()), contentType: .commaSeparatedText, defaultFilename: L("Uso de Aster")) { if case .failure(let error) = $0 { core.library.report(error) } }
            }
        } content: {
            if let model, model.loaded {
                figures(model)
                chart(model)
                shares(model)
                quotas
            } else if let problem = model?.problem { StatusLabel(problem, symbol: "exclamationmark.triangle", tone: .warning) }
        }
        .task {
            let core = core
            let current = model ?? UsageModel(store: core.services.store) { grouping, key in
                switch grouping {
                case .model: ModelRef(key).map { core.models.name($0) } ?? key
                case .project: UUID(uuidString: key).flatMap { core.library.project($0)?.name } ?? L("Sin proyecto")
                case .provider: core.models.connections.first { $0.id == key }?.name ?? key
                case .feature: RunRecord.featureName(key)
                case .day: key
                }
            }
            model = current
            await current.load()
            let company = await core.panels.managed().monthlyBudgetUSD, own = await core.panels.connections.settings().monthlyBudgetUSD
            if let limit = company ?? own, limit > 0, let spent = try? await core.panels.connections.spentThisMonth() { budget = (spent, limit) }
        }
    }
    private func reload(_ model: UsageModel) { hovered = nil; Task { await model.load() } }

    private func figures(_ model: UsageModel) -> some View {
        HStack(alignment: .top, spacing: Theme.Space.xxl) {
            figure(L("Coste"), Format.money(model.cost))
            figure(L("Tokens"), Format.tokens(model.tokens))
            figure(L("Consultas"), "\(model.requests)")
            Spacer(minLength: 0)
            if let budget {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("Este mes")).font(Theme.caption).foregroundStyle(Theme.inkSoft)
                    Meter(value: budget.spent / budget.limit)
                    Text(LF("%@ de %@", Format.money(budget.spent), Format.money(budget.limit))).font(Theme.caption).foregroundStyle(Theme.inkSoft).monospacedDigit()
                }
                .frame(width: 160).accessibilityElement(children: .combine)
            }
        }
    }
    private func figure(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(Theme.caption).foregroundStyle(Theme.inkSoft)
            Text(value).font(Theme.title).foregroundStyle(Theme.ink).monospacedDigit().lineLimit(1).fixedSize()
        }
        .accessibilityElement(children: .combine)
    }

    private func chart(_ model: UsageModel) -> some View {
        let shown = hovered.flatMap { day in model.points.first { Calendar.current.isDate($0.id, inSameDayAs: day) } }
        return VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack {
                // The value under the pointer takes the place of the caption: nothing covers the bars.
                Text(shown.map { PanelFormat.day($0.id).capitalizedFirst + ": " + value($0) } ?? L("Por día")).font(Theme.body).foregroundStyle(shown == nil ? Theme.inkSoft : Theme.ink).monospacedDigit()
                Spacer()
                Picker(L("Medida"), selection: $measure) { ForEach(Measure.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            Chart(model.points) { point in
                BarMark(x: .value(L("Día"), point.id, unit: .day), y: .value(measure.title, amount(point)), width: .ratio(0.7))
                    .foregroundStyle(shown == nil || shown?.id == point.id ? Theme.accent : Theme.accent.opacity(0.35)).cornerRadius(3)
                    .accessibilityLabel(PanelFormat.day(point.id)).accessibilityValue(value(point))
            }
            .chartXSelection(value: $hovered)
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 6)) { AxisValueLabel(format: .dateTime.day().month(.abbreviated).locale(Format.locale)).foregroundStyle(Theme.inkSoft) } }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { mark in
                    AxisGridLine().foregroundStyle(Theme.line)
                    AxisValueLabel { if let number = mark.as(Double.self) { Text(measure == .cost ? Format.money(number) : Format.tokens(Int(number))).foregroundStyle(Theme.inkSoft) } }
                }
            }
            .frame(height: 180)
            .overlay { if amountTotal(model) == 0 { Text(measure == .cost ? L("Sin coste en este periodo: lo cubren tus planes o se hizo en este Mac.") : L("Sin uso en este periodo.")).foregroundStyle(Theme.inkSoft) } }
        }
    }
    private func amount(_ point: UsageModel.Point) -> Double { measure == .cost ? point.cost : Double(point.tokens) }
    private func amountTotal(_ model: UsageModel) -> Double { measure == .cost ? model.cost : Double(model.tokens) }
    private func value(_ point: UsageModel.Point) -> String { measure == .cost ? Format.money(point.cost) : LF("%@ tokens", Format.tokens(point.tokens)) }

    private func shares(_ model: UsageModel) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            SectionTitle(L("Reparto")) {
                Picker(L("Agrupar por"), selection: Binding { model.grouping } set: { model.grouping = $0; reload(model) }) {
                    Text(L("Por modelo")).tag(UsageGrouping.model); Text(L("Por proyecto")).tag(UsageGrouping.project); Text(L("Por conexión")).tag(UsageGrouping.provider); Text(L("Por función")).tag(UsageGrouping.feature)
                }
                .labelsHidden().fixedSize()
            }
            Grid(alignment: .leading, horizontalSpacing: Theme.Space.l, verticalSpacing: 0) {
                GridRow {
                    Text(L("Nombre")); Text(L("Consultas")).gridColumnAlignment(.trailing); Text(L("Tokens")).gridColumnAlignment(.trailing); Text(L("Coste")).gridColumnAlignment(.trailing)
                }
                .font(Theme.caption).foregroundStyle(Theme.inkSoft).frame(height: 24)
                ForEach(model.shares) { share in
                    Divider().overlay(Theme.line)
                    GridRow {
                        Text(share.name).foregroundStyle(Theme.ink).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        Text("\(share.requests)").foregroundStyle(Theme.inkSoft)
                        Text(Format.tokens(share.tokens)).foregroundStyle(Theme.inkSoft)
                        // Zero is either free or unknown: a plan, this Mac or a price nobody publishes.
                        Text(share.cost > 0 ? Format.money(share.cost) : "—").foregroundStyle(Theme.ink).help(share.cost > 0 ? "" : L("Incluido en un plan, hecho en este Mac o sin precio conocido"))
                    }
                    .font(Theme.body).monospacedDigit().frame(height: 32)
                }
            }
        }
    }

    @ViewBuilder private var quotas: some View {
        let known = core.models.connections.filter { $0.quota != nil && $0.vendor != PlanEntry.chatGPT }
        if !known.isEmpty {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                SectionTitle(L("Lo que queda de tus planes"))
                ForEach(known) { connection in if let quota = connection.quota { QuotaView(name: connection.name, quota: quota) } }
            }
        }
    }
}

/// The windows of a plan and when they start again, as the vendor reports them.
struct QuotaView: View {
    var name: String
    var quota: QuotaSnapshot
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack {
                Text([name, quota.plan].compactMap(\.self).joined(separator: " ")).foregroundStyle(Theme.ink)
                Spacer()
                if let balance = quota.balance { Text(LF("Saldo: %@", Format.money(balance))).foregroundStyle(Theme.inkSoft).monospacedDigit() }
            }
            ForEach(quota.windows, id: \.label) { window in
                HStack(spacing: Theme.Space.m) {
                    Text(window.label).foregroundStyle(Theme.inkSoft).frame(width: 90, alignment: .leading)
                    Meter(value: window.used).accessibilityHidden(true)
                    Text(LF("Queda %@", PanelFormat.percent(max(0, 1 - window.used)))).foregroundStyle(Theme.ink).monospacedDigit().frame(width: 84, alignment: .trailing)
                    Text(window.resets.map { LF("vuelve %@", PanelFormat.moment($0)) } ?? "").foregroundStyle(Theme.inkSoft).frame(width: 150, alignment: .leading).lineLimit(1)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .font(Theme.body).card()
    }
}

// MARK: Auditoría

private struct AuditView: View {
    @Environment(AppCore.self) private var core
    @State private var model: AuditModel?
    @State private var saving: AuditExportFormat?
    var body: some View {
        ActivityPage {
            if let model {
                @Bindable var bound = model
                TextField(L("Buscar en los detalles"), text: $bound.text).textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                Picker(L("Quién"), selection: $bound.actor) {
                    Text(L("Todos")).tag("")
                    ForEach(["user", "aster", "lumi", "flow", "hub"], id: \.self) { Text(AuditEvent.actorTitle($0)).tag($0) }
                }
                .labelsHidden().fixedSize().accessibilityLabel(L("Quién"))
                Spacer()
                Menu(L("Exportar")) { Button("CSV") { export(.csv, model) }; Button("JSONL") { export(.jsonl, model) } }.menuStyle(.button).buttonStyle(.bordered).fixedSize()
            }
        } content: {
            if let model {
                health(model)
                if let problem = model.problem { StatusLabel(problem, symbol: "exclamationmark.triangle", tone: .warning) }
                table(model)
            }
        }
        .task(id: [model?.actor, model?.text]) {
            if let model {
                if model.loaded { try? await Task.sleep(for: .milliseconds(200)) }
                if !Task.isCancelled { await model.load() }
            } else {
                let new = AuditModel(reader: core.panels.audit)
                model = new
                await new.verify()
            }
        }
    }
    private func export(_ format: AuditExportFormat, _ model: AuditModel) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = L("Auditoría de Aster") + "." + format.rawValue
        if panel.runModal() == .OK, let url = panel.url { Task { await model.export(format, to: url) } }
    }
    private func health(_ model: AuditModel) -> some View {
        HStack(spacing: Theme.Space.m) {
            Group {
                if let health = model.health {
                    if let broken = health.broken { line("exclamationmark.octagon", Theme.danger, L("La cadena está rota"), broken.message + " " + L("Exporta el registro y avisa a quien administra Aster.")) } else {
                        line("checkmark.seal", Theme.positive, L("Cadena verificada"), LF("%@ entradas, ninguna cambiada ni borrada.", health.entries.formatted(.number.locale(Format.locale))))
                    }
                } else { line("seal", Theme.inkSoft, model.checking ? L("Comprobando la cadena…") : L("Sin comprobar"), L("Cada entrada lleva la huella de la anterior, así se nota cualquier cambio.")) }
            }
            Spacer(minLength: 0)
            Button(L("Verificar")) { Task { await model.verify() } }.buttonStyle(.secondary).disabled(model.checking)
        }
        .card()
    }
    private func line(_ symbol: String, _ color: Color, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.m) {
            Image(systemName: symbol).foregroundStyle(color).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(Theme.ink)
                Text(detail).foregroundStyle(Theme.inkSoft).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(Theme.body).accessibilityElement(children: .combine)
    }
    private func table(_ model: AuditModel) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            if model.loaded, model.entries.isEmpty { Text(L("Ninguna entrada coincide.")).font(Theme.body).foregroundStyle(Theme.inkSoft).frame(height: 32) }
            ForEach(model.entries) { entry in
                HStack(spacing: Theme.Space.m) {
                    Text(entry.event.date.formatted(Date.FormatStyle(locale: Format.locale).day().month(.abbreviated).hour().minute())).foregroundStyle(Theme.inkSoft).monospacedDigit().lineLimit(1).frame(width: 128, alignment: .leading)
                    Text(entry.event.actorTitle).foregroundStyle(Theme.inkSoft).frame(width: 60, alignment: .leading)
                    Text(entry.event.actionTitle).foregroundStyle(Theme.ink).lineLimit(1).frame(width: 176, alignment: .leading)
                    Text(entry.event.target).foregroundStyle(Theme.inkSoft).lineLimit(1).truncationMode(.middle).help(entry.event.target)
                    Spacer(minLength: 0)
                    outcome(entry.event.outcome)
                }
                .font(Theme.body).frame(height: 32).overlay(alignment: .bottom) { Divider().overlay(Theme.line) }
                .accessibilityElement(children: .combine)
            }
            if model.hasMore { Button(L("Mostrar más")) { Task { await model.loadMore() } }.buttonStyle(.secondary).frame(maxWidth: .infinity).padding(.top, Theme.Space.l) }
        }
    }
    @ViewBuilder private func outcome(_ outcome: String) -> some View {
        switch outcome {
        case "", "ok", "allowed", "completed", "done", "saved", "shown": EmptyView()
        case "blocked", "denied": StatusLabel(L("Bloqueado"), symbol: "nosign", tone: .warning)
        case "failed", "error": StatusLabel(L("Falló"), symbol: "exclamationmark.triangle", tone: .danger)
        case "asked": StatusLabel(L("Preguntó"), symbol: "hand.raised", tone: .active)
        default: Text(outcome).font(Theme.caption).foregroundStyle(Theme.inkSoft)
        }
    }
}
