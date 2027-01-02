import ApplicationServices
import AsterFlow
import Foundation

/// The controls of one window, kept up to date with as few messages as possible.
///
/// Every read costs a round trip to the app's main thread, so a refresh reads, in this order: what
/// notifications marked, what is known to change silently, what was left unread, and then a short
/// slice of the rest in rotation. That slice finds changes the app never announced.
/// Lives on the accessibility thread; not Sendable on purpose.
final class WindowTree {
    final class Entry {
        let element: AXElement
        let id: NodeID
        weak var parent: Entry?
        var children: [Entry] = []
        /// The children as the app reported them, to notice changes without reading them.
        var reported: [AXElement] = []
        var node: UINode
        var subrole = ""
        /// A label taken from another control, read once.
        var borrowed: String?
        /// The part of the screen where its children can be seen.
        var clip = UIRect(x: 0, y: 0, width: 0, height: 0)
        var isRead = false, isIgnored = false, isAlive = true
        /// Its first read failed, as in a page that is still loading: unknown, not uninteresting.
        var isUnanswered = false
        /// A popover or sheet: it may hang outside its window.
        var floats = false
        var lastRead: UInt64 = 0
        /// Refreshes left in which it is read again because it changed without a notification.
        var restless = 0
        init(_ element: AXElement, id: NodeID, parent: Entry?) { self.element = element; self.id = id; self.parent = parent; node = UINode(id: id, role: .other) }
        var role: UIRole { node.role }
        var isHidden: Bool { node.state.contains(.offscreen) }
    }
    enum Change { case content, subtree, removed }

    let root: Entry
    let visibleOnly: Bool
    private var entries: [AXElement: Entry] = [:]
    private var urgent: [Entry] = []
    private var unread: [Entry] = []
    private var order: [Entry] = []
    private var cursor = 0
    private var pass: UInt64 = 1
    private var changed = true
    private var lists: [ListKey: AXAttributes] = [:]
    private struct ListKey: Hashable { var role: UIRole; var titled: Bool; var labelled: Bool; var scrolled: Bool }

    private(set) var nodes: [UINode] = []
    private(set) var url: String?
    private(set) var isTruncated = false
    /// When every control had been read again; nil until the first complete pass.
    private(set) var checked: ContinuousClock.Instant?
    /// The next refreshes read everything again instead of a slice.
    var needsFullPass = false { didSet { if needsFullPass { owed = .max } } }
    private var owed = 0
    /// Messages sent, for measuring.
    private(set) var messages = 0
    var count: Int { entries.count }
    private let ask: (AXElement, AXAttributes) -> AXReply

    init(window: AXElement, visibleOnly: Bool, registry: inout NodeRegistry, ask: @escaping (AXElement, AXAttributes) -> AXReply = { $0.read($1) }) {
        self.ask = ask
        root = Entry(window, id: registry.id(for: window), parent: nil)
        self.visibleOnly = visibleOnly
        entries[window] = root; unread = [root]
    }

    /// Nothing is waiting to be read.
    var isSettled: Bool { urgent.isEmpty && unread.isEmpty && !needsFullPass && !changed }
    func entry(_ element: AXElement) -> Entry? { entries[element] }

    /// Reads this control first in the next refreshes: it was just operated.
    func watchClosely(_ element: AXElement) { entries[element]?.restless = 40 }

    func mark(_ element: AXElement, _ change: Change) -> Bool {
        guard let entry = entries[element] else { return false }
        switch change {
        case .content: urgent.append(entry)
        case .subtree:
            urgent.append(entry)
            var stack = entry.children, found = 0
            while let next = stack.popLast() {
                found += 1
                if found > 60 { needsFullPass = true; break }
                urgent.append(next); stack += next.children
            }
        case .removed: if entry === root { return false } else { remove(entry) }
        }
        return true
    }

    // MARK: Refresh

    /// Returns true when the contents changed. Stops at the deadline and continues there next time.
    func refresh(until deadline: ContinuousClock.Instant, slice: Duration, limit: Int, focused: AXElement?, registry: inout NodeRegistry) throws(AXFault) -> Bool {
        let clock = ContinuousClock()
        pass &+= 1
        urgent += order.lazy.filter { $0.restless > 0 }
        var index = 0
        defer { urgent.removeFirst(min(index, urgent.count)) }
        while index < urgent.count, clock.now < deadline {
            let entry = urgent[index]
            if entry.lastRead != pass { try visit(entry, announced: entry.restless == 0, &registry) }
            index += 1
        }
        try readPending(until: deadline, limit: limit, &registry)
        if clock.now < deadline {
            try recheck(until: needsFullPass ? deadline : min(deadline, clock.now + slice), &registry)
            try readPending(until: deadline, limit: limit, &registry)
        }
        if focusChanged(focused) { changed = true }
        guard changed else { return false }
        changed = false
        return assemble(focused: focused)
    }

    private func readPending(until deadline: ContinuousClock.Instant, limit: Int, _ registry: inout NodeRegistry) throws(AXFault) {
        let clock = ContinuousClock()
        var head = 0
        defer { unread.removeFirst(head); isTruncated = !unread.isEmpty }
        // Breadth first: when time runs out, what is missing is detail and not a whole side of the window.
        while head < unread.count, entries.count - unread.count + head < limit, clock.now < deadline {
            let entry = unread[head]
            // When the app is too busy to answer, it stays first in the queue. Nothing else would ask for
            // it again, and what it contains, often a whole page, would be missing for good.
            if entry.isAlive, !entry.isRead { try visit(entry, announced: true, &registry) }
            head += 1
        }
    }

    private func recheck(until deadline: ContinuousClock.Instant, _ registry: inout NodeRegistry) throws(AXFault) {
        let clock = ContinuousClock()
        var left = needsFullPass ? min(owed, order.count) : order.count
        defer { if needsFullPass { owed = left; if left == 0 { needsFullPass = false } } }
        while left > 0, clock.now < deadline {
            if cursor >= order.count { cursor = 0 }
            let entry = order[cursor]
            if entry.isAlive, entry.lastRead != pass { try visit(entry, announced: false, &registry) }
            cursor += 1; left -= 1
            if cursor == order.count { checked = clock.now }
        }
        if left == 0 { checked = clock.now }
    }

    private func visit(_ entry: Entry, announced: Bool, _ registry: inout NodeRegistry) throws(AXFault) {
        guard entry.isAlive else { return }
        entry.lastRead = pass
        let before = entry.node, children = entry.reported.count, wasRead = entry.isRead, wasIgnored = entry.isIgnored
        do { try load(entry, &registry) } catch {
            guard error == .gone, entry !== root else { throw error }
            return remove(entry)
        }
        let differs = before != entry.node || children != entry.reported.count || wasIgnored != entry.isIgnored
        if differs || !wasRead { changed = true }
        if differs, wasRead, !announced { entry.restless = 40 } else if entry.restless > 0 { entry.restless = differs ? 40 : entry.restless - 1 }
    }

    // MARK: One control

    private func load(_ entry: Entry, _ registry: inout NodeRegistry) throws(AXFault) {
        let old = entry.node
        let scrolled = visibleOnly && (entry.parent?.role == .scrollArea || [.table, .outline, .list].contains(old.role))
        let base = scrolled ? AXRoles.scrolled : AXRoles.core
        // Once the role is known one message is enough, except for fields: their role decides whether
        // the value may be read at all, and a page can turn a field into a password at any time.
        let once = entry.isRead && !entry.isIgnored && !AXRoles.isText(old.role) && old.role != .secureField
        let key = ListKey(role: old.role, titled: !entry.subrole.isEmpty, labelled: !old.label.isEmpty && entry.borrowed == nil, scrolled: scrolled)
        let extra = once ? list(key, base, entry.subrole) : nil
        guard let reply = try read(entry.element, extra ?? base) else {
            // What is already known of it stays until it answers or its container drops it.
            if !entry.isRead { entry.isRead = true; entry.isIgnored = true; entry.isUnanswered = true }
            return
        }

        let raw = reply.string("AXRole")
        entry.isRead = true; entry.isUnanswered = false
        entry.isIgnored = AXRoles.ignored.contains(raw) || raw == "AXMenu" || raw == "AXMenuBar"
        guard !entry.isIgnored else { return adopt([], entry, &registry) }
        entry.subrole = reply.string("AXSubrole")
        var role = AXRoles.role(raw, entry.subrole)
        if role == .textField, reply.isUnknown("AXSubrole") { role = .secureField }

        var node = UINode(id: entry.id, role: role, identifier: AXText.short(reply.string("AXIdentifier"), 200), abilities: AXRoles.abilities(role))
        node.frame = reply.frame ?? old.frame
        node.label = AXText.short(reply.string("AXTitle"), 400)
        if node.label.isEmpty { node.label = AXText.short(reply.string("AXDescription"), 400) }
        if reply.bool("AXEnabled") == false { node.state.insert(.disabled) }
        let region = entry.parent?.clip ?? node.frame
        entry.floats = entry === root || role == .sheet || raw == "AXPopover"
        if !entry.floats, !node.frame.isEmpty, !node.frame.intersects(region) { node.state.insert(.offscreen) }

        var detail: AXReply? = extra == nil ? nil : reply
        if extra == nil, let list = AXRoles.detail(role, subrole: entry.subrole, labelled: !node.label.isEmpty) { detail = try read(entry.element, list) }
        if let detail { try describe(&node, entry, detail) }
        entry.node = node
        entry.clip = clip(entry, inside: region)
        if old.frame != node.frame, !entry.children.isEmpty { follow(entry, from: old.frame) }
        try adopt(children(of: entry, reply, scrolled: scrolled), entry, &registry)
    }

    private func read(_ element: AXElement, _ list: AXAttributes) throws(AXFault) -> AXReply? {
        messages += 1
        let reply = ask(element, list)
        if let fault = AXFault(reply.error) { throw fault }
        return reply.error == .success ? reply : nil
    }

    private func list(_ key: ListKey, _ base: AXAttributes, _ subrole: String) -> AXAttributes {
        if let list = lists[key] { return list }
        let list = AXRoles.detail(key.role, subrole: subrole, labelled: key.labelled).map { base + $0 } ?? base
        lists[key] = list
        return list
    }

    private func describe(_ node: inout UINode, _ entry: Entry, _ detail: AXReply) throws(AXFault) {
        let value = AXText.short(detail.string("AXValue"))
        switch node.role {
        case .text, .heading:
            // What is written is its name.
            if !value.isEmpty { node.label = value }
        case .checkbox, .radio, .toggle:
            node.value = value
            if detail.number("AXValue") ?? 0 != 0 { node.state.insert(.checked) }
        case .tab: if detail.number("AXValue") ?? 0 != 0 { node.state.insert(.selected) }
        case .textArea:
            node.value = try areaText(entry.element, detail)
            if entry.borrowed == nil, !entry.element.canSet("AXValue") { node.abilities.subtract([.setValue]) }
        case .webArea: if entry.parent.map({ !Self.isInsidePage($0) }) ?? true { url = page(detail.string("AXURL")) }
        case .row, .cell: if detail.bool("AXSelected") == true { node.state.insert(.selected) }
        case .secureField: break
        default: node.value = value
        }
        if detail.bool("AXExpanded") == true || detail.bool("AXDisclosing") == true { node.state.insert(.expanded) }
        guard node.label.isEmpty, node.role != .row, node.role != .cell else { return }
        if entry.borrowed == nil { entry.borrowed = try borrow(detail) }
        node.label = entry.borrowed ?? ""
    }

    private func areaText(_ element: AXElement, _ detail: AXReply) throws(AXFault) -> String {
        messages += 1
        if let count = detail.number("AXNumberOfCharacters"), Int(count) > AXText.limit {
            let visible = detail.range("AXVisibleCharacterRange") ?? CFRange(location: 0, length: AXText.limit)
            return AXText.clean(element.text(in: CFRange(location: visible.location, length: min(visible.length, AXText.limit))) ?? "")
        }
        return try read(element, AXRoles.value)?.string("AXValue") ?? ""
    }

    /// The text of the control that names this one, then its placeholder or its help.
    private func borrow(_ detail: AXReply) throws(AXFault) -> String {
        if let title = detail.element("AXTitleUIElement") {
            messages += 1
            let reply = title.read(AXAttributes(["AXValue", "AXTitle"]))
            for text in [reply.string("AXValue"), reply.string("AXTitle")] where !text.isEmpty { return AXText.short(text, 400) }
        }
        for name in ["AXPlaceholderValue", "AXHelp", "AXRoleDescription"] where !detail.string(name).isEmpty { return AXText.short(detail.string(name), 400) }
        return ""
    }

    /// Web content: what is written there must look typed, or the page does not notice.
    static func isInsidePage(_ entry: Entry) -> Bool {
        var next: Entry? = entry
        while let current = next { if current.role == .webArea { return true }; next = current.parent }
        return false
    }
    private func page(_ url: String) -> String? { ["http://", "https://", "file://"].contains { url.hasPrefix($0) } ? url : nil }

    private func clip(_ entry: Entry, inside region: UIRect) -> UIRect {
        let node = entry.node
        if entry.floats { return node.frame }
        return [.scrollArea, .webArea, .table, .outline, .list].contains(node.role) && !node.frame.isEmpty ? node.frame.intersection(region) : region
    }

    // MARK: Children

    private func children(of entry: Entry, _ reply: AXReply, scrolled: Bool) throws(AXFault) -> [AXElement] {
        let node = entry.node
        guard AXRoles.opens(node.role, labelled: !node.label.isEmpty), !(visibleOnly && entry.isHidden) else { return [] }
        var found = reply.elements("AXVisibleRows") ?? reply.elements("AXVisibleChildren") ?? reply.elements("AXChildren")
        if found == nil, scrolled { found = try read(entry.element, AXAttributes(["AXChildren"]))?.elements("AXChildren") }
        guard var children = found else { return [] }
        if visibleOnly, children.count > 64 { children = try visible(children, in: entry.clip) }
        if let header = reply.element("AXHeader"), !children.contains(header) { children.insert(header, at: 0) }
        return children
    }

    /// Long lists come in screen order, so the visible part is found by halving instead of reading every child.
    private func visible(_ children: [AXElement], in clip: UIRect) throws(AXFault) -> [AXElement] {
        let cap = 400
        guard !clip.isEmpty, let first = try frame(children[0]), let last = try frame(children[children.count - 1]), last.y - first.y > clip.height / 2 else {
            return Array(children.prefix(cap))
        }
        func firstIndex(_ test: (UIRect) -> Bool) throws(AXFault) -> Int {
            var low = 0, high = children.count
            while low < high {
                let middle = (low + high) / 2
                // A child without a frame says nothing; treat it as before the edge.
                if let frame = try frame(children[middle]), test(frame) { high = middle } else { low = middle + 1 }
            }
            return low
        }
        let start = try firstIndex { $0.y + $0.height > clip.y }
        let end = try firstIndex { $0.y >= clip.y + clip.height }
        guard start < end else { return Array(children.prefix(cap)) }
        return Array(children[max(0, start - 1)..<min(children.count, min(end + 1, start + cap))])
    }
    private func frame(_ element: AXElement) throws(AXFault) -> UIRect? { try read(element, AXRoles.geometry)?.frame }

    private func adopt(_ reported: [AXElement], _ entry: Entry, _ registry: inout NodeRegistry) {
        guard reported != entry.reported else { return }
        let old = entry.children
        var kept = Set<ObjectIdentifier>()
        entry.reported = reported
        entry.children = reported.map { element in
            if let known = entries[element], known.isAlive, known.parent === entry { kept.insert(ObjectIdentifier(known)); return known }
            if let moved = entries[element], moved !== root { detach(moved) }
            let child = Entry(element, id: registry.id(for: element), parent: entry)
            entries[element] = child; unread.append(child)
            return child
        }
        for child in old where !kept.contains(ObjectIdentifier(child)) { detach(child) }
        changed = true
    }

    /// Moves everything inside along with its container, without asking the app.
    private func follow(_ entry: Entry, from old: UIRect) {
        let frame = entry.node.frame
        guard old.width == frame.width, old.height == frame.height else { urgent += entry.children; return }
        let dx = frame.x - old.x, dy = frame.y - old.y
        var stack = entry.children
        while let next = stack.popLast() {
            guard next.isRead, !next.isIgnored else { continue }
            next.node.frame = next.node.frame.moved(dx, dy)
            let region = next.parent?.clip ?? next.node.frame, wasHidden = next.isHidden
            if !next.floats, !next.node.frame.isEmpty, !next.node.frame.intersects(region) { next.node.state.insert(.offscreen) } else { next.node.state.remove(.offscreen) }
            next.clip = clip(next, inside: region)
            // Now in view for the first time, or a list whose visible rows are others.
            if wasHidden != next.isHidden || [.table, .outline, .list].contains(next.role) { urgent.append(next) }
            stack += next.children
        }
        changed = true
    }

    private func remove(_ entry: Entry) {
        if let parent = entry.parent {
            parent.children.removeAll { $0 === entry }
            parent.reported.removeAll { $0 == entry.element }
        }
        detach(entry); changed = true
    }
    private func detach(_ entry: Entry) {
        var stack = [entry]
        while let next = stack.popLast() {
            next.isAlive = false
            if entries[next.element] === next { entries[next.element] = nil }
            stack += next.children
        }
    }

    // MARK: Result

    private func focusChanged(_ element: AXElement?) -> Bool {
        let id = element.flatMap { entries[$0]?.id }
        return id != nodes.first { $0.state.contains(.focused) }?.id
    }

    private func assemble(focused: AXElement?) -> Bool {
        var result: [UINode] = []; result.reserveCapacity(nodes.count + 16)
        var visited: [Entry] = []; visited.reserveCapacity(order.count + 16)
        let focus = focused.flatMap { entries[$0]?.id }
        func emit(_ entry: Entry, _ parent: NodeID?) {
            guard entry.isRead, !entry.isIgnored || entry.isUnanswered else { return }
            visited.append(entry)
            guard !entry.isIgnored else { return }
            let keeps = isWorthShowing(entry)
            if keeps {
                var node = entry.node
                node.parent = parent
                if node.id == focus { node.state.insert(.focused) }
                if node.label.isEmpty, [.row, .cell, .button, .link, .tab, .heading].contains(node.role) { node.label = innerText(entry) }
                result.append(node)
            }
            for child in inOrder(entry) { emit(child, keeps ? entry.id : parent) }
        }
        emit(root, nil)
        order = visited
        guard result != nodes else { return false }
        nodes = result
        return true
    }
    private func isWorthShowing(_ entry: Entry) -> Bool {
        let node = entry.node
        if visibleOnly, entry.isHidden { return false }
        return switch node.role {
        case .group, .other, .image: !node.label.isEmpty || !node.identifier.isEmpty
        case .cell: !node.label.isEmpty
        case .text, .heading: !node.label.isEmpty || !entry.children.isEmpty
        default: true
        }
    }
    /// Pages and lists already come in reading order; AppKit gives views in the order they were added.
    private func inOrder(_ entry: Entry) -> [Entry] {
        guard entry.children.count > 1, ![.webArea, .table, .outline, .list, .row, .toolbar].contains(entry.role), !Self.isInsidePage(entry) else { return entry.children }
        return ReadingOrder.sorted(entry.children.map(\.node.frame)).map { entry.children[$0] }
    }
    /// A row is called by the first text in it.
    private func innerText(_ entry: Entry) -> String {
        var stack = Array(entry.children.reversed())
        while let next = stack.popLast() {
            if !next.node.label.isEmpty { return AXText.short(next.node.label, 160) }
            if next.role == .textField, !next.node.value.isEmpty { return AXText.short(next.node.value, 160) }
            stack += next.children.reversed()
        }
        return ""
    }
}
