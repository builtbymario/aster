import AppKit
import AsterKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    let launch = Launch()
    private var estela: EstelaBarController?
    private var overlay: EstelaOverlayController?
    private var leaving = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        // Run from the terminal without a bundle, macOS would treat the app as a background tool.
        if Bundle.main.bundleIdentifier == nil { NSApp.setActivationPolicy(.regular) }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            await launch.begin()
            guard let core = launch.core else { return }
            followAppearance(core.preferences)
            let bar = EstelaBarController(core: core)
            estela = bar; overlay = EstelaOverlayController(core: core)
            core.toggleEstela = { bar.toggle() }
            core.pressEstela = { bar.handle($0) }
            core.activateShortcuts()
            if let folder = launch.options.shots { await Snapshots.run(core: core, folder: URL(filePath: folder, directoryHint: .isDirectory)) }
        }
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
    func application(_ application: NSApplication, open urls: [URL]) { for url in urls { launch.core?.open(url) } }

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

enum ProcessClock {
    /// Seconds since the kernel started this process.
    static func sinceStart() -> Double? {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0 else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        return Date().timeIntervalSince1970 - Double(start.tv_sec) - Double(start.tv_usec) / 1_000_000
    }
}
