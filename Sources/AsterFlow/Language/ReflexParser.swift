import AsterKit
import Foundation

/// What the parser knows about the Mac. Everything is optional: with less, it understands less.
public struct ReflexContext: Sendable {
    public var apps: [AppRef]
    public var front: AppRef?
    public var screen: ElementIndex?
    public init(apps: [AppRef] = [], front: AppRef? = nil, screen: ElementIndex? = nil) { self.apps = apps; self.front = front; self.screen = screen }
    var frontIsBrowser: Bool { front.map { Places.browsers.contains($0.bundleID) } ?? false }
}

public struct ReflexResult: Sendable, Hashable {
    public enum Control: Sendable, Hashable { case stop, resume }
    /// Understood from the start of the sentence, in order. The rest is for the planner.
    public var steps: [FlowStep] = []
    /// Of the least certain step. 0 when nothing was understood.
    public var confidence = 0.0
    /// Every word of the command is explained by `steps`.
    public var understood = false
    /// Steps that no later word can change: their clause was closed by the start of another command.
    public var closed = 0
    /// What was not understood, in the person's words.
    public var remainder = ""
    /// Seeing the window would settle a doubt ("escribe hola en Madrid": is Madrid a field?).
    public var needsScreen = false
    /// Steps whose meaning depends on what will be on screen when their turn comes, with their clause.
    public var doubts: [FlowStep: String] = [:]
    /// Words for Estela itself: stop or go on.
    public var control: Control?
}

/// Spanish and English commands to steps, without a model. It explains the whole clause or leaves it
/// to the planner: a word left over means it was not understood.
public struct ReflexParser: Sendable {
    static let certain = 0.75
    public init() {}

    public func parse(_ command: String, context: ReflexContext = .init()) -> ReflexResult {
        let tokens = Clauses.corrected(ReflexTokens(command))
        var result = ReflexResult()
        let whole = Clauses(tokens).trim(0..<tokens.tokens.count, keepTail: false)
        guard !whole.isEmpty else { return result }
        let phrase = tokens.folded(whole)
        if Lexicon.stop.contains(phrase) { result.control = .stop; result.understood = true; result.confidence = 1; return result }
        if Lexicon.resume.contains(phrase) { result.control = .resume; result.understood = true; result.confidence = 1; return result }

        let clauses = Clauses(tokens).split()
        var confidence = 1.0
        for (i, clause) in clauses.enumerated() {
            var reading = ClauseReader(tokens: tokens, context: context, previous: result.steps)
            guard let read = reading.read(clause), read.confidence > 0 else {
                result.needsScreen = result.needsScreen || reading.needsScreen
                result.remainder = tokens.text(clause.lowerBound..<tokens.tokens.count)
                result.confidence = result.steps.isEmpty ? 0 : confidence
                return result
            }
            result.needsScreen = result.needsScreen || reading.needsScreen
            result.steps += read.steps
            if reading.doubtful, let step = read.steps.first { result.doubts[step] = tokens.text(clause) }
            confidence = min(confidence, read.confidence)
            if i < clauses.count - 1 { result.closed = result.steps.count }
        }
        result.steps = Self.joinMenus(result.steps)
        result.confidence = confidence
        result.understood = !result.steps.isEmpty && confidence >= Self.certain
        return result
    }

    /// "abre el menú Archivo y elige Exportar" is one path, not a menu left open.
    private static func joinMenus(_ steps: [FlowStep]) -> [FlowStep] {
        steps.reduce(into: []) { joined, step in
            if case .select(let option, nil) = step, case .menu(let path)? = joined.last { joined[joined.count - 1] = .menu(path + [option]) } else { joined.append(step) }
        }
    }
}

// MARK: Splitting

/// Finds where one command ends and the next begins. "y" only separates when a command follows, so
/// "escribe pan y leche" stays whole.
struct Clauses {
    let source: ReflexTokens
    private var tokens: [ReflexTokens.Token] { source.tokens }
    init(_ source: ReflexTokens) { self.source = source }

    func split() -> [Range<Int>] {
        var clauses: [Range<Int>] = [], start = 0, i = 0
        func close(_ end: Int) {
            let clause = trim(start..<end, keepTail: isDictation(start..<end))
            // "Oye Estela," is a greeting, not a command.
            if !clause.isEmpty, !Lexicon.openers.contains(source.folded(clause)) { clauses.append(clause) }
        }
        while i < tokens.count {
            guard i > start, let next = boundary(at: i, dictating: isDictation(start..<i)) else { i += 1; continue }
            close(i)
            start = next; i = next
        }
        close(tokens.count)
        return clauses
    }

    /// "abre Safari, no, Chrome": the correction replaces the object, or the whole command when it
    /// brings its own verb. Never inside dictated text, where "no" is a word like any other.
    static func corrected(_ source: ReflexTokens) -> ReflexTokens {
        let all = Clauses(source)
        for i in source.tokens.indices.dropFirst() where source.tokens[i - 1].kind == .comma || source.tokens[i - 1].kind == .stop {
            guard let length = source.longest(in: Lexicon.repairs, at: i, upTo: source.tokens.count), i + length < source.tokens.count else { continue }
            let clauses = Clauses(ReflexTokens(String(source.source[..<source.tokens[i - 1].range.lowerBound]))), before = clauses.source
            guard let last = clauses.split().last, !clauses.isDictation(last) else { continue }
            let correction = all.trim(i + length..<source.tokens.count, keepTail: true)
            guard !correction.isEmpty else { continue }
            var keep = last.lowerBound
            if !all.startsCommand(correction.lowerBound, strict: false) { keep += before.longest(in: Lexicon.verbs, at: last.lowerBound, upTo: last.upperBound) ?? 0 }
            let kept = keep > 0 ? String(before.source[..<before.tokens[keep - 1].range.upperBound]) + " " : ""
            return corrected(ReflexTokens(kept + source.source[source.tokens[correction.lowerBound].range.lowerBound...]))
        }
        return source
    }

    /// Whether the clause types free text, where "y" and commas are normally part of what is typed.
    private func isDictation(_ range: Range<Int>) -> Bool {
        let clause = trim(range, keepTail: true)
        guard let length = source.longest(in: Lexicon.verbs, at: clause.lowerBound, upTo: clause.upperBound), let verb = Lexicon.verbs[source.folded(clause.lowerBound..<clause.lowerBound + length)] else { return false }
        return ["type", "put", "fill", "change", "search"].contains(verb)
    }

    /// Where the next command starts, when the tokens at `i` separate two commands.
    private func boundary(at i: Int, dictating: Bool) -> Int? {
        var next = i
        while next < tokens.count, tokens[next].kind == .comma || tokens[next].kind == .stop { next += 1 }
        next += source.longest(in: Lexicon.connectors, at: next, upTo: tokens.count) ?? 0
        while next < tokens.count, tokens[next].kind == .comma { next += 1 }
        guard next > i, next < tokens.count else { return nil }
        let command = trim(next..<tokens.count, keepTail: true).lowerBound
        return command < tokens.count && startsCommand(command, strict: dictating) ? next : nil
    }

    /// `strict` while text is being dictated: only the verbs that usually follow typing cut it.
    private func startsCommand(_ i: Int, strict: Bool) -> Bool {
        if let length = source.longest(in: Lexicon.shortcuts, at: i, upTo: tokens.count) {
            return !strict || i + length == tokens.count || tokens[i + length].kind != .word || Lexicon.smallWords.contains(tokens[i + length].folded)
        }
        if let length = source.longest(in: Lexicon.verbs, at: i, upTo: tokens.count), let verb = Lexicon.verbs[source.folded(i..<i + length)] {
            guard i + length < tokens.count || verb == "send" else { return !strict && verb != "create" }
            return !strict || ["press", "double", "secondary", "type", "send", "check", "uncheck", "choose", "fill", "put", "search"].contains(verb)
        }
        // "…y dime si es gratis" is not for a reflex, but it does end the command before it.
        if !strict, source.longest(in: Lexicon.requests, at: i, upTo: tokens.count) != nil { return true }
        return !strict && (source.longest(in: Lexicon.scroll, at: i, upTo: tokens.count) != nil || typo(at: i) != nil)
    }

    /// Without greetings and polite words around the command.
    func trim(_ range: Range<Int>, keepTail: Bool) -> Range<Int> {
        var start = range.lowerBound, end = range.upperBound
        while start < end {
            if tokens[start].kind == .comma || tokens[start].kind == .stop { start += 1; continue }
            guard let length = source.longest(in: Lexicon.openers, at: start, upTo: end) ?? source.longest(in: Lexicon.connectors, at: start, upTo: end), start + length < end else { break }
            start += length
        }
        while end > start {
            if tokens[end - 1].kind == .comma || tokens[end - 1].kind == .stop { end -= 1; continue }
            guard !keepTail, let length = source.longest(in: Lexicon.closers, endingAt: end, from: start) ?? source.longest(in: Lexicon.connectors, endingAt: end, from: start), end - length > start else { break }
            end -= length
        }
        return start..<end
    }

    /// The command meant by a long verb with one letter wrong ("escrive", "pulza").
    func typo(at i: Int) -> String? {
        guard i < tokens.count, tokens[i].kind == .word, tokens[i].folded.utf8.count >= 5 else { return nil }
        let word = tokens[i].folded
        let close = Set(Lexicon.verbs.filter { !$0.key.contains(" ") && $0.key.utf8.count >= 5 && Typos.distance($0.key.utf8, word.utf8, limit: 1) != nil }.values)
        return close.count == 1 ? close.first : nil
    }
}
