import AppKit
import AsterKit

/// One picture: what to prepare, which window to show and how to leave things afterwards.
struct SnapshotScene {
    var name: String
    var prepare: () async -> Void
    /// nil is the main window.
    var window: (() -> NSWindow?)?
    var finish: () async -> Void = {}
}

/// `--shots DIR`: opens the real windows with the sample company and saves each screen in light, dark and
/// the smallest window; with `--language en`, in English.
enum Snapshots {
    private struct Pass {
        var name: String, appearance: Preferences.Appearance
        var size = NSSize(width: 1024, height: 700)
        /// nil is every scene.
        var only: Set<String>?
    }
    private static var passes: [Pass] {
        if Localization.language != "es" { return [Pass(name: Localization.language, appearance: .light)] }
        return [Pass(name: "light", appearance: .light), Pass(name: "dark", appearance: .dark),
                Pass(name: "narrow", appearance: .light, size: NSSize(width: 760, height: 520), only: ["today", "chat", "mission", "empty-chat", "models", "project", "palette", "responsibilities", "activity-usage"])]
    }
    static func run(core: AppCore, folder: URL) async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSApp.activate(ignoringOtherApps: true)
        try? await Task.sleep(for: .seconds(1))
        guard let main = NSApp.windows.first(where: { $0.canBecomeMain && $0.isVisible }) else { say("no window"); exit(1) }
        main.makeKeyAndOrderFront(nil)
        for pass in passes {
            core.preferences.appearance = pass.appearance
            main.setFrame(NSRect(origin: NSPoint(x: 0, y: 30), size: pass.size), display: true)
            for scene in scenes(core) + PanelSnapshots.scenes(core) where pass.only?.contains(scene.name) ?? true {
                await scene.prepare()
                try? await Task.sleep(for: .milliseconds(900))
                if let window = scene.window.map({ $0() }) ?? main {
                    if !window.isKeyWindow { window.makeKeyAndOrderFront(nil); try? await Task.sleep(for: .milliseconds(200)) }
                    capture(window, to: folder.appending(path: "\(scene.name)-\(pass.name).jpg"))
                } else { say("no window for \(scene.name)") }
                await scene.finish()
            }
        }
        exit(0)
    }

    private static func scenes(_ core: AppCore) -> [SnapshotScene] {
        let library = core.library
        func chat(_ title: String) -> UUID? { library.conversations.first { $0.title.hasPrefix(title) }?.id }
        func open(_ name: String, _ destination: @escaping () -> Destination?) -> SnapshotScene { SnapshotScene(name: name, prepare: { if let place = destination() { core.destination = place } }) }
        func pause(_ milliseconds: Int) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }
        return [
            open("today") { .today },
            open("chat") { chat("Informe").map(Destination.conversation) },
            SnapshotScene(name: "chat-top", prepare: { if let id = chat("Informe") { core.destination = .conversation(id); await pause(300); core.chat(id).scrollRequest = .top } }),
            open("approval") { chat("Propuesta").map(Destination.conversation) },
            open("mission") { chat("Comparar").map(Destination.conversation) },
            SnapshotScene(name: "empty-chat", prepare: { core.newChat() }),
            SnapshotScene(name: "models", prepare: { let id = core.newChat(); await pause(300); core.chat(id).composer.pickerOpen = true }, finish: { core.currentChat?.composer.pickerOpen = false }),
            SnapshotScene(name: "mention", prepare: { let id = core.newChat(); core.chat(id).composer.replaceText("Resume @ho") }),
            open("project") { library.projects.first { $0.name.hasPrefix("Lanzamiento") }.map { .project($0.id) } },
            SnapshotScene(name: "search", prepare: { core.searchText = "hotel"; core.destination = .search }),
            SnapshotScene(name: "palette", prepare: { core.destination = .today; core.paletteOpen = true }, finish: { core.paletteOpen = false }),
            SnapshotScene(name: "streaming", prepare: { core.newChat(draft: ComposerDraft(text: "¿Qué hago primero para el lanzamiento?"), send: true); await pause(900) }, finish: { core.currentChat?.stop() }),
        ]
    }

    /// The screen where the window is, so popovers over it are in the picture; the window's own
    /// drawing when the system does not allow it.
    static func capture(_ window: NSWindow, to file: URL) {
        let screen = NSScreen.screens.first?.frame ?? .zero, frame = window.frame
        let tool = Process()
        tool.executableURL = URL(filePath: "/usr/sbin/screencapture")
        tool.arguments = ["-x", "-t", "jpg", "-R", "\(Int(frame.minX)),\(Int(screen.maxY - frame.maxY)),\(Int(frame.width)),\(Int(frame.height))", file.path]
        do { try tool.run(); tool.waitUntilExit() } catch { say("screencapture: \(error.localizedDescription)") }
        if FileManager.default.fileExists(atPath: file.path) { return }
        guard let view = window.contentView, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { say("no picture \(file.lastPathComponent)"); return }
        view.cacheDisplay(in: view.bounds, to: image)
        try? image.representation(using: .jpeg, properties: [.compressionFactor: 0.85])?.write(to: file)
    }
    private static func say(_ text: String) { FileHandle.standardError.write(Data("shots: \(text)\n".utf8)) }
}
