import AsterKit
import Foundation

/// Turns a task that worked into steps that can be repeated without a model, and recognises it when
/// it is asked for again. What the person said becomes a slot; what came from anywhere else is only
/// kept if the person saves the recipe on purpose.
enum RecipeBook {
    /// Failures in a row that retire a recipe, and successes of the same shape that activate it.
    static let patience = 3, trust = 2

    // MARK: Learning

    /// nil when repeating it would mean guessing: a picture was needed, a text was composed by the
    /// model, or something was chosen by its contents and the command does not say which.
    static func learn(_ command: String, _ done: [StepResult], constants: Bool = false) -> Recipe? {
        var writer = Writer(command, constants: constants), steps: [RecipeStep] = []
        for result in done {
            switch result.report.outcome {
            // A step that found nothing did nothing: the way that worked is what came after.
            case .failed where !result.acted: continue
            case .verified, .alreadyDone: break
            case .unverified: if case .key = result.report.step { break }; return nil
            default: return nil
            }
            if case .wait = result.report.step { continue }
            guard let step = writer.write(result) else { return nil }
            steps.append(step)
        }
        guard !steps.isEmpty, let pattern = writer.pattern, constants || !writer.leavesSomethingPersonal else { return nil }
        return Recipe(pattern: pattern, title: constants ? command : writer.title, steps: steps, state: constants ? .active : .learning, saved: constants)
    }

    /// The same task done again: it earns trust, moves its anchors or starts over.
    static func merge(_ new: Recipe, into old: Recipe) -> Recipe {
        var merged = old
        merged.updated = Date(); merged.failures = 0; merged.steps = new.steps
        if new.saved { merged.saved = true; merged.state = .active; merged.title = new.title; return merged }
        let same = zip(old.steps, new.steps).allSatisfy { $0.isLike($1) } && old.steps.count == new.steps.count
        if same, old.state != .retired {
            merged.successes += 1
            if merged.successes >= trust { merged.state = .active }
        } else {
            // A model wrote these steps: they do not inherit the trust of what the person saved.
            merged.saved = false; merged.title = new.title
            // By the same route, only where its controls are has changed.
            if old.state != .active || old.steps.map(\.verb) != new.steps.map(\.verb) { merged.state = .learning; merged.successes = 1 }
        }
        return merged
    }

    /// Writes steps with slots for what the command said.
    private struct Writer {
        let tokens: ReflexTokens, body: Range<Int>, constants: Bool
        private var slots: [Range<Int>] = []
        /// The apps it went through, whose names are not personal.
        private var apps: Set<String> = []
        /// Named by what they contain, which will be something else next time.
        private static let contents: Set<UIRole> = [.row, .cell, .link, .text, .image, .heading, .tab]

        init(_ command: String, constants: Bool) {
            tokens = Clauses.corrected(ReflexTokens(command)); self.constants = constants
            body = Clauses(tokens).trim(0..<tokens.tokens.count, keepTail: false)
        }

        /// "apunta {1} en la lista". nil when nothing but slots is left to recognise it by.
        var pattern: String? {
            var words: [String] = [], own = 0, i = body.lowerBound
            while i < body.upperBound {
                if let slot = slots.firstIndex(where: { $0.lowerBound == i }) { words.append("{\(slot + 1)}"); i = slots[slot].upperBound; continue }
                let word = tokens.tokens[i].folded; i += 1
                if word.isEmpty { continue }
                words.append(word)
                if !Lexicon.smallWords.contains(word) { own += 1 }
            }
            return own > 0 ? words.joined(separator: " ") : nil
        }

        /// The words of the command that no slot covers: they are written to disk as they are.
        private var constantWords: [Int] { body.filter { i in !tokens.tokens[i].folded.isEmpty && !slots.contains { $0.contains(i) } } }
        /// A number, an address or a name that no step used. Nothing explains it, so it is not kept.
        var leavesSomethingPersonal: Bool {
            constantWords.contains { i in
                let word = tokens.tokens[i]
                if word.text.contains(where: { $0.isNumber || $0 == "@" }) { return true }
                return i > body.lowerBound && word.text.first?.isUppercase == true && !apps.contains(word.folded)
            }
        }
        /// "recuérdame … entre mis cosas"
        var title: String {
            var words: [String] = [], i = body.lowerBound
            while i < body.upperBound {
                if let slot = slots.first(where: { $0.lowerBound == i }) { words.append("…"); i = slot.upperBound; continue }
                if !tokens.tokens[i].folded.isEmpty { words.append(tokens.tokens[i].text) }
                i += 1
            }
            return words.joined(separator: " ")
        }

        mutating func write(_ result: StepResult) -> RecipeStep? {
            if let app = result.app { apps.formUnion(Fold.words(app.name)) }
            let anchor = result.anchor, step = result.report.step
            var kept = anchor
            // What surrounds a control may be somebody's data. Without it, two equal controls are simply not found.
            if !constants { kept?.section = "" }
            /// The control: a slot when it is named by contents the person mentioned, its anchor otherwise.
            func place(_ writer: inout Self) -> Target? {
                guard let anchor, !anchor.name.isEmpty || !anchor.identifier.isEmpty else { return nil }
                if Self.contents.contains(anchor.role) {
                    if let slot = writer.mention(in: anchor.name) { kept = nil; return Target(slot) }
                    guard writer.constants else { return nil }
                }
                return anchor.name.contains("{") ? nil : Target(anchor.name.isEmpty ? anchor.identifier : anchor.name)
            }
            let written: FlowStep
            switch step {
            case .press(_, let kind): guard let target = place(&self) else { return nil }; written = .press(target, kind)
            case .check(_, let on): guard let target = place(&self) else { return nil }; written = .check(target, on: on)
            case .scroll(.some, let direction, let amount): guard let target = place(&self) else { return nil }; written = .scroll(target, direction, amount: amount)
            case .set(_, let text, let enter): guard let target = place(&self), let text = self.text(text) else { return nil }; written = .set(target, text, enter: enter)
            case .type(let text, let enter): guard let text = self.text(text) else { return nil }; written = .type(text, enter: enter)
            case .search(let text): guard let text = self.text(text) else { return nil }; written = .search(text)
            case .select(let option, .some): guard let target = place(&self), let option = text(option) else { return nil }; written = .select(option: option, from: target)
            case .select(let option, nil): guard let option = text(option) else { return nil }; if option.hasPrefix("{") { kept = nil }; written = .select(option: option, from: nil)
            case .openURL(let url): guard let url = address(url) else { return nil }; written = .openURL(url)
            case .openFile(let path): guard let path = text(path) else { return nil }; written = .openFile(path)
            case .openApp, .key, .menu, .scroll, .closeWindow, .quitApp: written = step
            case .point, .wait, .ask, .look, .say, .done: return nil
            }
            return RecipeStep(step: written, app: result.app?.bundleID ?? "", anchor: kept)
        }

        /// What was typed, if the person said it. Anything else was composed or read somewhere.
        private mutating func text(_ text: String) -> String? {
            if let slot = slot(for: text) { return slot }
            return constants && !text.contains("{") ? text : nil
        }
        private mutating func slot(for text: String) -> String? {
            let wanted = Fold.string(text)
            guard wanted.count > 1 || Int(wanted) != nil else { return nil }
            for start in body { for end in start + 1...body.upperBound where tokens.folded(start..<end) == wanted {
                guard let number = take(start..<end) else { continue }
                // "llevar pan" was written «Llevar pan»: next time too.
                let raised = text.first?.isUppercase == true && tokens.text(start..<end).first?.isUppercase == false
                return "{\(number)\(raised ? "^" : "")}"
            } }
            return nil
        }
        /// The longest part of the command that a name contains.
        private mutating func mention(in name: String) -> String? {
            let label = " " + Fold.words(name).joined(separator: " ") + " "
            var best: Range<Int>?
            for start in body { for end in start + 1...body.upperBound where end - start > best?.count ?? 0 {
                let phrase = tokens.folded(start..<end)
                if !phrase.isEmpty, label.contains(" " + phrase + " "), !phrase.split(separator: " ").allSatisfy({ Lexicon.smallWords.contains(String($0)) }) { best = start..<end }
            } }
            return best.flatMap { take($0) }.map { "{\($0)}" }
        }
        private mutating func take(_ range: Range<Int>) -> Int? {
            if let known = slots.firstIndex(of: range) { return known + 1 }
            guard !slots.contains(where: { $0.overlaps(range) }) else { return nil }
            slots.append(range)
            return slots.count
        }
        /// A site, or a search in it for something the person said. Any other address may name somebody or carry their data.
        private mutating func address(_ url: String) -> String? {
            if constants { return url.contains("{") ? nil : url }
            guard var parts = URLComponents(string: url), ["http", "https"].contains(parts.scheme), parts.user == nil, parts.password == nil, parts.fragment == nil else { return nil }
            guard var items = parts.queryItems, !items.isEmpty else { return ["", "/"].contains(parts.path) ? url : nil }
            guard parts.path.allSatisfy({ $0.isLetter || $0 == "/" }) else { return nil }
            for i in items.indices {
                guard let value = items[i].value, !value.isEmpty else { continue }
                guard let slot = slot(for: value) else { return nil }
                items[i].value = slot
            }
            parts.queryItems = items
            return parts.string
        }
    }

    // MARK: Recognising

    /// The recipe for exactly this phrase, slots aside, and what fills them.
    static func match(_ command: String, in recipes: [Recipe], front: String?) -> (recipe: Recipe, slots: [String])? {
        let tokens = Clauses.corrected(ReflexTokens(command))
        let words = Clauses(tokens).trim(0..<tokens.tokens.count, keepTail: false).filter { !tokens.tokens[$0].folded.isEmpty }
        for recipe in recipes where recipe.state == .active {
            guard let first = recipe.steps.first, first.opensSomething || first.app == front else { continue }
            var taken: [Int: Range<Int>] = [:]
            if walk(recipe.pattern.split(separator: " ")[...], words[...], tokens, &taken) {
                return (recipe, (1...max(1, taken.count)).compactMap { taken[$0].map(tokens.text) })
            }
        }
        return nil
    }
    private static func walk(_ pattern: ArraySlice<Substring>, _ words: ArraySlice<Int>, _ tokens: ReflexTokens, _ taken: inout [Int: Range<Int>]) -> Bool {
        guard let part = pattern.first else { return words.isEmpty }
        guard let next = words.first else { return false }
        guard part.hasPrefix("{"), let slot = Int(part.dropFirst().dropLast()) else {
            return tokens.tokens[next].folded == part && walk(pattern.dropFirst(), words.dropFirst(), tokens, &taken)
        }
        for length in 1...min(12, words.count) {
            let range = next..<words[words.startIndex + length - 1] + 1
            // "…a Ana y borra todo" is more than a name: a slot never swallows another command.
            guard Clauses(ReflexTokens(tokens.text(range))).split().count <= 1 else { break }
            taken[slot] = range
            if walk(pattern.dropFirst(), words.dropFirst(length), tokens, &taken) { return true }
        }
        taken[slot] = nil
        return false
    }
}

extension RecipeStep {
    var verb: String { step.json["do"]?.string ?? "" }
    /// It brings its own app to the front, so it does not matter which one is there.
    var opensSomething: Bool { switch step { case .openApp, .openURL, .openFile: true; default: false } }
    fileprivate func isLike(_ other: RecipeStep) -> Bool {
        step == other.step && app == other.app && anchor?.role == other.anchor?.role && anchor?.name == other.anchor?.name
    }

    /// The step with its slots filled.
    func filled(with slots: [String]) -> FlowStep {
        func fill(_ text: String) -> String {
            guard text.contains("{") else { return text }
            return slots.enumerated().reduce(text) { text, slot in
                text.replacingOccurrences(of: "{\(slot.offset + 1)}", with: slot.element).replacingOccurrences(of: "{\(slot.offset + 1)^}", with: slot.element.prefix(1).uppercased() + slot.element.dropFirst())
            }
        }
        if case .openURL(let url) = step, var parts = URLComponents(string: url), let items = parts.queryItems {
            parts.queryItems = items.map { URLQueryItem(name: $0.name, value: $0.value.map(fill)) }
            return .openURL(parts.string ?? url)
        }
        return (try? FlowStep(json: step.json.mapStrings(fill))) ?? step
    }
}
