import Foundation

/// A window prepared for finding things by name. Built once per revision and shared: matching a
/// phrase then only touches the words it contains.
public final class ElementIndex: Sendable {
    public let snapshot: UISnapshot
    let position: [NodeID: Int]
    /// Index of each node's parent, or -1.
    let parents: [Int32]
    /// The dialog or sheet in front, which takes the attention from everything behind it.
    let modal: Int?
    /// The name a person would use: the label, or the text inside or beside an unlabelled control.
    private let names: [String?]

    /// A text of a node: its name, its value or its developer identifier.
    struct Document { var node: Int32; var factor: Float; var weight: Float; var start: Int32; var end: Int32 }
    let documents: [Document]
    let bytes: [UInt8]
    let words: [Range<Int32>]
    private let lookup: [UInt64: Int32]
    /// Documents that contain each word: `postings[postingStart[w]..<postingStart[w + 1]]`.
    private let postings: [Int32]
    private let postingStart: [Int32]
    private static let small = Set(Lexicon.smallWords.map { $0.utf8.fnv1a })

    public init(_ snapshot: UISnapshot) {
        self.snapshot = snapshot
        let nodes = snapshot.nodes
        var position = [NodeID: Int](minimumCapacity: nodes.count)
        for i in nodes.indices { position[nodes[i].id] = i }
        var parents = [Int32](repeating: -1, count: nodes.count)
        var modal: Int?
        for i in nodes.indices {
            if let parent = nodes[i].parent, let index = position[parent], index < i { parents[i] = Int32(index) }
            if nodes[i].role == .dialog || nodes[i].role == .sheet { modal = i }
        }
        let names = Self.borrowedNames(nodes, parents)

        var bytes: [UInt8] = []; bytes.reserveCapacity(nodes.count * 24)
        var documents: [Document] = []; documents.reserveCapacity(nodes.count * 2)
        var words: [Range<Int32>] = [], lookup = [UInt64: Int32](minimumCapacity: nodes.count * 2)
        var pairs: [(word: Int32, document: Int32)] = []; pairs.reserveCapacity(nodes.count * 4)
        let small = Self.small

        func add(_ text: String, node: Int, factor: Float) {
            let start = bytes.count
            if Fold.append(text, to: &bytes, limit: 160) == 0 {
                guard let name = Lexicon.signs[text.trimmingCharacters(in: .whitespaces)] else { return }
                bytes.append(contentsOf: name.utf8)
            }
            let end = bytes.count, document = Int32(documents.count)
            var weight: Float = 0, i = start
            while i < end {
                var j = i, hash: UInt64 = 0xcbf2_9ce4_8422_2325
                while j < end, bytes[j] != Fold.space { hash = (hash ^ UInt64(bytes[j])) &* 0x0100_0000_01b3; j += 1 }
                let word: Int32
                if let known = lookup[hash] { word = known } else { word = Int32(words.count); words.append(Int32(i)..<Int32(j)); lookup[hash] = word }
                pairs.append((word, document))
                weight += small.contains(hash) ? 0.15 : 1
                i = j + 1
            }
            documents.append(Document(node: Int32(node), factor: factor, weight: weight, start: Int32(start), end: Int32(end)))
        }
        for i in nodes.indices {
            let node = nodes[i], name = names[i] ?? node.label
            if !name.isEmpty { add(name, node: i, factor: 1) }
            if !node.value.isEmpty, node.role != .secureField, name != node.value { add(node.value, node: i, factor: 0.85) }
            if !node.identifier.isEmpty, node.role.isInteractive { add(Fold.splitCamelCase(node.identifier), node: i, factor: 0.8) }
        }
        var postingStart = [Int32](repeating: 0, count: words.count + 1)
        for pair in pairs { postingStart[Int(pair.word) + 1] += 1 }
        for w in 0..<words.count { postingStart[w + 1] += postingStart[w] }
        var next = postingStart, postings = [Int32](repeating: 0, count: pairs.count)
        for pair in pairs { postings[Int(next[Int(pair.word)])] = pair.document; next[Int(pair.word)] += 1 }

        self.position = position; self.parents = parents; self.modal = modal; self.names = names
        self.documents = documents; self.bytes = bytes; self.words = words; self.lookup = lookup
        self.postings = postings; self.postingStart = postingStart
    }

    // MARK: Reading

    public subscript(id: NodeID) -> UINode? { position[id].map { snapshot.nodes[$0] } }
    /// What a person would call the node.
    public func name(of id: NodeID) -> String { position[id].map(name(at:)) ?? "" }
    func name(at index: Int) -> String { names[index] ?? snapshot.nodes[index].label }
    var focused: UINode? { snapshot.focused.flatMap { self[$0] } }

    func isInside(_ index: Int, _ ancestor: Int) -> Bool {
        var current = index
        while current > ancestor { current = Int(parents[current]) }
        return current == ancestor
    }
    /// The nearest ancestor, the node included, that satisfies the condition.
    func nearest(_ index: Int, where condition: (UINode) -> Bool) -> Int? {
        var current = index
        while current >= 0 { if condition(snapshot.nodes[current]) { return current }; current = Int(parents[current]) }
        return nil
    }
    /// The named section around a node ("Hoy", "Auriculares"), to tell two equal buttons apart.
    func section(of index: Int) -> String {
        var current = Int(parents[index])
        let own = name(at: index)
        while current >= 0 {
            let name = name(at: current), role = snapshot.nodes[current].role
            if !name.isEmpty, name != own, role != .window, role != .webArea { return name }
            // The first text of a card names the card.
            if name.isEmpty, [.group, .cell, .row].contains(role) {
                for i in (current + 1)..<snapshot.nodes.count {
                    guard isInside(i, current) else { break }
                    if snapshot.nodes[i].role == .text || snapshot.nodes[i].role == .heading, i != index { return self.name(at: i) }
                }
            }
            current = Int(parents[current])
        }
        return ""
    }

    func word(_ index: Int) -> ArraySlice<UInt8> { bytes[Int(words[index].lowerBound)..<Int(words[index].upperBound)] }
    func wordIndex(_ word: String) -> Int? { lookup[word.utf8.fnv1a].map(Int.init) }
    func documents(containing word: Int) -> ArraySlice<Int32> { postings[Int(postingStart[word])..<Int(postingStart[word + 1])] }

    /// Controls a person sees with no name of their own: rows take the text inside them, fields the
    /// text to their left or just above.
    private static func borrowedNames(_ nodes: [UINode], _ parents: [Int32]) -> [String?] {
        var names = [String?](repeating: nil, count: nodes.count)
        for i in nodes.indices where nodes[i].label.isEmpty {
            switch nodes[i].role {
            case .text, .heading: names[i] = nodes[i].value
            case .row, .cell, .button, .link, .menuItem, .tab, .menuButton:
                var parts: [String] = []
                for j in (i + 1)..<max(i + 1, min(nodes.count, i + 24)) {
                    var ancestor = Int(parents[j])
                    while ancestor > i { ancestor = Int(parents[ancestor]) }
                    guard ancestor == i, parts.count < 5 else { break }
                    let text = nodes[j].label.isEmpty && nodes[j].role == .text ? nodes[j].value : nodes[j].label
                    if !text.isEmpty { parts.append(text) }
                }
                if !parts.isEmpty { names[i] = parts.joined(separator: " · ") }
            case .textField, .textArea, .searchField, .secureField, .comboBox, .popUp, .checkbox, .radio, .toggle, .slider, .stepper:
                let frame = nodes[i].frame
                for j in stride(from: i - 1, through: max(0, i - 4), by: -1) where nodes[j].role == .text || nodes[j].role == .heading {
                    let other = nodes[j].frame
                    let sameLine = abs(other.center.y - frame.center.y) < max(frame.height, 16) && other.x < frame.x
                    let above = other.y < frame.y && frame.y - other.y - other.height < 24 && abs(other.x - frame.x) < 60
                    if sameLine || above { names[i] = nodes[j].label.isEmpty ? nodes[j].value : nodes[j].label; break }
                }
            default: break
            }
        }
        return names
    }
}
