import AppKit
import AsterAI
import AsterKit
import SwiftUI

/// Three steps, all of them skippable: connect an AI, tell Lumi what to look after, choose permissions.
struct OnboardingView: View {
    @Environment(AppCore.self) private var core
    @Environment(\.dismiss) private var dismiss
    @State var step = 0
    @State private var picked: Set<UUID> = []
    @State private var suggestions: [Responsibility] = []
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Theme.Space.xl) {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text(LF("%@ de %@", "\(step + 1)", "3")).font(Theme.caption).foregroundStyle(Theme.inkSoft).monospacedDigit().accessibilityLabel(LF("Paso %@", "\(step + 1)"))
                    Text(title).font(Theme.title).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
                    Text(message).font(Theme.reading).foregroundStyle(Theme.inkSoft).fixedSize(horizontal: false, vertical: true)
                }
                switch step {
                case 0: ConnectStep().layoutPriority(1)
                case 1: care
                default: permissions
                }
                if let problem { StatusLabel(problem, symbol: "exclamationmark.triangle", tone: .warning) }
                Spacer(minLength: 0)
            }
            .padding([.horizontal, .top], Theme.Space.xxl).frame(maxWidth: .infinity, alignment: .leading)
            SheetFooter {
                if step > 0 { Button(L("Atrás")) { step -= 1 }.buttonStyle(.secondary) } else { Button(L("Omitir todo")) { dismiss() }.buttonStyle(.secondary).keyboardShortcut(.cancelAction) }
            } trailing: {
                if step == 1, picked.isEmpty { Button(L("Ahora no")) { step += 1 }.buttonStyle(.secondary) }
                Button(action, action: advance).buttonStyle(.primary).keyboardShortcut(.defaultAction).disabled(step == 1 && picked.isEmpty)
            }
        }
        .frame(width: 560, height: 520).background(Theme.canvas).tint(Theme.accent)
        .task { suggestions = Array(await core.panels.lumi.suggestions().prefix(3)) }
    }
    private var title: String { switch step { case 0: L("Conecta una IA"); case 1: L("¿Qué quieres que cuide Lumi?"); default: L("Decide a qué tiene acceso") } }
    private var message: String {
        switch step {
        case 0: L("Aster trabaja con la que ya usas: un plan, una clave o un modelo en este Mac.")
        case 1: L("Mira por ti en segundo plano y te avisa solo cuando importa. Puedes cambiarlo cuando quieras.")
        default: L("macOS te preguntará al pulsar cada uno. Aster funciona sin ellos y puedes activarlos más tarde.")
        }
    }
    private var action: String { switch step { case 0: core.models.connections.isEmpty ? L("Seguir sin conectar") : L("Continuar"); case 1: L("Encargárselo"); default: L("Empezar") } }

    private var care: some View {
        VStack(spacing: Theme.Space.s) {
            ForEach(suggestions) { item in
                let on = picked.contains(item.id)
                Button { if on { picked.remove(item.id) } else { picked.insert(item.id) } } label: {
                    HStack(spacing: Theme.Space.m) {
                        Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 16)).foregroundStyle(on ? Theme.accent : Theme.inkSoft).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).foregroundStyle(Theme.ink)
                            Text(item.brief).font(Theme.caption).foregroundStyle(Theme.inkSoft).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .font(Theme.body).padding(Theme.Space.m).background(Theme.raised, in: .rect(cornerRadius: Theme.Radius.card)).contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
    private var permissions: some View {
        VStack(spacing: Theme.Space.l) { ForEach([AccessKind.calendar, .notifications, .accessibility, .microphone]) { AccessRow(kind: $0) } }.font(Theme.body).card()
    }
    private func advance() {
        problem = nil
        guard step == 1 else { if step == 2 { dismiss() } else { step += 1 }; return }
        Task {
            do {
                for item in suggestions where picked.contains(item.id) { try await core.services.store.save(item) }
                picked = []; step += 1
            } catch { problem = error.localizedDescription }
        }
    }
}

/// What is already on this Mac, first; then, while nothing is connected, what most people have; the rest behind one button.
private struct ConnectStep: View {
    @Environment(AppCore.self) private var core
    @State private var found: [FoundProvider]?
    @State private var plans: [PlanEntry] = []
    @State private var managed = ManagedPolicy()
    @State private var busy: String?
    @State private var sheet: Opening?
    @State private var problem: String?
    private struct Opening: Identifiable { let id = UUID(); var step: AddConnectionSheet.Step }
    /// Many connections scroll; a few take only the room they need.
    @State private var height = CGFloat.infinity

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            ScrollView { rows.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 } }.scrollBounceBehavior(.basedOnSize).frame(maxHeight: height)
            HStack(spacing: Theme.Space.s) {
                Button(L("Otra IA…")) { sheet = Opening(step: .choose) }.buttonStyle(.secondary)
                if managed.allowPersonalKeys != false { Button(L("Usar la clave que he copiado"), action: paste).buttonStyle(.secondary).help(L("Aster solo mira el portapapeles cuando pulsas aquí.")) }
            }
            if let problem { StatusLabel(problem, symbol: "exclamationmark.triangle", tone: .warning) }
        }
        .task { managed = await core.panels.managed(); plans = await core.panels.connections.plans(); found = await core.panels.connections.discover() }
        .sheet(item: $sheet, onDismiss: { Task { await core.models.refresh() } }) { opening in AddConnectionSheet(managed: managed, step: opening.step) }
    }
    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(core.models.connections) { connection in row(connection.kind.symbol, connection.name, connection.summary) { ConnectionStatus(connection.status) } }
            ForEach((found ?? []).filter { item in !core.models.connections.contains { $0.id == item.id } }) { item in
                row("laptopcomputer", item.name, item.detail) {
                    if busy == item.id { ProgressView().controlSize(.small) } else { Button(item.useTitle) { use(item) }.buttonStyle(.secondary).disabled(busy != nil).accessibilityLabel(LF("Usar %@", item.name)) }
                }
            }
            if found == nil { row("magnifyingglass", L("Buscando en este Mac…"), "") { ProgressView().controlSize(.small) } }
            if core.models.connections.isEmpty {
                ForEach(UsualProvider.all(plans: plans, managed: managed)) { item in
                    row(item.symbol, item.name, item.detail) { Button(item.action) { sheet = Opening(step: item.step) }.buttonStyle(.secondary).disabled(busy != nil).accessibilityLabel(LF("Usar %@", item.name)) }
                }
            }
        }
    }
    private func row(_ symbol: String, _ name: String, _ detail: String, @ViewBuilder trailing: () -> some View) -> some View {
        HStack(spacing: Theme.Space.m) {
            Image(systemName: symbol).foregroundStyle(Theme.inkSoft).frame(width: 20).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).foregroundStyle(Theme.ink)
                if !detail.isEmpty { Text(detail).font(Theme.caption).foregroundStyle(Theme.inkSoft).lineLimit(1) }
            }
            Spacer(minLength: Theme.Space.s)
            trailing()
        }
        .font(Theme.body).frame(minHeight: 48).overlay(alignment: .bottom) { Divider().overlay(Theme.line) }
        .accessibilityElement(children: .contain)
    }
    private func use(_ item: FoundProvider) {
        switch item.way {
        case .plan(let entry): sheet = Opening(step: .plan(entry))
        case .ready(let connection):
            busy = item.id; problem = nil
            Task {
                do { try await core.panels.connections.add(connection, key: nil); await core.models.refresh() } catch { problem = error.localizedDescription }
                busy = nil
            }
        }
    }
    private func paste() {
        guard let text = NSPasteboard.general.string(forType: .string), let id = KeyGuess.preset(for: text), let preset = ProviderPreset.builtIn(id) else { problem = L("No hay ninguna clave conocida en el portapapeles. Cópiala y vuelve a pulsar."); return }
        problem = nil
        sheet = Opening(step: .key(preset, Connection(preset: preset), key: text.trimmingCharacters(in: .whitespacesAndNewlines)))
    }
}

private extension FoundProvider {
    var useTitle: String { if case .plan(let entry) = way, entry.id == PlanEntry.chatGPT { entry.connectTitle } else { L("Usar") } }
}

/// An AI most people already have, offered even when nothing of it is on this Mac.
struct UsualProvider: Identifiable {
    var id: String
    var name: String
    var detail: String
    var symbol: String
    var action: String
    var step: AddConnectionSheet.Step

    static func all(plans: [PlanEntry], managed: ManagedPolicy) -> [UsualProvider] {
        let plan = managed.allowPlans == false ? [] : plans.filter { $0.id == PlanEntry.chatGPT && $0.connection == nil && $0.isAllowed }.map {
            UsualProvider(id: $0.id, name: $0.name, detail: $0.line, symbol: $0.symbol, action: $0.connectTitle, step: .plan($0))
        }
        let keys = managed.allowPersonalKeys == false ? [] : [("anthropic", "Claude"), ("openai", "OpenAI"), ("gemini", "Gemini")].compactMap { id, name -> UsualProvider? in
            guard let preset = ProviderPreset.builtIn(id), managed.offers(preset) else { return nil }
            return UsualProvider(id: id, name: name, detail: LF("Con una clave de %@", preset.name), symbol: preset.kind.symbol, action: L("Conectar"), step: .key(preset, Connection(preset: preset)))
        }
        return plan + keys
    }
}

/// Which vendor a key belongs to, by how it begins.
nonisolated enum KeyGuess {
    static let prefixes = [("sk-ant-", "anthropic"), ("sk-or-", "openrouter"), ("sk-proj-", "openai"), ("sk-svcacct-", "openai"), ("AIza", "gemini"), ("xai-", "xai"), ("gsk_", "groq"), ("pplx-", "perplexity"), ("csk-", "cerebras"), ("fw_", "fireworks"), ("hf_", "huggingface"), ("nvapi-", "nvidia")]
    static func preset(for text: String) -> String? {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (20...400).contains(key.count), !key.contains(where: \.isWhitespace) else { return nil }
        return prefixes.first { key.hasPrefix($0.0) }?.1
    }
}
