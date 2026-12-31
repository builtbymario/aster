import AsterKit
import SwiftUI

/// Everything in a conversation except the text of the answers, which `AnswerTextView` draws.
struct TranscriptRowView: View {
    var row: TranscriptRow
    var chat: ChatModel
    var state: TranscriptState
    var body: some View {
        switch row.content {
        case .user(let text, let files, _, let waiting): QuestionRow(row: row, text: text, files: files, waiting: waiting, chat: chat, state: state)
        case .reasoning(let text, let live): ReasoningRow(key: "r\(row.id.message)", text: text, live: live, chat: chat, state: state)
        case .answer: EmptyView()
        case .tools(let lines): ToolsRow(key: "t\(row.id.message)", lines: lines, state: state)
        case .media(let files): FileStrip(files: files, message: row.id.message, chat: chat, state: state)
        case .sources(let sources): SourcesRow(sources: sources)
        case .footer(let footer): FooterRow(row: row, footer: footer, chat: chat, state: state)
        case .approval(let request): ApprovalCard(request: request)
        case .failure(let failure): FailureRow(failure: failure, chat: chat)
        case .activity(let text): ActivityRow(text: text)
        }
    }
}

/// What the person wrote, on the right.
private struct QuestionRow: View {
    var row: TranscriptRow, text: String, files: [TranscriptRow.File], waiting: Bool
    var chat: ChatModel
    var state: TranscriptState
    private var isLong: Bool { text.count > 900 || text.count { $0 == "\n" } > 12 }
    var body: some View {
        let key = "q\(row.id.message)", open = state.expanded.contains(key)
        VStack(alignment: .trailing, spacing: Theme.Space.s) {
            if !files.isEmpty { FileStrip(files: files, message: row.id.message, chat: chat, state: state, trailing: true) }
            if !text.isEmpty {
                HStack(alignment: .bottom, spacing: Theme.Space.xs) {
                    Spacer(minLength: Theme.Space.xxl)
                    HStack(spacing: 0) {
                        IconButton(L("Copiar"), symbol: "doc.on.doc", size: 24) { Clipboard.copy(text) }
                        IconButton(L("Corregir y volver a enviar"), symbol: "pencil", size: 24) { chat.edit(row.id.message) }.disabled(chat.isRunning)
                    }
                    .opacity(state.hoveredTurn == row.turn ? 1 : 0)
                    VStack(alignment: .leading, spacing: Theme.Space.s) {
                        Text(text).font(Theme.reading).foregroundStyle(Theme.ink).lineSpacing(3).textSelection(.enabled)
                            .lineLimit(isLong && !open ? 10 : nil)
                        if isLong { Button(open ? L("Mostrar menos") : L("Mostrar todo")) { state.toggle(key) }.buttonStyle(.link).font(Theme.caption) }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Theme.raised, in: .rect(cornerRadius: Theme.Radius.floating))
                }
            }
            if waiting { StatusLabel(L("Lo leerá en cuanto acabe este paso"), symbol: "clock") }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityElement(children: .contain).accessibilityLabel(L("Tu mensaje"))
    }
}

/// A quiet line that opens what is behind it.
private struct DisclosureLine<Icon: View>: View {
    var title: String
    var detail: String?
    var open: Bool
    var toggle: () -> Void
    @ViewBuilder var icon: Icon
    @State private var hovering = false
    var body: some View {
        Button(action: toggle) {
            HStack(spacing: Theme.Space.s) {
                icon.frame(width: 16)
                Text(title).lineLimit(1).truncationMode(.middle)
                if let detail { Text(detail).foregroundStyle(Theme.inkFaint).monospacedDigit().layoutPriority(1) }
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.inkFaint)
                    .rotationEffect(.degrees(open ? 90 : 0)).opacity(hovering || open ? 1 : 0.55)
                Spacer(minLength: 0)
            }
            .font(Theme.body).foregroundStyle(hovering ? Theme.ink : Theme.inkSoft).frame(minHeight: 24).contentShape(.rect)
        }
        .buttonStyle(.plain).onHover { hovering = $0 }
        .accessibilityLabel([title, detail].compactMap(\.self).joined(separator: ", ")).accessibilityHint(open ? L("Ocultar los detalles") : L("Mostrar los detalles"))
    }
}

private struct ReasoningRow: View {
    var key: String, text: String, live: Bool
    var chat: ChatModel
    var state: TranscriptState
    var body: some View {
        let open = state.expanded.contains(key)
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            DisclosureLine(title: live ? L("Pensando…") : L("Razonamiento"), open: open, toggle: { state.toggle(key) }) {
                if live { ProgressView().controlSize(.mini) } else { Image(systemName: "sparkle.magnifyingglass").imageScale(.small) }
            }
            if open {
                Text(live ? chat.live.reasoning : text).font(Theme.body).foregroundStyle(Theme.inkSoft).lineSpacing(3).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).modifier(Indented())
            }
        }
    }
}
/// Hangs content from the icon of the line above it.
private struct Indented: ViewModifier {
    func body(content: Content) -> some View { content.padding(.leading, Theme.Space.l).overlay(alignment: .leading) { Rectangle().fill(Theme.line).frame(width: 1) }.padding(.leading, 7.5) }
}

/// «Leer ventas.xlsx y 2 pasos más · 1,2 s», which opens each step and what it returned.
private struct ToolsRow: View {
    var key: String, lines: [TranscriptRow.ToolLine]
    var state: TranscriptState
    var body: some View {
        let group = ToolGroup(lines), open = state.expanded.contains(key)
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            DisclosureLine(title: group.title, detail: group.milliseconds.map { Format.duration(milliseconds: $0) }, open: open, toggle: { state.toggle(key) }) {
                if group.isRunning { ProgressView().controlSize(.mini) } else { StatusIcon(status: group.failures > 0 ? .failed : .completed) }
            }
            if open {
                VStack(alignment: .leading, spacing: 0) { ForEach(lines) { ToolStep(line: $0, state: state) } }.modifier(Indented())
            }
        }
    }
}
private struct ToolStep: View {
    var line: TranscriptRow.ToolLine
    var state: TranscriptState
    var body: some View {
        let key = "s" + line.id, open = state.expanded.contains(key), hasOutput = !line.output.isEmpty
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            DisclosureLine(title: line.summary.map { line.title + " · " + $0 } ?? line.title, detail: line.milliseconds.map { Format.duration(milliseconds: $0) }, open: open, toggle: { if hasOutput { state.toggle(key) } }) { StatusIcon(status: line.status) }
            if open {
                ScrollView {
                    Text(line.output).font(Theme.code).foregroundStyle(Theme.inkSoft).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(Theme.Space.m)
                }
                .frame(maxHeight: 200).fixedSize(horizontal: false, vertical: true)
                .background(Theme.raised, in: .rect(cornerRadius: Theme.Radius.card)).padding(.bottom, Theme.Space.s)
            }
        }
    }
}
/// The state of a step, with its word for whoever cannot see the icon.
struct StatusIcon: View {
    var status: RunStatus
    var body: some View {
        Group {
            switch status {
            case .running: ProgressView().controlSize(.mini)
            case .completed: Image(systemName: "checkmark").foregroundStyle(Theme.inkSoft)
            case .failed: Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.warning)
            case .waitingForUser: Image(systemName: "hand.raised").foregroundStyle(Theme.accent)
            case .stopped: Image(systemName: "stop.circle").foregroundStyle(Theme.inkSoft)
            case .idle: Image(systemName: "circle.dotted").foregroundStyle(Theme.inkFaint)
            }
        }
        .imageScale(.small).accessibilityLabel(status.name)
    }
}
nonisolated extension RunStatus {
    var name: String {
        switch self {
        case .idle: L("Pendiente"); case .running: L("En marcha"); case .waitingForUser: L("Te necesita")
        case .completed: L("Hecho"); case .failed: L("Con error"); case .stopped: L("Parado")
        }
    }
}

private struct SourcesRow: View {
    @Environment(AppCore.self) private var core
    var sources: [Citation]
    var body: some View {
        Flow(spacing: Theme.Space.s) {
            ForEach(Array(sources.enumerated()), id: \.offset) { _, source in
                Button { open(source) } label: { Chip(source.title.isEmpty ? source.url : source.title, symbol: isFile(source) ? "doc" : "globe").frame(maxWidth: 240, alignment: .leading) }
                    .buttonStyle(.plain).help(source.url).accessibilityLabel(LF("Fuente: %@", source.title))
            }
        }
    }
    private func isFile(_ source: Citation) -> Bool { source.url.hasPrefix("file:") }
    /// A web page opens in the browser and a place of Aster, here. A file is only pointed at: opening it could run something.
    private func open(_ source: Citation) {
        if let url = SafeLink.url(source.url) { NSWorkspace.shared.open(url) }
        else if let url = URL(string: source.url), url.scheme == "aster" { core.open(url) }
        else if let url = URL(string: source.url), url.isFileURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
}

private struct FooterRow: View {
    var row: TranscriptRow, footer: TranscriptRow.Footer
    var chat: ChatModel
    var state: TranscriptState
    @Environment(AppCore.self) private var core
    @State private var copied = false
    var body: some View {
        HStack(spacing: 0) {
            IconButton(copied ? L("Copiado") : L("Copiar respuesta"), symbol: copied ? "checkmark" : "doc.on.doc", size: 26) {
                Clipboard.copy(chat.answer(turn: row.turn)); copied = true
                Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
            }
            if footer.last { IconButton(L("Responder de nuevo"), symbol: "arrow.clockwise", size: 26) { chat.retry() }.disabled(chat.isRunning) }
            IconButton(L("Seguir en una conversación nueva desde aquí"), symbol: "arrow.triangle.branch", size: 26) { chat.branch(turn: row.turn) }
            Text([footer.model.map(core.models.name), Format.ago(footer.date)].compactMap(\.self).joined(separator: " · "))
                .font(Theme.caption).foregroundStyle(Theme.inkSoft).lineLimit(1).padding(.leading, Theme.Space.s).help(footer.date.formatted(date: .long, time: .shortened))
            Spacer(minLength: 0)
        }
        // Lines up the first icon with the text above.
        .padding(.leading, -6)
        .opacity(footer.last || state.hoveredTurn == row.turn ? 1 : 0)
    }
}

/// What Aster wants to do, exactly, and the three answers.
struct ApprovalCard: View {
    @Environment(AppCore.self) private var core
    var request: ApprovalRequest
    /// Outside its conversation the card offers a way to go there.
    var showsPlace = false
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                Image(systemName: "hand.raised").foregroundStyle(Theme.accent).accessibilityHidden(true)
                Text(request.title).font(Theme.heading).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
            }
            if !request.detail.isEmpty {
                ScrollView {
                    Text(request.detail).font(Theme.body).foregroundStyle(Theme.ink).lineSpacing(2).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(Theme.Space.m)
                }
                .frame(maxHeight: showsPlace ? 110 : 220).fixedSize(horizontal: false, vertical: true)
                .background(Theme.canvas, in: .rect(cornerRadius: Theme.Radius.control)).overlay(RoundedRectangle(cornerRadius: Theme.Radius.control).strokeBorder(Theme.line))
            }
            if !request.reason.isEmpty { Text(request.reason).font(Theme.caption).foregroundStyle(Theme.inkSoft) }
            HStack(spacing: Theme.Space.s) {
                Button(L("Permitir una vez")) { core.approvals.decide(request.id, .allowOnce) }.buttonStyle(.primary)
                if request.canRemember { Button(L("Permitir siempre")) { core.approvals.decide(request.id, .allowAlways) }.buttonStyle(.secondary) }
                Button(L("No")) { core.approvals.decide(request.id, .deny) }.buttonStyle(.secondary)
                Spacer(minLength: 0)
                if showsPlace, let id = request.conversation { Button(L("Ver la conversación")) { core.destination = .conversation(id) }.buttonStyle(.link) }
            }
        }
        .card().overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(Theme.line))
        .accessibilityElement(children: .contain).accessibilityLabel(LF("Permiso: %@", request.title))
    }
}

private struct FailureRow: View {
    var failure: TurnFailure
    var chat: ChatModel
    @Environment(AppCore.self) private var core
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.m) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.warning).accessibilityHidden(true)
            Text(failure.message).font(Theme.body).foregroundStyle(Theme.ink).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            switch failure.remedy {
            case .retry: EmptyView()
            case .connections: Button(L("Abrir conexiones")) { core.openSettings(.models) }.buttonStyle(.secondary)
            case .model: Button(L("Elegir otro modelo")) { chat.composer.pickerOpen = true }.buttonStyle(.secondary)
            case .usage: Button(L("Ver el uso")) { core.destination = .activity }.buttonStyle(.secondary)
            }
            Button(L("Reintentar")) { chat.resume() }.buttonStyle(.secondary)
        }
        .card(padding: Theme.Space.m)
    }
}
private struct ActivityRow: View {
    var text: String
    var body: some View {
        HStack(spacing: Theme.Space.s) { ProgressView().controlSize(.mini).frame(width: 16); Text(text).font(Theme.body).foregroundStyle(Theme.inkSoft) }
            .frame(minHeight: 24).accessibilityElement(children: .combine).accessibilityAddTraits(.updatesFrequently)
    }
}

enum Clipboard {
    static func copy(_ text: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) }
}
