import AppKit
import AsterKit

/// A whole answer in one text view, so a selection runs from the first word to the last. Uses the
/// classic layout manager: exact heights and cheap edits at the end while a model writes.
final class AnswerTextView: NSTextView {
    private struct Part { var length: Int; var decorations: [MarkdownRenderer.Decoration] }
    private let backing: NSTextStorage
    private let renderer: MarkdownRenderer
    private var document = MarkdownDocument()
    private(set) var source = ""
    private var parts: [Part] = []
    /// Views over the text, by block and position inside it.
    private var overlays: [[NSView]] = []

    init(renderer: MarkdownRenderer = MarkdownRenderer()) {
        self.renderer = renderer
        backing = NSTextStorage()
        let manager = NSLayoutManager(), container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true; container.lineFragmentPadding = 0
        backing.addLayoutManager(manager); manager.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        isEditable = false; isSelectable = true; isRichText = true
        drawsBackground = true; backgroundColor = .clear
        textContainerInset = .zero; isVerticallyResizable = false; isHorizontallyResizable = false
        linkTextAttributes = [.foregroundColor: Theme.Native.accent, .cursor: NSCursor.pointingHand]
        selectedTextAttributes = [.backgroundColor: NSColor.selectedTextBackgroundColor]
        setAccessibilityLabel(L("Respuesta de Aster"))
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    // MARK: Content

    /// Shows this text, touching only what is different from what is on screen.
    func show(_ text: String) {
        guard text != source else { return }
        if !source.isEmpty, text.hasPrefix(source) { append(String(text.dropFirst(source.count))); return }
        source = text
        document = MarkdownDocument(text)
        replaceParts(from: 0)
    }
    func append(_ piece: String) {
        source += piece
        document.append(piece)
        replaceParts(from: document.changedFrom)
    }
    private func replaceParts(from first: Int) {
        let start = parts.prefix(first).reduce(0) { $0 + $1.length }
        parts.removeSubrange(min(first, parts.count)...)
        for view in overlays.dropFirst(first).joined() { view.removeFromSuperview() }
        overlays.removeSubrange(min(first, overlays.count)...)
        let fresh = NSMutableAttributedString()
        for index in first..<document.blocks.count {
            let output = renderer.block(document.blocks[index], after: index == 0 ? nil : document.blocks[index - 1])
            fresh.append(output.text)
            parts.append(Part(length: output.text.length, decorations: output.decorations))
            overlays.append(output.decorations.compactMap(overlay))
        }
        let old = NSRange(location: start, length: backing.length - start), same = Self.commonPrefix(backing, from: start, fresh)
        guard same < old.length || same < fresh.length else { return }
        backing.beginEditing()
        backing.replaceCharacters(in: NSRange(location: start + same, length: old.length - same), with: fresh.attributedSubstring(from: NSRange(location: same, length: fresh.length - same)))
        backing.endEditing()
    }
    /// How much of the text already there is equal, looks included. A growing paragraph or code
    /// block then costs only its new letters.
    static func commonPrefix(_ old: NSAttributedString, from start: Int, _ new: NSAttributedString) -> Int {
        let limit = min(old.length - start, new.length), a = old.string as NSString, b = new.string as NSString
        var position = 0
        while position < limit {
            var oldRun = NSRange(), newRun = NSRange()
            let one = old.attributes(at: start + position, effectiveRange: &oldRun), two = new.attributes(at: position, effectiveRange: &newRun)
            guard (one as NSDictionary).isEqual(to: two) else { return position }
            let end = min(NSMaxRange(oldRun) - start, NSMaxRange(newRun), limit)
            while position < end {
                guard a.character(at: start + position) == b.character(at: position) else { return position }
                position += 1
            }
        }
        return position
    }

    // MARK: Size and what is drawn over the text

    /// Lays out for a width and returns the height it needs.
    func fit(width: CGFloat) -> CGFloat {
        guard let manager = layoutManager, let container = textContainer else { return 0 }
        if frame.width != width { setFrameSize(NSSize(width: width, height: frame.height)) }
        manager.ensureLayout(for: container)
        let height = backing.length == 0 ? 0 : ceil(manager.usedRect(for: container).maxY)
        if frame.height != height { setFrameSize(NSSize(width: width, height: height)) }
        placeOverlays()
        return height
    }
    private func overlay(_ decoration: MarkdownRenderer.Decoration) -> NSView? {
        let view: NSView
        switch decoration.kind {
        case .code(let text): view = CopyButton(text)
        case .table(let metrics): view = TableOverlay(metrics)
        case .quote, .rule: return nil
        }
        addSubview(view)
        return view
    }
    private func placeOverlays() {
        var start = 0
        for (part, views) in zip(parts, overlays) {
            var next = views.makeIterator()
            for decoration in part.decorations {
                let range = NSRange(location: start + decoration.range.location, length: decoration.range.length)
                switch decoration.kind {
                case .code:
                    guard let button = next.next(), let box = codeBox(range) else { continue }
                    button.frame = NSRect(x: box.maxX - 30, y: box.minY + 3, width: 26, height: 24)
                case .table(let metrics):
                    guard let table = next.next() as? TableOverlay, let line = lineRect(range.location) else { continue }
                    let indent = paragraphIndent(range.location)
                    table.fit(NSRect(x: indent, y: line.maxY - metrics.height, width: bounds.width - indent, height: metrics.height))
                case .quote, .rule: continue
                }
            }
            start += part.length
        }
    }
    private func lineRect(_ character: Int) -> NSRect? {
        guard let manager = layoutManager, character < backing.length else { return nil }
        return manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: character), effectiveRange: nil)
    }
    private func paragraphIndent(_ character: Int) -> CGFloat { (backing.attribute(.paragraphStyle, at: character, effectiveRange: nil) as? NSParagraphStyle)?.headIndent ?? 0 }
    /// From the label's line to the padding under the last one. Heights come from the end of each
    /// line, because the start includes the space before the block.
    private func codeBox(_ range: NSRange) -> NSRect? {
        guard let first = lineRect(range.location), let last = lineRect(NSMaxRange(range) - 1) else { return nil }
        let left = paragraphIndent(range.location) - 12, top = first.maxY - MarkdownRenderer.codeHeader
        return NSRect(x: left, y: top, width: bounds.width - left, height: last.maxY - top)
    }
    override func drawBackground(in rect: NSRect) {
        var start = 0
        for part in parts {
            for decoration in part.decorations {
                let range = NSRange(location: start + decoration.range.location, length: decoration.range.length)
                switch decoration.kind {
                case .code:
                    guard let box = codeBox(range), box.intersects(rect) else { continue }
                    Theme.Native.raised.setFill()
                    NSBezierPath(roundedRect: box, xRadius: Theme.Radius.card, yRadius: Theme.Radius.card).fill()
                case .quote(let indent):
                    guard let first = lineRect(range.location), let last = lineRect(NSMaxRange(range) - 1) else { continue }
                    let before = (backing.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle)?.paragraphSpacingBefore ?? 0
                    let top = first.minY + (range.location == 0 ? 0 : before)
                    Theme.Native.inkFaint.withAlphaComponent(0.6).setFill()
                    NSBezierPath(roundedRect: NSRect(x: indent, y: top, width: 3, height: last.maxY - top), xRadius: 1.5, yRadius: 1.5).fill()
                case .rule:
                    guard let line = lineRect(range.location) else { continue }
                    Theme.Native.line.setFill()
                    NSRect(x: 0, y: line.maxY - 1, width: bounds.width, height: 1).fill(using: .sourceOver)
                case .table: continue
                }
            }
            start += part.length
        }
    }

    // MARK: Copying and links

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string, .rtf] }
    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        let selected = NSMutableAttributedString()
        for range in selectedRanges.map(\.rangeValue) { selected.append(clean(range)) }
        guard type == .rtf else { return pboard.setString(selected.string, forType: .string) }
        for key in [NSAttributedString.Key.foregroundColor, .backgroundColor] { selected.removeAttribute(key, range: NSRange(location: 0, length: selected.length)) }
        guard let data = selected.rtf(from: NSRange(location: 0, length: selected.length)) else { return false }
        return pboard.setData(data, forType: .rtf)
    }
    /// The selection as the person expects to paste it: no labels, tables as text, plain line breaks.
    func clean(_ range: NSRange) -> NSAttributedString {
        let result = NSMutableAttributedString()
        backing.enumerateAttributes(in: range) { attributes, run, _ in
            if attributes[.asterDecoration] != nil { return }
            if let text = attributes[.asterCopy] as? String { result.append(NSAttributedString(string: text)) } else { result.append(backing.attributedSubstring(from: run)) }
        }
        result.mutableString.replaceOccurrences(of: "\u{2028}", with: "\n", range: NSRange(location: 0, length: result.length))
        while result.string.hasPrefix("\n") { result.deleteCharacters(in: NSRange(location: 0, length: 1)) }
        return result
    }
    override func clicked(onLink link: Any, at charIndex: Int) { if let url = link as? URL, SafeLink.url(url.absoluteString) != nil { NSWorkspace.shared.open(url) } }
}

/// Copies a block of code and says so for a moment.
private final class CopyButton: NSButton {
    private let text: String
    private var reset: Task<Void, Never>?
    init(_ text: String) {
        self.text = text
        super.init(frame: .zero)
        isBordered = false; imagePosition = .imageOnly; contentTintColor = Theme.Native.inkSoft
        toolTip = L("Copiar código"); setAccessibilityLabel(L("Copiar código"))
        target = self; action = #selector(copyText)
        show("doc.on.doc")
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    private func show(_ symbol: String) { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 12, weight: .regular)) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    @objc private func copyText() {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
        show("checkmark")
        reset?.cancel()
        reset = Task { try? await Task.sleep(for: .seconds(1.5)); if !Task.isCancelled { show("doc.on.doc") } }
    }
}
