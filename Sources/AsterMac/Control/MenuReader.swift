import AsterFlow
import Foundation

/// The menus of one app. Titles are read once and kept: reading a closed menu runs the app's own code.
final class MenuReader {
    private struct Menu { var item: AXElement; var node: UINode; var items: [UINode] = []; var read: ContinuousClock.Instant? }
    private struct Item { var element: AXElement; var node: UINode; var submenu: AXElement? }
    private let app: AXElement
    private var menus: [Menu] = []
    /// Where a path led last time; the title is checked again before using it.
    private var known: [[String]: AXElement] = [:]
    init(app: AXElement) { self.app = app }

    /// The menu bar and its items, reading at most until the deadline. `complete` is false when time ran out.
    func nodes(until deadline: ContinuousClock.Instant, registry: inout NodeRegistry) throws(AXFault) -> (nodes: [UINode], complete: Bool) {
        let clock = ContinuousClock()
        guard let bar = try titles(&registry) else { return ([], true) }
        var complete = true, result = [UINode(id: bar.id, role: .menuBar)]
        for index in menus.indices {
            // The first menu is Apple's: the same everywhere, and about the Mac rather than the app.
            if index > 0, menus[index].read.map({ clock.now - $0 > .seconds(20) }) ?? true {
                if clock.now < deadline {
                    var items: [UINode] = []
                    let finished = try collect(menus[index].item, parent: menus[index].node.id, depth: 0, into: &items, until: deadline, &registry)
                    menus[index].items = items; menus[index].read = finished ? clock.now : nil
                    complete = complete && finished
                } else { complete = false }
            }
            var node = menus[index].node; node.parent = bar.id
            result.append(node); result += menus[index].items
        }
        return (result, complete)
    }

    /// The items of an open menu, whoever opened it.
    func open(_ menu: AXElement, until deadline: ContinuousClock.Instant, registry: inout NodeRegistry) throws(AXFault) -> [UINode] {
        let id = registry.id(for: menu)
        var node = UINode(id: id, role: .menu), items: [UINode] = []
        node.frame = menu.read(AXRoles.geometry).frame ?? node.frame
        _ = try collect(menu, parent: id, depth: 0, into: &items, until: deadline, &registry, framed: true)
        return [node] + items
    }

    /// The menu item at the end of the path. Exact names only: a wrong menu command can do harm.
    func item(at path: [String], registry: inout NodeRegistry) throws -> AXElement {
        let keys = path.map(AXText.key)
        guard !keys.isEmpty, !keys.contains("") else { throw AsterFailure.menuMissing(path.joined(separator: " › ")) }
        if let element = known[keys], let live = try? read(element, &registry), AXText.key(live.node.label) == keys.last {
            return try enabled(live)
        }
        guard try titles(&registry) != nil, let menu = menus.first(where: { AXText.key($0.node.label) == keys[0] }) else { throw AsterFailure.menuMissing(path[0]) }
        var element = menu.item
        for (index, key) in keys.enumerated().dropFirst() {
            let matches = try items(of: element, &registry).filter { AXText.key($0.node.label) == key }
            let usable = matches.count > 1 ? matches.filter { !$0.node.state.contains(.disabled) } : matches
            guard let match = usable.first, usable.count == 1 else { throw AsterFailure.menuMissing(path[index]) }
            element = match.submenu ?? match.element
            if index == keys.count - 1 { known[keys] = match.element; return try enabled(match) }
        }
        return element
    }
    private func enabled(_ item: Item) throws -> AXElement {
        guard !item.node.state.contains(.disabled) else { throw AsterFailure.disabled(item.node.label) }
        return item.element
    }

    // MARK: Reading

    private func titles(_ registry: inout NodeRegistry) throws(AXFault) -> UINode? {
        let reply = app.read("AXMenuBar")
        if let fault = AXFault(reply.error) { throw fault }
        guard let bar = reply.element("AXMenuBar") else { return nil }
        let items = bar.read("AXChildren").elements("AXChildren") ?? []
        if items != menus.map(\.item) {
            var fresh: [Menu] = []
            for item in items {
                guard let read = try read(item, &registry) else { continue }
                fresh.append(Menu(item: item, node: read.node))
            }
            menus = fresh; known = [:]
        }
        return UINode(id: registry.id(for: bar), role: .menuBar)
    }

    private func collect(_ owner: AXElement, parent: NodeID, depth: Int, into result: inout [UINode], until deadline: ContinuousClock.Instant,
                         _ registry: inout NodeRegistry, framed: Bool = false) throws(AXFault) -> Bool {
        let clock = ContinuousClock()
        for element in children(of: owner) {
            guard clock.now < deadline else { return false }
            guard var item = try read(element, &registry), !item.node.label.isEmpty else { continue }
            item.node.parent = parent
            if framed { item.node.frame = element.read(AXRoles.geometry).frame ?? item.node.frame }
            result.append(item.node)
            // Deeper levels are rare and can be endless (fonts, services, history).
            if let submenu = item.submenu, depth < 1, try !collect(submenu, parent: item.node.id, depth: depth + 1, into: &result, until: deadline, &registry) { return false }
        }
        return true
    }
    private func items(of owner: AXElement, _ registry: inout NodeRegistry) throws(AXFault) -> [Item] {
        var result: [Item] = []
        for element in children(of: owner) { if let item = try read(element, &registry), !item.node.label.isEmpty { result.append(item) } }
        return result
    }
    /// A bar item or an item with a submenu has one child, the menu, which holds the items.
    private func children(of owner: AXElement) -> [AXElement] {
        let children = owner.read("AXChildren").elements("AXChildren") ?? []
        guard children.count == 1, children[0].read("AXRole").string("AXRole") == "AXMenu" else { return children }
        return children[0].read("AXChildren").elements("AXChildren") ?? []
    }
    private func read(_ element: AXElement, _ registry: inout NodeRegistry) throws(AXFault) -> Item? {
        let reply = element.read(AXRoles.menu)
        if reply.error == .invalidUIElement { return nil }
        if let fault = AXFault(reply.error) { throw fault }
        let role = AXRoles.role(reply.string("AXRole"), "")
        guard role == .menuItem || role == .menuBarItem else { return nil }
        var node = UINode(id: registry.id(for: element), role: role, label: AXText.short(reply.string("AXTitle"), 200), identifier: reply.string("AXIdentifier"), abilities: [.press])
        if reply.bool("AXEnabled") == false { node.state.insert(.disabled) }
        if !reply.string("AXMenuItemMarkChar").isEmpty { node.state.insert(.checked) }
        node.shortcut = Self.shortcut(character: reply.string("AXMenuItemCmdChar"), key: reply.number("AXMenuItemCmdVirtualKey").map(Int.init), modifiers: Int(reply.number("AXMenuItemCmdModifiers") ?? 0))
        return Item(element: element, node: node, submenu: role == .menuItem ? reply.elements("AXChildren")?.first : nil)
    }

    private static let keys: [Int: String] = [36: "↩", 48: "⇥", 49: "␣", 51: "⌫", 53: "⎋", 76: "⌤", 115: "↖", 116: "⇞", 117: "⌦", 119: "↘", 121: "⇟", 123: "←", 124: "→", 125: "↓", 126: "↑"]
    /// Modifiers as the accessibility API gives them: 1 shift, 2 option, 4 control, 8 without command.
    static func shortcut(character: String, key: Int?, modifiers: Int) -> String? {
        let printable = character.unicodeScalars.allSatisfy { $0.value > 32 && $0.value != 127 && !(0xE000...0xF8FF).contains($0.value) }
        let name = !character.isEmpty && printable ? character.uppercased() : key.flatMap { keys[$0] }
        guard let name else { return nil }
        return (modifiers & 4 != 0 ? "⌃" : "") + (modifiers & 2 != 0 ? "⌥" : "") + (modifiers & 1 != 0 ? "⇧" : "") + (modifiers & 8 == 0 ? "⌘" : "") + name
    }
}
