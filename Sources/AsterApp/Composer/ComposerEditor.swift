import AppKit
import AsterKit
import SwiftUI

/// The text field of the composer: grows with the text up to eight lines and then scrolls.
struct ComposerEditor: NSViewRepresentable {
    var composer: ComposerModel
    var placeholder: String
    var returnSends: Bool
    /// Changes when the keyboard should come here.
    var focus: Int
    var isRunning: Bool
    var send: () -> Void
    var stop: () -> Void
    var editLast: () -> Void
    @Binding var height: CGFloat
    @Binding var focused: Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let view = ComposerTextView(usingTextLayoutManager: false), scroll = NSScrollView()
        view.delegate = context.coordinator; view.handler = context.coordinator
        view.isRichText = false; view.importsGraphics = false; view.allowsUndo = true; view.drawsBackground = false
        view.font = .systemFont(ofSize: Theme.readingSize); view.textColor = Theme.Native.ink; view.insertionPointColor = Theme.Native.accent
        view.textContainerInset = NSSize(width: 0, height: 2); view.textContainer?.lineFragmentPadding = 0
        view.isVerticallyResizable = true; view.autoresizingMask = [.width]; view.textContainer?.widthTracksTextView = true
        view.isAutomaticQuoteSubstitutionEnabled = false; view.isAutomaticDashSubstitutionEnabled = false
        view.setAccessibilityLabel(L("Mensaje"))
        scroll.documentView = view; scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; scroll.scrollerStyle = .overlay
        scroll.contentView.postsFrameChangedNotifications = true
        context.coordinator.watch(view, scroll)
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let view = scroll.documentView as? ComposerTextView else { return }
        view.placeholder = placeholder
        if view.string != composer.draft.text, !view.hasMarkedText() {
            coordinator.writing = true
            view.string = composer.draft.text
            let caret = min(composer.caretRequest ?? view.string.utf16.count, view.string.utf16.count)
            view.setSelectedRange(NSRange(location: caret, length: 0)); view.scrollRangeToVisible(view.selectedRange())
            coordinator.writing = false
            Task { composer.caretMoved(); coordinator.measure(view) }
        }
        if coordinator.focus != focus { coordinator.focus = focus; view.wantsFocus = true }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerEditor
        var writing = false
        /// The composer takes the keyboard when it appears.
        var focus = -1
        init(_ parent: ComposerEditor) { self.parent = parent }

        func watch(_ view: ComposerTextView, _ scroll: NSScrollView) {
            NotificationCenter.default.addObserver(self, selector: #selector(resized(_:)), name: NSView.frameDidChangeNotification, object: scroll.contentView)
            view.focusChanged = { [weak self] has in Task { if self?.parent.focused != has { self?.parent.focused = has } } }
        }
        @objc private func resized(_ note: Notification) { if let clip = note.object as? NSClipView, let view = clip.documentView as? ComposerTextView { Task { measure(view) } } }
        func measure(_ view: ComposerTextView) {
            guard let manager = view.layoutManager, let container = view.textContainer, let font = view.font else { return }
            manager.ensureLayout(for: container)
            let line = manager.defaultLineHeight(for: font), used = max(line, manager.usedRect(for: container).height)
            let height = ceil(min(used, line * 8)) + 4
            if parent.height != height { parent.height = height }
        }
        func textDidChange(_ notification: Notification) {
            guard !writing, let view = notification.object as? ComposerTextView else { return }
            parent.composer.edited(view.string, caret: view.selectedRange().location)
            measure(view)
        }
        func textViewDidChangeSelection(_ notification: Notification) {
            guard !writing, let view = notification.object as? ComposerTextView, view.string == parent.composer.draft.text else { return }
            parent.composer.caret = view.selectedRange().location
        }
        /// Runs after the input method: Return that confirms a Japanese word never gets here.
        func textView(_ view: NSTextView, doCommandBy selector: Selector) -> Bool {
            let composer = parent.composer, choosing = !composer.suggestions.isEmpty
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                if choosing { composer.acceptHighlighted(); return true }
                if NSApp.currentEvent?.modifierFlags.contains(.shift) == true || !parent.returnSends { view.insertNewlineIgnoringFieldEditor(nil); return true }
                send()
                return true
            case #selector(NSResponder.insertTab(_:)):
                if choosing { composer.acceptHighlighted() } else { view.window?.selectNextKeyView(nil) }
                return true
            case #selector(NSResponder.insertBacktab(_:)): view.window?.selectPreviousKeyView(nil); return true
            case #selector(NSResponder.moveDown(_:)) where choosing: composer.moveHighlight(1); return true
            case #selector(NSResponder.moveUp(_:)) where choosing: composer.moveHighlight(-1); return true
            case #selector(NSResponder.moveUp(_:)) where view.string.isEmpty: parent.editLast(); return true
            case #selector(NSResponder.cancelOperation(_:)):
                if choosing { composer.dismissSuggestions() } else if composer.draft.editing != nil { composer.draft = ComposerDraft() } else if parent.isRunning { parent.stop() } else { return false }
                return true
            default: return false
            }
        }
        func send() { if !parent.isRunning { parent.send() } }
        func attach(_ urls: [URL]) { parent.composer.attach(urls) }
        func attach(_ blob: Blob) { parent.composer.attach(blob) }
    }
}

final class ComposerTextView: NSTextView {
    weak var handler: ComposerEditor.Coordinator?
    var focusChanged: (Bool) -> Void = { _ in }
    var placeholder = "" { didSet { if placeholder != oldValue { needsDisplay = true; setAccessibilityPlaceholderValue(placeholder) } } }
    /// Asked before the view was in a window, or now.
    var wantsFocus = false { didSet { takeFocus() } }

    private func takeFocus() {
        guard wantsFocus, let window else { return }
        wantsFocus = false
        Task { window.makeFirstResponder(self) }
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); takeFocus() }
    override func becomeFirstResponder() -> Bool { let done = super.becomeFirstResponder(); if done { focusChanged(true) }; return done }
    override func resignFirstResponder() -> Bool { let done = super.resignFirstResponder(); if done { focusChanged(false) }; return done }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText(), let font else { return }
        placeholder.draw(at: NSPoint(x: 0, y: textContainerInset.height), withAttributes: [.font: font, .foregroundColor: Theme.Native.inkSoft])
    }
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) { super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange); needsDisplay = true }

    /// ⌘↩ sends whatever Return is set to do.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.charactersIgnoringModifiers == "\r" else { return super.performKeyEquivalent(with: event) }
        handler?.send()
        return true
    }
    /// Reading keys move the conversation, not the message.
    override func pageUp(_ sender: Any?) { nearbyTranscript?.pageUp(sender) }
    override func pageDown(_ sender: Any?) { nearbyTranscript?.pageDown(sender) }
    private var nearbyTranscript: NSScrollView? {
        func find(_ view: NSView) -> NSScrollView? { (view as? TranscriptScrollView) ?? view.subviews.lazy.compactMap(find).first }
        return window?.contentView.flatMap(find)
    }

    // MARK: Pasting. Files and pictures become attachments; anything else, plain text.

    override func paste(_ sender: Any?) {
        let board = NSPasteboard.general
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty { handler?.attach(urls); return }
        if board.string(forType: .string) == nil, let image = Self.picture(board) { handler?.attach(image); return }
        pasteAsPlainText(sender)
    }
    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)), NSPasteboard.general.canReadObject(forClasses: [NSURL.self, NSImage.self]) { return true }
        return super.validateUserInterfaceItem(item)
    }
    private static func picture(_ board: NSPasteboard) -> Blob? {
        let name = L("Imagen pegada") + ".png"
        if let data = board.data(forType: .png) { return Blob(name: name, mimeType: "image/png", data: data) }
        guard let data = board.data(forType: .tiff), let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) else { return nil }
        return Blob(name: name, mimeType: "image/png", data: png)
    }
    /// Files dropped here go to the screen behind, which accepts them anywhere.
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [.string] }
}
