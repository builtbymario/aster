import Foundation

/// Light coloring for code: comments, texts, numbers and keywords. No grammar, one pass.
nonisolated enum SyntaxHighlighter {
    enum Kind: Sendable { case comment, string, number, keyword }
    struct Span: Hashable, Sendable { var range: NSRange; var kind: Kind }

    private struct Rules { var line: [String]; var block: (String, String)?; var quotes = "\"'"; var words: Set<String>; var ignoresCase = false }
    private static func words(_ text: String) -> Set<String> { Set(text.split(separator: " ").map(String.init)) }
    private static let families: [(String, Rules)] = [
        ("swift", .init(line: ["//"], block: ("/*", "*/"), quotes: "\"", words: words("let var func if else guard return for in while switch case default struct class enum protocol extension import public private static self Self nil true false try await async throws throw do catch init some any actor where break continue defer nonisolated"))),
        ("js javascript ts typescript jsx tsx", .init(line: ["//"], block: ("/*", "*/"), quotes: "\"'`", words: words("const let var function return if else for of in while switch case default break continue class extends new this null undefined true false import export from async await try catch finally throw typeof interface type enum as"))),
        ("python py", .init(line: ["#"], block: nil, words: words("def return if elif else for in while class import from as try except finally raise with lambda None True False and or not is pass break continue yield async await self global"))),
        ("bash sh zsh shell console", .init(line: ["#"], block: nil, words: words("if then else elif fi for in do done while case esac function return export local echo exit set"))),
        ("sql", .init(line: ["--"], block: ("/*", "*/"), words: words("select from where group by order having join left right inner outer on as and or not null insert into values update set delete create table index view with limit distinct union all case when then else end in is like between count sum avg min max desc asc"), ignoresCase: true)),
        ("ruby rb", .init(line: ["#"], block: nil, words: words("def end if else elsif unless do class module return nil true false self require yield while case when"))),
        ("yaml yml toml ini dockerfile makefile", .init(line: ["#"], block: nil, words: words("true false null"))),
        ("json", .init(line: [], block: nil, quotes: "\"", words: words("true false null"))),
        ("html xml svg", .init(line: [], block: ("<!--", "-->"), words: [])),
        ("css scss", .init(line: [], block: ("/*", "*/"), words: [])),
        ("rust rs", .init(line: ["//"], block: ("/*", "*/"), quotes: "\"", words: words("fn let mut if else match for in while loop return struct enum impl trait pub use mod self Self true false async await move ref where const static"))),
        ("go golang", .init(line: ["//"], block: ("/*", "*/"), quotes: "\"`", words: words("func return if else for range switch case default package import type struct interface var const go defer chan select map nil true false"))),
        ("c cpp c++ h java kotlin kt csharp cs php dart scala", .init(line: ["//"], block: ("/*", "*/"), words: words("if else for while do switch case default break continue return true false null new class struct enum public private protected static const void int float double char bool try catch finally throw import package extends implements interface this super final var using namespace template typename auto sizeof fun val when object echo string foreach override sealed data"))),
    ]
    private static let byName: [String: Rules] = Dictionary(families.flatMap { names, rules in names.split(separator: " ").map { (String($0), rules) } }, uniquingKeysWith: { first, _ in first })

    /// Ranges in UTF-16 units. Empty for languages it does not know.
    static func spans(_ code: String, language: String) -> [Span] {
        guard let rules = byName[language] else { return [] }
        let text = Array(code.utf16)
        // Coloring is a courtesy: a huge file is shown plain.
        guard text.count <= 60_000 else { return [] }
        var spans: [Span] = [], index = 0
        let line = rules.line.map { Array($0.utf16) }, block = rules.block.map { (Array($0.0.utf16), Array($0.1.utf16)) }, quotes = Set(rules.quotes.utf16)
        func starts(_ mark: [UInt16], _ at: Int) -> Bool { at + mark.count <= text.count && text[at..<(at + mark.count)].elementsEqual(mark) }
        func isDigit(_ unit: UInt16) -> Bool { (48...57).contains(unit) }
        func isWord(_ unit: UInt16) -> Bool { unit == 95 || isDigit(unit) || (65...90).contains(unit) || (97...122).contains(unit) || unit > 127 }
        func add(_ from: Int, _ kind: Kind) { spans.append(.init(range: NSRange(location: from, length: index - from), kind: kind)) }
        while index < text.count {
            let start = index, unit = text[index]
            if let block, starts(block.0, index) {
                index += block.0.count
                while index < text.count, !starts(block.1, index) { index += 1 }
                index = min(text.count, index + block.1.count); add(start, .comment)
            } else if index == 0 || !isWord(text[index - 1]), line.contains(where: { starts($0, index) }) {
                while index < text.count, text[index] != 10 { index += 1 }
                add(start, .comment)
            } else if quotes.contains(unit) {
                index += 1
                while index < text.count, text[index] != unit, text[index] != 10 || unit == 96 { index += text[index] == 92 ? 2 : 1 }
                index = min(text.count, index + 1); add(start, .string)
            } else if isWord(unit) {
                while index < text.count, isWord(text[index]) || (text[index] == 46 && isDigit(unit)) { index += 1 }
                if isDigit(unit) { add(start, .number) } else {
                    let word = String(decoding: text[start..<index], as: UTF16.self)
                    if rules.words.contains(rules.ignoresCase ? word.lowercased() : word) { add(start, .keyword) }
                }
            } else { index += 1 }
        }
        return spans
    }
}
