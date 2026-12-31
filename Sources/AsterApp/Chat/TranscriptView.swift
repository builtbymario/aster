import AppKit
import AsterKit
import SwiftUI

/// What the rows and the screen share while a conversation is on screen.
@Observable final class TranscriptState {
    /// Groups the person has opened: "tools" of a message, one tool, a long question.
    var expanded: Set<String> = []
    /// The exchange under the pointer shows its actions.
    var hoveredTurn: UUID?
    var atBottom = true
    /// A file opened in a quick look.
    var preview: URL?
    func toggle(_ key: String) { if expanded.remove(key) == nil { expanded.insert(key) } }
}

/// The conversation, drawing only the rows on screen. AppKit does the scrolling because thousands of
/// rows of unknown height, text written every frame and pages added above need exact positions.
struct TranscriptView: NSViewRepresentable {
    @Environment(AppCore.self) private var core
    var chat: ChatModel
    var rows: [TranscriptRow]
    var state: TranscriptState

    func makeNSView(context: Context) -> TranscriptScrollView { TranscriptScrollView(chat: chat, state: state, core: core) }
    func updateNSView(_ view: TranscriptScrollView, context: Context) {
        view.show(rows)
        if let request = chat.scrollRequest {
            view.perform(request)
            Task { chat.scrollRequest = nil }
        }
    }
    static func dismantleNSView(_ view: TranscriptScrollView, coordinator: ()) { view.detach() }
}

final class TranscriptScrollView: NSScrollView {
    private final class Page: NSView {
        override var isFlipped: Bool { true }
        override func accessibilityChildren() -> [Any]? { subviews.sorted { $0.frame.minY < $1.frame.minY } }
    }
    private let chat: ChatModel
    private let state: TranscriptState
    private let core: AppCore
    private let page = Page()
    private var rows: [TranscriptRow] = []
    private var map = TranscriptLayout<TranscriptRow.ID>()
    private var shown: [TranscriptRow.ID: NSView] = [:]
    private var follower = ScrollFollower()
    private var ready = false
    /// Set while the position changes from code, to tell it from the person's scrolling.
    private var moving = false
    private var arranging = false
    private var viewport = NSSize.zero
    private var remeasure: Set<TranscriptRow.ID> = []

    init(chat: ChatModel, state: TranscriptState, core: AppCore) {
        self.chat = chat; self.state = state; self.core = core
        super.init(frame: .zero)
        drawsBackground = false; hasVerticalScroller = true; autohidesScrollers = true; scrollerStyle = .overlay
        automaticallyAdjustsContentInsets = false
        contentView.drawsBackground = false
        documentView = page
        map.topMargin = Theme.Space.xl; map.bottomMargin = Theme.Space.xl
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(moved), name: NSView.boundsDidChangeNotification, object: contentView)
        page.setAccessibilityElement(true); page.setAccessibilityRole(.list); page.setAccessibilityLabel(L("Conversación"))
        chat.live.sink = { [weak self] _ in self?.liveGrew() }
        ready = true
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func detach() { NotificationCenter.default.removeObserver(self); chat.live.sink = nil }

    // MARK: Geometry

    private var column: CGFloat { min(Theme.Width.reading, max(200, contentView.bounds.width - Theme.Space.xl * 2)) }
    private var left: CGFloat { ((contentView.bounds.width - column) / 2).rounded() }

    override func tile() {
        super.tile()
        guard ready, contentView.bounds.size != viewport else { return }
        let old = viewport, anchor = follower.following ? nil : map.anchor(at: contentView.bounds.minY)
        viewport = contentView.bounds.size
        if old.width != viewport.width {
            map.forgetHeights()
            for case let host as RowHost in shown.values { host.width = column }
        }
        arrange(keeping: anchor)
    }
    @objc private func moved() {
        guard !moving, !arranging, ready else { return }
        // A change of size is not the person scrolling.
        guard contentView.bounds.size == viewport else { return }
        follower.personScrolled(offset: contentView.bounds.minY, viewport: viewport.height, content: page.frame.height)
        arrange(keeping: map.anchor(at: contentView.bounds.minY))
        if contentView.bounds.minY < 800, chat.hasOlder { Task { await chat.loadOlder() } }
    }
    private func scroll(to y: CGFloat) {
        guard abs(contentView.bounds.minY - y) > 0.25 else { return }
        moving = true; defer { moving = false }
        contentView.scroll(to: NSPoint(x: 0, y: y))
        reflectScrolledClipView(contentView)
    }

    // MARK: Rows

    func show(_ next: [TranscriptRow]) {
        guard next != rows else { return }
        let anchor = follower.following ? nil : map.anchor(at: contentView.bounds.minY)
        let before = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        rows = next
        map.set(next.enumerated().map { index, row in (row.id, index == 0 ? 0 : Self.gap(next[index - 1], row), Self.estimate(row, width: column)) })
        for row in next where before[row.id] != row { if let view = shown[row.id] { fill(view, with: row); remeasure.insert(row.id) } }
        arrange(keeping: anchor)
    }
    private static func gap(_ above: TranscriptRow, _ below: TranscriptRow) -> CGFloat {
        switch (above.content, below.content) {
        case (_, .user): Theme.Space.xxl
        case (.user, _): Theme.Space.xl
        case (_, .footer): Theme.Space.xs
        case (_, .approval), (_, .failure): Theme.Space.l
        default: Theme.Space.m
        }
    }
    private static func estimate(_ row: TranscriptRow, width: CGFloat) -> CGFloat {
        func lines(_ text: String, _ width: CGFloat) -> CGFloat { max(1, (CGFloat(text.utf8.count) * 7.2 / max(1, width)).rounded(.up)) }
        return switch row.content {
        case .user(let text, let files, _): 24 + min(12, lines(text, width * 0.7)) * 21 + (files.isEmpty ? 0 : 88)
        case .answer(let text, _): lines(text, width) * 26
        case .media: 180
        case .approval: 220
        case .failure: 64
        default: 26
        }
    }
    private func view(for row: TranscriptRow) -> NSView {
        if let view = shown[row.id] { return view }
        let view: NSView
        if case .answer = row.content { view = AnswerTextView() } else {
            let host = RowHost(row: row, width: column, chat: chat, state: state, core: core)
            host.resized = { [weak self] in self?.rowResized(row.id) }
            view = host
        }
        fill(view, with: row)
        shown[row.id] = view
        page.addSubview(view)
        return view
    }
    private func fill(_ view: NSView, with row: TranscriptRow) {
        if let view = view as? AnswerTextView, case .answer(let text, let live) = row.content { view.show(live ? chat.live.text : text) }
        else if let host = view as? RowHost { host.row = row }
    }
    private func height(of view: NSView) -> CGFloat { (view as? AnswerTextView)?.fit(width: column) ?? (view as? RowHost)?.fit() ?? 0 }

    /// The new words of the answer being written. Off screen there is nothing to draw: the row takes the whole text when it comes back.
    private func liveGrew() {
        guard let index = rows.lastIndex(where: { if case .answer(_, true) = $0.content { true } else { false } }), let view = shown[rows[index].id] as? AnswerTextView else { return }
        view.show(chat.live.text)
        remeasure.insert(rows[index].id)
        arrange(keeping: follower.following ? nil : map.anchor(at: contentView.bounds.minY))
    }
    /// A row changed its size by itself, for example when it was opened.
    private func rowResized(_ id: TranscriptRow.ID) {
        guard !arranging else { return }
        remeasure.insert(id)
        // Together with any other in the same pass, once SwiftUI has finished with this one.
        RunLoop.main.perform { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.remeasure.isEmpty else { return }
                self.arrange(keeping: self.map.anchor(at: self.contentView.bounds.minY))
            }
        }
    }

    /// Measures what is about to be seen, places it and keeps the reader where they were.
    private func arrange(keeping anchor: TranscriptLayout<TranscriptRow.ID>.Anchor?) {
        guard ready, !arranging, viewport.width > 0 else { return }
        arranging = true; defer { arranging = false }
        for id in remeasure { if let index = map.position(of: id), let view = shown[id] { map.setHeight(height(of: view), at: index) } }
        remeasure = []
        var visible = 0..<0
        // Real heights bring other rows into view; it settles in two or three passes.
        for _ in 0..<6 {
            settle(anchor)
            let y = contentView.bounds.minY, margin = viewport.height * 0.6
            visible = map.rows(from: y - margin, to: y + viewport.height + margin)
            var changed = false
            for index in visible where !map.isMeasured(index) || shown[rows[index].id] == nil {
                let view = view(for: rows[index])
                if map.setHeight(height(of: view), at: index) { changed = true }
            }
            if !changed { break }
        }
        settle(anchor)
        let keep = Set(rows[visible].map(\.id))
        for (id, view) in shown where !keep.contains(id) {
            // A selection being made or read aloud keeps its row.
            if map.position(of: id) != nil, let focused = window?.firstResponder as? NSView, focused === view || focused.isDescendant(of: view) { continue }
            view.removeFromSuperview(); shown[id] = nil
        }
        for (id, view) in shown {
            guard let index = map.position(of: id) else { continue }
            let frame = NSRect(x: left, y: map.top(index), width: column, height: map.height(index))
            if view.frame != frame { view.frame = frame }
        }
        let atBottom = contentView.bounds.maxY >= page.frame.height - ScrollFollower.slack
        if state.atBottom != atBottom { Task { [state] in state.atBottom = atBottom } }
    }
    private func settle(_ anchor: TranscriptLayout<TranscriptRow.ID>.Anchor?) {
        let size = NSSize(width: viewport.width, height: max(map.height, viewport.height))
        if page.frame.size != size { moving = true; page.setFrameSize(size); moving = false }
        if follower.following { scroll(to: ScrollFollower.bottom(viewport: viewport.height, content: size.height)) }
        else if let anchor, let y = map.offset(for: anchor) { scroll(to: min(y, ScrollFollower.bottom(viewport: viewport.height, content: size.height))) }
    }

    func perform(_ request: ChatModel.ScrollRequest) {
        switch request {
        case .bottom: follower.follow()
        case .top: follower.release(); scroll(to: 0)
        }
        arrange(keeping: map.anchor(at: contentView.bounds.minY))
    }

    // MARK: Pointer and keyboard

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with event: NSEvent) { hover(at: page.convert(event.locationInWindow, from: nil).y) }
    override func mouseExited(with event: NSEvent) { hover(at: nil) }
    private func hover(at y: CGFloat?) {
        let turn = y.flatMap { y in map.rows(from: y - 6, to: y + 6).first.map { rows[$0].turn } }
        if state.hoveredTurn != turn { state.hoveredTurn = turn }
    }
    override var acceptsFirstResponder: Bool { true }
    override func scrollToEndOfDocument(_ sender: Any?) { perform(.bottom) }
    override func scrollToBeginningOfDocument(_ sender: Any?) { perform(.top) }
}

/// One SwiftUI row, measured for the width of the column.
private final class RowHost: NSHostingView<RowHost.Root> {
    struct Root: View {
        var row: TranscriptRow, width: CGFloat
        var chat: ChatModel, state: TranscriptState, core: AppCore
        var body: some View { TranscriptRowView(row: row, chat: chat, state: state).frame(width: width, alignment: .leading).fixedSize(horizontal: false, vertical: true).environment(core).tint(Theme.accent) }
    }
    var resized: () -> Void = {}
    var row: TranscriptRow { didSet { if row != oldValue { rootView.row = row } } }
    var width: CGFloat { didSet { if width != oldValue { rootView.width = width } } }

    init(row: TranscriptRow, width: CGFloat, chat: ChatModel, state: TranscriptState, core: AppCore) {
        self.row = row; self.width = width
        super.init(rootView: Root(row: row, width: width, chat: chat, state: state, core: core))
        sizingOptions = [.intrinsicContentSize]
    }
    @available(*, unavailable) required init(rootView: Root) { fatalError("made from a row") }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    override func invalidateIntrinsicContentSize() { super.invalidateIntrinsicContentSize(); resized() }
    func fit() -> CGFloat { layoutSubtreeIfNeeded(); return ceil(intrinsicContentSize.height) }
}
