import SwiftUI

@main struct PhoneApp: App {
    @State private var model: PhoneModel
    @Environment(\.scenePhase) private var phase

    init() {
        Localization.useBundled()
        #if DEBUG
        _model = State(initialValue: Demo.model() ?? PhoneModel())
        #else
        _model = State(initialValue: PhoneModel())
        #endif
    }
    var body: some Scene {
        WindowGroup {
            RootView().environment(model).tint(Theme.accent)
                .onChange(of: phase, initial: true) {
                    switch phase {
                    case .active: model.enter()
                    case .background: model.leave()
                    default: break
                    }
                }
        }
    }
}

struct RootView: View {
    @Environment(PhoneModel.self) private var model
    var body: some View {
        @Bindable var model = model
        Group {
            if model.pairing == nil { PairingScreen() } else {
                NavigationStack(path: $model.path) {
                    ConversationList().navigationDestination(for: Route.self) { ConversationScreen(route: $0) }
                }
                .sheet(item: $model.sheet) { sheet in
                    switch sheet {
                    case .approval(let id): ApprovalSheet(id: id)
                    case .settings: SettingsSheet()
                    }
                }
            }
        }
        .foregroundStyle(Theme.ink)
        .alert(L("No se ha podido hacer"), isPresented: Binding { model.notice != nil && model.sheet == nil } set: { if !$0 { model.notice = nil } }) {
            Button(L("Entendido")) { model.notice = nil }
        } message: { Text(model.notice ?? "") }
    }
}

extension Localization {
    /// The same table format as the Mac app: Spanish is the source and the key.
    static func useBundled() {
        guard let language = Bundle.main.preferredLocalizations.first, language != "es", let url = Bundle.main.url(forResource: language, withExtension: "json"),
              let data = try? Data(contentsOf: url), let table = try? JSONDecoder().decode([String: String].self, from: data) else { return }
        use(language: language, table: table)
    }
}
