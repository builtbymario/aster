import AsterKit
import Foundation

/// Turns the bytes of one kind of document into text. AsterMac adds PDF and scanned pages.
public typealias DocumentReader = @Sendable (Data) async throws -> String

/// Files in the folders the person granted.
struct FileTools: Sendable {
    let access: FileAccess
    var readers: [String: DocumentReader] = [:]
    static let pageCharacters = 20_000

    var tools: [any AgentTool] { [list, find, search, read, write, edit, move] }

    private static let place = "Ruta completa, ~/ruta o ruta dentro de la carpeta de Aster"

    private var list: LocalTool {
        LocalTool("list_files", "Lista una carpeta: nombre, tamaño y fecha. Sin path, dice qué carpetas puedes usar.", effect: .readExternal, [Field.text("path", Self.place).optional],
                  title: { $0.optional("path").map { LF("Ver la carpeta %@", $0) } ?? L("Ver las carpetas disponibles") }) { arguments, _ in
            guard let path = arguments.optional("path") else {
                let roots = await access.roots()
                return ToolOutput(roots.enumerated().map { "- \(FileAccess.display($1.path))\($0 == 0 ? " (carpeta de Aster)" : $1.writable ? "" : " (solo lectura)")" }.joined(separator: "\n"), summary: LF("%@ carpetas", "\(roots.count)"))
            }
            let url = try await access.resolve(path, for: .read)
            guard let items = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Self.keys, options: .skipsHiddenFiles) else { throw AsterError(.notFound, LF("No encuentro la carpeta «%@».", path)) }
            let sorted = items.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            var lines = sorted.prefix(300).map(Self.line)
            if sorted.count > 300 { lines.append("… y \(sorted.count - 300) más. Usa find_files para buscar por nombre.") }
            return ToolOutput(lines.isEmpty ? L("La carpeta está vacía.") : lines.joined(separator: "\n"), summary: LF("%@ elementos", "\(sorted.count)"))
        }
    }
    private var find: LocalTool {
        LocalTool("find_files", "Busca archivos por nombre en las carpetas permitidas, con parte del nombre o un patrón como *.pdf.", effect: .readExternal,
                  [.text("name", "Parte del nombre o patrón con *", max: 200), Field.text("path", "Carpeta donde buscar; por defecto, todas").optional],
                  title: { LF("Buscar archivos «%@»", $0.text("name")) }) { arguments, _ in
            let name = try arguments.required("name"), found = try walk(try await folders(arguments), limit: 100) { Self.matches($0.lastPathComponent, name) ? Self.line($0, full: true) : nil }
            return ToolOutput(found.isEmpty ? L("No hay archivos con ese nombre.") : found.joined(separator: "\n"), summary: LF("%@ archivos", "\(found.count)"))
        }
    }
    private var search: LocalTool {
        LocalTool("search_files", "Busca un texto exacto (sin distinguir mayúsculas) dentro de los archivos de texto y devuelve archivo, línea y extracto.", effect: .readExternal,
                  [.text("text", "Texto a buscar", max: 300), Field.text("path", "Carpeta donde buscar; por defecto, todas").optional, Field.text("name", "Solo archivos con este nombre o patrón, como *.csv", max: 200).optional],
                  title: { LF("Buscar «%@» en los archivos", $0.text("text")) }) { arguments, _ in
            let text = try arguments.required("text"), pattern = arguments.optional("name")
            var budget = 200 << 20
            let found = try walk(try await folders(arguments), limit: 60) { url in
                guard budget > 0, pattern.map({ Self.matches(url.lastPathComponent, $0) }) ?? true,
                      let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 4 << 20, let data = try? Data(contentsOf: url) else { return nil }
                budget -= size
                guard let content = TextFile.decode(data)?.text, content.range(of: text, options: .caseInsensitive) != nil else { return nil }
                let hits = content.split(separator: "\n", omittingEmptySubsequences: false).enumerated().lazy.filter { $1.range(of: text, options: .caseInsensitive) != nil }.prefix(5)
                return FileAccess.display(url.path) + "\n" + hits.map { "  \($0 + 1): \(Self.excerpt($1, around: text))" }.joined(separator: "\n")
            }
            return ToolOutput(found.isEmpty ? L("Ningún archivo contiene ese texto.") : found.joined(separator: "\n"), summary: LF("%@ archivos", "\(found.count)"))
        }
    }
    private var read: LocalTool {
        LocalTool("read_file", "Lee un archivo de texto, código, Word, PowerPoint o imagen. Los largos se leen por partes con start_line. Para hojas de cálculo y CSV usa read_table.", effect: .readExternal,
                  [.text("path", Self.place), Field.integer("start_line", "Primera línea, desde 1", 1...10_000_000).optional, Field.integer("lines", "Cuántas líneas (400 por defecto)", 1...2_000).optional],
                  title: { LF("Leer %@", $0.text("path")) }) { arguments, _ in
            let (url, data) = try await access.read(try arguments.required("path")), kind = url.pathExtension.lowercased()
            if let mime = Self.images[kind] {
                guard data.count <= 5 << 20 else { throw AsterError(.invalidInput, L("La imagen pasa de 5 MB. Redúcela y vuelve a intentarlo.")) }
                return ToolOutput(LF("Imagen %@", url.lastPathComponent), images: [Blob(name: url.lastPathComponent, mimeType: mime, data: data)], summary: url.lastPathComponent)
            }
            let text: String
            if let reader = readers[kind] { text = try await reader(data) }
            else if kind == "docx" || kind == "docm" { text = try OfficeReader.docx(data) }
            else if kind == "pptx" { text = try OfficeReader.pptx(data) }
            else if ["xlsx", "xlsm"].contains(kind) { throw AsterError(.invalidInput, L("Es una hoja de cálculo: usa read_table o query_table.")) }
            else if let decoded = TextFile.decode(data) { text = decoded.text }
            else { throw AsterError(.unsupported, LF("«%@» no es un archivo de texto que pueda leer.", url.lastPathComponent)) }
            let page = Self.page(text, start: arguments.int("start_line", 1), count: arguments.int("lines", 400))
            return ToolOutput(page.text, summary: LF("%@ líneas", "\(page.lines)"))
        }
    }
    private var write: LocalTool {
        LocalTool("write_file", "Crea un archivo de texto (Markdown, código, HTML, JSON…). No sustituye uno que ya exista salvo con overwrite. Para Word usa write_document; para Excel o CSV, write_spreadsheet.", effect: .writeLocal,
                  [.text("path", Self.place), .text("content", "Contenido completo", max: 1_000_000), Field.flag("overwrite", "Sustituir el archivo si existe").optional],
                  exactEffect: { access.isOwn($0.text("path")) ? .writeLocal : .writeExternal },
                  title: { LF($0.flag("overwrite") ? "Guardar %@, sustituyendo el actual" : "Crear %@", $0.text("path")) }) { arguments, _ in
            let path = try arguments.required("path")
            guard !["docx", "xlsx", "pptx", "pdf"].contains((path as NSString).pathExtension.lowercased()) else { throw AsterError(.invalidInput, L("Ese formato no es texto. Usa write_document o write_spreadsheet.")) }
            let url = try await access.write(Data(arguments.text("content").utf8), to: path, overwrite: arguments.flag("overwrite"))
            return ToolOutput(LF("Guardado en %@", FileAccess.display(url.path)), summary: url.lastPathComponent)
        }
    }
    private var edit: LocalTool {
        LocalTool("edit_file", "Cambia un fragmento exacto de un archivo de texto. old_text debe aparecer una sola vez, con sus espacios y saltos de línea, o usa all para cambiar todas.", effect: .writeLocal,
                  [.text("path", Self.place), .text("old_text", "Texto actual, exacto", max: 100_000), .text("new_text", "Texto nuevo; vacío para quitarlo", max: 100_000), Field.flag("all", "Cambiar todas las apariciones").optional],
                  exactEffect: { access.isOwn($0.text("path")) ? .writeLocal : .writeExternal }, title: { LF("Editar %@", $0.text("path")) }) { arguments, _ in
            let path = try arguments.required("path"), old = arguments.text("old_text"), new = arguments.text("new_text")
            guard !old.isEmpty, old != new else { throw AsterError(.invalidInput, L("old_text debe tener contenido y ser distinto de new_text.")) }
            let (url, data) = try await access.read(path)
            guard let file = TextFile.decode(data), file.encoding == .utf8 else { throw AsterError(.unsupported, L("Solo edito archivos de texto en UTF-8.")) }
            let count = file.text.components(separatedBy: old).count - 1
            guard count > 0 else { throw AsterError(.invalidInput, L("No encuentro old_text en el archivo. Léelo otra vez y copia el fragmento exacto.")) }
            guard count == 1 || arguments.flag("all") else { throw AsterError(.invalidInput, LF("old_text aparece %@ veces. Añade más contexto o usa all.", "\(count)")) }
            try await access.write(Data(file.text.replacingOccurrences(of: old, with: new).utf8), to: url.path, overwrite: true)
            return ToolOutput(LF("Cambiado en %@ (%@)", FileAccess.display(url.path), "\(count)"), summary: url.lastPathComponent)
        }
    }
    private var move: LocalTool {
        LocalTool("move_file", "Mueve o renombra un archivo o carpeta. Nunca sustituye lo que haya en el destino.", effect: .writeLocal, [.text("from", Self.place), .text("to", "Destino: carpeta o ruta con el nombre nuevo")],
                  exactEffect: { access.isOwn($0.text("from")) && access.isOwn($0.text("to")) ? .writeLocal : .writeExternal },
                  title: { LF("Mover %@ a %@", $0.text("from"), $0.text("to")) }) { arguments, _ in
            let (from, to) = try await access.move(try arguments.required("from"), to: try arguments.required("to"))
            return ToolOutput(LF("Movido de %@ a %@", FileAccess.display(from.path), FileAccess.display(to.path)), summary: to.lastPathComponent)
        }
    }

    // MARK: Walking folders

    private static let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
    private static let noise: Set<String> = ["node_modules", ".git", ".build", "DerivedData", "__pycache__", ".versions"]
    private static let images = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp"]

    private func folders(_ arguments: Arguments) async throws -> [URL] {
        if let path = arguments.optional("path") { return [try await access.resolve(path, for: .read)] }
        return await access.roots().map { URL(fileURLWithPath: $0.path) }
    }
    /// Visits regular files without following links, up to a fixed amount of work.
    private func walk(_ folders: [URL], limit: Int, _ visit: (URL) -> String?) throws -> [String] {
        var found: [String] = [], visited = 0, seen: Set<String> = []
        for folder in folders {
            guard let items = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Self.keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            while let url = items.nextObject() as? URL {
                try Task.checkCancellation()
                visited += 1
                if visited > 100_000 { return found + [L("He parado tras revisar 100.000 archivos. Indica una carpeta más concreta.")] }
                if Self.noise.contains(url.lastPathComponent) { items.skipDescendants(); continue }
                guard let values = try? url.resourceValues(forKeys: Set(Self.keys)), values.isRegularFile == true, values.isSymbolicLink != true, seen.insert(url.path).inserted else { continue }
                if let line = visit(url) { found.append(line); if found.count == limit { return found + [LF("Hay más. Muestro los primeros %@.", "\(limit)")] } }
            }
        }
        return found
    }
    private static func line(_ url: URL) -> String { line(url, full: false) }
    private static func line(_ url: URL, full: Bool) -> String {
        let values = try? url.resourceValues(forKeys: Set(keys)), name = full ? FileAccess.display(url.path) : url.lastPathComponent
        if values?.isDirectory == true { return "- \(name)/" }
        return "- \(name) · \(size(values?.fileSize ?? 0))" + (values?.contentModificationDate.map { " · " + DateText.minute($0, in: .current) } ?? "")
    }
    static func size(_ bytes: Int) -> String { bytes < 1_000 ? "\(bytes) B" : bytes < 1_000_000 ? "\(bytes / 1_000) KB" : "\(bytes / 100_000 / 10).\(bytes / 100_000 % 10) MB" }
    static func matches(_ name: String, _ pattern: String) -> Bool {
        func fold(_ text: String) -> String { text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        let name = fold(name), pattern = fold(pattern)
        guard pattern.contains("*") else { return name.contains(pattern) }
        let pieces = pattern.components(separatedBy: "*")
        guard let first = pieces.first, let last = pieces.last, name.hasPrefix(first), name.hasSuffix(last), name.count >= first.count + last.count else { return false }
        var rest = name.dropFirst(first.count).dropLast(last.count)
        for piece in pieces.dropFirst().dropLast() where !piece.isEmpty { guard let range = rest.range(of: piece) else { return false }; rest = rest[range.upperBound...] }
        return true
    }
    private static func excerpt(_ line: Substring, around text: String) -> String {
        guard line.count > 200, let range = line.range(of: text, options: .caseInsensitive) else { return line.trimmingCharacters(in: .whitespaces) }
        let start = line.index(range.lowerBound, offsetBy: -80, limitedBy: line.startIndex) ?? line.startIndex
        return "…" + String(line[start...]).clipped(200)
    }
    static func page(_ text: String, start: Int, count: Int) -> (text: String, lines: Int) {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false), first = start - 1
        guard first < lines.count else { return (LF("El archivo tiene %@ líneas.", "\(lines.count)"), 0) }
        var shown: [String] = [], characters = 0
        for line in lines[first...].prefix(count) {
            let line = String(line.last == "\r" ? line.dropLast() : line).clipped(pageCharacters)
            characters += line.count + 1
            if characters > pageCharacters, !shown.isEmpty { break }
            shown.append(line)
        }
        let end = first + shown.count, body = shown.joined(separator: "\n")
        guard end < lines.count || first > 0 else { return (body, shown.count) }
        return (body + "\n\n" + LF("[Líneas %@ a %@ de %@.", "\(start)", "\(end)", "\(lines.count)") + (end < lines.count ? " " + LF("Sigue con start_line: %@", "\(end + 1)") : "") + "]", shown.count)
    }
}

/// Text in the encodings office files and exports really use.
enum TextFile {
    static func decode(_ data: Data) -> (text: String, encoding: String.Encoding)? {
        if data.starts(with: [0xef, 0xbb, 0xbf]) { return String(data: data.dropFirst(3), encoding: .utf8).map { ($0, .utf8) } }
        if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) { return String(data: data, encoding: .utf16).map { ($0, .utf16) } }
        guard !data.prefix(8_192).contains(0) else { return nil }
        if let text = String(data: data, encoding: .utf8) { return (text, .utf8) }
        return String(data: data, encoding: .windowsCP1252).map { ($0, .windowsCP1252) } ?? String(data: data, encoding: .isoLatin1).map { ($0, .isoLatin1) }
    }
}
