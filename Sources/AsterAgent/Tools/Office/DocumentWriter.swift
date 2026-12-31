import AsterKit
import Foundation

/// Writes Markdown as a Word document or a web page that needs nothing else.
enum DocumentWriter {
    static func html(_ markdown: String, title: String) -> String {
        func inline(_ runs: [Markdown.Run]) -> String {
            runs.map { run in
                var text = Entities.escape(run.text).replacingOccurrences(of: "\n", with: "<br>")
                if run.code { text = "<code>\(text)</code>" }
                if run.bold { text = "<strong>\(text)</strong>" }
                if run.italic { text = "<em>\(text)</em>" }
                if run.strike { text = "<del>\(text)</del>" }
                return run.link.map { "<a href=\"\(Entities.escape($0))\">\(text)</a>" } ?? text
            }.joined()
        }
        var body = "", open: [String] = []
        func close(to depth: Int) { while open.count > depth { body += "</li></\(open.removeLast())>\n" } }
        for block in Markdown.blocks(markdown) {
            if case .item(let level, let ordered, _, let start, let runs) = block {
                let tag = ordered ? "ol" : "ul"
                close(to: level + 1)
                if open.count == level + 1 { if open.last == tag { body += "</li>" } else { close(to: level) } }
                while open.count < level + 1 {
                    body += "<\(tag)\(ordered && start != 1 ? " start=\"\(start)\"" : "")>"; open.append(tag)
                    if open.count < level + 1 { body += "<li>" }
                }
                body += "<li>\(inline(runs))"; continue
            }
            close(to: 0)
            switch block {
            case .heading(let level, let runs): body += "<h\(level)>\(inline(runs))</h\(level)>\n"
            case .paragraph(let runs): body += "<p>\(inline(runs))</p>\n"
            case .quote(let runs): body += "<blockquote>\(inline(runs))</blockquote>\n"
            case .code(let code): body += "<pre><code>\(Entities.escape(code))</code></pre>\n"
            case .rule: body += "<hr>\n"
            case .table(let header, let rows):
                body += "<table><thead><tr>" + header.map { "<th>\(inline($0))</th>" }.joined() + "</tr></thead><tbody>"
                body += rows.map { "<tr>" + $0.map { "<td>\(inline($0))</td>" }.joined() + "</tr>" }.joined(separator: "\n") + "</tbody></table>\n"
            case .item: continue
            }
        }
        close(to: 0)
        return "<!doctype html>\n<html lang=\"es\">\n<head>\n<meta charset=\"utf-8\">\n<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">\n<title>\(Entities.escape(title))</title>\n<style>\(css)</style>\n</head>\n<body>\n\(body)</body>\n</html>\n"
    }
    private static let css = """
        body{font:17px/1.6 -apple-system,system-ui,sans-serif;max-width:44rem;margin:3rem auto;padding:0 1.25rem;color:#1c1c1e;background:#fff}
        h1,h2,h3{line-height:1.25;margin:2em 0 .5em}h1{margin-top:0}a{color:#0a58ca}
        table{border-collapse:collapse;width:100%;margin:1.5em 0}th,td{border-bottom:1px solid #d5d8de;padding:.5em .75em;text-align:left;vertical-align:top}th{background:#edeff3}
        pre,code{font-family:ui-monospace,Menlo,monospace;font-size:.9em}pre{background:#f4f5f7;padding:1em;overflow-x:auto}
        blockquote{margin:1em 0;padding-left:1em;border-left:3px solid #c5cad3;color:#4a4f58}
        @media(prefers-color-scheme:dark){body{color:#ececee;background:#17181a}a{color:#7ab0ff}th{background:#26282c}pre{background:#202225}th,td{border-color:#3a3d43}blockquote{color:#b5bac4;border-color:#4a4f58}}
        @media print{body{margin:0;max-width:none}}
        """

    static func docx(_ markdown: String, title: String) -> Data {
        var links: [String] = [], lists: [(list: Int, start: Int)] = []
        func run(_ run: Markdown.Run, bold: Bool) -> String {
            var properties = ""
            if run.link != nil { properties += "<w:rStyle w:val=\"Hyperlink\"/>" } else if run.code { properties += "<w:rStyle w:val=\"CodeText\"/>" }
            if run.bold || bold { properties += "<w:b/>" }
            if run.italic { properties += "<w:i/>" }
            if run.strike { properties += "<w:strike/>" }
            let text = run.text.split(separator: "\n", omittingEmptySubsequences: false).map { "<w:t xml:space=\"preserve\">\(Entities.escape(String($0)))</w:t>" }.joined(separator: "<w:br/>")
            let xml = "<w:r>" + (properties.isEmpty ? "" : "<w:rPr>\(properties)</w:rPr>") + text + "</w:r>"
            guard let target = run.link else { return xml }
            links.append(target)
            return "<w:hyperlink r:id=\"rLink\(links.count)\">\(xml)</w:hyperlink>"
        }
        func paragraph(_ runs: [Markdown.Run], style: String? = nil, extra: String = "", bold: Bool = false) -> String {
            let properties = (style.map { "<w:pStyle w:val=\"\($0)\"/>" } ?? "") + extra
            return "<w:p>" + (properties.isEmpty ? "" : "<w:pPr>\(properties)</w:pPr>") + runs.map { run($0, bold: bold) }.joined() + "</w:p>"
        }
        func table(_ header: [[Markdown.Run]], _ rows: [[[Markdown.Run]]]) -> String {
            let width = 9_026 / max(1, header.count)
            func row(_ cells: [[Markdown.Run]], head: Bool) -> String {
                let shade = head ? "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"EDEFF3\"/>" : ""
                let columns = cells.map { "<w:tc><w:tcPr><w:tcW w:w=\"\(width)\" w:type=\"dxa\"/>\(shade)</w:tcPr>" + paragraph($0, style: "TableText", bold: head) + "</w:tc>" }
                return "<w:tr><w:trPr><w:cantSplit/>" + (head ? "<w:tblHeader/>" : "") + "</w:trPr>" + columns.joined() + "</w:tr>"
            }
            let edges = ["top", "left", "bottom", "right", "insideH", "insideV"].map { "<w:\($0) w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"C5CAD3\"/>" }.joined()
            let margins = "<w:tblCellMar><w:left w:w=\"100\" w:type=\"dxa\"/><w:right w:w=\"100\" w:type=\"dxa\"/></w:tblCellMar>"
            let grid = String(repeating: "<w:gridCol w:w=\"\(width)\"/>", count: header.count)
            // Word needs a paragraph after a table.
            return "<w:tbl><w:tblPr><w:tblW w:w=\"5000\" w:type=\"pct\"/><w:tblBorders>\(edges)</w:tblBorders>\(margins)</w:tblPr><w:tblGrid>\(grid)</w:tblGrid>" + row(header, head: true) + rows.map { row($0, head: false) }.joined() + "</w:tbl><w:p/>"
        }
        var body = ""
        for block in Markdown.blocks(markdown) {
            switch block {
            case .heading(let level, let runs): body += paragraph(runs, style: "Heading\(level)")
            case .paragraph(let runs): body += paragraph(runs)
            case .quote(let runs): body += paragraph(runs, style: "Quote")
            case .code(let code): body += paragraph([.init(text: code)], style: "CodeBlock")
            case .rule: body += "<w:p><w:pPr><w:pBdr><w:bottom w:val=\"single\" w:sz=\"6\" w:space=\"1\" w:color=\"9AA3B2\"/></w:pBdr></w:pPr></w:p>"
            case .item(let level, let ordered, let list, let start, let runs):
                if ordered, lists.last?.list != list { lists.append((list, level == 0 ? start : 1)) }
                body += paragraph(runs, style: "ListParagraph", extra: "<w:numPr><w:ilvl w:val=\"\(level)\"/><w:numId w:val=\"\(ordered ? lists.count + 1 : 1)\"/></w:numPr>")
            case .table(let header, let rows): body += table(header, rows)
            }
        }
        return package(body, title: title, links: links, starts: lists.map(\.start))
    }

    private static func package(_ body: String, title: String, links: [String], starts: [Int]) -> Data {
        let head = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n", office = "http://schemas.openxmlformats.org/officeDocument/2006/relationships", package = "http://schemas.openxmlformats.org/package/2006"
        let main = "xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\" xmlns:r=\"\(office)\"", type = "application/vnd.openxmlformats-officedocument.wordprocessingml"
        func part(_ name: String, _ type: String) -> String { "<Override PartName=\"/\(name)\" ContentType=\"\(type)+xml\"/>" }
        let parts = part("word/document.xml", type + ".document.main") + part("word/styles.xml", type + ".styles") + part("word/numbering.xml", type + ".numbering") + part("docProps/core.xml", "application/vnd.openxmlformats-package.core-properties")
        let relations = links.enumerated().map { "<Relationship Id=\"rLink\($0 + 1)\" Type=\"\(office)/hyperlink\" Target=\"\(Entities.escape($1))\" TargetMode=\"External\"/>" }.joined()
        let page = "<w:sectPr><w:pgSz w:w=\"11906\" w:h=\"16838\"/><w:pgMar w:top=\"1440\" w:right=\"1440\" w:bottom=\"1440\" w:left=\"1440\" w:header=\"708\" w:footer=\"708\" w:gutter=\"0\"/></w:sectPr>"
        return ZipArchive.write([
            ("[Content_Types].xml", head + "<Types xmlns=\"\(package)/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/>\(parts)</Types>"),
            ("_rels/.rels", head + "<Relationships xmlns=\"\(package)/relationships\"><Relationship Id=\"rId1\" Type=\"\(office)/officeDocument\" Target=\"word/document.xml\"/><Relationship Id=\"rId2\" Type=\"\(package)/relationships/metadata/core-properties\" Target=\"docProps/core.xml\"/></Relationships>"),
            ("docProps/core.xml", head + "<cp:coreProperties xmlns:cp=\"\(package)/metadata/core-properties\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\"><dc:title>\(Entities.escape(title))</dc:title></cp:coreProperties>"),
            ("word/_rels/document.xml.rels", head + "<Relationships xmlns=\"\(package)/relationships\"><Relationship Id=\"rId1\" Type=\"\(office)/styles\" Target=\"styles.xml\"/><Relationship Id=\"rId2\" Type=\"\(office)/numbering\" Target=\"numbering.xml\"/>\(relations)</Relationships>"),
            ("word/document.xml", head + "<w:document \(main)><w:body>\(body)\(page)</w:body></w:document>"),
            ("word/styles.xml", head + "<w:styles \(main)>\(styles)</w:styles>"),
            ("word/numbering.xml", head + "<w:numbering \(main)>\(numbering(starts))</w:numbering>")])
    }
    private static func numbering(_ starts: [Int]) -> String {
        func abstract(_ id: Int, _ format: (Int) -> (String, String)) -> String {
            let levels = (0..<9).map { level in
                let (kind, text) = format(level)
                return "<w:lvl w:ilvl=\"\(level)\"><w:start w:val=\"1\"/><w:numFmt w:val=\"\(kind)\"/><w:lvlText w:val=\"\(text)\"/><w:lvlJc w:val=\"left\"/><w:pPr><w:ind w:left=\"\(720 * (level + 1) - 260)\" w:hanging=\"360\"/></w:pPr></w:lvl>"
            }
            return "<w:abstractNum w:abstractNumId=\"\(id)\"><w:multiLevelType w:val=\"hybridMultilevel\"/>\(levels.joined())</w:abstractNum>"
        }
        let bullets = abstract(0) { ("bullet", ["•", "–", "·"][$0 % 3]) }, numbers = abstract(1) { (["decimal", "lowerLetter", "lowerRoman"][$0 % 3], "%\($0 + 1).") }
        return bullets + numbers + "<w:num w:numId=\"1\"><w:abstractNumId w:val=\"0\"/></w:num>"
            + starts.enumerated().map { "<w:num w:numId=\"\($0 + 2)\"><w:abstractNumId w:val=\"1\"/><w:lvlOverride w:ilvl=\"0\"><w:startOverride w:val=\"\($1)\"/></w:lvlOverride></w:num>" }.joined()
    }
    private static let styles: String = {
        func style(_ id: String, _ name: String, _ paragraph: String, _ run: String, base: String? = "Normal", kind: String = "paragraph") -> String {
            var xml = "<w:style w:type=\"\(kind)\" w:styleId=\"\(id)\"\(id == "Normal" ? " w:default=\"1\"" : "")><w:name w:val=\"\(name)\"/>"
            if let base { xml += "<w:basedOn w:val=\"\(base)\"/>" }
            if id.hasPrefix("Heading") { xml += "<w:next w:val=\"Normal\"/>" }
            xml += "<w:qFormat/>"
            if !paragraph.isEmpty { xml += "<w:pPr>\(paragraph)</w:pPr>" }
            if !run.isEmpty { xml += "<w:rPr>\(run)</w:rPr>" }
            return xml + "</w:style>"
        }
        var xml = "<w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii=\"Calibri\" w:hAnsi=\"Calibri\" w:eastAsia=\"Calibri\" w:cs=\"Calibri\"/><w:sz w:val=\"22\"/><w:lang w:val=\"es-ES\"/></w:rPr></w:rPrDefault>"
        xml += "<w:pPrDefault><w:pPr><w:spacing w:after=\"140\" w:line=\"276\" w:lineRule=\"auto\"/></w:pPr></w:pPrDefault></w:docDefaults>"
        xml += style("Normal", "Normal", "", "", base: nil)
        for (index, size) in [36, 28, 24, 22, 22, 22].enumerated() {
            let space = "<w:keepNext/><w:keepLines/><w:spacing w:before=\"\(index == 0 ? 0 : 320 - index * 30)\" w:after=\"100\"/><w:outlineLvl w:val=\"\(index)\"/>"
            xml += style("Heading\(index + 1)", "heading \(index + 1)", space, "<w:b/><w:color w:val=\"1C2B4A\"/><w:sz w:val=\"\(size)\"/>")
        }
        let mono = "<w:rFonts w:ascii=\"Menlo\" w:hAnsi=\"Menlo\" w:cs=\"Menlo\"/><w:sz w:val=\"19\"/>"
        xml += style("ListParagraph", "List Paragraph", "<w:spacing w:after=\"60\"/><w:contextualSpacing/>", "")
        xml += style("TableText", "Table Text", "<w:spacing w:before=\"40\" w:after=\"40\" w:line=\"240\" w:lineRule=\"auto\"/>", "")
        xml += style("Quote", "Quote", "<w:pBdr><w:left w:val=\"single\" w:sz=\"18\" w:space=\"10\" w:color=\"C5CAD3\"/></w:pBdr><w:ind w:left=\"360\"/>", "<w:i/><w:color w:val=\"4A4F58\"/>")
        xml += style("CodeBlock", "Code Block", "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"F4F5F7\"/><w:spacing w:line=\"240\" w:lineRule=\"auto\"/>", mono)
        xml += style("CodeText", "Code Text", "", mono, base: nil, kind: "character")
        return xml + style("Hyperlink", "Hyperlink", "", "<w:color w:val=\"0A58CA\"/><w:u w:val=\"single\"/>", base: nil, kind: "character")
    }()
}

/// Turns Markdown and a title into the bytes of one format. AsterMac adds PDF.
public typealias DocumentExporter = @Sendable (_ markdown: String, _ title: String) async throws -> Data

struct DocumentTools: Sendable {
    let access: FileAccess
    var exporters: [String: DocumentExporter] = [:]
    var tools: [any AgentTool] {
        [LocalTool("write_document", "Crea un documento Word (.docx), una página web (.html)\(exporters.keys.sorted().map { ", .\($0)" }.joined()) o un .md a partir de Markdown: títulos, listas, tablas, negrita, código, citas y enlaces.", effect: .writeLocal,
                   [.text("path", "Dónde guardarlo; la extensión decide el formato"), .text("markdown", "Contenido en Markdown", max: 1_000_000), Field.text("title", "Título del documento", max: 200).optional, Field.flag("overwrite", "Sustituir el archivo si existe").optional],
                   exactEffect: { access.isOwn($0.text("path")) ? .writeLocal : .writeExternal }, title: { LF("Crear el documento %@", $0.text("path")) }) { arguments, _ in
            let path = try arguments.required("path"), markdown = try arguments.required("markdown"), name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            let title = arguments.optional("title") ?? name, data: Data
            let kind = (path as NSString).pathExtension.lowercased()
            switch kind {
            case "docx": data = DocumentWriter.docx(markdown, title: title)
            case "html", "htm": data = Data(DocumentWriter.html(markdown, title: title).utf8)
            case "md", "markdown": data = Data((markdown + "\n").utf8)
            default:
                guard let export = exporters[kind] else { throw AsterError(.invalidInput, LF("La ruta debe terminar en %@.", (["docx", "html", "md"] + exporters.keys.sorted()).map { "." + $0 }.joined(separator: ", "))) }
                data = try await export(markdown, title)
            }
            let url = try await access.write(data, to: path, overwrite: arguments.flag("overwrite"))
            return ToolOutput(LF("Guardado en %@", FileAccess.display(url.path)), summary: url.lastPathComponent)
        }]
    }
}
