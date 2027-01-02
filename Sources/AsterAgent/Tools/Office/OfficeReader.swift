import AsterKit
import Foundation

/// The text of Word and PowerPoint files, as Markdown.
enum OfficeReader {
    static func docx(_ data: Data) throws -> String {
        var archive = try ZipArchive(data)
        guard let document = try archive.text("word/document.xml") else { throw AsterError(.invalidInput, L("No es un documento de Word (.docx) válido.")) }
        var links: [String: String] = [:], relations = MarkupScanner(try archive.text("word/_rels/document.xml.rels") ?? "", html: false)
        while let token = relations.next() { if case .open("Relationship", let item, _) = token, item["TargetMode"] == "External", let id = item["Id"] { links[id] = item["Target"] } }
        var output: [String] = [], paragraph = "", prefix = "", link: String?, linkStart = 0, collecting = false
        // Tables can be nested: only the outer one becomes rows; inner text joins its cell.
        var tables = 0, rows: [[String]] = [], row: [String] = [], cell = ""
        var scanner = MarkupScanner(document, html: false)
        while let token = scanner.next() {
            switch token {
            case .open("p", _, let empty): if !empty { paragraph = ""; prefix = "" }
            case .open("pStyle", let item, _): prefix = heading(item["val"] ?? "")
            case .open("numPr", _, _): if prefix.isEmpty { prefix = "- " }
            case .open("ilvl", let item, _): if prefix == "- " { prefix = String(repeating: "  ", count: min(8, Int(item["val"] ?? "") ?? 0)) + "- " }
            case .open("t", _, let empty): collecting = !empty
            case .close("t"): collecting = false
            case .text(let text): if collecting { paragraph += text }
            case .open("tab", _, _): if !paragraph.isEmpty { paragraph += "\t" }
            case .open("br", _, _), .open("cr", _, _): paragraph += "\n"
            case .open("hyperlink", let item, let empty): if !empty { link = links[item["r:id"] ?? ""]; linkStart = paragraph.count }
            case .close("hyperlink"):
                if let target = link { let label = String(paragraph.dropFirst(linkStart)); paragraph = String(paragraph.prefix(linkStart)) + "[\(label)](\(target))" }
                link = nil
            case .open("tbl", _, let empty): if !empty { tables += 1; if tables == 1 { rows = [] } }
            case .open("tr", _, _): if tables == 1 { row = [] }
            case .open("tc", _, _): if tables == 1 { cell = "" }
            case .close("p"):
                let text = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { if tables > 0 { cell += (cell.isEmpty ? "" : " ") + text } else { output.append(prefix + text) } }
            case .close("tc"): if tables == 1 { row.append(cell) }
            case .close("tr"): if tables == 1 { rows.append(row) }
            case .close("tbl"):
                tables = max(0, tables - 1)
                if tables == 0, let first = rows.first { let width = rows.map(\.count).max() ?? 0; output.append(Table.markdown(first + [String](repeating: "", count: width - first.count), rows.dropFirst().map { $0.map(Cell.text) })) }
            default: continue
            }
        }
        // A list reads better without blank lines between its items.
        var text = ""
        for (index, block) in output.enumerated() {
            let item = block.trimmingCharacters(in: .whitespaces).hasPrefix("- "), before = index > 0 && output[index - 1].trimmingCharacters(in: .whitespaces).hasPrefix("- ")
            text += (index == 0 ? "" : item && before ? "\n" : "\n\n") + block
        }
        return text
    }
    private static func heading(_ style: String) -> String {
        let style = style.lowercased()
        if style == "title" || style == "ttulo" || style == "puesto" { return "# " }
        guard style.hasPrefix("heading") || style.hasPrefix("ttulo") || style.hasPrefix("título"), let level = style.last.flatMap({ Int(String($0)) }), (1...6).contains(level) else { return style.contains("list") ? "- " : "" }
        return String(repeating: "#", count: level) + " "
    }

    static func pptx(_ data: Data) throws -> String {
        var archive = try ZipArchive(data)
        guard let presentation = try archive.text("ppt/presentation.xml") else { throw AsterError(.invalidInput, L("No es una presentación de PowerPoint (.pptx) válida.")) }
        let relations = try XLSXReader.relations(archive.text("ppt/_rels/presentation.xml.rels") ?? "")
        var slides: [String] = [], scanner = MarkupScanner(presentation, html: false)
        while let token = scanner.next() { if case .open("sldId", let item, _) = token, let target = relations[item["r:id"] ?? ""] { slides.append(XLSXReader.path(target, in: "ppt")) } }
        var output: [String] = []
        for (index, path) in slides.prefix(1_000).enumerated() {
            guard let slide = try archive.text(path) else { continue }
            let (title, body) = shapes(slide), file = path.split(separator: "/").last.map(String.init) ?? ""
            output.append("## Diapositiva \(index + 1)" + (title.isEmpty ? "" : ": \(title)") + (body.isEmpty ? "" : "\n" + body.joined(separator: "\n")))
            let own = try XLSXReader.relations(archive.text("ppt/slides/_rels/\(file).rels") ?? "")
            if let notes = own.values.first(where: { $0.contains("notesSlide") }), let text = try archive.text(XLSXReader.path(notes, in: "ppt/slides")) {
                let lines = shapes(text).body.filter { Int($0.dropFirst(2)) == nil }
                if !lines.isEmpty { output.append("Notas: " + lines.map { String($0.dropFirst(2)) }.joined(separator: " ")) }
            }
        }
        return output.joined(separator: "\n\n")
    }
    private static func shapes(_ slide: String) -> (title: String, body: [String]) {
        var title = "", body: [String] = [], paragraph = "", isTitle = false, collecting = false, level = 0, scanner = MarkupScanner(slide, html: false)
        while let token = scanner.next() {
            switch token {
            case .open("sp", _, _): isTitle = false
            case .open("ph", let item, _): isTitle = ["title", "ctrTitle"].contains(item["type"] ?? "")
            case .open("p", _, _): paragraph = ""; level = 0
            case .open("pPr", let item, _): level = min(8, Int(item["lvl"] ?? "") ?? 0)
            case .open("t", _, let empty): collecting = !empty
            case .close("t"): collecting = false
            case .text(let text): if collecting { paragraph += text }
            case .open("br", _, _): paragraph += " "
            case .close("p"):
                let text = paragraph.oneLine
                if text.isEmpty { continue }
                if isTitle, title.isEmpty { title = text } else { body.append(String(repeating: "  ", count: level) + "- " + text) }
            default: continue
            }
        }
        return (title, body)
    }
}
