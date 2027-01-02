import AsterKit
import SwiftUI

/// The first screen: ask for something, answer what waits, see what runs, what is new and what is next. Only what exists is shown.
struct TodayView: View {
    @Environment(AppCore.self) private var core
    @State private var today: TodayModel?
    @State private var dropping = false

    var body: some View {
        let library = core.library, news = library.feed.filter { $0.kind != .decision }
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.xxl) {
                VStack(alignment: .leading, spacing: Theme.Space.l) {
                    TimelineView(.everyMinute) { Text(Format.day($0.date).capitalizedFirst).font(Theme.title).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader) }
                    ComposerView(composer: core.quickComposer, placeholder: L("Pide algo o encarga algo…"), send: { core.sendQuick() })
                }
                // Above the sections, so its suggestions are drawn over them.
                .zIndex(1)
                if core.needsYou > 0 {
                    section(L("Te necesita")) {
                        VStack(spacing: Theme.Space.m) {
                            ForEach(core.approvals.pending) { ApprovalCard(request: $0, showsPlace: true) }
                            ForEach(library.decisions) { DecisionCard(card: $0) }
                        }
                    }
                }
                if !library.running.isEmpty { section(L("En marcha")) { rows(library.running) { RunningRow(run: $0) } } }
                if !news.isEmpty { section(L("Novedades")) { rows(news) { NewsRow(card: $0) } } }
                agenda
                if library.loaded, library.feed.isEmpty, library.running.isEmpty, core.needsYou == 0, library.conversations.isEmpty {
                    EmptyState(symbol: "eye", title: L("Aster puede estar pendiente por ti"), message: L("Dile qué vigilar, por ejemplo tus facturas o los correos de clientes, y lo que importe aparecerá aquí."), action: (L("Crear un encargo"), { core.destination = .responsibilities }))
                }
            }
            .readingColumn().padding(.horizontal, Theme.Space.xl).padding(.top, Theme.Space.xl).padding(.bottom, Theme.Space.xxxl)
        }
        .navigationTitle(L("Hoy"))
        .overlay { if dropping { DropHint() } }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            if !files.isEmpty { core.quickComposer.attach(files) }
            return !files.isEmpty
        } isTargeted: { dropping = $0 }
        .task {
            let model = today ?? TodayModel(agenda: core.services.agenda)
            today = model
            await model.follow()
        }
    }

    @ViewBuilder private var agenda: some View {
        if let today {
            // Finished meetings leave by themselves.
            TimelineView(.everyMinute) { context in
                let entries = AgendaEntry.today(events: today.events, tasks: core.library.tasks, now: context.date)
                if !entries.isEmpty || !today.allowed {
                    section(L("Agenda")) {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(entries) { AgendaRow(entry: $0, now: context.date) }
                            if !today.allowed { Button(L("Conectar el calendario")) { core.openSettings(.privacy) }.buttonStyle(.link).frame(minHeight: 32) }
                        }
                    }
                }
            }
        }
    }
    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) { SectionTitle(title); content() }
    }
    /// Rows whose highlight reaches a little past the text, so the text keeps the column's edge.
    private func rows<T: Identifiable>(_ items: [T], @ViewBuilder row: @escaping (T) -> some View) -> some View {
        VStack(spacing: 0) { ForEach(items) { row($0) } }.padding(.horizontal, -Theme.Space.m)
    }
}

/// A question that only the person can answer, with its buttons in sight.
private struct DecisionCard: View {
    @Environment(AppCore.self) private var core
    var card: FeedCard
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                HStack(alignment: .firstTextBaseline) {
                    Text(card.title).font(Theme.heading).foregroundStyle(Theme.ink)
                    Spacer(minLength: Theme.Space.s)
                    Text(Format.ago(card.created)).font(Theme.caption).foregroundStyle(Theme.inkSoft)
                }
                if !card.body.isEmpty { Text(card.body).font(Theme.body).foregroundStyle(Theme.inkSoft).lineSpacing(2).fixedSize(horizontal: false, vertical: true) }
            }
            HStack(spacing: Theme.Space.s) {
                ForEach(Array(card.actions.prefix(3).enumerated()), id: \.offset) { index, action in
                    let button = Button(action.title) { core.perform(action, of: card) }
                    if index == 0 { button.buttonStyle(.primary) } else { button.buttonStyle(.secondary) }
                }
                Button(L("Ahora no")) { core.library.close(card, as: .dismissed) }.buttonStyle(.secondary)
                Spacer(minLength: 0)
            }
        }
        .card().overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(Theme.line)).help(card.why ?? "").contextMenu { CardOpinions(card: card) }
        .accessibilityElement(children: .contain).accessibilityLabel(card.title)
    }
}

private struct RunningRow: View {
    @Environment(AppCore.self) private var core
    var run: RunRecord
    var body: some View {
        let step = run.steps.last { $0.status == .running } ?? run.steps.last
        HStack(spacing: Theme.Space.m) {
            ProgressView().controlSize(.small).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(run.title).foregroundStyle(Theme.ink).lineLimit(1)
                Text([step?.title, Format.ago(run.started)].compactMap(\.self).joined(separator: " · ")).foregroundStyle(Theme.inkSoft).lineLimit(1)
            }
            Spacer(minLength: Theme.Space.s)
            if run.conversation != nil { Button(L("Parar")) { core.stop(run) }.buttonStyle(.secondary) }
        }
        .font(Theme.body).padding(.horizontal, Theme.Space.m).frame(minHeight: 52).row()
        .onTapGesture { if let id = run.conversation { core.destination = .conversation(id) } }
        .accessibilityElement(children: .contain).accessibilityAction(named: L("Abrir")) { if let id = run.conversation { core.destination = .conversation(id) } }
    }
}

/// What the person thinks of a card. Lumi learns from it when to speak up.
private struct CardOpinions: View {
    @Environment(AppCore.self) private var core
    var card: FeedCard
    var body: some View {
        if core.judgeCard != nil {
            Button(L("Me sirve"), systemImage: "hand.thumbsup") { core.judge(card, .useful) }
            Button(L("Menos como esto"), systemImage: "hand.thumbsdown") { core.judge(card, .lessLikeThis) }
        }
    }
}

/// Title, a line, where it comes from and when; the actions take the place of the hour under the pointer.
private struct NewsRow: View {
    @Environment(AppCore.self) private var core
    var card: FeedCard
    @State private var hovering = false
    private var symbol: String { switch card.kind { case .suggestion: "lightbulb"; case .brief: "newspaper"; case .update, .decision: "bell" } }
    var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.m) {
            Image(systemName: symbol).foregroundStyle(Theme.inkSoft).frame(width: 18, height: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(card.title).foregroundStyle(Theme.ink)
                if !card.body.isEmpty { Text(card.body).foregroundStyle(Theme.inkSoft).lineLimit(2).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: Theme.Space.l)
            Text(Format.ago(card.created)).font(Theme.caption).foregroundStyle(Theme.inkSoft).monospacedDigit().opacity(hovering ? 0 : 1)
        }
        .font(Theme.body).padding(.horizontal, Theme.Space.m).padding(.vertical, 9)
        .overlay(alignment: .topTrailing) {
            HStack(spacing: Theme.Space.xs) {
                ForEach(Array(card.actions.prefix(2).enumerated()), id: \.offset) { _, action in Button(action.title) { core.perform(action, of: card) }.buttonStyle(.secondary) }
                if core.judgeCard != nil {
                    Menu { CardOpinions(card: card) } label: { Image(systemName: "ellipsis").font(.system(size: 14)).foregroundStyle(Theme.inkSoft).frame(width: 28, height: 28).contentShape(.rect) }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help(L("Qué te parece este aviso")).accessibilityLabel(L("Qué te parece este aviso"))
                }
                IconButton(L("Quitar de Novedades"), symbol: "xmark") { core.library.close(card, as: .dismissed) }
            }
            .padding(.leading, Theme.Space.l).background(Theme.canvas, in: .rect(cornerRadius: Theme.Radius.control)).padding(6).opacity(hovering ? 1 : 0)
        }
        .row().onHover { hovering = $0 }.help(card.why ?? "").contextMenu { CardOpinions(card: card) }
        .accessibilityElement(children: .contain)
    }
}

private struct AgendaRow: View {
    @Environment(AppCore.self) private var core
    var entry: AgendaEntry
    var now: Date
    var body: some View {
        HStack(spacing: Theme.Space.m) {
            Text(entry.time.map(Format.time) ?? L("Todo el día")).foregroundStyle(late ? Theme.warning : Theme.inkSoft).monospacedDigit().frame(width: 66, alignment: .leading)
            switch entry.kind {
            case .event(let event):
                Text(event.title).foregroundStyle(Theme.ink).lineLimit(1)
                if !event.place.isEmpty { Text(event.place).foregroundStyle(Theme.inkSoft).lineLimit(1) }
                Spacer(minLength: Theme.Space.s)
                if let link = event.link.flatMap({ SafeLink.url($0.absoluteString) }) { Link(L("Entrar"), destination: link) }
            case .task(let task):
                TaskToggle(task: task)
                Text(task.title).foregroundStyle(Theme.ink).lineLimit(1)
                Spacer(minLength: 0)
                if let project = core.library.project(task.project) { Text(project.name).font(Theme.caption).foregroundStyle(Theme.inkSoft).lineLimit(1) }
            }
        }
        .font(Theme.body).frame(height: 32).accessibilityElement(children: .combine)
    }
    private var late: Bool { if case .task(let task) = entry.kind, let due = task.due { due < now } else { false } }
}

struct TaskToggle: View {
    @Environment(AppCore.self) private var core
    var task: TaskItem
    var body: some View {
        Button { var copy = task; copy.done.toggle(); core.library.save(copy) } label: {
            Image(systemName: task.done ? "checkmark.circle.fill" : "circle").font(.system(size: 14)).foregroundStyle(task.done ? Theme.inkSoft : Theme.ink.opacity(0.55)).frame(width: 24, height: 24).contentShape(.rect)
        }
        .buttonStyle(.plain).help(task.done ? L("Marcar como pendiente") : L("Marcar como hecha")).accessibilityLabel(task.title).accessibilityValue(task.done ? L("Hecho") : L("Pendiente"))
    }
}

extension String {
    /// "miércoles, 31 de diciembre" → "Miércoles, 31 de diciembre"
    nonisolated var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
