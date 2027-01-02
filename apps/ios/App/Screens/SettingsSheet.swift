import SwiftUI

struct SettingsSheet: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage(Owner.key) private var confirmsOwner = true
    @State private var isUnpairing = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LinkRow()
                    LabeledContent(L("Mac"), value: model.pairing?.name ?? "")
                    LabeledContent(L("Punto de encuentro"), value: model.pairing?.host ?? "")
                    if let heard = model.state.lastHeard, model.state.link != .online { LabeledContent(L("Última respuesta")) { Text(heard, format: .relative(presentation: .named)) } }
                } footer: { Text(L("Tus conversaciones siguen en el Mac. Van cifradas entre los dos y este iPhone no las guarda. Con la app cerrada no hay conexión ni avisos.")) }
                Section {
                    Toggle(L("Confirmar que eres tú al permitir"), isOn: Binding { confirmsOwner && Owner.isAvailable } set: { set($0) }).disabled(!Owner.isAvailable)
                } footer: { Text(Owner.isAvailable ? L("Con Face ID, Touch ID o el código del iPhone. Para decir que no, no hace falta.") : L("Pon un código en este iPhone para usarlo.")) }
                Section {
                    Button(L("Desenlazar este iPhone"), role: .destructive) { isUnpairing = true }.foregroundStyle(Theme.danger)
                        .confirmationDialog(L("¿Desenlazar este iPhone?"), isPresented: $isUnpairing, titleVisibility: .visible) {
                            Button(L("Desenlazar"), role: .destructive) { model.unpair() }
                            Button(L("Cancelar"), role: .cancel) {}
                        } message: { Text(L("Se borra el enlace de este iPhone. Para que el código deje de valer del todo, desconéctalo también en el Mac.")) }
                } footer: { Text(verbatim: "Aster " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")) }
            }
            .scrollContentBackground(.hidden).background(Theme.canvas).tint(Theme.accent)
            .navigationTitle(L("Ajustes")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("Listo")) { dismiss() } } }
        }
        .foregroundStyle(Theme.ink)
        .alert(L("No se ha podido hacer"), isPresented: Binding { model.notice != nil } set: { if !$0 { model.notice = nil } }) {
            Button(L("Entendido")) { model.notice = nil }
        } message: { Text(model.notice ?? "") }
    }
    /// Turning it off asks too: otherwise it would protect nothing.
    private func set(_ isOn: Bool) {
        if isOn { confirmsOwner = true } else { Task { if await Owner.confirm(L("Permitir sin confirmar que eres tú")) { confirmsOwner = false } } }
    }
}
