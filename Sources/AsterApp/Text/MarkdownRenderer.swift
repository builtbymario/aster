import AppKit
import AsterKit

extension NSAttributedString.Key {
    /// Drawn but never copied: labels and padding of code blocks.
    static let asterDecoration = NSAttributedString.Key("asterDecoration")
    /// What is copied in place of a drawn object, such as a table.
    static let asterCopy = NSAttributedString.Key("asterCopy")
}

/// Turns Markdown blocks into text for `AnswerTextView`, which draws what the text system cannot:
/// code backgrounds, quote bars, rules and tables.
struct MarkdownRenderer {
    struct Decoration {
        enum Kind { case code(String), quote(CGFloat), rule, table(TableMetrics) }
        var kind: Kind
        var range: NSRange
    }
    struct Output { var text = NSMutableAttributedString(); var decorations: [Decoration] = [] }

    static let codeHeader: CGFloat = 30
    static let codeFooter: CGFloat = 12
    static let indentStep: CGFloat = 24
    let size: CGFloat
    private let regular: NSFont, mono: NSFont, inlineMono: NSFont

    init(size: CGFloat = Theme.readingSize) {
        self.size = size
        regular = .systemFont(ofSize: size)
        mono = .monospacedSystemFont(ofSize: size - 2, weight: .regular)
        inlineMono = .monospacedSystemFont(ofSize: size - 1.5, weight: .regular)
    }

    /// `previous` nil means that this is the first block. Any other starts with the line break that ends the one before.
    func block(_ block: MarkdownBlock, after previous: MarkdownBlock?) -> Output {
        var writer = Writer(renderer: self, started: previous != nil)
        writer.gap = previous.map { Self.gap(from: $0, to: block) } ?? 0
        writer.write(block, Place())
        return writer.output
    }
    private static func gap(from previous: MarkdownBlock, to next: MarkdownBlock) -> CGFloat {
        if case .heading = previous { return 6 }
        switch next {
        case .heading(let level, _): return level <= 2 ? 22 : 16
        case .rule: return 16
        case .code, .table: return 12
        default: break
        }
        switch previous { case .code, .table, .rule: return 14; default: return 10 }
    }

    /// Where a block is: inside which list or quote.
    fileprivate struct Place { var indent: CGFloat = 0; var color: NSColor = Theme.Native.ink }

    fileprivate struct Writer {
        let renderer: MarkdownRenderer
        var output = Output()
        /// Whether a line break has to come before the next line.
        var started: Bool
        /// Space before the next line.
        var gap: CGFloat = 0
        private var last: [NSAttributedString.Key: Any] = [:]
        /// A list marker waiting for the first line of its item.
        private var marker: NSAttributedString?

        init(renderer: MarkdownRenderer, started: Bool) { self.renderer = renderer; self.started = started }

        mutating func write(_ block: MarkdownBlock, _ place: Place) {
            let size = renderer.size
            switch block {
            case .paragraph(let runs): line(renderer.text(runs, font: renderer.regular, color: place.color), place)
            case .heading(let level, let runs):
                let font = NSFont.systemFont(ofSize: size + [6, 3, 1, 0, 0, 0][min(max(level, 1), 6) - 1], weight: .semibold)
                line(renderer.text(runs, font: font, color: place.color), place) { $0.lineSpacing = 2; $0.headerLevel = level }
            case .math(let text): line(NSAttributedString(string: text, attributes: [.font: renderer.serif(size + 1), .foregroundColor: place.color]), Place(indent: place.indent + 16, color: place.color))
            case .code(let language, let text): code(text, language, place)
            case .quote(let blocks):
                let inner = Place(indent: place.indent + 16, color: Theme.Native.inkSoft), start = output.text.length + (started ? 1 : 0)
                for (index, child) in blocks.enumerated() { if index > 0 { gap = 6 }; write(child, inner) }
                decorate(.quote(place.indent), from: start)
            case .list(let items): for (index, item) in items.enumerated() { if index > 0 { gap = item.blocks.count > 1 ? 8 : 5 }; list(item, place) }
            case .rule: fixed("\u{200B}", height: 1, place); decorate(.rule, from: output.text.length - 1)
            case .table(let table): self.table(table, place)
            }
        }
        private mutating func list(_ item: MarkdownItem, _ place: Place) {
            let symbol = switch item.marker { case .bullet: "•"; case .number(let number): "\(number)."; case .task(let done): done ? "☑︎" : "☐" }
            marker = NSAttributedString(string: "\t" + symbol + "\t", attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: renderer.size, weight: .regular), .foregroundColor: Theme.Native.inkSoft])
            let inner = Place(indent: place.indent + MarkdownRenderer.indentStep, color: place.color)
            if item.blocks.isEmpty { line(NSAttributedString(string: " ", attributes: [.font: renderer.regular]), inner) }
            for (index, block) in item.blocks.enumerated() { if index > 0 { gap = 6 }; write(block, inner) }
            marker = nil
        }
        private mutating func code(_ text: String, _ language: String, _ place: Place) {
            let start = output.text.length + (started ? 1 : 0)
            fixed(language.isEmpty ? L("código") : language, height: MarkdownRenderer.codeHeader, place, inset: 12, raise: 7)
            let content = NSMutableAttributedString(string: text.isEmpty ? " " : text, attributes: [.font: renderer.mono, .foregroundColor: Theme.Native.ink])
            for span in SyntaxHighlighter.spans(text, language: language) {
                let color = switch span.kind { case .comment: Theme.Native.inkSoft; case .string: Theme.Native.positive; case .number: Theme.Native.warning; case .keyword: Theme.Native.accent }
                content.addAttribute(.foregroundColor, value: color, range: span.range)
            }
            line(content, Place(indent: place.indent + 12)) { $0.lineSpacing = 3; $0.headIndent += 16; $0.tailIndent = -12 }
            fixed("\u{200B}", height: MarkdownRenderer.codeFooter, place)
            decorate(.code(text), from: start)
        }
        private mutating func table(_ table: MarkdownTable, _ place: Place) {
            let metrics = TableMetrics(table, renderer: renderer), object = NSTextAttachment()
            object.image = NSImage(size: NSSize(width: 1, height: 1))
            object.bounds = CGRect(x: 0, y: 0, width: 1, height: metrics.height)
            let text = NSMutableAttributedString(attachment: object)
            text.addAttributes([.asterCopy: table.plain, .font: renderer.regular], range: NSRange(location: 0, length: text.length))
            line(text, place) { $0.lineSpacing = 0 }
            decorate(.table(metrics), from: output.text.length - 1)
        }

        /// A line of exact height that is not part of the text.
        private mutating func fixed(_ text: String, height: CGFloat, _ place: Place, inset: CGFloat = 0, raise: CGFloat = 0) {
            let content = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: raise > 0 ? 11 : 1), .foregroundColor: Theme.Native.inkSoft, .asterDecoration: true, .baselineOffset: raise])
            line(content, Place(indent: place.indent + inset)) { $0.minimumLineHeight = height; $0.maximumLineHeight = height; $0.lineSpacing = 0 }
        }
        private mutating func line(_ content: NSAttributedString, _ place: Place, _ adjust: (NSMutableParagraphStyle) -> Void = { _ in }) {
            if started { output.text.append(NSAttributedString(string: "\n", attributes: last)) }
            started = true
            let style = NSMutableParagraphStyle(), text = NSMutableAttributedString()
            style.lineSpacing = (renderer.size * 0.32).rounded()
            style.paragraphSpacingBefore = gap; gap = 0
            style.headIndent = place.indent; style.firstLineHeadIndent = place.indent
            if let marker {
                text.append(marker); self.marker = nil
                let outer = place.indent - MarkdownRenderer.indentStep
                style.firstLineHeadIndent = outer
                style.tabStops = [NSTextTab(textAlignment: .right, location: outer + 17), NSTextTab(textAlignment: .left, location: place.indent)]
            }
            adjust(style)
            text.append(content)
            text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
            output.text.append(text)
            last = text.length > 0 ? text.attributes(at: text.length - 1, effectiveRange: nil).filter { $0.key != .link && $0.key != .attachment && $0.key != .asterCopy && $0.key != .backgroundColor } : [:]
        }
        private mutating func decorate(_ kind: Decoration.Kind, from start: Int) {
            output.decorations.append(.init(kind: kind, range: NSRange(location: start, length: output.text.length - start)))
        }
    }

    // MARK: Runs

    func text(_ runs: [InlineRun], font: NSFont, color: NSColor) -> NSMutableAttributedString {
        let result = NSMutableAttributedString()
        for run in runs {
            var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: color]
            if run.style.contains(.code) {
                attributes[.font] = inlineMono; attributes[.backgroundColor] = Theme.Native.selected
            } else if run.style.contains(.math) {
                attributes[.font] = serif(font.pointSize)
            } else {
                var traits: NSFontDescriptor.SymbolicTraits = []
                if run.style.contains(.bold) { traits.insert(.bold) }
                if run.style.contains(.italic) { traits.insert(.italic) }
                attributes[.font] = traits.isEmpty ? font : NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(traits)), size: font.pointSize) ?? font
            }
            if run.style.contains(.strike) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link, let url = SafeLink.url(link) { attributes[.link] = url; attributes[.toolTip] = link }
            // A line separator breaks the line without starting a paragraph.
            result.append(NSAttributedString(string: run.text.replacingOccurrences(of: "\n", with: "\u{2028}"), attributes: attributes))
        }
        return result
    }
    func serif(_ size: CGFloat) -> NSFont {
        let base = NSFont.systemFont(ofSize: size)
        return base.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: size) } ?? base
    }
}

/// Answers may contain addresses written by strangers: only web pages and mail open.
nonisolated enum SafeLink {
    static func url(_ text: String) -> URL? {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else { return nil }
        return url
    }
}

/// Column widths, row heights and texts of a table, computed once.
final class TableMetrics {
    let table: MarkdownTable
    let cells: [[NSAttributedString]]
    let widths: [CGFloat]
    let heights: [CGFloat]
    var width: CGFloat { widths.reduce(0, +) }
    var height: CGFloat { heights.reduce(0, +) }
    static let pad = NSSize(width: 12, height: 7)
    private static let widest: CGFloat = 300

    init(_ table: MarkdownTable, renderer: MarkdownRenderer) {
        self.table = table
        let body = NSFont.monospacedDigitSystemFont(ofSize: renderer.size - 1, weight: .regular), head = NSFont.systemFont(ofSize: renderer.size - 1, weight: .semibold)
        func cell(_ runs: [InlineRun], _ font: NSFont, _ alignment: MarkdownTable.Alignment) -> NSAttributedString {
            let text = renderer.text(runs, font: font, color: Theme.Native.ink), style = NSMutableParagraphStyle()
            style.alignment = switch alignment { case .leading: .natural; case .center: .center; case .trailing: .right }
            text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
            return text
        }
        let cells = [zip(table.header, table.alignments).map { cell($0, head, $1) }] + table.rows.map { zip($0, table.alignments).map { cell($0, body, $1) } }
        let widths = table.alignments.indices.map { column in min(Self.widest, cells.map { ceil($0[column].size().width) }.max() ?? 0) + Self.pad.width * 2 }
        self.cells = cells; self.widths = widths
        heights = cells.map { row in
            (zip(row, widths).map { ceil($0.boundingRect(with: NSSize(width: $1 - Self.pad.width * 2 + 1, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading]).height) }.max() ?? 0) + Self.pad.height * 2 + 1
        }
    }
}
