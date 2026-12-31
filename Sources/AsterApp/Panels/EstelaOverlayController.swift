import AppKit
import AsterFlow
import AsterMac
import SwiftUI

/// The ring over the control Estela is about to touch: one window per screen that lets every click
/// through, and none at all when there is nothing to point at.
final class EstelaOverlayController {
    private let model: EstelaModel
    private var panels: [NSPanel] = []

    init(core: AppCore) { model = core.panels.bar; observe() }

    private func observe() {
        withObservationTracking { _ = model.ring } onChange: { [weak self] in Task { @MainActor in self?.update(); self?.observe() } }
    }
    private func update() {
        guard model.ring != nil else { for panel in panels { panel.orderOut(nil); panel.contentView = nil }; panels = []; return }
        let screens = NSScreen.screens
        if panels.map(\.frame) != screens.map(\.frame) {
            for panel in panels { panel.orderOut(nil) }
            panels = screens.map(makePanel)
        }
    }
    private func makePanel(_ screen: NSScreen) -> NSPanel {
        let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .screenSaver; panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false; panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false; panel.isReleasedWhenClosed = false; panel.animationBehavior = .none
        // Out of the pictures Estela takes to look at the screen, and of shared screens where macOS respects it.
        panel.sharingType = LaunchOptions().shots == nil ? .none : .readOnly
        let host = NSHostingView(rootView: EstelaRing(model: model, screen: screen.frame))
        host.sizingOptions = []; host.setAccessibilityElement(false)
        panel.contentView = host
        panel.setFrame(screen.frame, display: false)
        panel.orderFrontRegardless()
        return panel
    }
}

private struct EstelaRing: View {
    @Environment(\.accessibilityReduceMotion) private var still
    var model: EstelaModel
    /// In AppKit's coordinates.
    var screen: CGRect

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            if let ring = model.ring, let box = RingGeometry.local(ScreenGeometry.current().cocoa(ring.frame), in: screen) {
                RoundedRectangle(cornerRadius: Theme.Radius.control + RingGeometry.gap).strokeBorder(Theme.accent, lineWidth: 2).frame(width: box.width, height: box.height).offset(x: box.minX, y: box.minY)
                if !ring.name.isEmpty {
                    let above = RingGeometry.labelGoesAbove(box, height: screen.height)
                    Text(ring.name).font(Theme.caption).foregroundStyle(Theme.canvas).lineLimit(1).truncationMode(.middle).padding(.horizontal, Theme.Space.s).frame(height: RingGeometry.label).frame(maxWidth: 260).fixedSize()
                        .background(Theme.accent, in: .rect(cornerRadius: Theme.Radius.control))
                        .offset(x: box.minX, y: above ? box.minY - RingGeometry.label - Theme.Space.xs : box.maxY + Theme.Space.xs)
                }
            }
        }
        .animation(still ? nil : Theme.quick, value: model.ring)
        .accessibilityHidden(true)
    }
}

nonisolated enum RingGeometry {
    static let gap: CGFloat = 4, label: CGFloat = 22
    /// The ring in the coordinates of one screen, from its top left; nil when it is on another one.
    static func local(_ rect: CGRect, in screen: CGRect) -> CGRect? {
        guard screen.contains(CGPoint(x: rect.midX, y: rect.midY)) else { return nil }
        return CGRect(x: rect.minX - screen.minX, y: screen.maxY - rect.maxY, width: rect.width, height: rect.height).insetBy(dx: -gap, dy: -gap)
    }
    /// Below, unless there is no room.
    static func labelGoesAbove(_ box: CGRect, height: CGFloat) -> Bool { box.maxY + label + gap > height }
}
