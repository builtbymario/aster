import AppKit
import AsterKit

/// A table over the text: fills the column, and scrolls sideways when it does not fit.
final class TableOverlay: NSScrollView {
    private let grid: Grid
    init(_ metrics: TableMetrics) {
        grid = Grid(metrics)
        super.init(frame: .zero)
        drawsBackground = false; hasHorizontalScroller = true; hasVerticalScroller = false; autohidesScrollers = true
        scrollerStyle = .overlay; horizontalScrollElasticity = .automatic; verticalScrollElasticity = .none
        documentView = grid
        let menu = NSMenu()
        menu.addItem(withTitle: L("Copiar tabla"), action: #selector(copyTable), keyEquivalent: "").target = self
        self.menu = menu
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    func fit(_ frame: NSRect) {
        self.frame = frame
        grid.stretch(to: frame.width)
    }
    @objc private func copyTable() { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(grid.metrics.table.plain, forType: .string) }
    /// Vertical movement belongs to the conversation.
    override func scrollWheel(with event: NSEvent) {
        if grid.frame.width > frame.width + 1, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) { super.scrollWheel(with: event) } else { nextResponder?.scrollWheel(with: event) }
    }

    private final class Grid: NSView {
        let metrics: TableMetrics
        private var widths: [CGFloat]
        init(_ metrics: TableMetrics) {
            self.metrics = metrics; widths = metrics.widths
            super.init(frame: .zero)
            setAccessibilityElement(true); setAccessibilityRole(.table)
            setAccessibilityLabel(LF("Tabla de %@ filas", "\(metrics.table.rows.count)")); setAccessibilityValue(metrics.table.plain)
        }
        @available(*, unavailable) required init?(coder: NSCoder) { nil }
        override var isFlipped: Bool { true }

        func stretch(to width: CGFloat) {
            let extra = max(0, width - metrics.width) / CGFloat(max(1, metrics.widths.count))
            widths = metrics.widths.map { $0 + extra }
            setFrameSize(NSSize(width: max(width, metrics.width), height: metrics.height))
            needsDisplay = true
        }
        override func draw(_ dirtyRect: NSRect) {
            var y: CGFloat = 0
            for (index, row) in metrics.cells.enumerated() {
                let height = metrics.heights[index]
                defer { y += height }
                guard y <= dirtyRect.maxY, y + height >= dirtyRect.minY else { continue }
                var x: CGFloat = 0
                for (cell, width) in zip(row, widths) {
                    // Aligned with the text of the answer: the first column has no space before it.
                    cell.draw(with: NSRect(x: x + (x == 0 ? 0 : TableMetrics.pad.width), y: y + TableMetrics.pad.height, width: width - TableMetrics.pad.width * (x == 0 ? 1 : 2), height: height - TableMetrics.pad.height * 2), options: [.usesLineFragmentOrigin, .usesFontLeading])
                    x += width
                }
                (index == 0 ? Theme.Native.inkFaint : Theme.Native.line).setFill()
                if index < metrics.cells.count - 1 { NSRect(x: 0, y: y + height - 1, width: bounds.width, height: 1).fill(using: .sourceOver) }
            }
        }
    }
}
