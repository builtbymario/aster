import SwiftUI

struct ConversationScreen: View {
    var route: Route
    @Environment(PhoneModel.self) private var model
    @FocusState private var isWriting: Bool

    /// A conversation started here gets its name when the Mac creates it.
    private var id: UUID? { if case .conversation(let id) = route { id } else { model.state.open } }

    var body: some View {
        let state = model.state, id = id, mission = state.mission(id), conversation = id.flatMap { state.conversations[$0] }
        let pending = state.messages(to: id), isBusy = mission?.progress == .running || mission?.progress == .waiting
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.xl) {
                ForEach(conversation?.messages ?? []) { MessageView(message: $0).equatable() }
                ForEach(pending) { OutgoingView(message: $0) }
                if mission?.progress == .running {
                    HStack(spacing: Theme.Space.s) { ProgressView().controlSize(.small); Text(L("Trabajando")).font(.subheadline).foregroundStyle(Theme.inkSoft) }.accessibilityElement(children: .combine)
                } else if let error = conversation?.error { Label(error, systemImage: "exclamationmark.triangle").font(.subheadline).foregroundStyle(Theme.danger) }
            }
            .frame(maxWidth: 720).padding(Theme.Space.l).frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.bottom, for: .initialOffset).defaultScrollAnchor(.bottom, for: .sizeChanges).defaultScrollAnchor(.top, for: .alignment)
        .scrollDismissesKeyboard(.interactively).background(Theme.canvas)
        .overlay { placeholder(isNew: id == nil && pending.isEmpty, isMissing: id != nil && conversation == nil && pending.isEmpty) }
        .safeAreaInset(edge: .top, spacing: 0) {
            if state.link != .online { LinkRow().padding(.horizontal, Theme.Space.l).padding(.vertical, Theme.Space.m).background(Theme.raised).overlay(alignment: .bottom) { Theme.line.frame(height: 1) } }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: Theme.Space.s) {
                ForEach(state.approvals(in: id)) { question($0) }
                Composer(conversation: id, isBusy: isBusy, isWriting: $isWriting)
            }
            .frame(maxWidth: 720).padding(.horizontal, Theme.Space.l).padding(.vertical, Theme.Space.s).frame(maxWidth: .infinity).background(Theme.canvas)
        }
        .navigationTitle(mission?.title ?? L("Nueva conversación")).navigationBarTitleDisplayMode(.inline)
        .onAppear { model.show(id); if route == .draft { isWriting = true } }
        .onDisappear { model.hide(id) }
        .onChange(of: mission?.progress) { old, new in if old == .running, new == .ready { AccessibilityNotification.Announcement(L("Aster ha terminado")).post() } }
    }

    @ViewBuilder private func placeholder(isNew: Bool, isMissing: Bool) -> some View {
        if isNew {
            ContentUnavailableView { Label { Text(L("¿Qué necesitas?")) } icon: { AsterMark().fill(Theme.inkSoft).frame(width: 40, height: 40) } } description: { Text(L("Aster trabaja en tu Mac. Puedes cerrar el iPhone mientras tanto.")) }
        } else if isMissing {
            if model.state.link == .online || model.state.link == .connecting { ProgressView() } else { Text(L("Se verá cuando tu Mac se conecte.")).foregroundStyle(Theme.inkSoft) }
        }
    }
    private func question(_ approval: RemoteApproval) -> some View {
        Button { isWriting = false; model.sheet = .approval(approval.id) } label: {
            HStack(spacing: Theme.Space.m) {
                Image(systemName: "hand.raised").foregroundStyle(Theme.warning).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Necesita tu respuesta")).font(.footnote).foregroundStyle(Theme.inkSoft)
                    Text(approval.title).font(.subheadline).lineLimit(2).multilineTextAlignment(.leading)
                }
                Spacer(minLength: Theme.Space.s)
                Text(L("Revisar")).font(.subheadline.weight(.medium)).foregroundStyle(Theme.accent)
            }
            .padding(Theme.Space.m).background(Theme.raised, in: .rect(cornerRadius: Theme.Radius.floating))
            .overlay { RoundedRectangle(cornerRadius: Theme.Radius.floating).strokeBorder(Theme.line) }
        }
        .buttonStyle(.plain)
    }
}

/// Equal messages are not laid out again when the Mac sends the conversation.
private struct MessageView: View, Equatable {
    var message: RemoteMessage
    nonisolated static func == (a: Self, b: Self) -> Bool { a.message == b.message }
    var body: some View {
        Group {
            if message.isMine { Bubble(text: message.text) } else { MarkdownView(message.text).textSelection(.enabled) }
        }
        .contextMenu { Button(L("Copiar"), systemImage: "doc.on.doc") { UIPasteboard.general.string = message.text } }
        .accessibilityElement(children: .contain).accessibilityLabel(message.isMine ? L("Tú") : L("Aster"))
    }
}

private struct Bubble: View {
    var text: String
    var body: some View {
        Text(text).textSelection(.enabled).padding(.horizontal, Theme.Space.l).padding(.vertical, Theme.Space.m)
            .background(Theme.raised, in: .rect(cornerRadius: Theme.Radius.floating)).padding(.leading, Theme.Space.xxl).frame(maxWidth: .infinity, alignment: .trailing)
    }
}

private struct OutgoingView: View {
    var message: Outgoing
    @Environment(PhoneModel.self) private var model
    var body: some View {
        VStack(alignment: .trailing, spacing: Theme.Space.s) {
            Bubble(text: message.command.text ?? "")
            Group {
                switch message.stage {
                case .sending: Text(L("Enviando…")).foregroundStyle(Theme.inkSoft)
                case .accepted: Text(L("Recibido en el Mac")).foregroundStyle(Theme.inkSoft)
                case .failed(let reason):
                    Label(reason, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.danger).multilineTextAlignment(.trailing)
                    HStack(spacing: Theme.Space.xl) {
                        Button(L("Descartar")) { model.discard(message) }
                        Button(L("Enviar otra vez")) { model.retry(message) }.disabled(!model.canSend)
                    }
                    .frame(minHeight: 44)
                }
            }
            .font(.footnote)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

private struct Composer: View {
    var conversation: UUID?
    var isBusy: Bool
    var isWriting: FocusState<Bool>.Binding
    @Environment(PhoneModel.self) private var model

    var body: some View {
        let text = Binding { model.drafts[conversation] ?? "" } set: { model.drafts[conversation] = $0 }
        let isEmpty = text.wrappedValue.allSatisfy(\.isWhitespace), isReady = model.state.snapshot?.connectionReady != false
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            if !isReady { Label(L("Conecta un modelo en el Mac para que Aster pueda contestar."), systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(Theme.warning) }
            HStack(alignment: .bottom, spacing: Theme.Space.s) {
                TextField(L("Escribe a Aster"), text: text, axis: .vertical).lineLimit(1...6).focused(isWriting).padding(.vertical, Theme.Space.m)
                // While it works and nothing is written, the only thing to do is stop it.
                if isBusy, isEmpty, let conversation {
                    round("stop.fill", L("Parar"), isOn: model.canSend && !model.state.isStopping(conversation)) { model.stop(conversation) }
                } else {
                    round("arrow.up", L("Enviar"), isOn: model.canSend && isReady && !isEmpty) { model.send(text.wrappedValue, to: conversation) }
                }
            }
            .padding(.leading, Theme.Space.l).padding(.trailing, 2)
            .background(Theme.raised, in: .rect(cornerRadius: 24)).overlay { RoundedRectangle(cornerRadius: 24).strokeBorder(Theme.line) }
        }
    }
    private func round(_ symbol: String, _ label: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.canvas).frame(width: 34, height: 34)
                .background(Theme.ink.opacity(isOn ? 1 : 0.25), in: .circle).frame(width: 44, height: 46).contentShape(.rect)
        }
        .buttonStyle(.plain).disabled(!isOn).accessibilityLabel(label)
    }
}
