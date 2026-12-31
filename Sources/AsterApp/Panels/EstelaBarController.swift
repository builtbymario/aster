import AppKit
import AsterMac
import SwiftUI

/// Estela's floating bar: over any app and any space, without taking the focus from the app in use.
final class EstelaBarController: NSObject, NSWindowDelegate {
    private let core: AppCore
    private let model: EstelaModel
    private var panel: EstelaPanel?
    private var placement: EstelaBarPlacement
    private var size = CGSize(width: Theme.Width.bar + 2 * EstelaBarView.margin, height: 60 + 2 * EstelaBarView.margin)
    private var screen: NSScreen?
    /// Moves made here are not the person's.
    private var placing = false
    private var announced: EstelaModel.Phase?
    /// The bar was already open when the shortcut went down: a tap closes it.
    private var wasOpen = false
    private static let key = "estela.placement"
    private let defaults: UserDefaults?

    init(core: AppCore) {
        self.core = core; model = core.panels.bar
        defaults = LaunchOptions().demo ? nil : .standard
        placement = defaults?.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(EstelaBarPlacement.self, from: $0) } ?? EstelaBarPlacement()
        super.init()
        Task { [model] in await model.follow() }
        observe()
    }

    /// From a menu or a button.
    func toggle() {
        if model.open, model.collapsed { model.collapsed = false } else if model.open, !model.isRunning { model.close() } else { show() }
    }
    /// From the global shortcut: a tap opens the bar to write, holding it talks.
    func handle(_ press: HotKeyPress) {
        switch press {
        case .pressed: wasOpen = model.open; if !wasOpen { show() }
        case .held: model.listen(holding: true)
        case .released(wasHeld: true): model.endListening()
        case .released(wasHeld: false): if wasOpen { toggle() }
        }
    }
    private func show() {
        screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? .main
        model.open = true; model.collapsed = false
        present()
        if !model.isRunning { panel?.makeKey(); model.requestFocus() }
    }

    // MARK: Follow the model

    private func observe() {
        withObservationTracking { _ = (model.open, model.phase, model.collapsed) } onChange: { [weak self] in Task { @MainActor in self?.update(); self?.observe() } }
    }
    private func update() {
        if model.open { present() } else { panel?.orderOut(nil) }
        guard let panel, model.phase != announced else { return }
        announced = model.phase
        // The keys belong to the app Estela works on, not to the bar.
        if model.isRunning, !model.needsPerson, panel.isKeyWindow { panel.orderOut(nil); panel.orderFrontRegardless() }
        if let text = model.announcement { AccessibilityNotification.Announcement(text).post() }
    }
    private func present() {
        let panel = panel ?? makePanel()
        if !panel.isVisible { place(); panel.orderFrontRegardless() }
    }
    private func makePanel() -> EstelaPanel {
        let new = EstelaPanel(contentRect: CGRect(origin: .zero, size: size))
        new.onEscape = { [model] in model.escape() }
        new.delegate = self
        let host = NSHostingView(rootView: EstelaBarView(model: model) { [weak self] in self?.resize($0) }.environment(core))
        // The window follows the bar through `resize`; without this both would try.
        host.sizingOptions = []
        new.contentView = host
        panel = new
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        return new
    }

    // MARK: Place

    private func resize(_ new: CGSize) {
        guard new.width > 0, new.height > 0, new != size else { return }
        size = new; place()
    }
    private func place() {
        guard let panel, let screen = screen ?? .main else { return }
        placing = true; defer { placing = false }
        panel.setFrame(placement.frame(for: size, in: screen.visibleFrame, margin: EstelaBarView.margin), display: true)
    }
    @objc private func screensChanged() { if let old = screen, !NSScreen.screens.contains(old) { screen = .main }; place() }
    func windowDidMove(_ notification: Notification) {
        guard !placing, let panel, let now = panel.screen else { return }
        screen = now
        placement = EstelaBarPlacement(frame: panel.frame, in: now.visibleFrame, margin: EstelaBarView.margin)
        defaults?.set(try? JSONEncoder().encode(placement), forKey: Self.key)
    }
}

/// Takes the keyboard without activating Aster, so the app in use stays in front.
final class EstelaPanel: NSPanel {
    var onEscape: () -> Void = {}
    init(contentRect: CGRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .statusBar; collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false; backgroundColor = .clear; hasShadow = false
        hidesOnDeactivate = false; isReleasedWhenClosed = false; isMovableByWindowBackground = true; animationBehavior = .none
        setAccessibilityLabel("Estela")
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func sendEvent(_ event: NSEvent) {
        // Before the text field, which would only close its own suggestions. While composing an accent, Esc is the field's.
        let composing = (firstResponder as? NSTextView)?.hasMarkedText() ?? false
        if event.type == .keyDown, event.keyCode == 53, !composing { onEscape(); return }
        super.sendEvent(event)
    }
}
