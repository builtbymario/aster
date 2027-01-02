import SwiftUI

/// Chips one after another, in as many lines as they need.
struct Flow: Layout {
    var spacing: CGFloat = 8
    var trailing = false

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = lines(subviews, width: proposal.width ?? .infinity)
        let widest = lines.map(\.width).max() ?? 0, gaps = spacing * CGFloat(max(0, lines.count - 1))
        let height = lines.reduce(gaps) { $0 + $1.height }
        guard let offered = proposal.width, offered.isFinite else { return CGSize(width: widest, height: height) }
        return CGSize(width: offered, height: height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in lines(subviews, width: bounds.width) {
            var x = trailing ? bounds.maxX - line.width : bounds.minX
            for (index, size) in line.items { subviews[index].place(at: CGPoint(x: x, y: y + (line.height - size.height) / 2), proposal: ProposedViewSize(size)); x += size.width + spacing }
            y += line.height + spacing
        }
    }
    private struct Line { var items: [(Int, CGSize)] = []; var width: CGFloat = 0; var height: CGFloat = 0 }
    private func lines(_ subviews: Subviews, width: CGFloat) -> [Line] {
        var lines = [Line()]
        for index in subviews.indices {
            var size = subviews[index].sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            var line = lines[lines.count - 1]
            if !line.items.isEmpty, line.width + spacing + size.width > width { lines.append(Line()); line = Line() }
            line.width += size.width + (line.items.isEmpty ? 0 : spacing); line.height = max(line.height, size.height); line.items.append((index, size))
            lines[lines.count - 1] = line
        }
        return lines
    }
}
