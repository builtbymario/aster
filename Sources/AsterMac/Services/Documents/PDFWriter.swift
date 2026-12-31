import AppKit
import AsterAgent
import AsterKit
import CoreText
import Foundation

/// Draws Markdown as a PDF with selectable text and working links. Nothing is loaded from the network.
enum PDFWriter {
    enum Paper: Sendable, Hashable {
        case a4, letter
        /// Letter where people have letter in the printer.
        static var usual: Paper { ["US", "CA", "MX", "CL", "CO", "VE", "PH"].contains(Locale.current.region?.identifier ?? "") ? .letter : .a4 }
        var size: CGSize { self == .a4 ? CGSize(width: 595, height: 842) : CGSize(width: 612, height: 792) }
    }
    static func data(markdown: String, title: String, paper: Paper = .usual) throws -> Data {
        let output = NSMutableData()
        var page = CGRect(origin: .zero, size: paper.size)
        let info = [kCGPDFContextTitle: title, kCGPDFContextCreator: "Aster"] as CFDictionary
        guard let consumer = CGDataConsumer(data: output as CFMutableData), let context = CGContext(consumer: consumer, mediaBox: &page, info) else { throw AsterError(.internalError, L("No se ha podido crear el PDF.")) }
        var layout = PageLayout(context: context, size: paper.size)
        for block in Markdown.blocks(markdown) { layout.draw(block) }
        layout.finish()
        return output as Data
    }
}

/// Places blocks down the page and starts another when one does not fit.
private struct PageLayout {
    private let context: CGContext
    private let size: CGSize
    private let margin: CGFloat = 60
    /// Distance from the bottom of the page to the next free point.
    private var top: CGFloat
    private var number = 0
    private var counters: [Int: [Int]] = [:]
    private var bottom: CGFloat { margin }
    private var width: CGFloat { size.width - margin * 2 }
    private var isAtStart: Bool { top >= size.height - margin - 0.5 }

    init(context: CGContext, size: CGSize) { self.context = context; self.size = size; top = 0; newPage() }

    mutating func draw(_ block: Markdown.Block) {
        switch block {
        case .heading(let level, let runs):
            let points: CGFloat = [22, 17, 14, 12.5, 11.5, 11][max(0, min(level - 1, 5))]
            // A title alone at the foot of a page is worse than some white space.
            space(isAtStart ? 0 : points * 0.9, keeping: points * 5)
            flow(Ink.text(runs, size: points, bold: true)); space(points * 0.35)
        case .paragraph(let runs): flow(Ink.text(runs)); space(8)
        case .quote(let runs): flow(Ink.text(runs, color: Ink.soft), indent: 16, bar: true); space(8)
        case .code(let code): flow(Ink.code(code), indent: 10, inset: 7, fill: true); space(10)
        case .rule: space(6, keeping: 20); line(at: top); space(14)
        case .item(let level, let ordered, let list, let start, let runs):
            let indent = CGFloat(level + 1) * 20
            flow(Ink.text(runs), indent: indent, marker: ordered ? "\(count(list, level, start))." : ["•", "◦", "▪"][level % 3]); space(3)
        case .table(let header, let rows): table(header, rows); space(12)
        }
    }
    mutating func finish() { endPage(); context.closePDF() }

    // MARK: Pages

    private mutating func newPage() {
        if number > 0 { endPage() }
        number += 1; top = size.height - margin
        context.beginPDFPage(nil)
    }
    private func endPage() {
        let foot = CTLineCreateWithAttributedString(Ink.plain("\(number)", size: 9, color: Ink.soft))
        context.textPosition = CGPoint(x: (size.width - CTLineGetTypographicBounds(foot, nil, nil, nil)) / 2, y: margin / 2)
        CTLineDraw(foot, context)
        context.endPDFPage()
    }
    /// Moves down, and to another page when less than `keeping` would be left.
    private mutating func space(_ height: CGFloat, keeping: CGFloat = 0) {
        top -= height
        if top - keeping < bottom, !isAtStart { newPage() }
    }
    private func line(at y: CGFloat) { context.setStrokeColor(Ink.line); context.setLineWidth(0.6); context.strokeLineSegments(between: [CGPoint(x: margin, y: y), CGPoint(x: margin + width, y: y)]) }

    /// The number of an item. A shallower item restarts the lists inside it.
    private mutating func count(_ list: Int, _ level: Int, _ start: Int) -> Int {
        var counts = counters[list] ?? []
        if counts.count > level + 1 { counts.removeLast(counts.count - level - 1) }
        while counts.count < level { counts.append(0) }
        if counts.count == level { counts.append(start) } else { counts[level] += 1 }
        counters = [list: counts]
        return counts[level]
    }

    // MARK: Text

    private mutating func flow(_ text: NSAttributedString, indent: CGFloat = 0, inset: CGFloat = 0, bar: Bool = false, fill: Bool = false, marker: String? = nil) {
        guard text.length > 0 else { return }
        let setter = CTFramesetterCreateWithAttributedString(text), room = width - indent - inset
        var start = 0
        while start < text.length {
            let free = top - bottom - inset * 2
            let frame = CTFramesetterCreateFrame(setter, CFRange(location: start, length: 0), CGPath(rect: CGRect(x: margin + indent, y: bottom + inset, width: room, height: max(free, 1)), transform: nil), nil)
            let shown = CTFrameGetVisibleStringRange(frame)
            guard shown.length > 0 else {
                // Not even a line fits in what is left; on a whole page it means there is nothing to draw.
                if isAtStart { return }
                newPage(); continue
            }
            let height = ceil(CTFramesetterSuggestFrameSizeWithConstraints(setter, shown, nil, CGSize(width: room, height: .greatestFiniteMagnitude), nil).height) + inset * 2
            if fill { context.setFillColor(Ink.fill); context.fill(CGRect(x: margin, y: top - height, width: width, height: height)) }
            if bar { context.setFillColor(Ink.line); context.fill(CGRect(x: margin + 3, y: top - height, width: 2.5, height: height)) }
            draw(frame, marker: start == 0 ? marker : nil)
            start = shown.location + shown.length; top -= height
            if start < text.length { newPage() }
        }
    }
    private func draw(_ frame: CTFrame, marker: String? = nil) {
        CTFrameDraw(frame, context)
        let lines = CTFrameGetLines(frame) as? [CTLine] ?? [], corner = CTFrameGetPath(frame).boundingBox.origin
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
        if let marker, let first = origins.first {
            let line = CTLineCreateWithAttributedString(Ink.plain(marker))
            context.textPosition = CGPoint(x: corner.x - CTLineGetTypographicBounds(line, nil, nil, nil) - 6, y: corner.y + first.y)
            CTLineDraw(line, context)
        }
        for (line, origin) in zip(lines, origins) { links(line, at: CGPoint(x: corner.x + origin.x, y: corner.y + origin.y)) }
    }
    private func links(_ line: CTLine, at origin: CGPoint) {
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            guard let target = (CTRunGetAttributes(run) as? [String: Any])?[Ink.link.rawValue] as? String, let url = URL(string: target) else { continue }
            var ascent: CGFloat = 0, descent: CGFloat = 0
            let length = CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), &ascent, &descent, nil), x = CTLineGetOffsetForStringIndex(line, CTRunGetStringRange(run).location, nil)
            context.setURL(url as CFURL, for: CGRect(x: origin.x + x, y: origin.y - descent, width: length, height: ascent + descent))
        }
    }

    // MARK: Tables

    private static let padding: CGFloat = 5
    private mutating func table(_ header: [[Markdown.Run]], _ rows: [[[Markdown.Run]]]) {
        guard !header.isEmpty else { return }
        let titles = header.map { Ink.text($0, size: 9.5, bold: true) }, cells = rows.map { $0.map { Ink.text($0, size: 9.5) } }
        let columns = widths([titles] + cells, count: header.count), whole = size.height - margin * 2
        let titleHeight = height(titles, columns)
        space(0, keeping: titleHeight + 40)
        row(titles, columns, titleHeight, fill: true)
        for cells in cells {
            let height = height(cells, columns)
            guard height + titleHeight < whole else {
                // A row taller than a page cannot be drawn as one: its cells go one under the other, in full.
                for (title, cell) in zip(titles, cells) { flow(title); flow(cell); space(4) }
                continue
            }
            if top - height < bottom { newPage(); row(titles, columns, titleHeight, fill: true) }
            row(cells, columns, height, fill: false)
        }
    }
    /// The width each column asks for; when they do not fit, the wide ones give way.
    private func widths(_ rows: [[NSAttributedString]], count: Int) -> [CGFloat] {
        let wanted = (0..<count).map { column in
            rows.prefix(200).reduce(CGFloat(24)) { widest, row in column < row.count ? max(widest, CTLineGetTypographicBounds(CTLineCreateWithAttributedString(row[column]), nil, nil, nil) + Self.padding * 2 + 1) : widest }
        }
        let fair = width / CGFloat(count), narrow = wanted.filter { $0 <= fair }.reduce(0, +), wide = wanted.filter { $0 > fair }.reduce(0, +)
        guard narrow + wide > width else { return wanted }
        return wanted.map { $0 <= fair ? $0 : (width - narrow) * $0 / wide }
    }
    private func height(_ cells: [NSAttributedString], _ columns: [CGFloat]) -> CGFloat {
        zip(cells, columns).reduce(CGFloat(12)) { tallest, cell in
            let setter = CTFramesetterCreateWithAttributedString(cell.0)
            return max(tallest, ceil(CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(location: 0, length: 0), nil, CGSize(width: cell.1 - Self.padding * 2, height: .greatestFiniteMagnitude), nil).height))
        } + Self.padding * 2
    }
    private mutating func row(_ cells: [NSAttributedString], _ columns: [CGFloat], _ height: CGFloat, fill: Bool) {
        if fill { context.setFillColor(Ink.fill); context.fill(CGRect(x: margin, y: top - height, width: columns.reduce(0, +), height: height)) }
        var x = margin
        for (cell, column) in zip(cells, columns) {
            // A little extra height: a frame exactly as tall as its text can lose the last line to rounding.
            let box = CGRect(x: x + Self.padding, y: top - height + Self.padding - 2, width: column - Self.padding * 2, height: height - Self.padding * 2 + 2)
            if cell.length > 0 { draw(CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(cell), CFRange(location: 0, length: 0), CGPath(rect: box, transform: nil), nil)) }
            x += column
        }
        top -= height
        line(at: top)
    }
}

/// Fonts and colours of a document. Always dark on white: it is meant for paper.
private enum Ink {
    static let black = CGColor(gray: 0.11, alpha: 1), soft = CGColor(gray: 0.38, alpha: 1), line = CGColor(gray: 0.8, alpha: 1), fill = CGColor(gray: 0.955, alpha: 1), blue = CGColor(red: 0.03, green: 0.33, blue: 0.72, alpha: 1)
    static let link = NSAttributedString.Key("AsterLink")

    static func text(_ runs: [Markdown.Run], size: CGFloat = 11, bold: Bool = false, color: CGColor = black) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for run in runs {
            var attributes = base(font(size, bold: bold || run.bold, italic: run.italic, code: run.code), color: run.link == nil ? color : blue)
            if run.strike { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let target = run.link { attributes[link] = target }
            result.append(NSAttributedString(string: run.text, attributes: attributes))
        }
        return result
    }
    static func plain(_ text: String, size: CGFloat = 11, color: CGColor = black) -> NSAttributedString { NSAttributedString(string: text, attributes: base(.systemFont(ofSize: size), color: color)) }
    static func code(_ text: String) -> NSAttributedString { NSAttributedString(string: text, attributes: base(.monospacedSystemFont(ofSize: 9, weight: .regular), color: black)) }

    private static func base(_ font: NSFont, color: CGColor) -> [NSAttributedString.Key: Any] {
        [.font: font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): color, NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraph(font.pointSize * 0.28)]
    }
    private static func font(_ size: CGFloat, bold: Bool, italic: Bool, code: Bool) -> NSFont {
        if code { return .monospacedSystemFont(ofSize: size * 0.92, weight: bold ? .semibold : .regular) }
        let font = NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
        return italic ? NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(.italic), size: size) ?? font : font
    }
    private static func paragraph(_ spacing: CGFloat) -> CTParagraphStyle {
        withUnsafePointer(to: spacing) { pointer in
            CTParagraphStyleCreate([CTParagraphStyleSetting(spec: .lineSpacingAdjustment, valueSize: MemoryLayout<CGFloat>.size, value: pointer)], 1)
        }
    }
}
