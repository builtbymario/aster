import SwiftUI

struct ConversationList: View {
    @Environment(PhoneModel.self) private var model

    var body: some View {
        let state = model.state, groups = state.groups
        List {
            LinkRow().listRowSeparator(.hidden).listRowBackground(Color.clear)
            if !state.approvals.isEmpty || !groups.waiting.isEmpty {
                section(L("Necesita tu respuesta")) {
                    ForEach(state.approvals) { approval in
                        Button { model.sheet = .approval(approval.id) } label: { ApprovalRow(approval: approval, conversation: state.mission(approval.missionID)?.title) }.listRowBackground(Color.clear)
                    }
                    ForEach(groups.waiting, content: link)
                }
            }
            if !groups.running.isEmpty { section(L("En marcha")) { ForEach(groups.running, content: link) } }
            if !groups.recent.isEmpty { section(L("Recientes")) { ForEach(groups.recent, content: link) } }
        }
        .listStyle(.plain).scrollContentBackground(.hidden).background(Theme.canvas)
        .overlay { if state.snapshot?.missions.isEmpty == true, state.approvals.isEmpty { empty } }
        .navigationTitle(model.pairing?.name ?? "")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { Button(L("Ajustes"), systemImage: "gearshape") { model.sheet = .settings } }
            ToolbarItem(placement: .topBarTrailing) { Button(L("Nueva conversación"), systemImage: "square.and.pencil") { model.path.append(.draft) } }
        }
    }
    private var empty: some View {
        ContentUnavailableView {
            Label { Text(L("Aún no hay conversaciones")) } icon: { AsterMark().fill(Theme.inkSoft).frame(width: 40, height: 40) }
        } description: { Text(L("Lo que hables con Aster aquí o en el Mac aparecerá en esta lista.")) } actions: {
            Button(L("Escribir a Aster")) { model.path.append(.draft) }
        }
    }
    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        Section { content() } header: { Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.inkSoft).textCase(nil) }
    }
    private func link(_ mission: RemoteMission) -> some View {
        NavigationLink(value: Route.conversation(mission.id)) { MissionRow(mission: mission) }.listRowBackground(Color.clear)
    }
}

private struct ApprovalRow: View {
    var approval: RemoteApproval
    var conversation: String?
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.m) {
            Image(systemName: "hand.raised").foregroundStyle(Theme.warning).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(approval.title).lineLimit(3).multilineTextAlignment(.leading)
                if let conversation { Text(conversation).font(.subheadline).foregroundStyle(Theme.inkSoft).lineLimit(1) }
            }
            Spacer(minLength: Theme.Space.s)
            Text(L("Revisar")).font(.subheadline.weight(.medium)).foregroundStyle(Theme.accent)
        }
        .padding(.vertical, Theme.Space.xs).contentShape(.rect)
    }
}

private struct MissionRow: View {
    var mission: RemoteMission
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text(mission.title).lineLimit(2)
            HStack(spacing: Theme.Space.xs + 2) {
                switch mission.progress {
                case .running: ProgressView().controlSize(.mini); Text(L("Trabajando"))
                case .waiting: Image(systemName: "hand.raised").foregroundStyle(Theme.warning); Text(mission.activity.isEmpty ? L("Te espera") : mission.activity)
                case .failed: Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.danger); Text(L("No terminó")); Text(verbatim: "·"); time
                case .stopped: Image(systemName: "stop.circle"); Text(L("Parada")); Text(verbatim: "·"); time
                case .ready: time
                }
            }
            .font(.subheadline).foregroundStyle(Theme.inkSoft).lineLimit(2)
        }
        .padding(.vertical, Theme.Space.xs).accessibilityElement(children: .combine)
    }
    private var time: some View { Text(mission.updated, format: .relative(presentation: .named)) }
}

/// Where the connection stands, in words, with what to do when it is not working.
struct LinkRow: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dynamicTypeSize) private var size
    var body: some View {
        let link = model.state.link
        // With very large text the button goes below, so the advice keeps the whole width.
        let row = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Space.m)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Theme.Space.s))
        row {
            words(link)
            if !size.isAccessibilitySize { Spacer(minLength: Theme.Space.s) }
            if [.retrying, .silent, .waiting].contains(link) { Button(L("Reintentar")) { model.reconnect() }.buttonStyle(.borderless).fontWeight(.medium) }
        }
        .font(.subheadline).accessibilityElement(children: .combine)
        .onChange(of: link) { AccessibilityNotification.Announcement(link.title).post() }
    }
    private func words(_ link: PhoneState.Link) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
            if link == .connecting { ProgressView().controlSize(.mini) } else { Image(systemName: link.symbol).font(link == .online ? .caption2 : .subheadline).foregroundStyle(link == .online ? Theme.positive : Theme.warning).accessibilityHidden(true) }
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(link.title).foregroundStyle(link == .online || link == .connecting ? Theme.inkSoft : Theme.ink)
                if let advice = link.advice { Text(advice).foregroundStyle(Theme.inkSoft).fixedSize(horizontal: false, vertical: true) }
            }
        }
    }
}

extension PhoneState.Link {
    var title: String {
        switch self {
        case .offline: L("Este iPhone no tiene internet")
        case .connecting: L("Conectando…")
        case .waiting: L("Tu Mac no está conectado")
        case .retrying: L("Sin conexión. Reintentando…")
        case .silent: L("Tu Mac no responde")
        case .online: L("Conectado")
        }
    }
    var advice: String? {
        switch self {
        case .offline: L("Se conectará solo cuando vuelva la red.")
        case .waiting: L("Enciéndelo y abre Aster. Si lo desconectaste allí, desenlaza este iPhone en Ajustes y escanea el código nuevo.")
        case .retrying: L("No se llega al punto de encuentro.")
        case .silent: L("Comprueba que Aster esté abierto y al día, y que los dos tengan la hora correcta.")
        case .connecting, .online: nil
        }
    }
    var symbol: String {
        switch self {
        case .offline: "wifi.slash"
        case .waiting: "desktopcomputer.trianglebadge.exclamationmark"
        case .retrying: "arrow.triangle.2.circlepath"
        case .silent: "exclamationmark.triangle"
        case .connecting, .online: "circle.fill"
        }
    }
}
