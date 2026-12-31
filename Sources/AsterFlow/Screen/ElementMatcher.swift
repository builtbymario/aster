import Foundation

public struct ElementMatch: Sendable, Hashable {
    public enum Kind: Int, Sendable, Comparable {
        /// By place only: "el segundo", "el campo de la derecha".
        case position
        case fuzzy, partial, synonym, exact
        public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }
    public var node: UINode
    /// What a person would call it, which an unlabelled control borrows from the text around it.
    public var name: String
    /// The section it is in, to tell equals apart.
    public var section: String
    public var score: Double
    public var kind: Kind
}

public enum MatchVerdict: Sendable, Hashable {
    case found(ElementMatch)
    /// Several fit equally well: the caller asks instead of guessing. Best first.
    case ambiguous([ElementMatch])
    case missing
}

public enum ElementMatcher {
    static let accepted = 0.6
    /// Two candidates closer than this are equally good.
    private static let margin = 0.05

    public static func find(_ description: String, purpose: ElementQuery.Purpose = .any, in index: ElementIndex) -> MatchVerdict {
        find(ElementQuery(description, purpose: purpose), in: index)
    }
    public static func find(_ query: ElementQuery, in index: ElementIndex) -> MatchVerdict {
        // Someone may literally be reading the label: "Guardar en la nube", "Botón de ayuda".
        let literal = Search(query.literal, index).ranked()
        if let best = literal.first, best.kind >= .synonym, best.score > 0.9, best.kind == .exact || query.roles.isEmpty || query.words.isEmpty { return verdict(literal) }
        if query.relation != nil {
            let placed = Search(query, index).ranked()
            return placed.isEmpty ? find(query.unplaced, in: index) : verdict(placed)
        }
        let ranked = Search(query, index).ranked()
        return verdict(ranked.isEmpty ? literal : ranked)
    }

    private static func verdict(_ ranked: [ElementMatch]) -> MatchVerdict {
        guard let best = ranked.first, best.score >= accepted else { return .missing }
        let equals = ranked.prefix { $0.score > best.score - margin }
        return equals.count == 1 ? .found(best) : .ambiguous(Array(equals.prefix(6)))
    }

    // MARK: One search

    private struct Search {
        typealias Hit = (node: Int, score: Double, kind: ElementMatch.Kind)
        let query: ElementQuery, index: ElementIndex, nodes: [UINode]
        init(_ query: ElementQuery, _ index: ElementIndex) { self.query = query; self.index = index; nodes = index.snapshot.nodes }

        func ranked() -> [ElementMatch] {
            var hits = query.words.isEmpty ? byRole() : byText(query.words)
            if let relation = query.relation { hits = place(hits, relation) }
            if let ordinal = query.ordinal { return pick(ordinal, hits) }
            return hits.sorted { $0.score != $1.score ? $0.score > $1.score : $0.node < $1.node }.prefix(12).map(match)
        }
        private func match(_ hit: Hit) -> ElementMatch {
            ElementMatch(node: nodes[hit.node], name: index.name(at: hit.node), section: index.section(of: hit.node), score: hit.score, kind: hit.kind)
        }

        // MARK: By text

        private func byText(_ words: [String]) -> [Hit] {
            var best: [Int: Hit] = [:]
            func merge(_ words: [String], factor: Double, kind: ElementMatch.Kind) {
                for hit in overlap(words) {
                    guard let node = target(for: hit.node) else { continue }
                    let score = adjust(hit.score * factor - (node == hit.node ? 0 : 0.03), node)
                    if score > best[node]?.score ?? 0 { best[node] = (node, score, min(kind, hit.kind)) }
                }
            }
            merge(words, factor: 1, kind: .exact)
            for other in Lexicon.synonyms[words.joined(separator: " ")] ?? [] { merge(other.split(separator: " ").map(String.init), factor: 0.97, kind: .synonym) }
            return best.values.filter { $0.score >= 0.45 }
        }

        /// Texts that share words with the phrase, scored by how much of each covers the other.
        private func overlap(_ words: [String]) -> [Hit] {
            struct Tally { var matched: Float = 0, covered: Float = 0, last: Float = 0, word: Int32 = -1, kind = ElementMatch.Kind.exact }
            let documents = index.documents
            var tallies = [Tally](repeating: Tally(), count: documents.count), touched: [Int] = [], total: Float = 0
            for (i, word) in words.enumerated() {
                let weight: Float = Lexicon.smallWords.contains(word) ? 0.15 : 1
                total += weight
                for (found, similarity, kind) in similar(word) {
                    for document in index.documents(containing: found) {
                        let d = Int(document)
                        if tallies[d].word == -1 { touched.append(d) }
                        if tallies[d].word == Int32(i) {
                            if tallies[d].last >= similarity { continue }
                            tallies[d].matched -= tallies[d].last * weight
                        } else { tallies[d].covered += weight }
                        tallies[d].matched += similarity * weight; tallies[d].last = similarity; tallies[d].word = Int32(i)
                        tallies[d].kind = min(tallies[d].kind, kind)
                    }
                }
            }
            let phrase = Array(words.joined(separator: " ").utf8)
            return touched.map { d in
                let document = documents[d], tally = tallies[d]
                let said = Double(tally.matched / total), read = Double(min(1, tally.covered / max(document.weight, 0.15)))
                let text = index.bytes[Int(document.start)..<Int(document.end)]
                var score: Double, kind = tally.kind
                if text.elementsEqual(phrase) { score = 1 }
                else if said > 0.99, read > 0.99 { score = 0.96 }
                else if said > 0.9, read > 0.99, tally.kind == .synonym { score = 0.95 }
                else {
                    score = pow(said, 1.5) * (0.74 + 0.22 * read) + (text.starts(with: phrase) ? 0.03 : 0)
                    // Everything the control says was said, among other words: "guardar los cambios" for «Guardar».
                    if read > 0.99, said >= 0.5 { score = max(score, 0.5 + 0.25 * said) }
                    kind = min(kind, .partial)
                }
                return (Int(document.node), score * Double(document.factor), kind)
            }
        }

        /// Words of the window that are, mean or sound like the one said.
        private func similar(_ word: String) -> [(Int, Float, ElementMatch.Kind)] {
            var found: [(Int, Float, ElementMatch.Kind)] = []
            if let same = index.wordIndex(word) { found.append((same, 1, .exact)) }
            for other in Lexicon.synonyms[word] ?? [] { if let known = index.wordIndex(other) { found.append((known, 0.97, .synonym)) } }
            let spoken = Array(word.utf8), limit = Typos.allowed(spoken.count)
            guard found.isEmpty, spoken.count >= 3 else { return found }
            for i in index.words.indices {
                let length = index.words[i].count
                if length > spoken.count, length <= spoken.count * 3, index.word(i).starts(with: spoken) { found.append((i, 0.88, .partial)); continue }
                if length >= 4, length < spoken.count, spoken.count - length <= 3, spoken.starts(with: index.word(i)) { found.append((i, 0.88, .partial)); continue }
                guard limit > 0, abs(length - spoken.count) <= limit, let mistakes = Typos.distance(spoken, index.word(i), limit: limit) else { continue }
                found.append((i, mistakes == 1 ? 0.88 : 0.8, .fuzzy))
            }
            return found
        }

        // MARK: By role and place

        private func byRole() -> [Hit] {
            var roles = query.roles
            if roles.isEmpty {
                // "el segundo": an item of the main list; next to something, whatever fits the purpose.
                if query.relation == nil || query.relation == .inside { return listItems() }
                roles = purposeRoles ?? UIRole.allCases.filter(\.isInteractive)
            } else if roles.contains(.row), query.ordinal != nil { return listItems() }
            return nodes.indices.filter { roles.contains(nodes[$0].role) }.map { ($0, adjust(0.9, $0), .position) }.filter { $0.1 >= 0.45 }
        }
        private var purposeRoles: [UIRole]? {
            switch query.purpose {
            case .edit: [.textField, .textArea, .searchField, .secureField, .comboBox]
            case .toggle: [.checkbox, .radio, .toggle]
            case .choose: [.popUp, .comboBox, .menuButton]
            case .any, .press: nil
            }
        }
        /// The items of the largest list of the window, or of the dialog in front.
        private func listItems() -> [Hit] {
            var groups: [Int: [Int]] = [:]
            for i in nodes.indices where [.row, .cell, .link, .menuItem, .radio].contains(nodes[i].role) {
                if let modal = index.modal, !index.isInside(i, modal) { continue }
                // A cell belongs to its row, and a link inside a row is not another item.
                if index.parents[i] >= 0, index.nearest(Int(index.parents[i]), where: { $0.role == .row }) != nil { continue }
                // One link per card: the cards are the siblings.
                var parent = Int(index.parents[i])
                if parent >= 0, nodes[parent].role == .group { parent = Int(index.parents[parent]) }
                groups[parent, default: []].append(i)
            }
            func rank(_ items: [Int]) -> Int { items.count + (items.contains { nodes[$0].role == .row } ? 1000 : 0) }
            guard let items = groups.values.max(by: { rank($0) != rank($1) ? rank($0) < rank($1) : $0[0] > $1[0] }) else { return [] }
            return items.map { ($0, 0.9, .position) }
        }

        private func pick(_ ordinal: Int, _ hits: [Hit]) -> [ElementMatch] {
            guard let best = hits.map(\.score).max() else { return [] }
            let equals = hits.filter { $0.score > best - 0.12 }.sorted { $0.node < $1.node }
            let i = ordinal > 0 ? ordinal - 1 : equals.count + ordinal
            return equals.indices.contains(i) ? [match(equals[i])] : []
        }

        private func place(_ hits: [Hit], _ relation: Lexicon.Relation) -> [Hit] {
            if relation == .inside {
                let containers = containers()
                return containers.isEmpty ? [] : hits.filter { hit in containers.contains { $0 != hit.node && index.isInside(hit.node, $0) } }
            }
            guard let anchor = overlap(query.anchor).filter({ $0.score > 0.6 }).max(by: { $0.score != $1.score ? $0.score < $1.score : $0.node > $1.node })?.node else { return [] }
            let origin = nodes[anchor].frame
            let placed: [(hit: Hit, distance: Double)] = hits.compactMap { hit in
                guard hit.node != anchor else { return nil }
                let frame = nodes[hit.node].frame, dx = frame.center.x - origin.center.x, dy = frame.center.y - origin.center.y
                let sameLine = abs(dy) < max(origin.height, frame.height) * 0.75
                switch relation {
                case .right where !(sameLine && dx > 0), .left where !(sameLine && dx < 0), .below where dy <= 0 || sameLine, .above where dy >= 0 || sameLine: return nil
                default: return (hit, (dx * dx + dy * dy).squareRoot() * (sameLine ? 0.5 : 1))
                }
            }
            guard let nearest = placed.map(\.distance).min() else { return [] }
            return placed.map { ($0.hit.node, $0.distance == nearest ? max($0.hit.score, 0.8) : $0.hit.score - 0.3, $0.hit.kind) }
        }
        private func containers() -> [Int] {
            if let roles = Lexicon.containerWords[query.anchor.joined(separator: " ")] { return nodes.indices.filter { roles.contains(nodes[$0].role) } }
            return overlap(query.anchor).filter { $0.score > 0.7 }.compactMap { hit in
                switch nodes[hit.node].role {
                case .text, .heading: index.parents[hit.node] >= 0 ? Int(index.parents[hit.node]) : nil
                case .row, .cell: hit.node
                case let role: role.isInteractive ? nil : hit.node
                }
            }
        }

        // MARK: Fitness

        /// The node to act on when a text matched: the row or button that contains it.
        private func target(for i: Int) -> Int? {
            if nodes[i].role.isInteractive || nodes[i].abilities.contains(.press) { return i }
            if [.window, .webArea, .menuBar].contains(nodes[i].role) { return nil }
            return index.nearest(i) { $0.role.isInteractive || $0.abilities.contains(.press) } ?? i
        }

        private func adjust(_ base: Double, _ i: Int) -> Double {
            let node = nodes[i]
            var score = base
            if !query.roles.isEmpty { score += query.roles.contains(node.role) ? 0.04 : -0.2 }
            let editable = node.role.isEditable
            switch query.purpose {
            case .any: if !node.role.isInteractive { score -= 0.06 }
            case .press:
                if editable || node.role == .popUp { score -= 0.07 } else if !node.role.isInteractive, !node.abilities.contains(.press) { score -= 0.12 }
            case .edit: score += editable ? 0.02 : node.role == .popUp ? -0.1 : -0.5
            case .toggle: score += [.checkbox, .radio, .toggle].contains(node.role) ? 0.02 : -0.5
            case .choose: score += [.popUp, .comboBox, .menuButton].contains(node.role) ? 0.02 : -0.3
            }
            if node.state.contains(.disabled) { score -= 0.25 }
            if node.state.contains(.offscreen) { score -= 0.08 }
            if let modal = index.modal, !index.isInside(i, modal) { score -= 0.25 }
            if isNearFocus(i) { score += 0.06 }
            return score
        }
        /// In the same card, row or form section as the keyboard focus.
        private func isNearFocus(_ i: Int) -> Bool {
            guard let focused = index.snapshot.focused.flatMap({ index.position[$0] }), focused != i, index.parents[i] >= 0, index.parents[i] == index.parents[focused] else { return false }
            return [.group, .row, .cell, .dialog, .sheet].contains(nodes[Int(index.parents[i])].role)
        }
    }
}

extension UIRole {
    /// Takes text from the keyboard.
    public var isEditable: Bool {
        switch self { case .textField, .textArea, .searchField, .secureField, .comboBox: true; default: false }
    }
}
