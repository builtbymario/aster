import Foundation
import Testing
@testable import AsterApp

@Suite struct MarkdownTests {
    private func plain(_ text: String) -> MarkdownBlock { .paragraph([InlineRun(text: text)]) }
    private func text(_ runs: [InlineRun]) -> String { runs.map(\.text).joined() }

    @Test func readsEveryKindOfBlock() {
        let blocks = BlockParser.parse("""
        # Título ##
        Uno
        dos
        - a
          - b
        1. x
        > cita
        sigue

        ---
        | A | B |
        |:--|--:|
        | 1 | `a|b` |
        ```swift
        let x = 1
        ```
        $$
        \\frac{a}{b}
        $$
        """)
        #expect(blocks.count == 9)
        #expect(blocks[0] == .heading(1, [InlineRun(text: "Título")]))
        #expect(blocks[1] == .paragraph([InlineRun(text: "Uno\ndos")]))
        let inner = MarkdownItem(marker: .bullet, blocks: [plain("b")]), outer = MarkdownItem(marker: .bullet, blocks: [plain("a"), .list([inner])])
        #expect(blocks[2] == .list([outer]))
        #expect(blocks[3] == .list([MarkdownItem(marker: .number(1), blocks: [plain("x")])]))
        #expect(blocks[4] == .quote([plain("cita\nsigue")]))
        #expect(blocks[5] == .rule)
        guard case .table(let table) = blocks[6] else { Issue.record("not a table"); return }
        #expect(table.alignments == [.leading, .trailing] && table.plain == "A\tB\n1\ta|b")
        #expect(table.rows[0][1].first?.style == .code)
        #expect(blocks[7] == .code(language: "swift", text: "let x = 1"))
        #expect(blocks[8] == .math("a/b"))
    }

    @Test func readsInlineMarks() {
        #expect(InlineParser.parse("**a** *b* ~~c~~ `d*e*`").map(\.style) == [.bold, [], .italic, [], .strike, [], .code])
        #expect(InlineParser.parse("***a***").first?.style == [.bold, .italic])
        #expect(InlineParser.parse("snake_case_name") == [InlineRun(text: "snake_case_name")])
        #expect(InlineParser.parse("2 * 3 * 4") == [InlineRun(text: "2 * 3 * 4")])
        #expect(InlineParser.parse("cuesta $5 y no $6") == [InlineRun(text: "cuesta $5 y no $6")])
        #expect(InlineParser.parse("$x^2$").first == InlineRun(text: "x²", style: .math))
        #expect(text(InlineParser.parse("\\*no\\* &amp; a<br>b")) == "*no* & a\nb")
        #expect(InlineParser.parse("a **sin cerrar") == [InlineRun(text: "a **sin cerrar")])
    }

    @Test func findsLinks() {
        #expect(InlineParser.parse("[Aster **1**](https://a.es \"t\")").map(\.link) == ["https://a.es", "https://a.es"])
        #expect(InlineParser.parse("mira https://a.es/x(1). Bien")[1] == InlineRun(text: "https://a.es/x(1)", link: "https://a.es/x(1)"))
        #expect(InlineParser.parse("(https://a.es)")[1].link == "https://a.es")
        #expect(InlineParser.parse("<ana@a.es>").first?.link == "mailto:ana@a.es")
        // A picture never becomes a download: only its description and where it leads.
        #expect(InlineParser.parse("![logo](https://a.es/l.png)") == [InlineRun(text: "logo", link: "https://a.es/l.png")])
        #expect(InlineParser.parse("[a] (b)") == [InlineRun(text: "[a] (b)")])
    }

    @Test func listsKeepNumbersTasksAndContinuations() {
        guard case .list(let items) = BlockParser.parse("3. a\n   sigue\n\n   otro\n4. [x] b\n5. [ ] c")[0] else { Issue.record("not a list"); return }
        #expect(items.map(\.marker) == [.number(3), .task(done: true), .task(done: false)])
        #expect(items[0].blocks.count == 2)
        // Two spaces nest under a number too, as models write it.
        guard case .list(let outer) = BlockParser.parse("1. a\n  - b\n2. c")[0] else { Issue.record("not a list"); return }
        #expect(outer.count == 2)
    }

    @Test func arrivingInPiecesGivesTheSameBlocks() {
        let source = PreviewData.answer + "\n\n" + PreviewData.reply + "\n\n- a\n\n- b\n\n  más\n\nfin\n\n3. x\n4. y\n\n```\ncódigo sin cerrar"
        let whole = BlockParser.parse(source)
        for size in [1, 2, 3, 7, 40, 333] {
            var document = MarkdownDocument(), rest = Substring(source)
            while !rest.isEmpty { document.append(String(rest.prefix(size))); rest = rest.dropFirst(size) }
            #expect(document.blocks == whole, "pieces of \(size)")
        }
    }

    @Test func onlyTheEndIsParsedAgain() {
        var document = MarkdownDocument(PreviewData.answer + "\n\nUn párrafo\n")
        let before = document.blocks
        document.append("más texto")
        #expect(document.changedFrom >= before.count - 1)
        #expect(Array(document.blocks.prefix(before.count - 1)) == Array(before.dropLast()))
    }

    @Test(arguments: [String(repeating: "*a", count: 20_000), String(repeating: "[", count: 20_000), String(repeating: "`a``", count: 10_000), String(repeating: "> ", count: 3_000) + "x",
                      String(repeating: "- ", count: 3_000) + "x", String(repeating: "$a", count: 20_000), String(repeating: "\\frac{", count: 5_000), String(repeating: "|", count: 20_000)])
    func hostileTextEndsSoon(_ source: String) {
        let time = ContinuousClock().measure { _ = BlockParser.parse(source); _ = MathText.plain(source) }
        #expect(time < .seconds(4))
    }

    @Test func colorsCode() {
        let code = "let a = \"x\" // fin 1"
        let spans = SyntaxHighlighter.spans(code, language: "swift").map { ((code as NSString).substring(with: $0.range), $0.kind) }
        #expect(spans.map(\.0) == ["let", "\"x\"", "// fin 1"])
        #expect(SyntaxHighlighter.spans("x = 1", language: "desconocido").isEmpty)
        #expect(SyntaxHighlighter.spans("SELECT 'sin cerrar", language: "sql").count == 2)
    }
}
