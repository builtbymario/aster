import Foundation

/// The readable part of a web page as Markdown. Scripts, menus and text the person would not see are left out:
/// hidden text is where pages put instructions meant for a model.
public struct HTMLReader {
    public struct Page: Sendable { public var title = ""; public var published: String?; public var markdown = "" }

    public static func read(_ html: String, base: URL) -> Page {
        // The main part when the page marks one and it is not a stub; otherwise the whole body.
        for scope in ["main", "article"] {
            var reader = HTMLReader(base: base, scope: scope)
            let page = reader.convert(html)
            if reader.scopes == 1, page.markdown.count >= 200 { return page }
        }
        var reader = HTMLReader(base: base, scope: nil)
        return reader.convert(html)
    }

    private static let dropped: Set<String> = ["script", "style", "noscript", "template", "svg", "iframe", "nav", "footer", "aside", "button", "select", "textarea", "dialog", "object", "canvas", "video", "audio", "math", "menu"]
    private static let voids: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr"]
    private static let blocks: Set<String> = ["p", "div", "section", "article", "main", "header", "figure", "figcaption", "address", "dl", "dt", "dd", "details", "summary", "form", "fieldset", "center", "body"]
    private static let droppedRoles: Set<String> = ["navigation", "banner", "contentinfo", "search", "dialog", "alertdialog", "menu", "menubar"]

    private struct Grid {
        var rows: [[String]] = [], row: [String] = []
        /// How many columns the open cell takes; 0 when none is open.
        var span = 0
        /// Only places things on the page: its cells are ordinary blocks.
        var layout = false
    }
    private struct Link { var target: String; var label = "" }

    private let base: URL
    private let scope: String?
    private var scopes = 0, depth = 0
    private var page = Page()
    private var line = "", output = "", lastWasItem = false
    private var link: Link?
    private var lists: [(ordered: Bool, count: Int)] = [], marker: String?
    private var heading = 0, quote = 0, code: String?, codeLanguage = "", superscript = false
    private var tables: [Grid] = []

    private init(base: URL, scope: String?) { self.base = base; self.scope = scope }

    private mutating func convert(_ html: String) -> Page {
        var scanner = MarkupScanner(html, html: true), skipping: (name: String, count: Int)?, inTitle = false
        while let token = scanner.next() {
            if let skip = skipping {
                switch token {
                // A new paragraph closes the hidden one before it.
                case .open(skip.name, _, _) where skip.name == "p": skipping = nil
                case .open(skip.name, _, let empty): if !empty { skipping?.count += 1 }; continue
                case .close(skip.name): skipping = skip.count == 1 ? nil : (skip.name, skip.count - 1); continue
                default: continue
                }
            }
            let active = scope == nil || depth > 0
            switch token {
            case .open("title", _, _): inTitle = page.title.isEmpty
            case .close("title"): inTitle = false
            case .open("meta", let item, _): meta(item)
            case .text(let text): if inTitle { page.title = text.oneLine.clipped(300) } else if active { append(text) }
            case .open(let name, let attributes, let empty):
                if Self.isHidden(name, attributes) { if !Self.voids.contains(name), !empty { skipping = (name, 1) }; continue }
                if name == scope { if depth == 0 { scopes += 1 }; depth += 1 }
                if active { open(name, attributes) }
            case .close(let name):
                if active { close(name) }
                if name == scope, depth > 0 { depth -= 1; if depth == 0 { finish() } }
            }
        }
        finish()
        page.markdown = output
        return page
    }
    private mutating func finish() {
        close("pre")
        while !tables.isEmpty { closeTable() }
        breakBlock(); lists = []; quote = 0; heading = 0
    }
    private static func isHidden(_ name: String, _ attributes: [String: String]) -> Bool {
        if dropped.contains(name) || attributes["hidden"] != nil || attributes["aria-hidden"] == "true" || droppedRoles.contains(attributes["role"] ?? "") { return true }
        guard let style = attributes["style"] else { return false }
        return style.lowercased().split(separator: ";").contains { rule in
            let pair = rule.split(separator: ":").map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "!important", with: "").trimmingCharacters(in: .whitespaces) }
            guard pair.count == 2 else { return false }
            switch pair[0] {
            case "display": return pair[1] == "none"
            case "visibility": return pair[1] == "hidden"
            case "opacity", "font-size": return ["0", "0.0", "0px", "0pt", "0em", "0%"].contains(pair[1])
            default: return false
            }
        }
    }
    private mutating func meta(_ item: [String: String]) {
        let name = item["property"] ?? item["name"] ?? item["itemprop"] ?? ""
        if ["article:published_time", "datePublished", "date"].contains(name), page.published == nil, let date = item["content"], date.count >= 10 { page.published = date.oneLine.clipped(40) }
    }

    private mutating func open(_ name: String, _ attributes: [String: String]) {
        switch name {
        case "h1", "h2", "h3", "h4", "h5", "h6": breakBlock(); heading = Int(name.dropFirst()) ?? 2
        case "br": if code != nil { code? += "\n" } else if inTable || link != nil { space() } else { while line.last == " " { line.removeLast() }; line += "\n" }
        case "hr": breakBlock(); if !inTable { emit("---") }
        case "ul", "ol": breakBlock(); lists.append((name == "ol", max(1, Int(attributes["start"] ?? "") ?? 1) - 1))
        case "li":
            breakBlock()
            if lists.isEmpty { lists.append((false, 0)) }
            lists[lists.count - 1].count += 1
            marker = lists[lists.count - 1].ordered ? "\(lists[lists.count - 1].count). " : "- "
        case "blockquote": breakBlock(); quote += 1
        case "pre": breakBlock(); code = ""; codeLanguage = Self.language(attributes)
        case "code", "kbd", "samp": if code == nil { append("`") } else if codeLanguage.isEmpty { codeLanguage = Self.language(attributes) }
        case "del", "s", "strike": append("~~")
        case "sup": superscript = true
        case "a": closeLink(); if code == nil, let target = resolve(attributes["href"]) { link = Link(target: target) }
        case "img":
            let alt = (attributes["alt"] ?? "").oneLine.clipped(200)
            if alt.count > 3, code == nil { append(link == nil ? " (imagen: \(alt)) " : alt) }
        case "table": openTable()
        case "tr": if inTable { endRow() } else { breakBlock() }
        case "td", "th": if inTable { endCell(); tables[tables.count - 1].span = min(max(Int(attributes["colspan"] ?? "") ?? 1, 1), 50) } else { breakBlock() }
        default: if Self.blocks.contains(name) { breakBlock() }
        }
    }
    private mutating func close(_ name: String) {
        switch name {
        case "h1", "h2", "h3", "h4", "h5", "h6": breakBlock(); heading = 0
        case "ul", "ol": breakBlock(); marker = nil; _ = lists.popLast(); if lists.isEmpty { lastWasItem = false }
        case "li": breakBlock(); marker = nil
        case "blockquote": breakBlock(); quote = max(0, quote - 1)
        case "pre":
            guard let text = code else { return }
            code = nil
            if text.allSatisfy(\.isWhitespace) { return }
            let fence = text.contains("```") ? "````" : "```"
            if inTable { line += "`" + text.oneLine + "`" } else { emit(fence + codeLanguage + "\n" + text.trimmingCharacters(in: .newlines) + "\n" + fence) }
        case "code", "kbd", "samp": if code == nil { append("`") }
        case "del", "s", "strike": append("~~")
        case "sup": superscript = false
        case "a": closeLink()
        case "caption":
            closeLink()
            let text = line.oneLine
            line = ""; if !text.isEmpty { emit(text) }
        case "td", "th": if inTable { endCell() } else { breakBlock() }
        case "tr": if inTable { endRow() } else { breakBlock() }
        case "table": closeTable()
        default: if Self.blocks.contains(name) { breakBlock() }
        }
    }
    private static func language(_ attributes: [String: String]) -> String {
        let name = (attributes["class"] ?? "").split(separator: " ").first { $0.hasPrefix("language-") || $0.hasPrefix("lang-") }?.split(separator: "-").last.map(String.init) ?? ""
        return name.count <= 20 && name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "+" } ? name : ""
    }
    private func resolve(_ href: String?) -> String? {
        guard let href = href?.trimmingCharacters(in: .whitespacesAndNewlines), !href.isEmpty, !href.hasPrefix("#"), href.utf8.count <= 1_000,
              let url = URL(string: href, relativeTo: base)?.absoluteURL, ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url.absoluteString.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
    }

    // MARK: Inline text

    private var inTable: Bool { tables.last.map { !$0.layout } ?? false }
    private mutating func append(_ text: String) {
        if code != nil { code? += text; return }
        if text.first?.isWhitespace == true { space() }
        var body = text.oneLine
        guard !body.isEmpty else { return }
        if superscript { superscript = false; if body.first?.isNumber == true { body = "^" + body } }
        if link != nil { link?.label += body } else { line += body }
        if text.last?.isWhitespace == true { space() }
    }
    private mutating func space() {
        if let label = link?.label { if let last = label.last { if last != " " { link?.label += " " } } else if let last = line.last, !last.isWhitespace { line += " " } }
        else if let last = line.last, !last.isWhitespace { line += " " }
    }
    private mutating func closeLink() {
        guard let done = link else { return }
        link = nil
        let label = done.label.trimmingCharacters(in: .whitespaces)
        guard !label.isEmpty else { return }
        let safe = label.replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
        line += done.target.isEmpty || label == done.target ? label : "[\(safe)](\(done.target))"
        if done.label.last == " " { line += " " }
    }

    // MARK: Blocks

    private mutating func breakBlock() {
        guard code == nil else { return }
        if inTable { space(); return }
        // A link around several blocks goes on the first one with text; the rest stays plain.
        if let open = link, !open.label.allSatisfy(\.isWhitespace) { closeLink(); link = Link(target: "") }
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        line = ""
        if !text.isEmpty { emit(heading > 0 ? String(repeating: "#", count: heading) + " " + text.oneLine : text) }
    }
    private mutating func emit(_ block: String) {
        let first = lists.isEmpty ? "" : String(repeating: "  ", count: min(lists.count - 1, 8)), rest = lists.isEmpty ? "" : first + "  ", mark = marker
        let prefix = String(repeating: "> ", count: min(quote, 5))
        marker = nil
        if !output.isEmpty { output += lastWasItem && !lists.isEmpty ? "\n" : "\n\n" }
        for (index, text) in block.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            output += (index == 0 ? "" : "\n") + prefix + (index == 0 && mark != nil ? first + (mark ?? "") : rest) + text
        }
        lastWasItem = !lists.isEmpty
    }

    // MARK: Tables

    private mutating func openTable() {
        // A table with another inside is there for layout.
        if inTable {
            endRow()
            let rows = tables[tables.count - 1].rows
            tables[tables.count - 1] = Grid(layout: true)
            for text in rows.joined() where !text.isEmpty { emit(text) }
        } else { breakBlock() }
        tables.append(Grid())
    }
    private mutating func endCell() {
        closeLink()
        let last = tables.count - 1, text = line.oneLine
        line = ""
        guard tables[last].span > 0 || !text.isEmpty, tables[last].row.count < 500 else { return }
        tables[last].row += [text] + [String](repeating: "", count: max(0, tables[last].span - 1))
        tables[last].span = 0
    }
    private mutating func endRow() {
        endCell()
        let last = tables.count - 1
        if tables[last].row.contains(where: { !$0.isEmpty }) { tables[last].rows.append(tables[last].row) }
        tables[last].row = []
    }
    private mutating func closeTable() {
        guard !tables.isEmpty else { return }
        guard inTable else { breakBlock(); tables.removeLast(); return }
        endRow()
        let rows = tables.removeLast().rows, width = rows.map(\.count).max() ?? 0
        guard width > 1, let first = rows.first else { for text in rows.joined() where !text.isEmpty { emit(text) }; return }
        emit(Table.markdown(first + [String](repeating: "", count: width - first.count), rows.dropFirst().map { $0.map(Cell.text) }))
    }
}
