import AppKit
import SwiftUI

/// The mark: six even petals around an open center. The same geometry draws the app icon
/// (scripts/mac/icon.swift) and the menu bar.
struct AsterMark: Shape {
    static let petals = 6
    nonisolated func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height), center = CGPoint(x: rect.midX, y: rect.midY)
        let length = side * 0.36, width = side * 0.17, gap = side * 0.13
        var path = Path()
        for index in 0..<6 {
            let petal = Path(roundedRect: CGRect(x: -width / 2, y: gap, width: width, height: length), cornerRadius: width / 2)
            let turn = CGAffineTransform(translationX: center.x, y: center.y).rotated(by: Double(index) * .pi / 3)
            path.addPath(petal, transform: turn)
        }
        return path
    }
    /// A template image, so the menu bar gives it the right color. Filled while something runs.
    static func menuBar(filled: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            let path = NSBezierPath(cgPath: AsterMark().path(in: rect.insetBy(dx: 1, dy: 1)).cgPath)
            NSColor.black.set()
            if filled { path.fill() } else { path.lineWidth = 1; path.stroke() }
            return true
        }
        image.isTemplate = true
        return image
    }
}
