import AsterKit
import SwiftUI

/// From the menu bar: ask for something, answer what waits, stop what runs and see what is next.
struct MenuBarPanel: View {
    @Environment(AppCore.self) private var core
    @Environment(\.openWindow) private var openWindow
    @State private var text = ""
    @State private var today: TodayModel?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Theme.Space.s) {
                TextField(L("Pide algo a Aster…"), text: $text).textFieldStyle(.plain).focused($focused).onSubmit(send)
                IconButton(L("Hablar o escribir a Estela"), symbol: "cursorarrow.rays") { core.toggleEstela() }
            }
            .padding(.leading, Theme.Space.l).padding(.trailing, Theme.Space.s).frame(height: 44)
            Divider().overlay(Theme.line)
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                if core.needsYou > 0 { needs }
                if !core.library.running.isEmpty { running }
                next
            }
            .padding(Theme.Space.l)
            Divider().overlay(Theme.line)
            HStack(spacing: Theme.Space.s) {
                Button(L("Abrir Aster")) { go(nil) }.buttonStyle(.secondary)
                Spacer()
                IconButton(L("Ajustes"), symbol: "gearshape") { go(nil); core.showSettings() }
                IconButton(L("Salir de Aster"), symbol: "power") { NSApp.terminate(nil) }
            }
            .padding(.horizontal, Theme.Space.l).padding(.vertical, Theme.Space.s)
        }
        .font(Theme.body).frame(width: 320).background(Theme.canvas).tint(Theme.accent)
        .onAppear { focused = true }
        .task {
            let model = today ?? TodayModel(agenda: core.services.agenda)
            today = model
            await model.follow()
        }
    }

    private var needs: some View {
        group(L("Te necesita")) {
            ForEach(core.approvals.pending.prefix(2)) { request in
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    Text(request.title).foregroundStyle(Theme.ink).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: Theme.Space.s) {
                        // What it is about must be readable before saying yes.
                        if request.detail.isEmpty { Button(L("Permitir una vez")) { core.approvals.decide(request.id, .allowOnce) }.buttonStyle(.primary) } else { Button(L("Revisar")) { go(request.conversation.map(Destination.conversation) ?? .today) }.buttonStyle(.primary) }
                        Button(L("No")) { core.approvals.decide(request.id, .deny) }.buttonStyle(.secondary)
                    }
                }
            }
            ForEach(core.library.decisions.prefix(2)) { card in
                line(card.title, Format.ago(card.created)) { go(.today) }
            }
            if core.needsYou > 4 { Button(LF("Ver %@", L("Todo"))) { go(.today) }.buttonStyle(.link) }
        }
    }
    private var running: some View {
        group(L("En marcha")) {
            ForEach(core.library.running.prefix(3)) { run in
                HStack(spacing: Theme.Space.s) {
                    ProgressView().controlSize(.mini)
                    Button(run.title) { go(run.conversation.map(Destination.conversation) ?? .activity) }.buttonStyle(.plain).foregroundStyle(Theme.ink).lineLimit(1)
                    Spacer(minLength: Theme.Space.s)
                    if run.conversation != nil { IconButton(LF("Parar %@", run.title), symbol: "stop.circle", size: 24) { core.stop(run) } }
                }
                .frame(height: 28)
            }
        }
    }
    private var next: some View {
        group(L("Lo siguiente")) {
            TimelineView(.everyMinute) { context in
                if let entry = AgendaEntry.today(events: today?.events ?? [], tasks: core.library.tasks, now: context.date).first(where: { $0.time.map { $0 > context.date } ?? false }) {
                    HStack(spacing: Theme.Space.s) {
                        Text(entry.time.map(Format.time) ?? "").foregroundStyle(Theme.inkSoft).monospacedDigit()
                        Text(entry.title).foregroundStyle(Theme.ink).lineLimit(1)
                        Spacer(minLength: Theme.Space.s)
                        if case .event(let event) = entry.kind, let link = event.link.flatMap({ SafeLink.url($0.absoluteString) }) { Link(L("Entrar"), destination: link) }
                    }
                } else if today?.allowed == false {
                    Button(L("Conectar el calendario")) { go(nil); core.openSettings(.privacy) }.buttonStyle(.link)
                } else { Text(L("Nada más por hoy.")).foregroundStyle(Theme.inkSoft) }
            }
        }
    }

    private func group(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) { Text(title).font(Theme.caption).foregroundStyle(Theme.inkSoft).accessibilityAddTraits(.isHeader); content() }
    }
    private func line(_ title: String, _ detail: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Theme.Space.s) {
                Text(title).foregroundStyle(Theme.ink).lineLimit(1)
                Spacer(minLength: Theme.Space.s)
                Text(detail).font(Theme.caption).foregroundStyle(Theme.inkSoft)
            }
            .padding(.horizontal, Theme.Space.s).frame(height: 28).row().padding(.horizontal, -Theme.Space.s)
        }
        .buttonStyle(.plain)
    }
    private func send() {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        text = ""
        core.newChat(draft: ComposerDraft(text: words), send: true)
        go(nil)
    }
    private func go(_ place: Destination?) {
        if let place { core.destination = place }
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}
