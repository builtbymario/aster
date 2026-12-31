import AsterAI
import AsterKit
import SwiftUI

extension PlanEntry {
    /// OpenAI sets the words of its button and what must be said when its plan is used from another app.
    static let chatGPT = "chatgpt"
    var connectTitle: String { id == Self.chatGPT ? L("Continuar con ChatGPT") : L("Conectar") }
    var isAllowed: Bool { status != .notAllowed }
    /// One line for a list: what the person pays for and what is missing.
    var line: String {
        let state: String? = switch status {
        case .ready: connection == nil ? nil : L("Conectado")
        case .installed: L("Instalado en este Mac")
        case .needsSignIn: nil
        case .needsInstall: L("Falta su programa")
        case .needsKey: L("Con una clave del plan")
        case .notAllowed: L("No se puede usar desde otras apps")
        }
        return [plan, state].compactMap(\.self).filter { !$0.isEmpty && $0 != name }.joined(separator: " · ")
    }
    var symbol: String { switch status { case .ready where connection != nil: "checkmark.circle"; case .notAllowed: "nosign"; default: "person.crop.circle" } }
}

/// Said once, the first time the plan is connected.
struct ChatGPTNotice: View {
    @AppStorage("chatgptPlanNotice") private var said = false
    @State private var shows = false
    var body: some View {
        Group {
            if shows, let page = URL(string: "https://chatgpt.com/settings/usage") {
                HStack(spacing: Theme.Space.s) { Text(L("Estás usando tu plan de ChatGPT")).foregroundStyle(Theme.ink); Link(L("Gestionar uso"), destination: page) }.font(Theme.body)
            }
        }
        .onAppear { if !said { shows = true; said = true } }
    }
}

/// What a plan allows, whose it is, what is left of it, and the one step missing to use it.
struct PlanForm: View {
    @Environment(AppCore.self) private var core
    @Environment(\.dismiss) private var dismiss
    @State var entry: PlanEntry
    var go: (AddConnectionSheet.Step) -> Void
    @State private var work: Task<Void, Never>?
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.m) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.name).font(Theme.heading).foregroundStyle(Theme.ink)
                        Text([entry.plan, entry.account].compactMap(\.self).joined(separator: " · ")).foregroundStyle(Theme.inkSoft)
                    }
                    if !entry.isAllowed { StatusLabel(L("Su fabricante no lo permite"), symbol: "nosign", tone: .warning) }
                    Text(entry.note).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                    if let quota = entry.quota, entry.id != PlanEntry.chatGPT { QuotaView(name: entry.name, quota: quota) }
                    if case .terminal(let command) = entry.action { terminal(command) }
                    HStack(spacing: Theme.Space.l) {
                        if let page = entry.policy { Link(L("Ver las condiciones"), destination: page) }
                        if let page = entry.manage { Link(entry.isAllowed ? L("Ver mis límites") : L("Más información"), destination: page) }
                    }
                    if work != nil { HStack(spacing: Theme.Space.s) { ProgressView().controlSize(.small); Text(L("Termina de iniciar sesión en la ventana que se ha abierto.")).foregroundStyle(Theme.inkSoft) } }
                    if let problem { StatusLabel(problem, symbol: "exclamationmark.triangle", tone: .warning) }
                }
                .font(Theme.body).frame(maxWidth: .infinity, alignment: .leading).padding(Theme.Space.xl)
            }
            SheetFooter { Button(L("Atrás")) { work?.cancel(); go(.choose) }.buttonStyle(.secondary) } trailing: { actions }
        }
        .onDisappear { work?.cancel() }
    }
    private func terminal(_ command: String) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text(L("Inicia sesión en su programa: pega esto en Terminal y vuelve aquí.")).foregroundStyle(Theme.inkSoft)
            HStack(spacing: Theme.Space.s) {
                Text(command).font(Theme.code).foregroundStyle(Theme.ink).textSelection(.enabled).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                IconButton(L("Copiar"), symbol: "doc.on.doc") { Clipboard.copy(command) }
            }
            .card(padding: Theme.Space.s)
        }
    }
    @ViewBuilder private var actions: some View {
        switch entry.action {
        case .connect: main(entry.connectTitle, signIn)
        case .terminal: main(L("Ya he iniciado sesión"), signIn)
        case .install(let page):
            Button(L("Ya está instalado"), action: reload).buttonStyle(.secondary)
            Link(L("Instalar"), destination: page).buttonStyle(.primary)
        case .addKey(let id): main(L("Usar una clave del plan")) { open(id) }
        case .useInstead(let id): main(ProviderPreset.builtIn(id) == nil ? L("Ver la alternativa") : L("Usar una clave de API")) { open(id) }
        case nil: main(entry.isAllowed ? L("Cerrar") : L("Atrás")) { if entry.isAllowed { dismiss() } else { go(.choose) } }
        }
    }
    private func main(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(.primary).keyboardShortcut(.defaultAction).disabled(work != nil)
    }
    /// A preset to fill in, or another plan.
    private func open(_ id: String) {
        if let preset = ProviderPreset.builtIn(id) { go(.key(preset, Connection(preset: preset))); return }
        Task { if let other = await core.panels.connections.plans().first(where: { $0.id == id }) { go(.plan(other)) } }
    }
    private func reload() {
        problem = nil
        Task {
            guard let fresh = await core.panels.connections.plans().first(where: { $0.id == entry.id }) else { return }
            if fresh.status == .needsInstall { problem = LF("Aster no encuentra %@ en este Mac. Termina de instalarlo y vuelve a probar.", entry.name) }
            entry = fresh
        }
    }
    private func signIn() {
        problem = nil
        work = Task {
            do { try await core.panels.connections.signIn(plan: entry.id); if !Task.isCancelled { go(.done(name: entry.name, plan: entry.id)) } } catch {
                if !Task.isCancelled {
                    problem = error.localizedDescription
                    // The plan may know more now: that its program is not signed in, for example.
                    if let fresh = await core.panels.connections.plans().first(where: { $0.id == entry.id }) { entry = fresh }
                }
            }
            work = nil
        }
    }
}
