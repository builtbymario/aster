import AppKit
import AsterAgent
import AsterKit
import Foundation

/// The clipboard, opening things and the Shortcuts app.
struct DesktopTools: Sendable {
    let files: FileAccess
    let apps = AppIndex()

    var tools: [any AgentTool] { [readClipboard, writeClipboard, open, listShortcuts, runShortcut] }

    // MARK: Clipboard

    private var readClipboard: MacTool {
        MacTool("clipboard_read", "Lee el texto copiado en el portapapeles. Úsala solo si la persona habla de lo que ha copiado.", .readExternal, title: { _ in L("Leer el portapapeles") }) { _, _ in
            switch await Clipboard.read() {
            case .text(let text): return ToolOutput(text.capped(60_000), summary: LF("%@ caracteres", "\(text.count)"))
            case .files(let paths): return ToolOutput(L("Hay archivos copiados:") + "\n" + paths.joined(separator: "\n"), summary: LF("%@ archivos", "\(paths.count)"))
            case .secret: throw AsterError(.denied, L("El portapapeles tiene una contraseña u otro dato privado. Aster no lo lee."))
            case .empty: return ToolOutput(L("El portapapeles no tiene texto."), summary: L("Sin texto"))
            }
        }
    }
    private var writeClipboard: MacTool {
        MacTool("clipboard_write", "Copia un texto en el portapapeles. Sustituye lo que hubiera.", .writeExternal, [.text("text", "Texto")], title: { LF("Copiar «%@»", $0.text("text").brief(60)) }) { arguments, _ in
            await Clipboard.write(try arguments.required("text"))
            return ToolOutput(L("Copiado."), summary: L("Copiado"))
        }
    }

    // MARK: Opening

    private var open: MacTool {
        MacTool("mac_open", "Abre una app, una dirección web o un archivo de una carpeta permitida. Indica solo uno de los tres.", .writeExternal,
                [.text("app", "Nombre de la app; con url o path, la app donde abrirlo").optional, .text("url", "Dirección https, http o mailto").optional, .text("path", "Ruta del archivo o carpeta").optional],
                title: { a in LF("Abrir %@", (a.optional("url") ?? a.optional("path") ?? a.text("app")).brief(120)) }) { arguments, _ in
            var item: URL?
            if let text = arguments.optional("url") { item = try OpenTarget.web(text) } else if let path = arguments.optional("path") { item = try OpenTarget.file(try await files.resolve(path, for: .read)) }
            var app: AppIndex.App?
            if let name = arguments.optional("app") {
                app = await apps.find(name)
                guard app != nil else { throw AsterError(.notFound, LF("No encuentro la app «%@» en este Mac.", name)) }
            }
            guard item != nil || app != nil else { throw AsterError(.invalidInput, L("Indica qué hay que abrir: app, url o path.")) }
            try await OpenTarget.open(item, with: app.map { URL(fileURLWithPath: $0.path) })
            let name = item.map { $0.isFileURL ? $0.lastPathComponent : $0.absoluteString } ?? app?.name ?? ""
            return ToolOutput(LF("Abierto: %@", name.brief(300)), summary: LF("Abierto: %@", name.brief()))
        }
    }

    // MARK: Shortcuts

    private static let shortcuts = "/usr/bin/shortcuts"
    private static func names() async throws -> [String] {
        let result = try await ProcessRunner.run(ProcessRequest(executable: shortcuts, arguments: ["list"], timeout: .seconds(20)))
        guard result.status == 0 else { throw AsterError(.unsupported, L("No se han podido leer los atajos. Abre la app Atajos y vuelve a intentarlo.")) }
        return result.text.split(separator: "\n").map(String.init)
    }
    private var listShortcuts: MacTool {
        MacTool("shortcuts_list", "Lista los atajos de la app Atajos.", .readExternal, title: { _ in L("Ver los atajos") }) { _, _ in
            let names = try await Self.names()
            return ToolOutput(names.isEmpty ? L("No hay atajos.") : names.joined(separator: "\n").capped(20_000), summary: LF("%@ atajos", "\(names.count)"))
        }
    }
    private var runShortcut: MacTool {
        MacTool("shortcuts_run", "Ejecuta un atajo de la app Atajos y devuelve su resultado. Puede hacer cualquier cosa que haga el atajo.", .irreversible, [.text("name", "Nombre exacto, como en shortcuts_list"), .text("input", "Texto de entrada").optional], external: true,
                title: { LF("Ejecutar el atajo «%@»", $0.text("name").brief()) }) { arguments, _ in
            let name = try arguments.required("name")
            guard try await Self.names().contains(name) else { throw AsterError(.notFound, LF("No existe el atajo «%@».", name)) }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aster-shortcut-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: folder) }
            let input = folder.appendingPathComponent("input.txt"), output = folder.appendingPathComponent("output.txt")
            var options = ["run", "--output-path", output.path, "--output-type", "public.utf8-plain-text"]
            if let text = arguments.optional("input") { try Data(text.utf8).write(to: input); options += ["--input-path", input.path] }
            let result = try await ProcessRunner.run(ProcessRequest(executable: Self.shortcuts, arguments: options + ["--", name], timeout: .seconds(300)))
            if result.timedOut { throw AsterError(.timeout, LF("El atajo «%@» no ha terminado en 5 minutos.", name)) }
            guard result.status == 0 else { throw AsterError(.internalError, LF("El atajo «%@» ha fallado: %@", name, result.errorText.brief(300))) }
            let text = (try? String(contentsOf: output, encoding: .utf8)) ?? ""
            return ToolOutput(text.isEmpty ? L("El atajo ha terminado sin devolver nada.") : text.capped(40_000), summary: L("Atajo ejecutado"))
        }
    }
}

enum Clipboard {
    enum Content: Sendable, Hashable { case text(String), files([String]), secret, empty }
    /// Marks that password managers put on what they copy.
    private static let privateTypes = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "com.agilebits.onepassword"].map { NSPasteboard.PasteboardType($0) }

    @MainActor static func read(_ board: NSPasteboard = .general) -> Content {
        let types = board.types ?? []
        if types.contains(where: privateTypes.contains) { return .secret }
        if types.contains(.fileURL), let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty { return .files(urls.map(\.path)) }
        guard let text = board.string(forType: .string), !text.isEmpty else { return .empty }
        return .text(text)
    }
    @MainActor static func write(_ text: String, to board: NSPasteboard = .general) { board.clearContents(); board.setString(text, forType: .string) }
}

/// What may be opened from a tool: pages and documents, never something that runs.
enum OpenTarget {
    static func web(_ text: String) throws -> URL {
        let refused = AsterError(.invalidInput, L("Solo se pueden abrir direcciones https, http o mailto."))
        guard text.utf8.count <= 8_000, !text.unicodeScalars.contains(where: { $0.value < 33 || $0.value == 127 }), let parts = URLComponents(string: text), let url = parts.url else { throw refused }
        switch parts.scheme?.lowercased() {
        case "https", "http":
            // "https://banco.es@otro.sitio" shows one name and goes to another.
            guard parts.host?.isEmpty == false, parts.user == nil, parts.password == nil else { throw refused }
        case "mailto": guard !parts.path.isEmpty else { throw refused }
        default: throw refused
        }
        return url
    }
    private static let runnable: Set<String> = ["app", "command", "tool", "sh", "bash", "zsh", "csh", "terminal", "workflow", "action", "scpt", "scptd", "applescript", "jxa", "pkg", "mpkg", "dmg", "iso", "sparsebundle", "sparseimage",
                                                "shortcut", "py", "rb", "pl", "php", "js", "jar", "jnlp", "prefpane", "mobileconfig", "webloc", "inetloc", "fileloc", "url", "saver", "qlgenerator", "kext", "plugin", "bundle", "exe", "term", "ssh", "vncloc"]
    static func file(_ url: URL) throws -> URL {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { throw AsterError(.notFound, LF("No existe «%@».", url.lastPathComponent)) }
        let program = !isFolder.boolValue && FileManager.default.isExecutableFile(atPath: url.path)
        guard !program, !runnable.contains(url.pathExtension.lowercased()) else { throw AsterError(.denied, LF("«%@» es un programa o un instalador. Ábrelo tú si confías en él.", url.lastPathComponent)) }
        return url
    }
    static func open(_ item: URL?, with app: URL?) async throws {
        let options = NSWorkspace.OpenConfiguration()
        do {
            switch (item, app) {
            case (let item?, let app?): _ = try await NSWorkspace.shared.open([item], withApplicationAt: app, configuration: options)
            case (let item?, nil): _ = try await NSWorkspace.shared.open(item, configuration: options)
            case (nil, let app?): _ = try await NSWorkspace.shared.openApplication(at: app, configuration: options)
            case (nil, nil): return
            }
        } catch { throw AsterError(.unsupported, LF("macOS no ha podido abrirlo: %@", error.localizedDescription)) }
    }
}
