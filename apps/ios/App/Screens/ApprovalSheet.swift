import SwiftUI

/// One question, with everything needed to decide. Permanent permissions are only given on the Mac.
struct ApprovalSheet: View {
    var id: UUID
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage(Owner.key) private var confirmsOwner = true
    @State private var isAnswered = false

    var body: some View {
        let state = model.state, approval = state.approval(id)
        NavigationStack {
            Group {
                if let approval { card(approval) } else if state.snapshot == nil { ProgressView() } else if !isAnswered {
                    ContentUnavailableView(L("Ya no hace falta"), systemImage: "checkmark.circle", description: Text(L("Se ha contestado en el Mac o Aster ha parado.")))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.canvas)
            .navigationTitle(L("Necesita tu respuesta")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L("Cerrar")) { dismiss() } } }
        }
        .foregroundStyle(Theme.ink)
        .onChange(of: approval == nil) { if approval == nil, isAnswered { dismiss() } }
        .onChange(of: model.notice) { if model.notice != nil { isAnswered = false } }
        .alert(L("No se ha podido hacer"), isPresented: Binding { model.notice != nil } set: { if !$0 { model.notice = nil } }) {
            Button(L("Entendido")) { model.notice = nil }
        } message: { Text(model.notice ?? "") }
    }

    private func card(_ approval: RemoteApproval) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text(approval.title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    if let mission = model.state.mission(approval.missionID) { Text(mission.title).font(.subheadline).foregroundStyle(Theme.inkSoft) }
                }
                if approval.irreversible { Label(L("No se puede deshacer."), systemImage: "exclamationmark.triangle").font(.subheadline.weight(.medium)).foregroundStyle(Theme.danger) }
                if !approval.detail.isEmpty { part(L("Qué hará"), approval.detail) }
                if !approval.reason.isEmpty { part(L("Por qué pregunta"), approval.reason) }
                if !approval.canAllow { Label(L("Esta solo se puede permitir en el Mac."), systemImage: "desktopcomputer").font(.subheadline).foregroundStyle(Theme.inkSoft) }
            }
            .textSelection(.enabled).frame(maxWidth: 600, alignment: .leading).padding(Theme.Space.l).frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { actions(approval) }
    }
    private func part(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Theme.inkSoft)
            Text(verbatim: text).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(Theme.Space.l).background(Theme.raised, in: .rect(cornerRadius: Theme.Radius.card))
    }
    private func actions(_ approval: RemoteApproval) -> some View {
        let isBusy = model.state.isAnswering(approval.id)
        return VStack(spacing: Theme.Space.s) {
            if !model.canSend { Text(model.state.link.title).font(.subheadline).foregroundStyle(Theme.warning) }
            HStack(spacing: Theme.Space.m) {
                Button(L("No permitir")) { answer(approval, allow: false) }.buttonStyle(WideButton(isMain: false))
                if approval.canAllow { Button(isBusy ? L("Enviando…") : L("Permitir una vez")) { answer(approval, allow: true) }.buttonStyle(WideButton()) }
            }
            .disabled(isBusy || !model.canSend)
        }
        .frame(maxWidth: 600).padding(Theme.Space.l).frame(maxWidth: .infinity).background(Theme.canvas).overlay(alignment: .top) { Theme.line.frame(height: 1) }
    }
    private func answer(_ approval: RemoteApproval, allow: Bool) {
        Task {
            if allow, confirmsOwner, await !Owner.confirm(approval.title) { return }
            isAnswered = true
            model.answer(approval, allow: allow)
        }
    }
}
