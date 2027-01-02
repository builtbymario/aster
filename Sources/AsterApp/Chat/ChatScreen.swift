import AsterKit
import QuickLook
import SwiftUI

struct ChatScreen: View {
    @Environment(AppCore.self) private var core
    var chat: ChatModel
    @State private var state = TranscriptState()
    @State private var renaming = false
    @State private var name = ""
    @State private var dropping = false

    var body: some View {
        @Bindable var core = core
        @Bindable var state = state
        VStack(spacing: 0) {
            if chat.isEmpty && approvals.isEmpty { ChatWelcome(chat: chat) } else {
                TranscriptView(chat: chat, rows: chat.rows + approvals, state: state)
                    .overlay(alignment: .bottom) { if !state.atBottom { toBottom } }
            }
            ComposerView(composer: chat.composer, placeholder: chat.isMission ? L("Explica qué necesitas y qué sería un buen resultado…") : L("Escribe un mensaje…"),
                         isRunning: chat.isRunning, stopping: chat.stopping, send: { chat.send() }, stop: { chat.stop() }, editLast: { chat.editLast() })
                .readingColumn().padding(.horizontal, Theme.Space.xl).padding(.bottom, Theme.Space.l)
        }
        .overlay { if dropping { DropHint() } }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            if !files.isEmpty { chat.composer.attach(files) }
            return !files.isEmpty
        } isTargeted: { dropping = $0 }
        .quickLookPreview($state.preview)
        .task { await chat.load() }
        .navigationTitle(chat.title).navigationSubtitle(core.library.project(chat.conversation.project)?.name ?? "")
        .toolbar { toolbar }
        .inspector(isPresented: Binding { chat.isMission && core.inspectorOpen } set: { if chat.isMission { core.inspectorOpen = $0 } }) {
            MissionInspector(chat: chat, state: state).inspectorColumnWidth(min: 260, ideal: Theme.Width.inspector, max: 380)
        }
        .alert(L("Cambiar nombre"), isPresented: $renaming) {
            TextField(L("Nombre"), text: $name)
            Button(L("Cambiar")) { core.library.rename(chat.id, to: name) }
            Button(L("Cancelar"), role: .cancel) {}
        }
    }
    private var approvals: [TranscriptRow] {
        core.approvals.pending(in: chat.id).map { TranscriptRow(id: .init(message: $0.id, part: .approval), turn: chat.rows.last?.turn ?? $0.id, content: .approval($0)) }
    }
    private var toBottom: some View {
        Button { chat.scrollRequest = .bottom } label: { Image(systemName: "arrow.down").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink).frame(width: 32, height: 32).contentShape(.circle) }
            .buttonStyle(.plain).floating(radius: 16).padding(.bottom, Theme.Space.m).help(L("Ir al final")).accessibilityLabel(L("Ir al final"))
    }
    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if let conversation = core.library.conversation(chat.id) {
                Menu { ConversationMenu(conversation: conversation) { name = conversation.title; renaming = true } } label: { Label(L("Más acciones"), systemImage: "ellipsis") }
                    .menuIndicator(.hidden).help(L("Más acciones"))
            } else if chat.conversation.archived {
                // Found with the search: here is where the person wants it back.
                Button(L("Recuperar")) { core.undo(.archive(chat.id)) }.help(L("Sacarla del archivo"))
            }
            if chat.isMission {
                Button { core.toggleInspector() } label: { Label(L("Plan de la misión"), systemImage: "sidebar.right") }.help(L("Mostrar u ocultar el inspector"))
            }
        }
    }
}

/// A new conversation: what it is for and three ways to begin. A starter fills the message; sending is always the person's choice.
private struct ChatWelcome: View {
    @Environment(AppCore.self) private var core
    var chat: ChatModel
    private struct Starter: Identifiable { var id: String { title }; var symbol: String, title: String, detail: String, prompt: String }
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            Spacer()
            Text(chat.isMission ? L("¿Qué quieres que haga el equipo?") : L("¿Por dónde empezamos?")).font(Theme.title).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
            VStack(spacing: Theme.Space.xs) {
                ForEach(starters) { starter in
                    Button { chat.composer.replaceText(starter.prompt); core.focusComposer() } label: {
                        HStack(spacing: Theme.Space.m) {
                            Image(systemName: starter.symbol).font(.system(size: 15)).foregroundStyle(Theme.inkSoft).frame(width: 22)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(starter.title).font(Theme.body.weight(.medium)).foregroundStyle(Theme.ink)
                                Text(starter.detail).font(Theme.body).foregroundStyle(Theme.inkSoft).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, Theme.Space.m).frame(height: 52).row()
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, -Theme.Space.m)
        }
        .readingColumn().padding(.horizontal, Theme.Space.xl).padding(.bottom, Theme.Space.xl)
    }
    private var starters: [Starter] {
        if chat.isMission {
            return [.init(symbol: "scalemass", title: L("Comparar opciones"), detail: L("Precios, plazos y pros y contras, con fuentes"), prompt: L("Compara estas opciones y recomiéndame una, con precios y fuentes: ")),
                    .init(symbol: "doc.text.magnifyingglass", title: L("Investigar un tema"), detail: L("Un informe con lo importante y lo que no está claro"), prompt: L("Investiga y prepara un informe breve sobre ")),
                    .init(symbol: "checklist", title: L("Preparar un proyecto"), detail: L("Pasos, responsables, riesgos y presupuesto"), prompt: L("Prepara el plan completo para "))]
        }
        return [.init(symbol: "doc.text", title: L("Resumir un documento"), detail: L("Arrástralo aquí y pide lo que necesitas saber"), prompt: L("Resume el documento adjunto: lo importante, las fechas y lo que tengo que decidir.")),
                .init(symbol: "envelope", title: L("Escribir un correo"), detail: L("Con el tono y el detalle que quieras"), prompt: L("Escribe un correo a … para … Tono cercano y directo.")),
                .init(symbol: "calendar", title: L("Ordenar mi semana"), detail: L("Con tus tareas, tu calendario y tus prioridades"), prompt: L("Mira mis tareas y mi calendario y propón un plan realista para esta semana."))]
    }
}

struct DropHint: View {
    var body: some View {
        RoundedRectangle(cornerRadius: Theme.Radius.floating).fill(Theme.canvas.opacity(0.85))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.floating).strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
            .overlay { Label(L("Suelta para adjuntar"), systemImage: "paperclip").font(Theme.heading).foregroundStyle(Theme.ink) }
            .padding(Theme.Space.m).allowsHitTesting(false)
    }
}
