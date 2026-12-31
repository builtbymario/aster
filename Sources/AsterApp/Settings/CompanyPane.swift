import AsterKit
import AsterPolicy
import SwiftUI

struct CompanyPane: View {
    @Environment(AppCore.self) private var core
    var changed: () async -> Void
    @State private var state: CompanyState?
    @State private var loaded = false
    @State private var hub = ""
    @State private var code = ""
    @State private var busy = false
    @State private var leaving = false
    @State private var problem: String?

    var body: some View {
        PaneForm(problem: problem) { if let state { member(state) } else if loaded { form } }
            .task { await load() }
            .confirmationDialog(LF("¿Salir de %@?", state?.policy.managerName ?? ""), isPresented: $leaving) {
                Button(L("Salir"), role: .destructive) { perform { try await $0.leave() } }
            } message: { Text(L("Dejas de usar sus modelos y conectores. Tus conversaciones se quedan en este Mac.")) }
    }
    @ViewBuilder private func member(_ state: CompanyState) -> some View {
        Section {
            HStack(spacing: Theme.Space.m) {
                Image(systemName: "building.2").foregroundStyle(Theme.inkSoft).frame(width: 20).accessibilityHidden(true)
                Explained(state.policy.managerName, [state.person, state.team].filter { !$0.isEmpty }.joined(separator: " · "))
                Spacer()
                if state.hub != nil { Button(L("Actualizar")) { perform { try await $0.refresh() } }.buttonStyle(.secondary).disabled(busy) }
            }
            if let hub = state.hub { LabeledContent("Hub") { Text(verbatim: hub.host() ?? hub.absoluteString).foregroundStyle(Theme.inkSoft).textSelection(.enabled) } } else { Text(L("Lo gestiona el perfil instalado en este Mac.")).foregroundStyle(Theme.inkSoft) }
            if let checked = state.checked { LabeledContent(L("Última comprobación"), value: Format.ago(checked)) }
        }
        Section(L("Lo que decide tu empresa")) {
            let rules = state.policy.sentences
            if rules.isEmpty { Text(L("Nada por ahora.")).foregroundStyle(Theme.inkSoft) }
            ForEach(rules, id: \.self) { rule in Label { Text(rule).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "lock").foregroundStyle(Theme.inkSoft) } }
        }
        Section {
            LabeledContent { if state.hub != nil { Button(L("Salir…")) { leaving = true }.buttonStyle(.destructive).disabled(busy) } } label: { Explained(L("Lo que ve tu empresa"), L("Cuánto usas, qué modelos y el registro de acciones. Nunca tus conversaciones.")) }
        }
    }
    @ViewBuilder private var form: some View {
        Section {
            TextField(L("Dirección del Hub"), text: $hub, prompt: Text(verbatim: "https://aster.empresa.com")).autocorrectionDisabled()
            TextField(L("Código"), text: $code, prompt: Text(L("El que te dio tu empresa"))).autocorrectionDisabled().onSubmit(enroll)
            HStack(spacing: Theme.Space.s) {
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button(L("Entrar con la cuenta de empresa")) { join { try await $0.signIn(hub: $1) } }.buttonStyle(.secondary).disabled(hub.isEmpty || busy)
                Button(L("Unirme"), action: enroll).buttonStyle(.primary).disabled(hub.isEmpty || code.isEmpty || busy)
            }
        } header: {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(L("Usar Aster con tu empresa")).font(Theme.heading).foregroundStyle(Theme.ink)
                Text(L("Te da los modelos y conectores que ha aprobado, y aplica sus normas en este Mac.")).font(Theme.body).foregroundStyle(Theme.inkSoft)
            }
            .padding(.bottom, Theme.Space.s)
        }
    }
    private func load() async { state = await core.panels.company.state(); loaded = true }
    private func enroll() { guard !hub.isEmpty, !code.isEmpty, !busy else { return }; join { [code] in try await $0.enroll(hub: $1, code: code) } }
    private func join(_ work: @escaping @MainActor (any CompanyManaging, URL) async throws -> Void) {
        guard let address = HubAddress.url(hub) else { problem = L("Esa dirección no es válida. Copia la que te dio tu empresa, con https://."); return }
        perform { try await work($0, address) }
    }
    private func perform(_ work: @escaping @MainActor (any CompanyManaging) async throws -> Void) {
        busy = true; problem = nil
        Task { do { try await work(core.panels.company) } catch { problem = error.localizedDescription }; busy = false; await load(); await changed() }
    }
}

nonisolated extension ManagedPolicy {
    /// Each decision as a sentence the person understands.
    var sentences: [String] {
        var all: [String] = []
        if localOnly == true { all.append(L("Solo se usan modelos que corren en este Mac o en la empresa.")) }
        if let names = allowedProviders { all.append(LF("Proveedores permitidos: %@.", PanelFormat.list(names))) }
        if let names = allowedModels { all.append(LF("Modelos permitidos: %@.", PanelFormat.list(names))) }
        if let names = blockedModels, !names.isEmpty { all.append(LF("Modelos bloqueados: %@.", PanelFormat.list(names))) }
        if allowPersonalKeys == false { all.append(L("No se usan claves personales.")) }
        if allowPlans == false { all.append(L("No se usan planes personales.")) }
        if let limit = monthlyBudgetUSD { all.append(LF("El gasto máximo es de %@ al mes.", Format.money(limit))) }
        if redactPersonalData == true { all.append(L("Los datos personales se ocultan antes de enviarse a la nube.")) }
        if let days = retentionDays { all.append(LF("Las conversaciones se guardan %@ días.", "\(days)")) }
        if allowLumi == false { all.append(L("Lumi está apagada.")) }
        if let level = maximumAutonomy { all.append(LF("Lumi puede llegar como mucho a «%@».", level.title)) }
        if alwaysAskForWrites == true { all.append(L("Aster pregunta siempre antes de cambiar algo fuera.")) }
        if allowMacControl == false { all.append(L("Estela está apagada.")) }
        if let apps = allowedApps { all.append(LF("Estela solo usa %@ apps aprobadas.", "\(apps.count)")) }
        if let apps = blockedApps, !apps.isEmpty { all.append(apps.count == 1 ? L("Estela no puede usar 1 app.") : LF("Estela no puede usar %@ apps.", "\(apps.count)")) }
        if allowedWebHosts != nil { all.append(L("Solo se leen las webs aprobadas.")) } else if let hosts = blockedWebHosts, !hosts.isEmpty { all.append(LF("Webs bloqueadas: %@.", PanelFormat.list(hosts))) }
        if allowMCPServers == false { all.append(L("No se añaden conectores.")) } else if let names = allowedMCPServers { all.append(LF("Conectores permitidos: %@.", PanelFormat.list(names))) }
        if allowRemote == false { all.append(L("Aster no se usa desde el iPhone.")) }
        return all
    }
}
