import AsterKit
import SwiftUI

struct SettingsRoot: View {
    @Environment(AppCore.self) private var core
    @State private var managed = ManagedPolicy()

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            List(selection: Binding<SettingsPane?> { core.settingsPane } set: { if let pane = $0 { core.settingsPane = pane } }) {
                ForEach(SettingsPane.allCases, id: \.self) { Label($0.title, systemImage: $0.symbol).tag($0) }
            }
            .accessibilityLabel(L("Ajustes"))
            .sidebarColumn { EmptyView() }
            // The window of Settings ignores the column width alone.
            .frame(minWidth: 210)
            .toolbar(removing: .sidebarToggle)
            .navigationSplitViewColumnWidth(min: 210, ideal: 210, max: 210)
        } detail: {
            detail.navigationTitle(core.settingsPane.title).frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.canvas)
        }
        .frame(width: 840, height: 580)
        // Joining or leaving a company changes what is locked in the other panes.
        .task(id: core.settingsPane) { managed = await core.panels.managed() }
    }
    @ViewBuilder private var detail: some View {
        switch core.settingsPane {
        case .general: GeneralPane()
        case .models: ModelsPane(managed: managed)
        case .lumi: LumiPane(managed: managed)
        case .estela: EstelaPane(managed: managed)
        case .voice: VoicePane()
        case .privacy: PrivacyPane(managed: managed)
        case .connectors: ConnectorsPane(managed: managed)
        case .iphone: PhonePane(managed: managed)
        case .company: CompanyPane { managed = await core.panels.managed() }
        }
    }
}

extension SettingsPane {
    var title: String {
        switch self {
        case .general: L("General"); case .models: L("Modelos y planes"); case .lumi: "Lumi"; case .estela: "Estela"; case .voice: L("Voz")
        case .privacy: L("Privacidad y permisos"); case .connectors: L("Conectores"); case .iphone: "iPhone"; case .company: L("Empresa")
        }
    }
    var symbol: String {
        switch self {
        case .general: "gearshape"; case .models: "cpu"; case .lumi: "eye"; case .estela: "cursorarrow.rays"; case .voice: "mic"
        case .privacy: "hand.raised"; case .connectors: "puzzlepiece.extension"; case .iphone: "iphone"; case .company: "building.2"
        }
    }
}

extension PanelServices {
    /// What the company decides; empty when there is none.
    func managed() async -> ManagedPolicy { await company.state()?.policy ?? ManagedPolicy() }
}
