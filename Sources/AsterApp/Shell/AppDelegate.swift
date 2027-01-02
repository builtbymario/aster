import AppKit
import AsterKit
import AsterMac
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    let launch = Launch()
    private var estela: EstelaBarController?
    private var overlay: EstelaOverlayController?
    private var servicesMenu: ServicesMenu?
    private var answers: AsyncStream<CardResponse>?
    /// Links that arrived before there was a workspace to open them in: one of them may be what launched Aster.
    private var links: [URL] = []
    private var leaving = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        // Run from the terminal without a bundle, macOS would treat the app as a background tool.
        if Bundle.main.bundleIdentifier == nil { NSApp.setActivationPolicy(.regular) }
        // Otherwise macOS takes the folder after `--workspace` for a document and opens no window.
        UserDefaults.standard.register(defaults: ["NSTreatUnknownArgumentsAsOpen": "NO"])
        // macOS only hands over the click that launched Aster to who listens from here on.
        if !launch.options.demo { answers = launch.notifier.listen() }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        launch.prepare = { [weak self] in self?.prepare($0) }
        Task {
            await launch.begin()
            if let core = launch.core, let folder = launch.options.shots { await Snapshots.run(core: core, folder: URL(filePath: folder, directoryHint: .isDirectory)) }
        }
    }
    private func prepare(_ core: AppCore) {
        followAppearance(core.preferences)
        core.showMain = { [launch] in launch.openMain(); NSApp.activate(ignoringOtherApps: true) }
        let bar = EstelaBarController(core: core)
        estela = bar; overlay = EstelaOverlayController(core: core)
        core.toggleEstela = { bar.toggle() }
        core.pressEstela = { bar.handle($0) }
        core.activateShortcuts()
        openLinks()
        guard let answers else { return }
        self.answers = nil
        Task { for await answer in answers { await core.answer(answer) } }
        let menu = ServicesMenu { core.take($0) }
        menu.install(); servicesMenu = menu
    }
    private func openLinks() {
        guard let core = launch.core, !links.isEmpty else { return }
        for link in links { core.open(link) }
        links = []
        core.showMain()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    /// Gives the services a moment to save, never more than three seconds.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let core = launch.core else { return .terminateNow }
        guard !leaving else { return .terminateLater }
        leaving = true
        let answer = { [weak self] in
            guard self?.leaving == true else { return }
            self?.leaving = false
            sender.reply(toApplicationShouldTerminate: true)
        }
        Task { await core.shutDown(); answer() }
        Task { try? await Task.sleep(for: .seconds(3)); answer() }
        return .terminateLater
    }
    func application(_ application: NSApplication, open urls: [URL]) { links += urls; openLinks() }

    /// Applies the chosen appearance to every window, now and when it changes.
    private func followAppearance(_ preferences: Preferences) {
        withObservationTracking {
            NSApp.appearance = switch preferences.appearance {
            case .system: nil
            case .light: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            }
        } onChange: { [weak self] in Task { @MainActor in self?.followAppearance(preferences) } }
    }
}

nonisolated enum ProcessClock {
    /// Seconds since the kernel started this process.
    static func sinceStart() -> Double? {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0 else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        return Date().timeIntervalSince1970 - Double(start.tv_sec) - Double(start.tv_usec) / 1_000_000
    }
}
