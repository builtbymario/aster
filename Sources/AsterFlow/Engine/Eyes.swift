import AsterKit
import Foundation

/// The latest look at the front window and the signal that it changed. Looking again when nothing
/// changed costs one call to the driver: the index is built once per revision.
actor Eyes {
    private let driver: any DesktopDriver
    nonisolated let changes = ChangeSignal()
    private var known: [ElementIndex] = []
    /// Recognised text, valid until something moves: a drawn window does not tell when it changes.
    private var recognised: (generation: Int, revision: UInt64, index: ElementIndex)?

    init(driver: any DesktopDriver) { self.driver = driver }

    /// Listens to the desktop until the task is cancelled. The subscription exists when this returns.
    nonisolated func watch(_ control: RunControl, paused: @escaping @Sendable () -> Void) -> Task<Void, Never> {
        let events = driver.events()
        // Nobody was listening until now.
        changes.fire()
        return Task { [changes] in
            for await event in events {
                if case .personActed = event { if control.personActed() { paused() } } else { changes.fire() }
            }
        }
    }

    func look(menus: Bool = false, everything: Bool = false) async throws -> ElementIndex {
        let generation = changes.current
        let options = SnapshotOptions(includeMenus: menus, visibleOnly: !everything)
        var snapshot = try await driver.snapshot(of: nil, options: options)
        // A window seen for the first time may need more than one look, and a button that was not read
        // yet would seem not to exist. A window over the limit stops growing.
        for _ in 0..<8 where snapshot.truncated {
            let next = try await driver.snapshot(of: nil, options: options), grew = next.nodes.count > snapshot.nodes.count
            snapshot = next
            if !grew { break }
        }
        let index = known.first { $0.snapshot.revision == snapshot.revision && $0.snapshot.app == snapshot.app && $0.snapshot.nodes.count == snapshot.nodes.count } ?? remember(ElementIndex(snapshot))
        return menus || !index.isMute ? index : await recognise(index, generation)
    }
    private func remember(_ index: ElementIndex) -> ElementIndex {
        known.append(index)
        if known.count > 3 { known.removeFirst() }
        return index
    }

    /// Adds the words that recognition finds to a window that accessibility cannot describe.
    private func recognise(_ index: ElementIndex, _ generation: Int) async -> ElementIndex {
        if let recognised, recognised.generation == generation, recognised.revision == index.snapshot.revision { return recognised.index }
        guard let words = try? await driver.recognizeText(), !words.isEmpty else { return index }
        var snapshot = index.snapshot, seen: [String: Int] = [:]
        snapshot.nodes += words.map { word in
            var node = word
            seen[word.label, default: 0] += 1
            node.id = Self.visualID(word.label, seen[word.label] ?? 1); node.parent = nil; node.abilities = .press
            return node
        }
        let merged = ElementIndex(snapshot)
        recognised = (generation, index.snapshot.revision, merged)
        return merged
    }
    /// The same word keeps its number between looks. High numbers, away from the driver's.
    private static func visualID(_ text: String, _ copy: Int) -> NodeID { NodeID(0xF000_0000 | UInt32(truncatingIfNeeded: (text + "#\(copy)").utf8.fnv1a & 0x0FFF_FFFF)) }
}

extension NodeID {
    /// Known only by its picture: it can be clicked, not pressed through accessibility.
    var isVisual: Bool { raw >= 0xF000_0000 }
}

extension ElementIndex {
    /// A real window in which accessibility shows almost nothing to act on.
    var isMute: Bool {
        guard snapshot.windowFrame.width > 400, snapshot.windowFrame.height > 300, !snapshot.truncated else { return false }
        return snapshot.nodes.lazy.filter { $0.role.isInteractive || $0.abilities.contains(.press) }.prefix(5).count < 5
    }
    /// The dialog in front, or the window: where an «Aceptar» gets its meaning.
    var place: String { modal.map { name(at: $0) }.flatMap { $0.isEmpty ? nil : $0 } ?? snapshot.window }
    /// `focusing`: a control that only took the focus did not do what it is for.
    func differs(from other: ElementIndex, focusing own: NodeID? = nil) -> Bool {
        if self === other { return false }
        let new = snapshot, old = other.snapshot
        if new.app != old.app || new.window != old.window || new.url != old.url || new.nodes.count != old.nodes.count { return true }
        if new.focused != old.focused, new.focused != own || own == nil { return true }
        guard own != nil else { return new.nodes != old.nodes }
        return zip(new.nodes, old.nodes).contains { new, old in
            if new == old { return false }
            var plain = new; plain.state.remove(.focused); var before = old; before.state.remove(.focused)
            return plain != before
        }
    }
    /// The words of an element's drawing, to press where a picture points.
    func names(at point: UIPoint) -> [String] {
        snapshot.nodes.indices.filter { snapshot.nodes[$0].frame.contains(point) && (snapshot.nodes[$0].role.isInteractive || snapshot.nodes[$0].role == .text) }.map { name(at: $0) }.filter { !$0.isEmpty }
    }
    func control(at index: Int) -> ElementMatch {
        ElementMatch(node: snapshot.nodes[index], name: name(at: index), section: section(of: index), score: 1, kind: .exact)
    }
}

/// How long this app takes to react, to wait enough and no more.
struct Pace {
    static let launch = Duration.seconds(10), page = Duration.seconds(12)
    private var reaction = Duration.milliseconds(120)
    mutating func observed(_ time: Duration) { reaction = (reaction * 2 + min(time, .seconds(2))) / 3 }
    var patience: Duration { min(max(reaction * 4 + .milliseconds(150), .milliseconds(400)), .seconds(3)) }
}
