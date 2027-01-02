// A test app for Estela. `form`: ordinary controls with known behaviour. `target`: one target on a
// 16x16 grid that jumps when hit, recording when each one was shown and when the hit arrived.
// `keys` presses keys from a process that is not Aster, like a person would.
// usage: Banco form | Banco target <seconds> <result.json> | Banco keys <code>...
import AppKit
import QuartzCore

final class Target: NSView {
    var hit: () -> Void = {}
    override func draw(_ dirtyRect: NSRect) { NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1).setFill(); bounds.fill() }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { "Objetivo" }
    override func accessibilityPerformPress() -> Bool { hit(); return true }
}

final class Board: NSView {
    let target = Target(), seconds: Double, output: String
    /// From the frame that showed the target, and from the moment its position was set: who reads the
    /// position does not need to wait for the frame.
    var latencies: [Double] = [], sinceMoved: [Double] = [], moved = 0.0, misses = 0, shown = 0.0, start = 0.0, cell = 0, isPending = true, link: CADisplayLink?, frames = 0
    init(frame: NSRect, seconds: Double, output: String) {
        self.seconds = seconds; self.output = output
        super.init(frame: frame)
        addSubview(target); target.hit = { [weak self] in self?.received() }
    }
    required init?(coder: NSCoder) { nil }
    override func draw(_ dirtyRect: NSRect) { NSColor.white.setFill(); bounds.fill() }
    func run() { link = displayLink(target: self, selector: #selector(tick)); link?.add(to: .main, forMode: .common) }
    /// The jump is drawn in the frame that the display shows at `targetTimestamp`: that is when it is presented.
    @objc func tick(_ link: CADisplayLink) {
        frames += 1
        if start > 0, link.timestamp - start > seconds { return finish(link) }
        guard isPending else { return }
        isPending = false
        var next = cell; while next == cell { next = Int.random(in: 0..<256) }
        cell = next
        let side = bounds.width / 16
        target.frame = NSRect(x: CGFloat(cell % 16) * side, y: CGFloat(cell / 16) * side, width: side, height: side)
        shown = link.targetTimestamp; moved = CACurrentMediaTime()
        if start == 0 { start = shown }
    }
    func received() {
        guard !isPending else { return }
        let now = CACurrentMediaTime()
        latencies.append((now - shown) * 1000); sinceMoved.append((now - moved) * 1000); isPending = true
    }
    override func mouseDown(with event: NSEvent) { target.frame.contains(convert(event.locationInWindow, from: nil)) ? received() : (misses += 1) }
    func finish(_ link: CADisplayLink) {
        let result: [String: Any] = ["latencies": latencies, "sinceMoved": sinceMoved, "misses": misses, "seconds": seconds, "fps": Double(frames) / max(seconds, 0.001)]
        try? JSONSerialization.data(withJSONObject: result).write(to: URL(fileURLWithPath: output), options: .atomic)
        link.invalidate(); NSApp.terminate(nil)
    }
    override func hitTest(_ point: NSPoint) -> NSView? { self }
}

/// Text that only its pixels show, and a click it can count.
final class Canvas: NSView {
    var clicks = 0
    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill(); bounds.fill()
        NSAttributedString(string: "Lienzo pulsado \(clicks)", attributes: [.font: NSFont.systemFont(ofSize: 18), .foregroundColor: NSColor.black]).draw(at: NSPoint(x: 10, y: 12))
    }
    override func isAccessibilityElement() -> Bool { false }
    override func mouseDown(with event: NSEvent) { clicks += 1; needsDisplay = true }
}

final class Form: NSObject, NSApplicationDelegate, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    let status = NSTextField(labelWithString: "Listo"), edits = NSTextField(labelWithString: "Cambios 0")
    var window: NSWindow!, changes = 0
    func applicationDidFinishLaunching(_ note: Notification) {
        window = NSWindow(contentRect: NSRect(x: 120, y: 90, width: 640, height: 560), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Banco"
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 560))
        window.contentView = view
        func add(_ item: NSView, _ x: Double, _ y: Double, _ w: Double, _ h: Double) { item.frame = NSRect(x: x, y: y, width: w, height: h); view.addSubview(item) }
        let name = NSTextField(string: ""); name.placeholderString = "Nombre"; name.delegate = self; name.setAccessibilityIdentifier("nombre"); add(name, 20, 510, 280, 24)
        let secret = NSSecureTextField(string: "no-me-leas"); secret.placeholderString = "Clave"; add(secret, 320, 510, 280, 24)
        add(NSButton(title: "Saludar", target: self, action: #selector(greet)), 20, 470, 100, 28)
        add(NSButton(checkboxWithTitle: "Avisarme", target: self, action: #selector(toggled)), 140, 470, 110, 28)
        let popUp = NSPopUpButton(frame: .zero, pullsDown: false); popUp.addItems(withTitles: ["Rojo", "Verde", "Azul"]); popUp.target = self; popUp.action = #selector(picked); popUp.setAccessibilityLabel("Color"); add(popUp, 260, 470, 120, 28)
        let slider = NSSlider(value: 10, minValue: 0, maxValue: 100, target: self, action: #selector(slid)); slider.setAccessibilityLabel("Volumen"); add(slider, 400, 470, 180, 28)
        add(NSButton(title: "Aviso modal", target: self, action: #selector(alert)), 20, 435, 120, 28)
        add(NSButton(title: "Colgar", target: self, action: #selector(hang)), 150, 435, 100, 28)
        let off = NSButton(title: "Apagado", target: nil, action: nil); off.isEnabled = false; add(off, 260, 435, 100, 28)
        add(status, 20, 405, 380, 20); add(edits, 420, 405, 180, 20)
        add(Canvas(), 380, 430, 230, 40)
        let table = NSTableView(); table.addTableColumn(NSTableColumn(identifier: .init("a"))); table.tableColumns[0].width = 560; table.headerView = nil; table.dataSource = self; table.delegate = self
        let scroll = NSScrollView(); scroll.documentView = table; scroll.hasVerticalScroller = true; add(scroll, 20, 20, 600, 370)
        window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }
    func say(_ text: String) { status.stringValue = text; NSAccessibility.post(element: status, notification: .valueChanged) }
    @objc func greet(_ sender: Any) { status.stringValue = "Hola" } // Changes without telling, like many apps.
    @objc func toggled(_ sender: NSButton) { say("Aviso \(sender.state == .on ? "sí" : "no")") }
    @objc func picked(_ sender: NSPopUpButton) { say("Color \(sender.titleOfSelectedItem ?? "")") }
    @objc func slid(_ sender: NSSlider) { say("Volumen \(sender.integerValue)") }
    @objc func alert(_ sender: Any) { let alert = NSAlert(); alert.messageText = "¿Seguro?"; alert.addButton(withTitle: "Vale"); alert.runModal(); say("Aviso cerrado") }
    @objc func hang(_ sender: Any) { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { Thread.sleep(forTimeInterval: 3) } }
    @objc func command(_ sender: NSMenuItem) { say("Menú " + sender.title) }
    func controlTextDidChange(_ note: Notification) { changes += 1; edits.stringValue = "Cambios \(changes)" }
    func numberOfRows(in tableView: NSTableView) -> Int { 5000 }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTableCellView(), label = NSTextField(labelWithString: "Fila \(row + 1)")
        label.frame = NSRect(x: 4, y: 0, width: 300, height: 18); cell.addSubview(label); cell.textField = label
        return cell
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

final class Grid: NSObject, NSApplicationDelegate {
    var window: NSWindow!, board: Board!
    func applicationDidFinishLaunching(_ note: Notification) {
        let side = 640.0
        window = NSWindow(contentRect: NSRect(x: 100, y: 60, width: side, height: side), styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Diana"
        board = Board(frame: NSRect(x: 0, y: 0, width: side, height: side), seconds: Double(CommandLine.arguments[2]) ?? 10, output: CommandLine.arguments[3])
        window.contentView = board; window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        board.run()
    }
}

if CommandLine.arguments.dropFirst().first == "keys" {
    for code in CommandLine.arguments.dropFirst(2).compactMap({ UInt16($0) }) {
        for down in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)?.post(tap: .cghidEventTap); usleep(20_000) }
    }
    exit(0)
}
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let form = Form(), grid = Grid()
let isTarget = CommandLine.arguments.dropFirst().first == "target" && CommandLine.arguments.count > 3
app.delegate = isTarget ? grid : form
let bar = NSMenu(), first = NSMenuItem(), edit = NSMenuItem(), tools = NSMenuItem(), menu = NSMenu(title: "Herramientas"), sub = NSMenu(title: "Exportar")
first.submenu = NSMenu(title: "Banco"); first.submenu?.addItem(withTitle: "Salir de Banco", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
edit.submenu = NSMenu(title: "Edición")
edit.submenu?.addItem(withTitle: "Deshacer", action: Selector(("undo:")), keyEquivalent: "z")
edit.submenu?.addItem(withTitle: "Seleccionar todo", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
menu.autoenablesItems = false
menu.addItem(withTitle: "Contar…", action: #selector(Form.command), keyEquivalent: "k").target = form
menu.addItem(withTitle: "Prohibido", action: nil, keyEquivalent: "").isEnabled = false
let export = menu.addItem(withTitle: "Exportar", action: nil, keyEquivalent: ""); export.submenu = sub
sub.addItem(withTitle: "Como PDF…", action: #selector(Form.command), keyEquivalent: "P").target = form
tools.submenu = menu; bar.addItem(first); bar.addItem(edit); bar.addItem(tools); app.mainMenu = bar
app.run()
