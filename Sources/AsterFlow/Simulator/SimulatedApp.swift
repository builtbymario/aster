import Foundation

/// The parts every pretend app shares: its text fields, the focus and the menu a popup has open.
struct SimulatedText: Sendable {
    var fields: [String: String] = [:]
    var focus: String?
    var allSelected = false
    /// The popup whose options are showing.
    var openPopUp: String?

    mutating func type(_ text: String) {
        guard let focus else { return }
        fields[focus] = (allSelected ? "" : fields[focus] ?? "") + text
        allSelected = false
    }
}

struct SimulatedMenu: Sendable {
    struct Item: Sendable { var key: String; var title: String; var shortcut: String? }
    var title: String
    var items: [Item]
}

/// A pretend app: state, a drawing of that state, and what each control does to it.
protocol SimulatedApp: Sendable {
    var ref: AppRef { get }
    var window: String { get }
    var url: String? { get }
    var text: SimulatedText { get set }
    var menus: [SimulatedMenu] { get }
    func draw(_ ui: inout SimulatedCanvas)
    mutating func press(_ key: String, _ kind: ClickKind)
    /// Return in a field.
    mutating func submit(_ field: String)
    /// A keyboard shortcut of its own; false leaves it to the system.
    mutating func shortcut(_ chord: String) -> Bool
    func options(in popUp: String) -> [String]
    mutating func choose(_ option: String, in popUp: String)
}
extension SimulatedApp {
    var url: String? { nil }
    var menus: [SimulatedMenu] { [] }
    mutating func submit(_ field: String) {}
    mutating func shortcut(_ chord: String) -> Bool { false }
    func options(in popUp: String) -> [String] { [] }
    mutating func choose(_ option: String, in popUp: String) {}
    func field(_ key: String) -> String { text.fields[key] ?? "" }
}

/// Lays controls out in rows, so places ("debajo de", a click at a point) mean something.
struct SimulatedCanvas {
    private(set) var nodes: [UINode] = []
    private(set) var keys: [NodeID: String] = [:]
    private(set) var focused: NodeID?
    private var ids: [String: UInt32]
    private(set) var newIDs: [String: UInt32] = [:]
    private var parents: [NodeID] = []
    private var x = 20.0, y = 60.0, horizontal = false
    private let prefix: String, text: SimulatedText

    init(app: String, text: SimulatedText, ids: [String: UInt32]) { prefix = app + "/"; self.text = text; self.ids = ids }

    private mutating func id(_ key: String) -> NodeID {
        let full = prefix + key
        if let known = ids[full] { return NodeID(known) }
        let new = UInt32(ids.count + 1)
        ids[full] = new; newIDs[full] = new
        return NodeID(new)
    }
    mutating func add(_ role: UIRole, _ key: String, _ label: String = "", value: String = "", id identifier: String = "", state: UINode.State = [], width: Double = 160, at frame: UIRect? = nil) {
        let node = id(key)
        var state = state, abilities: UINode.Abilities = []
        if role.isEditable || [.slider, .popUp, .checkbox, .toggle].contains(role) { abilities.insert(.setValue) }
        if role.isInteractive { abilities.formUnion([.press, .focus]) }
        if text.focus == key { state.insert(.focused); focused = node }
        let place = frame ?? UIRect(x: x, y: y, width: width, height: 24)
        nodes.append(UINode(id: node, parent: parents.last, role: role, label: label, value: value, identifier: identifier, frame: place, state: state, abilities: abilities))
        keys[node] = key
        if frame == nil { if horizontal { x += width + 12 } else { y += 30 } }
    }
    mutating func field(_ role: UIRole, _ key: String, _ label: String, id: String = "") { add(role, key, label, value: role == .secureField ? "" : text.fields[key] ?? "", id: id, width: 260) }
    mutating func popUp(_ key: String, _ label: String, of app: some SimulatedApp, value: String) {
        let options = app.options(in: key)
        add(.popUp, key, label, value: value)
        guard text.openPopUp == key else { return }
        within(.menu, key + ".menu") { ui in for option in options { ui.add(.menuItem, key + "=" + option, option) } }
    }
    mutating func within(_ role: UIRole, _ key: String, _ label: String = "", inline: Bool = false, state: UINode.State = [], _ body: (inout Self) -> Void) {
        let outer = (x, y, horizontal), index = nodes.count
        add(role, key, label, state: state, at: UIRect(x: x, y: y, width: 0, height: 0))
        parents.append(id(key)); horizontal = inline; if !inline { x += 12 }
        body(&self)
        parents.removeLast()
        let right = nodes[index...].map { $0.frame.x + $0.frame.width }.max() ?? x
        let bottom = max(outer.1 + 24, nodes[index...].map { $0.frame.y + $0.frame.height }.max() ?? y)
        nodes[index].frame = UIRect(x: outer.0, y: outer.1, width: right - outer.0, height: bottom - outer.1)
        x = outer.0; y = outer.2 ? outer.1 : bottom + 6; horizontal = outer.2
        if horizontal { x = right + 12 }
    }
    mutating func menuBar(_ menus: [SimulatedMenu]) {
        within(.menuBar, "menubar", inline: true) { ui in
            for menu in menus {
                ui.within(.menuBarItem, "menu:" + menu.title, menu.title) { ui in
                    for item in menu.items { ui.add(.menuItem, item.key, item.title); ui.nodes[ui.nodes.count - 1].shortcut = item.shortcut }
                }
            }
        }
    }
}
