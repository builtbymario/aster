import Foundation

/// Where each row goes. Rows never seen have an estimated height; when the real one is known, the
/// caller keeps what the person is reading still with `Anchor`.
nonisolated struct TranscriptLayout<ID: Hashable & Sendable>: Sendable {
    struct Anchor: Hashable, Sendable {
        var id: ID
        /// From the top of the row to the top of the visible area.
        var offset: CGFloat
    }
    private struct Item: Sendable { var id: ID; var gap: CGFloat; var height: CGFloat; var measured: Bool }
    private var items: [Item] = []
    private var tops: [CGFloat] = []
    private var index: [ID: Int] = [:]
    private(set) var height: CGFloat = 0
    /// Space above the first row and below the last.
    var topMargin: CGFloat = 0
    var bottomMargin: CGFloat = 0

    var count: Int { items.count }
    func position(of id: ID) -> Int? { index[id] }
    func top(_ position: Int) -> CGFloat { tops[position] }
    func height(_ position: Int) -> CGFloat { items[position].height }
    func isMeasured(_ position: Int) -> Bool { items[position].measured }

    /// Replaces the rows, keeping the heights already known.
    mutating func set(_ rows: [(id: ID, gap: CGFloat, estimate: CGFloat)]) {
        let old = items, known = index
        items = rows.map { row in
            guard let before = known[row.id] else { return Item(id: row.id, gap: row.gap, height: row.estimate, measured: false) }
            return Item(id: row.id, gap: row.gap, height: old[before].height, measured: old[before].measured)
        }
        index = Dictionary(items.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        place(from: 0)
    }
    /// Returns whether anything moved.
    @discardableResult mutating func setHeight(_ value: CGFloat, at position: Int) -> Bool {
        items[position].measured = true
        guard abs(items[position].height - value) > 0.25 else { return false }
        items[position].height = value
        place(from: position)
        return true
    }
    /// The width changed: the heights known are only estimates now.
    mutating func forgetHeights() { for position in items.indices { items[position].measured = false } }

    private mutating func place(from start: Int) {
        if tops.count > items.count { tops.removeLast(tops.count - items.count) }
        var y = start == 0 ? topMargin : tops[start - 1] + items[start - 1].height
        for position in start..<items.count {
            if position > 0 { y += items[position].gap }
            if position < tops.count { tops[position] = y } else { tops.append(y) }
            y += items[position].height
        }
        height = y + bottomMargin
    }

    /// Rows that touch the band between two heights.
    func rows(from top: CGFloat, to bottom: CGFloat) -> Range<Int> {
        guard !items.isEmpty, bottom > top else { return 0..<0 }
        var low = 0, high = items.count
        while low < high { let middle = (low + high) / 2; if tops[middle] + items[middle].height < top { low = middle + 1 } else { high = middle } }
        var end = low
        while end < items.count, tops[end] <= bottom { end += 1 }
        return low..<end
    }
    func anchor(at y: CGFloat) -> Anchor? {
        let first = rows(from: y, to: .greatestFiniteMagnitude).lowerBound
        return first < items.count ? Anchor(id: items[first].id, offset: y - tops[first]) : nil
    }
    /// Where to scroll so that the anchor's row stays where it was; nil when the row is gone.
    func offset(for anchor: Anchor) -> CGFloat? { index[anchor.id].map { tops[$0] + min(anchor.offset, items[$0].height) } }
}

/// Follows new text only while the person is at the end; scrolling up lets go, coming back holds again.
nonisolated struct ScrollFollower: Sendable {
    private(set) var following = true
    static let slack: CGFloat = 32
    mutating func personScrolled(offset: CGFloat, viewport: CGFloat, content: CGFloat) { following = offset + viewport >= content - Self.slack }
    mutating func follow() { following = true }
    mutating func release() { following = false }
    static func bottom(viewport: CGFloat, content: CGFloat) -> CGFloat { max(0, content - viewport) }
}
