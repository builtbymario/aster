import SwiftUI

/// An answer, with the same parser as the Mac.
struct MarkdownView: View {
    var blocks: [MarkdownBlock]
    init(_ text: String) { blocks = BlockParser.parse(text) }
    init(blocks: [MarkdownBlock]) { self.blocks = blocks }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { BlockView(block: $1) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct BlockView: View {
    var block: MarkdownBlock
    var body: some View {
        switch block {
        case .paragraph(let runs): Text(runs.attributed).lineSpacing(4)
        case .heading(let level, let runs): Text(runs.attributed).font(level <= 1 ? .title3.weight(.semibold) : .headline).padding(.top, Theme.Space.xs).accessibilityAddTraits(.isHeader)
        case .code(_, let text): box(text)
        case .math(let text): box(text)
        case .rule: Divider().accessibilityHidden(true)
        case .quote(let blocks):
            MarkdownView(blocks: blocks).foregroundStyle(Theme.inkSoft).padding(.leading, Theme.Space.m)
                .overlay(alignment: .leading) { Capsule().fill(Theme.line).frame(width: 3) }
        case .list(let items):
            VStack(alignment: .leading, spacing: Theme.Space.s) { ForEach(Array(items.enumerated()), id: \.offset) { item($1) } }
        case .table(let table): grid(table)
        }
    }
    private func box(_ text: String) -> some View {
        ScrollView(.horizontal) { Text(verbatim: text).font(.callout.monospaced()).padding(Theme.Space.m) }
            .scrollIndicators(.hidden).background(Theme.raised, in: .rect(cornerRadius: Theme.Radius.card))
    }
    private func item(_ item: MarkdownItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
            switch item.marker {
            case .bullet: Text(verbatim: "•").foregroundStyle(Theme.inkSoft).accessibilityHidden(true)
            case .number(let number): Text(verbatim: "\(number).").monospacedDigit().foregroundStyle(Theme.inkSoft)
            case .task(let done): Image(systemName: done ? "checkmark.circle.fill" : "circle").foregroundStyle(Theme.inkSoft).accessibilityLabel(done ? L("Hecho") : L("Pendiente"))
            }
            MarkdownView(blocks: item.blocks)
        }
    }
    private func grid(_ table: MarkdownTable) -> some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: Theme.Space.l, verticalSpacing: Theme.Space.s) {
                row(table.header, table).fontWeight(.semibold)
                ForEach(Array(table.rows.enumerated()), id: \.offset) { Divider(); row($1, table) }
            }
            .font(.callout).padding(Theme.Space.m)
        }
        .scrollIndicators(.hidden).background(Theme.raised, in: .rect(cornerRadius: Theme.Radius.card))
    }
    private func row(_ cells: [[InlineRun]], _ table: MarkdownTable) -> some View {
        GridRow {
            ForEach(Array(cells.enumerated()), id: \.offset) { column, runs in
                let side = table.alignments.indices.contains(column) ? table.alignments[column] : .leading
                Text(runs.attributed).frame(maxWidth: 220, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                    .gridColumnAlignment(side == .trailing ? .trailing : side == .center ? .center : .leading)
            }
        }
    }
}

extension [InlineRun] {
    var attributed: AttributedString {
        reduce(into: AttributedString()) { result, run in
            var piece = AttributedString(run.text)
            var intent: InlinePresentationIntent = []
            if run.style.contains(.bold) { intent.insert(.stronglyEmphasized) }
            if run.style.contains(.italic) { intent.insert(.emphasized) }
            if run.style.contains(.strike) { intent.insert(.strikethrough) }
            if !run.style.isDisjoint(with: [.code, .math]) { intent.insert(.code) }
            piece.inlinePresentationIntent = intent
            // The answer may carry text from outside: only links that open the browser or Mail.
            if let link = run.link, let url = URL(string: link), ["https", "http", "mailto"].contains(url.scheme?.lowercased()) { piece.link = url; piece.foregroundColor = Theme.accent }
            result += piece
        }
    }
}
