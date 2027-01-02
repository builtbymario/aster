import AppKit
import AsterFlow

/// What is known of one running app. Lives on the accessibility thread.
final class AXSession {
    let ref: AppRef
    let app: AXElement
    let menus: MenuReader
    private(set) var watch: AXWatch?
    private var trees: [WindowTree] = []
    var window: AXElement?
    var focused: AXElement?
    /// The window and the focus are still those of the last answer.
    var isLocated = false
    /// Menus open right now, with their items.
    var openMenus: [(menu: AXElement, nodes: [UINode])] = []
    var lastUse = ContinuousClock.now
    var lastAction: ContinuousClock.Instant?
    private let launched: Date?
    /// How long it may take to answer before it counts as hung. Opening keeps an app busy for longer.
    var patience: Duration { launched.map { $0.timeIntervalSinceNow > -10 } ?? false ? .seconds(4) : .seconds(1) }
    /// It ran out of patience and has not answered since.
    var isStalled = false
    /// The last answers, returned again while nothing changes.
    var latest: [Bool: UISnapshot] = [:]
    private var switchedOn: String?

    init(_ ref: AppRef) { self.ref = ref; app = .application(ref.pid); menus = MenuReader(app: app); launched = NSRunningApplication(processIdentifier: ref.pid)?.launchDate }

    /// Every change will be heard. Until then nothing is taken as known.
    var isWatched: Bool { watch?.pending.names.isEmpty ?? false }
    var tree: WindowTree? { window.flatMap { window in trees.first { $0.root.element == window } } }
    var allTrees: [WindowTree] { trees }

    func startWatching(_ mailbox: AXMailbox) {
        if let watch { return watch.register() }
        watch = AXWatch(pid: ref.pid, app: app, mailbox: mailbox)
        // What happened while nobody watched is unknown.
        isLocated = false; openMenus = []
        trees.forEach { $0.needsFullPass = true }
    }
    func stopWatching() { watch?.end(); watch = nil; openMenus = [] }

    func tree(for window: AXElement, visibleOnly: Bool, registry: inout NodeRegistry) -> WindowTree {
        if let index = trees.firstIndex(where: { $0.root.element == window }) {
            let tree = trees.remove(at: index)
            if tree.visibleOnly == visibleOnly { trees.append(tree); return tree }
        }
        let tree = WindowTree(window: window, visibleOnly: visibleOnly, registry: &registry)
        trees.append(tree)
        if trees.count > 4 { trees.removeFirst() }
        return tree
    }
    func drop(_ window: AXElement) { trees.removeAll { $0.root.element == window }; if self.window == window { self.window = nil; isLocated = false } }

    /// Chromium and Electron build their accessibility tree only when asked, and it costs them energy:
    /// it is switched on while Estela uses the app and off again afterwards.
    func wakeWebContent() {
        guard switchedOn == nil, let attribute = Chromium.attribute(pid: ref.pid) else { return }
        if app.read(attribute).bool(attribute) != true { app.set(attribute, true); switchedOn = attribute } else { switchedOn = "" }
    }
    func restWebContent() {
        if let attribute = switchedOn, !attribute.isEmpty { app.set(attribute, false); trees = [] }
        switchedOn = nil
    }
    var isWebAwake: Bool { switchedOn?.isEmpty == false }
}

enum Chromium {
    /// The attribute that turns on the page's accessibility tree; nil for any other app, where it would
    /// change how windows move.
    static func attribute(pid: pid_t) -> String? {
        guard let bundle = NSRunningApplication(processIdentifier: pid)?.bundleURL else { return nil }
        return attribute(bundle: bundle)
    }
    static func attribute(bundle: URL) -> String? {
        let folder = bundle.appendingPathComponent("Contents/Frameworks")
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return nil }
        if names.contains("Electron Framework.framework") { return "AXManualAccessibility" }
        let isChromium = names.contains { name in
            name.hasSuffix(".framework") && ["Resources/chrome_100_percent.pak", "Versions/Current/Resources/chrome_100_percent.pak"].contains {
                FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).appendingPathComponent($0).path)
            }
        }
        return isChromium ? "AXEnhancedUserInterface" : nil
    }
}
