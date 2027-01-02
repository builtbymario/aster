import Foundation

/// The short numbers a model uses for controls. A number keeps its control for the whole run, with
/// the role and name the model saw: if the app reuses the element for something else, it no longer fits.
public struct RefTable: Sendable {
    public struct Entry: Sendable, Hashable { public var node: NodeID; public var role: UIRole; public var name: String; public var section: String }
    private var entries: [Entry] = []
    private var refs: [NodeID: Int] = [:]
    public init() {}
    public func entry(_ ref: Int) -> Entry? { entries.indices.contains(ref - 1) ? entries[ref - 1] : nil }
    mutating func ref(for entry: Entry) -> Int {
        if let ref = refs[entry.node] { entries[ref - 1] = entry; return ref }
        entries.append(entry); refs[entry.node] = entries.count
        return entries.count
    }
    /// The number of a control already shown to the model.
    func shown(_ node: NodeID) -> Int? { refs[node] }
}

public struct EncodedScreen: Sendable, Hashable {
    public var text: String
    /// Rough size for budgets: about 3.4 bytes per token in Spanish and English interfaces.
    public var tokens: Int { Int(Double(text.utf8.count) / 3.4) }
    /// Controls left out to stay within the budget.
    public var omitted: Int
}

/// Writes a window as short lines for a model. Everything here was written by others: line breaks
/// and angle brackets are neutralised so no text on screen can close the block it travels in.
public enum SnapshotEncoder {
    public struct Options: Sendable {
        public var tokenBudget: Int
        public var textLimit: Int
        /// The command: what it mentions is kept first when not everything fits.
        public var task: String
        public init(tokenBudget: Int = 2000, textLimit: Int = 90, task: String = "") { self.tokenBudget = tokenBudget; self.textLimit = textLimit; self.task = task }
    }

    public static func encode(_ index: ElementIndex, refs: inout RefTable, options: Options = .init()) -> EncodedScreen {
        let nodes = index.snapshot.nodes
        let shown = nodes.indices.filter { worthShowing(index, $0) }
        var text = header(index, refs: &refs) + "\n"
        let budget = max(200, Int(Double(options.tokenBudget) * 3.4) - text.utf8.count)
        var lines: [Int: String] = [:], used = 0
        let ranks = shown.map { rank(index, $0, task: Set(Fold.words(options.task)).subtracting(Lexicon.smallWords)) }
        // Best first until the budget is spent, then written back in reading order.
        for i in zip(shown, ranks).sorted(by: { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }).map(\.0) {
            let line = self.line(index, i, refs: &refs, limit: options.textLimit)
            guard used + line.utf8.count + 4 <= budget else { break }
            lines[i] = line; used += line.utf8.count + 4
        }
        var section = "", skipped = 0
        func flush(_ text: inout String) { if skipped > 0 { text += "… \(skipped) more\n"; skipped = 0 } }
        for i in shown {
            guard let line = lines[i] else { skipped += 1; continue }
            flush(&text)
            let own = heading(index, i)
            if own != section { section = own; if !own.isEmpty { text += "[" + clean(own, 60) + "]\n" } }
            text += line + "\n"
        }
        flush(&text)
        if index.snapshot.truncated { text += "… the window has more than was read\n" }
        return EncodedScreen(text: text, omitted: shown.count - lines.count)
    }

    /// Only what changed since the last time the model looked; nil when it is another window or when
    /// sending everything is as short.
    public static func diff(from old: ElementIndex, to new: ElementIndex, refs: inout RefTable, options: Options = .init()) -> EncodedScreen? {
        guard old.snapshot.app == new.snapshot.app, old.snapshot.window == new.snapshot.window, old.snapshot.url == new.snapshot.url else { return nil }
        var changes: [String] = [], bytes = 0, visible = 0
        let limit = Int(Double(options.tokenBudget) * 3.4) / 2
        for i in new.snapshot.nodes.indices where worthShowing(new, i) {
            visible += 1
            let node = new.snapshot.nodes[i]
            var sign = "+"
            if let before = old.position[node.id], worthShowing(old, before) {
                let last = old.snapshot.nodes[before]
                if last.role == node.role, last.value == node.value, last.state == node.state, old.name(at: before) == new.name(at: i) { continue }
                sign = "~"
            }
            changes.append(sign + " " + line(new, i, refs: &refs, limit: options.textLimit)); bytes += changes[changes.count - 1].utf8.count
            if bytes > limit { return nil }
        }
        let gone = old.snapshot.nodes.indices.filter { worthShowing(old, $0) && new.position[old.snapshot.nodes[$0].id] == nil }.compactMap { refs.shown(old.snapshot.nodes[$0].id) }
        guard changes.count * 2 <= visible else { return nil }
        if !gone.isEmpty { changes.append("- " + gone.map(String.init).joined(separator: " ")) }
        if changes.isEmpty { changes = ["nothing changed"] }
        return EncodedScreen(text: header(new, refs: &refs) + "\n" + changes.joined(separator: "\n") + "\n", omitted: 0)
    }

    // MARK: Lines

    private static func header(_ index: ElementIndex, refs: inout RefTable) -> String {
        let snapshot = index.snapshot
        var text = "app \(clean(snapshot.app.name, 60)) | window \"\(clean(snapshot.window, 80))\""
        if let url = snapshot.url { text += " | page " + clean(url, 160) }
        if let focused = snapshot.focused.flatMap({ index.position[$0] }) { text += " | focus \(refs.ref(for: entry(index, focused)))" }
        return text
    }
    private static func entry(_ index: ElementIndex, _ i: Int) -> RefTable.Entry {
        .init(node: index.snapshot.nodes[i].id, role: index.snapshot.nodes[i].role, name: index.name(at: i), section: index.section(of: i))
    }
    private static func line(_ index: ElementIndex, _ i: Int, refs: inout RefTable, limit: Int) -> String {
        let node = index.snapshot.nodes[i]
        if !actionable(node) { return "text \"" + clean(index.name(at: i), limit * 2) + "\"" }
        var line = "\(refs.ref(for: entry(index, i))) \(name(node.role)) \"\(clean(index.name(at: i), limit))\""
        switch node.role {
        case .checkbox, .radio, .toggle: line += node.state.contains(.checked) ? " on" : " off"
        case .secureField: line += " (hidden)"
        default: if node.role.isEditable || !node.value.isEmpty && node.value != index.name(at: i) { line += " = \"" + clean(node.value, limit) + "\"" }
        }
        if node.state.contains(.disabled) { line += " disabled" }
        if node.state.contains(.selected) { line += " selected" }
        if node.state.contains(.offscreen) { line += " offscreen" }
        if let shortcut = node.shortcut { line += " " + clean(shortcut, 12) }
        return line
    }
    private static func name(_ role: UIRole) -> String {
        switch role {
        case .textField: "field"
        case .textArea: "area"
        case .searchField: "search"
        case .secureField: "password"
        case .menuItem, .menuBarItem: "menu"
        case .menuButton: "menubutton"
        case .popUp, .comboBox: "popup"
        default: role.rawValue
        }
    }
    /// One line, no control characters, nothing that looks like our own marks.
    static func clean(_ text: String, _ limit: Int) -> String {
        var out = "", count = 0, spaced = false
        for scalar in text.unicodeScalars {
            if count >= limit { return out + "…" }
            switch scalar {
            case "\"": out.append("'")
            case "<": out.append("‹")
            case ">": out.append("›")
            case _ where scalar.properties.isWhitespace || scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value):
                if spaced { continue }
                out.append(" "); spaced = true; count += 1; continue
            // Direction and zero-width marks can hide or reorder what a person sees.
            case _ where scalar.properties.generalCategory == .format: continue
            default: out.unicodeScalars.append(scalar)
            }
            spaced = false; count += 1
        }
        return out
    }

    // MARK: Relevance

    private static func actionable(_ node: UINode) -> Bool { node.role.isInteractive || node.abilities.contains(.press) || node.abilities.contains(.setValue) }

    private static func worthShowing(_ index: ElementIndex, _ i: Int) -> Bool {
        let node = index.snapshot.nodes[i]
        if actionable(node) { return true }
        guard node.role == .text || node.role == .heading || node.role == .image && !node.label.isEmpty || node.role == .progress, !index.name(at: i).isEmpty else { return false }
        // Text already read as the name of its row or button.
        var parent = Int(index.parents[i])
        while parent >= 0 { if actionable(index.snapshot.nodes[parent]), index.snapshot.nodes[parent].role != .group { return false }; parent = Int(index.parents[parent]) }
        return true
    }
    private static func rank(_ index: ElementIndex, _ i: Int, task: Set<String>) -> Int {
        let node = index.snapshot.nodes[i]
        var rank = actionable(node) ? 40 : 20
        if let modal = index.modal { rank += index.isInside(i, modal) ? 60 : -15 }
        if node.id == index.snapshot.focused { rank += 60 }
        if node.role.isEditable || node.role == .heading { rank += 12 }
        if node.role == .row || node.role == .cell { rank -= 6 }
        if node.state.contains(.offscreen) { rank -= 25 }
        if node.state.contains(.disabled) { rank -= 10 }
        if !task.isEmpty { rank += 30 * min(3, Fold.words(index.name(at: i)).filter(task.contains).count) }
        return rank
    }
    /// The nearest named container, written once above its controls.
    private static func heading(_ index: ElementIndex, _ i: Int) -> String {
        guard index.parents[i] >= 0, let container = index.nearest(Int(index.parents[i]), where: { !$0.role.isInteractive && $0.role != .window && $0.role != .webArea && !$0.label.isEmpty }) else { return "" }
        let node = index.snapshot.nodes[container]
        return node.role == .group ? node.label : node.role.rawValue + " " + node.label
    }
}
