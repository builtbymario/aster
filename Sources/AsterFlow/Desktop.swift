import AsterKit
import Foundation

// What Estela sees and touches. AsterMac implements `DesktopDriver` over Accessibility and
// ScreenCaptureKit; `SimulatedDesktop` implements it for tests, demos and benchmarks.

public struct AppRef: Sendable, Codable, Hashable {
    public var bundleID: String
    public var name: String
    public var pid: Int32
    public init(bundleID: String, name: String, pid: Int32 = 0) { self.bundleID = bundleID; self.name = name; self.pid = pid }
}

public struct UIRect: Sendable, Codable, Hashable {
    /// Global screen points, origin at the top left of the main screen.
    public var x: Double, y: Double, width: Double, height: Double
    public init(x: Double, y: Double, width: Double, height: Double) { self.x = x; self.y = y; self.width = width; self.height = height }
    public var center: UIPoint { .init(x: x + width / 2, y: y + height / 2) }
    public func contains(_ p: UIPoint) -> Bool { p.x >= x && p.y >= y && p.x < x + width && p.y < y + height }
}
public struct UIPoint: Sendable, Codable, Hashable {
    public var x: Double, y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
}

public enum UIRole: String, Sendable, Codable, Hashable, CaseIterable {
    case window, dialog, sheet, button, textField, textArea, secureField, searchField, checkbox, radio, toggle, popUp, comboBox
    case menuBar, menuBarItem, menu, menuItem, menuButton, link, tab, row, cell, list, table, outline, image, text, heading
    case slider, stepper, scrollArea, toolbar, group, webArea, disclosure, progress, other
    /// Something a person would click or type in.
    public var isInteractive: Bool {
        switch self {
        case .button, .textField, .textArea, .secureField, .searchField, .checkbox, .radio, .toggle, .popUp, .comboBox, .menuBarItem, .menuItem,
             .menuButton, .link, .tab, .row, .slider, .stepper, .disclosure: true
        default: false
        }
    }
}

/// Stable while the element is alive; the driver maps it to the real element.
public struct NodeID: Sendable, Codable, Hashable, CustomStringConvertible {
    public var raw: UInt32
    public init(_ raw: UInt32) { self.raw = raw }
    public var description: String { String(raw) }
}

public struct UINode: Sendable, Codable, Hashable, Identifiable {
    public struct State: OptionSet, Sendable, Codable, Hashable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let disabled = Self(rawValue: 1), focused = Self(rawValue: 2), selected = Self(rawValue: 4), expanded = Self(rawValue: 8)
        public static let offscreen = Self(rawValue: 16), checked = Self(rawValue: 32)
    }
    public struct Abilities: OptionSet, Sendable, Codable, Hashable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let press = Self(rawValue: 1), setValue = Self(rawValue: 2), showMenu = Self(rawValue: 4), scroll = Self(rawValue: 8)
        public static let increment = Self(rawValue: 16), confirm = Self(rawValue: 32), focus = Self(rawValue: 64)
    }
    public var id: NodeID
    public var parent: NodeID?
    public var role: UIRole
    /// Title, description or label: what a person would call it.
    public var label: String
    public var value: String
    /// Developer identifier, stable across languages. Used by recipes.
    public var identifier: String
    public var frame: UIRect
    public var state: State
    public var abilities: Abilities
    /// "⌘S", for menu items.
    public var shortcut: String?
    public init(id: NodeID, parent: NodeID? = nil, role: UIRole, label: String = "", value: String = "", identifier: String = "", frame: UIRect = .init(x: 0, y: 0, width: 0, height: 0),
                state: State = [], abilities: Abilities = [], shortcut: String? = nil) {
        self.id = id; self.parent = parent; self.role = role; self.label = label; self.value = value; self.identifier = identifier
        self.frame = frame; self.state = state; self.abilities = abilities; self.shortcut = shortcut
    }
}

public struct UISnapshot: Sendable, Codable, Hashable {
    public var app: AppRef
    public var window: String
    public var windowFrame: UIRect
    /// The page, when the app is a browser.
    public var url: String?
    /// Depth first, in reading order.
    public var nodes: [UINode]
    public var focused: NodeID?
    /// Grows with every observed change; equal revisions mean equal contents.
    public var revision: UInt64
    /// The time or node budget ran out before the whole window was read.
    public var truncated: Bool
    public init(app: AppRef, window: String = "", windowFrame: UIRect = .init(x: 0, y: 0, width: 0, height: 0), url: String? = nil, nodes: [UINode] = [],
                focused: NodeID? = nil, revision: UInt64 = 0, truncated: Bool = false) {
        self.app = app; self.window = window; self.windowFrame = windowFrame; self.url = url; self.nodes = nodes
        self.focused = focused; self.revision = revision; self.truncated = truncated
    }
}

public struct SnapshotOptions: Sendable, Hashable {
    /// Stop reading after this time and return what there is.
    public var budget: Duration
    public var maximumNodes: Int
    /// Also read the menu bar's items. Slower; asked for only when a command needs it.
    public var includeMenus: Bool
    public var visibleOnly: Bool
    public init(budget: Duration = .milliseconds(120), maximumNodes: Int = 1500, includeMenus: Bool = false, visibleOnly: Bool = true) {
        self.budget = budget; self.maximumNodes = maximumNodes; self.includeMenus = includeMenus; self.visibleOnly = visibleOnly
    }
}

public struct KeyChord: Sendable, Codable, Hashable {
    public struct Modifiers: OptionSet, Sendable, Codable, Hashable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let command = Self(rawValue: 1), shift = Self(rawValue: 2), option = Self(rawValue: 4), control = Self(rawValue: 8)
    }
    /// One character ("s") or a name: return, tab, space, escape, delete, up, down, left, right, home, end, pageup, pagedown, f1…f12.
    public var key: String
    public var modifiers: Modifiers
    public init(_ key: String, _ modifiers: Modifiers = []) { self.key = key; self.modifiers = modifiers }
}

public enum ScrollDirection: String, Sendable, Codable, Hashable { case up, down, left, right }

/// The primitives a driver performs. Everything smarter lives in the engine.
public enum DriverAction: Sendable, Hashable {
    /// By name or bundle id. Launches it when needed and brings it to the front.
    case openApp(String)
    case openURL(String)
    case openFile(String)
    /// The element's own accessibility action; no mouse movement.
    case press(NodeID)
    case showMenu(NodeID)
    case focus(NodeID)
    /// Replaces the field's whole contents.
    case setValue(NodeID, String)
    /// Picks a menu item by its path: ["Archivo", "Exportar como PDF…"].
    case menu([String])
    /// Types into whatever has the focus.
    case type(String)
    case key(KeyChord)
    case scroll(NodeID?, ScrollDirection, amount: Double)
    /// Mouse events, for what accessibility cannot reach.
    case click(UIPoint, count: Int, secondary: Bool)
    case drag(from: UIPoint, to: UIPoint)
    case closeWindow
    case quitApp(String)
}

public enum DesktopEvent: Sendable, Hashable {
    case appActivated(AppRef)
    case windowChanged(AppRef)
    /// Something inside the front window changed; carries the new revision.
    case contentsChanged(AppRef, revision: UInt64)
    /// The person used the mouse or the keyboard: Estela lets go at once.
    case personActed
}

public protocol DesktopDriver: Sendable {
    func frontmost() async -> AppRef?
    /// Installed and running apps, for matching names. Cached by the driver.
    func apps() async -> [AppRef]
    /// The front window of `app`, or of the frontmost app. Reuses what has not changed since the last call.
    func snapshot(of app: AppRef?, options: SnapshotOptions) async throws -> UISnapshot
    /// Observation starts with the first subscriber and stops with the last: no cost while idle.
    func events() -> AsyncStream<DesktopEvent>
    func perform(_ action: DriverAction) async throws
    /// JPEG or HEIC of the front window, longest side at most `maximumSide` pixels.
    func screenshot(maximumSide: Int) async throws -> Blob
    /// Visible text found by on-device recognition, for apps without accessibility. Empty when unsupported.
    func recognizeText() async throws -> [UINode]
}
