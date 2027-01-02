import CoreGraphics

/// Where the bar goes: its bottom centre, as a fraction of the visible screen, so that it lands in the
/// same place on a screen of another size.
nonisolated struct EstelaBarPlacement: Codable, Equatable, Sendable {
    /// Centred, in the lower third.
    var x = 0.5, y = 0.16

    /// `margin` is the transparent room around the bar, which may leave the screen; the bar may not.
    func frame(for size: CGSize, in visible: CGRect, margin: CGFloat) -> CGRect {
        let bar = CGSize(width: size.width - 2 * margin, height: size.height - 2 * margin)
        let left = min(max(visible.minX, visible.minX + visible.width * x - bar.width / 2), max(visible.minX, visible.maxX - bar.width))
        let bottom = min(max(visible.minY, visible.minY + visible.height * y), max(visible.minY, visible.maxY - bar.height))
        return CGRect(x: (left - margin).rounded(), y: (bottom - margin).rounded(), width: size.width, height: size.height)
    }
    /// The placement that gives this frame, after the person drags the bar.
    init(frame: CGRect, in visible: CGRect, margin: CGFloat) {
        guard visible.width > 0, visible.height > 0 else { return }
        x = min(1, max(0, (frame.midX - visible.minX) / visible.width))
        y = min(1, max(0, (frame.minY + margin - visible.minY) / visible.height))
    }
    init() {}
}
