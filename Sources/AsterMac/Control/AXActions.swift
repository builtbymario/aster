import ApplicationServices
import AsterFlow
import AsterKit
import Foundation

/// Operating controls. Each action uses the control's own accessibility action first; what it cannot
/// do comes back as a `Leftover` for the mouse and the keyboard.
extension AXReader {
    enum Leftover: Sendable, Equatable {
        case done
        case click(UIPoint, secondary: Bool)
        /// The field has the keyboard and its contents are selected: type this over them.
        case type(String)
        /// Scroll with the wheel at this point, in points.
        case wheel(UIPoint, dx: Double, dy: Double)
    }

    // MARK: Press

    func press(_ id: NodeID) async throws -> Leftover {
        if let picture = picture(id) { return .click(picture.frame.center, secondary: false) }
        let target = try target(id)
        defer { touched(target.session, target.element) }
        guard !target.node.state.contains(.disabled) else { throw AsterFailure.disabled(target.node.label) }
        switch target.node.role {
        case .row, .cell: if select(target) { return .done }
        case .textField, .textArea, .searchField, .secureField: if target.element.set("AXFocused", true) == .success { return .done }
        default: break
        }
        return try await perform("AXPress", on: target) ? .done : .click(try visiblePoint(target), secondary: false)
    }

    func showMenu(_ id: NodeID) async throws -> Leftover {
        if let picture = picture(id) { return .click(picture.frame.center, secondary: true) }
        let target = try target(id)
        defer { touched(target.session, target.element) }
        return try await perform("AXShowMenu", on: target) ? .done : .click(try visiblePoint(target), secondary: true)
    }

    func focus(_ id: NodeID) throws -> Leftover {
        if let picture = picture(id) { return .click(picture.frame.center, secondary: false) }
        let target = try target(id)
        defer { touched(target.session, target.element) }
        return hold(target) ? .done : .click(try visiblePoint(target), secondary: false)
    }

    /// Performs the action on the control or on the container that offers it. False when none does.
    private func perform(_ action: String, on target: Target) async throws -> Bool {
        var element = target.element
        for step in 0..<4 {
            switch try await fire(element, action, target.session) {
            case .success, .failure: return true // Some controls report a failure after doing it: never repeat.
            case .invalidUIElement: throw AsterFailure.gone
            case .apiDisabled: throw AsterFailure.noAccess
            default: break
            }
            if action == "AXPress", let other = element.actions.first(where: { ["AXOpen", "AXPick", "AXConfirm"].contains($0) }), try await fire(element, other, target.session) == .success { return true }
            // A caption often sits on the button that contains it.
            guard step < 3, [.text, .image, .heading, .group, .other].contains(target.node.role), let parent = element.read("AXParent").element("AXParent") else { return false }
            element = parent
            guard element.actions.contains(action) else { continue }
        }
        return false
    }

    /// Runs the action on another thread, because an app that opens a menu or a dialog does not answer
    /// until it closes. The dialog opening is then the answer.
    private func fire(_ element: AXElement, _ action: String, _ session: AXSession) async throws -> AXError {
        let shot = OneShot<AXError>()
        mailbox.expectOpening(shot)
        defer { mailbox.stopExpecting(shot) }
        DispatchQueue.global(qos: .userInteractive).async {
            element.limit(1)
            shot.resolve(AXUIElementPerformAction(element.raw, action as CFString))
        }
        // An app answers in order. One that answers this and not the action is running a dialog or a menu
        // that the action opened, even when it never announces it.
        let app = session.app, isSameProcess = element.pid == session.ref.pid
        let asking = Task {
            guard isSameProcess else { return }
            try await Task.sleep(for: .milliseconds(250))
            while AXFault(app.read("AXRole").error) != nil { try await Task.sleep(for: .milliseconds(50)) }
            shot.resolve(.success)
        }
        defer { asking.cancel() }
        let result = await shot.wait(.milliseconds(1100), else: .cannotComplete)
        guard result == .cannotComplete else { return result }
        // No answer: busy inside what the action opened, or hung. An app that still answers did receive it.
        guard AXFault(session.app.read("AXRole").error) == nil else { throw AsterFailure.hung(session.ref.name) }
        return .success
    }

    private func select(_ target: Target) -> Bool {
        var row = target.element
        if target.node.role == .cell, let parent = row.read("AXParent").element("AXParent"), parent.read("AXRole").string("AXRole") == "AXRow" { row = parent }
        if row.set("AXSelected", true) == .success, row.read("AXSelected").bool("AXSelected") == true { return true }
        guard let table = row.read("AXParent").element("AXParent"), table.set("AXSelectedRows", [row.raw] as CFArray) == .success else { return false }
        return row.read("AXSelected").bool("AXSelected") == true
    }

    /// Gives the control the keyboard. False when it did not take it.
    private func hold(_ target: Target) -> Bool {
        if target.element.read("AXFocused").bool("AXFocused") == true { return true }
        guard target.element.set("AXFocused", true) == .success else { return false }
        return target.element.read("AXFocused").bool("AXFocused") == true
    }

    /// The middle of the control, scrolled into view, when nothing of another app covers it.
    private func visiblePoint(_ target: Target) throws -> UIPoint {
        AXUIElementPerformAction(target.element.raw, "AXScrollToVisible" as CFString)
        guard let frame = target.element.read(AXRoles.geometry).frame, !frame.isEmpty else { throw AsterFailure.gone }
        guard let hit = target.session.app.element(at: frame.center) else { return frame.center }
        guard hit.pid == target.element.pid || hit.pid == target.session.ref.pid else { throw AsterFailure.gone }
        return frame.center
    }

    // MARK: Values

    func setValue(_ id: NodeID, _ text: String) async throws -> Leftover {
        let target = try target(id)
        defer { touched(target.session, target.element) }
        let name = target.node.label
        guard target.node.role != .secureField else { throw AsterFailure.password }
        guard !target.node.state.contains(.disabled) else { throw AsterFailure.disabled(name) }
        switch target.node.role {
        case .checkbox, .toggle, .radio:
            guard let wanted = Self.isOn(text) else { throw AsterFailure.refused(name) }
            if (target.element.read("AXValue").number("AXValue") ?? 0 != 0) != wanted { return try await press(id) }
            return .done
        case .slider, .stepper: try setNumber(text, target); return .done
        case .popUp, .menuButton: try await choose(text, target); return .done
        default: return try write(text, target)
        }
    }

    static func isOn(_ text: String) -> Bool? {
        switch AXText.key(text) {
        case "1", "true", "on", "si", "yes", "activado", "activar": true
        case "0", "false", "off", "no", "desactivado", "desactivar": false
        default: nil
        }
    }

    private func write(_ text: String, _ target: Target) throws -> Leftover {
        let element = target.element
        guard AXText.same(element.read("AXValue").string("AXValue"), text) == false else { return .done }
        let holds = hold(target)
        if !target.isInPage {
            // Replacing the selection goes through the editor like typing does: undo works and the app notices.
            if holds, selectAll(element), element.set("AXSelectedText", text as CFString) == .success, holdsText(element, text) { return .done }
            if element.set("AXValue", text as CFString) == .success, holdsText(element, text) { return .done }
        }
        // Pages react to typing, not to a value that changes by itself.
        guard holds else { throw AsterFailure.refused(target.node.label) }
        _ = selectAll(element)
        return .type(text)
    }
    private func selectAll(_ element: AXElement) -> Bool {
        let count = element.read("AXNumberOfCharacters").number("AXNumberOfCharacters").map(Int.init) ?? element.read("AXValue").string("AXValue").utf16.count
        return element.set("AXSelectedTextRange", range: CFRange(location: 0, length: count)) == .success
    }
    private func holdsText(_ element: AXElement, _ text: String) -> Bool { AXText.same(element.read("AXValue").string("AXValue"), text) }

    /// Whether the field holds the text, waiting a little for the app to handle the last keys.
    func confirms(_ id: NodeID, holds text: String, within limit: Duration) async -> Bool {
        guard let element = registry.element(id) else { return false }
        let deadline = ContinuousClock.now + limit
        while !holdsText(element, text) {
            guard ContinuousClock.now < deadline, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }

    private func setNumber(_ text: String, _ target: Target) throws {
        let digits = text.replacingOccurrences(of: ",", with: ".").filter { $0.isNumber || $0 == "." || $0 == "-" }
        guard let wanted = Double(digits) else { throw AsterFailure.refused(target.node.label) }
        let element = target.element
        func current() -> Double? { element.read("AXValue").number("AXValue") }
        if element.set("AXValue", wanted as CFNumber) == .success, let now = current(), abs(now - wanted) < 0.01 * max(1, abs(wanted)) { return }
        // Controls that only move by steps.
        for _ in 0..<200 {
            guard let before = current() else { break }
            if abs(before - wanted) < 1e-6 { return }
            guard AXUIElementPerformAction(element.raw, (before < wanted ? "AXIncrement" : "AXDecrement") as CFString) == .success, let after = current(), after != before else { break }
            if (before < wanted) != (after < wanted) { return }
        }
        throw AsterFailure.refused(target.node.label)
    }

    /// Opens the menu of a pop-up button and picks the option by name.
    private func choose(_ text: String, _ target: Target) async throws {
        let wanted = AXText.key(text), element = target.element
        func isChosen() -> Bool { AXText.key(element.read("AXValue").string("AXValue")) == wanted }
        if isChosen() { return }
        _ = try await fire(element, "AXPress", target.session)
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline {
            RunLoopExecutor.deliverPending()
            if let option = option(wanted, in: openMenus(target) + ownMenus(target)) {
                guard option.read("AXEnabled").bool("AXEnabled") != false else { close(target); throw AsterFailure.disabled(text) }
                _ = try await fire(option, "AXPress", target.session)
                // A menu of commands shows none of them as its value.
                if target.node.role == .popUp { try await wait(upTo: .seconds(1), until: isChosen) }
                return
            }
            try await Task.sleep(for: .milliseconds(8))
        }
        close(target)
        throw AsterFailure.menuMissing(text)
    }
    /// Safari tells the page what was chosen when its menu has faded out, a third of a second after the
    /// press. Until then the next action would find the old choice and the menu in front.
    private func wait(upTo limit: Duration, until isDone: () -> Bool) async throws {
        let end = ContinuousClock.now + limit
        while !isDone(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(5)) }
    }
    private func close(_ target: Target) {
        for menu in openMenus(target) + ownMenus(target) { AXUIElementPerformAction(menu.raw, "AXCancel" as CFString) }
    }
    private static let optionNames = AXAttributes(["AXTitle", "AXValue", "AXDescription"])
    private func ownMenus(_ target: Target) -> [AXElement] {
        (target.element.read("AXChildren").elements("AXChildren") ?? []).filter { $0.read("AXRole").string("AXRole") == "AXMenu" }
    }
    private func openMenus(_ target: Target) -> [AXElement] { mailbox.openMenus(pid: target.session.ref.pid) }
    private func option(_ wanted: String, in menus: [AXElement]) -> AXElement? {
        for menu in menus {
            let items = menu.read("AXChildren").elements("AXChildren") ?? []
            if let item = items.first(where: { item in
                let reply = item.read(Self.optionNames)
                return Self.optionNames.names.contains { AXText.key(reply.string($0)) == wanted }
            }) { return item }
        }
        return nil
    }

    // MARK: Menus and windows

    func menu(_ path: [String], in ref: AppRef) async throws {
        let session = try session(of: ref)
        defer { touched(session) }
        let item: AXElement
        do { item = try session.menus.item(at: path, registry: &registry) } catch let fault as AXFault { throw AsterFailure.from(fault, app: ref.name) }
        switch try await fire(item, "AXPress", session) {
        case .success, .failure: return
        case .invalidUIElement: throw AsterFailure.gone
        default: throw AsterFailure.refused(path.last ?? "")
        }
    }

    /// Presses the close button, so the app can ask about unsaved changes. False when there is none.
    func closeWindow(of ref: AppRef) async throws -> Bool {
        let session = try session(of: ref)
        defer { touched(session) }
        guard let window = session.app.read("AXFocusedWindow").element("AXFocusedWindow"), let button = window.read("AXCloseButton").element("AXCloseButton") else { return false }
        return [.success, .failure].contains(try await fire(button, "AXPress", session))
    }

    /// Brings a running app with a window to the front without the launch service. False when it could not.
    func bringForward(_ ref: AppRef) throws -> Bool {
        let session = try session(of: ref)
        session.isLocated = false
        let reply = session.app.read(AXAttributes(["AXHidden", "AXWindows", "AXMainWindow"]))
        guard reply.bool("AXHidden") != true, let windows = reply.elements("AXWindows"), !windows.isEmpty,
              windows.contains(where: { $0.read("AXMinimized").bool("AXMinimized") != true }) else { return false }
        return session.app.set("AXFrontmost", true) == .success
    }

    // MARK: Text at the cursor

    enum Insertion: Sendable { case done, type }
    /// Writes at the cursor through the editor when it is a native text view; otherwise asks for keys.
    func insert(_ text: String, in ref: AppRef) throws -> Insertion {
        let session = try session(of: ref)
        defer { touched(session) }
        guard let element = session.app.read("AXFocusedUIElement").element("AXFocusedUIElement") else { return .type }
        let reply = element.read(AXAttributes(["AXRole", "AXSubrole"]))
        if reply.string("AXSubrole") == "AXSecureTextField" || (reply.string("AXRole") == "AXTextField" && reply.isUnknown("AXSubrole")) { throw AsterFailure.password }
        // Only a multi-line editor may receive line ends as text; elsewhere they are keys.
        guard reply.string("AXRole") == "AXTextArea", element.pid == ref.pid, session.tree?.entry(element).map({ !WindowTree.isInsidePage($0) }) ?? false else { return .type }
        let before = element.read(Self.selection)
        guard let count = before.number("AXNumberOfCharacters"), let selected = before.range("AXSelectedTextRange"),
              element.set("AXSelectedText", text as CFString) == .success else { return .type }
        let expected = Int(count) - selected.length + text.utf16.count
        // An app that ignored it left the text as it was; anything else means it was written.
        let after = element.read(Self.selection).number("AXNumberOfCharacters").map(Int.init)
        return after == expected || after != Int(count) ? .done : .type
    }
    private static let selection = AXAttributes(["AXNumberOfCharacters", "AXSelectedTextRange"])

    // MARK: Scroll

    /// `pages` visible pages in one direction; 100 or more goes to the end.
    func scroll(_ id: NodeID?, _ direction: ScrollDirection, pages: Double, in ref: AppRef) throws -> Leftover {
        let session = try session(of: ref)
        defer { touched(session) }
        var start: AXElement?
        if let id {
            let target = try target(id)
            if session.tree?.entry(target.element)?.isHidden == true, AXUIElementPerformAction(target.element.raw, "AXScrollToVisible" as CFString) == .success { return .done }
            start = target.element
        }
        guard let area = scrollArea(from: start, session) else { throw AsterFailure.refused(ref.name) }
        let vertical = direction == .up || direction == .down, sign = direction == .up || direction == .left ? -1.0 : 1.0
        guard let frame = area.read(AXRoles.geometry).frame, !frame.isEmpty else { throw AsterFailure.gone }
        let visible = vertical ? frame.height : frame.width
        let name = vertical ? "AXVerticalScrollBar" : "AXHorizontalScrollBar"
        if let bar = area.read(name).element(name), let now = bar.read("AXValue").number("AXValue") {
            let content = (area.read("AXContents").elements("AXContents") ?? area.read("AXChildren").elements("AXChildren") ?? []).compactMap { $0.read(AXRoles.geometry).frame }
            let hidden = (content.map { vertical ? $0.height : $0.width }.max() ?? 0) - visible
            if pages >= 100 || hidden > 1 {
                let wanted = pages >= 100 ? (sign > 0 ? 1 : 0) : min(1, max(0, now + sign * pages * visible / hidden))
                if wanted == now { return .done }
                if bar.set("AXValue", wanted as CFNumber) == .success, bar.read("AXValue").number("AXValue") != now { return .done }
            }
        }
        let distance = -sign * min(pages, 100) * visible
        return .wheel(frame.center, dx: vertical ? 0 : distance, dy: vertical ? distance : 0)
    }
    private func scrollArea(from start: AXElement?, _ session: AXSession) -> AXElement? {
        var next = start ?? session.app.read("AXFocusedUIElement").element("AXFocusedUIElement")
        for _ in 0..<24 {
            guard let element = next else { break }
            if element.read("AXRole").string("AXRole") == "AXScrollArea" { return element }
            next = element.read("AXParent").element("AXParent")
        }
        // Nothing with the keyboard scrolls: the largest area of the window is what the person means.
        let areas = session.tree?.nodes.filter { $0.role == .scrollArea } ?? []
        return areas.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }.flatMap { registry.element($0.id) } ?? start
    }
}
