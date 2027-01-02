import AsterKit
import AsterMac
import SwiftUI

@main struct AsterApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private var launch: Launch { delegate.launch }

    var body: some Scene {
        Window("Aster", id: "main") {
            LaunchGate(launch: launch) { MainWindow(appeared: launch.windowAppeared) }
        }
        .defaultSize(width: 1080, height: 720)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands { AppMenus(launch: launch) }

        Settings { LaunchGate(launch: launch) { SettingsRoot() } }

        MenuBarExtra(isInserted: Binding { launch.core?.preferences.menuBar ?? false } set: { launch.core?.preferences.menuBar = $0 }) {
            LaunchGate(launch: launch) { MenuBarPanel() }
        } label: {
            Image(nsImage: AsterMark.menuBar(filled: launch.core?.isWorking == true))
                .accessibilityLabel(launch.core?.isWorking == true ? L("Aster, trabajando") : "Aster")
        }
        .menuBarExtraStyle(.window)
    }
}

/// Creates the core once and keeps it for as long as the app runs.
@Observable final class Launch {
    enum State { case starting, ready(AppCore), failed(String) }
    private(set) var state = State.starting
    let options: LaunchOptions
    /// Seconds from the start of the process to the first window with content.
    @ObservationIgnored private(set) var windowTime: Double?
    var core: AppCore? { if case .ready(let core) = state { return core }; return nil }

    /// Opens the main window or brings it forward. Set by the menus, where SwiftUI offers it even without windows.
    @ObservationIgnored var openMain: () -> Void = {}
    /// What the app joins to a workspace, once it is open: also after a first attempt that failed.
    @ObservationIgnored var prepare: (AppCore) -> Void = { _ in }
    @ObservationIgnored let notifier = CardNotifier()
    @ObservationIgnored private let preferences: Preferences?

    /// Chooses the language here, before the menus are built.
    init(options: LaunchOptions = LaunchOptions()) {
        self.options = options
        preferences = options.demo ? nil : Preferences()
        Languages.apply(options.language ?? preferences?.language ?? (options.demo ? "es" : nil))
    }

    func begin() async {
        Startup.mark("launched")
        do {
            let core = if let preferences { try await AppCore.live(preferences: preferences, folders: options.workspace.map { AsterFolders(root: $0) } ?? AsterFolders(), notifier: notifier) } else { await AppCore.preview() }
            core.start()
            state = .ready(core)
            prepare(core)
        } catch {
            state = .failed(error.localizedDescription)
            if options.measure { FileHandle.standardError.write(Data("launch-failed \(error.localizedDescription)\n".utf8)) }
        }
        // macOS opens no window by itself when something else launched Aster, such as a link.
        openMain()
    }
    func windowAppeared() {
        guard windowTime == nil else { return }
        windowTime = ProcessClock.sinceStart()
        Startup.mark("window shown")
        // Read by scripts/ci/mac-app.sh; there is nothing personal in it.
        if options.measure { FileHandle.standardError.write(Data("launch-to-window-ms \(Int((windowTime ?? 0) * 1000))\n".utf8)) }
    }
}

/// Shows content when the core is ready, and says what to do when it could not start.
struct LaunchGate<Content: View>: View {
    var launch: Launch
    @ViewBuilder var content: Content
    var body: some View {
        switch launch.state {
        case .starting: StartingView()
        // Dates and numbers of the system's own controls, in the language of the interface.
        case .ready(let core): content.environment(core).environment(\.locale, Format.locale)
        case .failed(let message):
            EmptyState(symbol: "exclamationmark.triangle", title: L("Aster no ha podido abrir tu espacio"), message: message, action: (L("Reintentar"), { Task { await launch.begin() } }))
                .frame(minWidth: 480, minHeight: 320).background(Theme.canvas)
        }
    }
}

/// An empty window while the workspace opens, which takes less than a blink. If it takes longer, macOS
/// is probably asking about the Keychain behind another window, and the person has to know.
private struct StartingView: View {
    @State private var isSlow = false
    var body: some View {
        ZStack {
            Theme.canvas
            if isSlow {
                VStack(spacing: Theme.Space.m) {
                    ProgressView().controlSize(.small)
                    Text(L("Abriendo tu espacio…")).font(Theme.body).foregroundStyle(Theme.ink)
                    Text(L("Si macOS te pide permiso para usar el Llavero, acéptalo: ahí guarda Aster sus claves.")).font(Theme.caption).foregroundStyle(Theme.inkSoft).multilineTextAlignment(.center)
                }
                .frame(maxWidth: 320).padding(Theme.Space.xl)
            }
        }
        .frame(minWidth: 320, minHeight: 200)
        .task { try? await Task.sleep(for: .seconds(2)); isSlow = !Task.isCancelled }
    }
}
