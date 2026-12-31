import AsterAgent
import AsterKit
import Foundation

/// Runs a command in a shell that can write only where the person allowed.
struct TerminalTool: Sendable {
    let files: FileAccess
    /// Folders with Aster's own data. No command reads or changes them.
    var protected: [URL] = []
    static let outputLimit = 30_000

    var tools: [any AgentTool] { [run] }

    private var run: MacTool {
        MacTool("terminal_run", """
            Ejecuta un comando en zsh y devuelve su salida. Solo puede escribir en las carpetas permitidas y en las temporales; no ve claves, el correo, los mensajes ni los datos de otras apps. \
            Sin interacción: no uses editores ni programas que pidan datos. Cada llamada empieza de cero.
            """, .writeExternal,
                [.text("command", "El comando"), .text("directory", "Carpeta donde se ejecuta; por defecto, la de Aster").optional, .integer("timeout", "Segundos como máximo; 60 por defecto", 1...600).optional], external: true,
                exactEffect: { CommandRisk($0.text("command")).isIrreversible ? .irreversible : .writeExternal },
                title: { a in
                    let command = a.text("command").brief(160)
                    return CommandRisk(a.text("command")).reason.map { LF("Ejecutar «%@» (%@)", command, $0) } ?? LF("Ejecutar «%@»", command)
                }) { arguments, _ in
            let command = try arguments.required("command"), seconds = arguments.int("timeout", 60, 1...600)
            guard command.utf8.count <= 100_000, !command.utf8.contains(0) else { throw AsterError(.invalidInput, L("El comando es demasiado largo. Guárdalo en un archivo y ejecútalo.")) }
            guard FileManager.default.isExecutableFile(atPath: TerminalSandbox.program) else { throw AsterError(.unsupported, L("Este Mac no permite aislar comandos, así que Aster no los ejecuta.")) }
            let directory = try await directory(arguments.optional("directory"))
            let sandbox = TerminalSandbox(grants: await files.grantedFolders(), protected: protected)
            var request = ProcessRequest(executable: TerminalSandbox.program, arguments: sandbox.arguments + ["/bin/zsh", "-f", "-c", command], directory: directory, timeout: .seconds(seconds), outputLimit: Self.outputLimit)
            request.environment.merge(Self.environment) { $1 }
            return Self.output(try await ProcessRunner.run(request), seconds: seconds)
        }
    }
    private func directory(_ path: String?) async throws -> String {
        guard let path else { return files.ownFolder.path }
        let url = try await files.resolve(path, for: .read)
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue else { throw AsterError(.notFound, LF("No existe la carpeta «%@».", path)) }
        return url.path
    }
    /// Homebrew's folders, and settings that stop common programs from waiting for an answer.
    private static let environment = ["PATH": "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin", "PAGER": "cat", "GIT_PAGER": "cat", "GIT_TERMINAL_PROMPT": "0", "HOMEBREW_NO_AUTO_UPDATE": "1",
                                      "NPM_CONFIG_USERCONFIG": "/dev/null", "NO_COLOR": "1"]

    static func output(_ result: ProcessResult, seconds: Int) -> ToolOutput {
        var parts: [String] = []
        if result.timedOut { parts.append(LF("Detenido a los %@ segundos.", "\(seconds)")) } else if result.status != 0 { parts.append(LF("Código de salida: %@", "\(result.status)")) }
        let text = result.text.trimmingCharacters(in: .newlines), errors = result.errorText.trimmingCharacters(in: .newlines)
        if !text.isEmpty { parts.append(text) }
        if !errors.isEmpty { parts.append("stderr:\n" + errors) }
        if result.status != 0, errors.contains("Operation not permitted") || errors.contains("operation not permitted") {
            parts.append(L("Es posible que el comando haya intentado escribir fuera de las carpetas permitidas o leer datos protegidos. La persona puede añadir carpetas en Ajustes › Privacidad y permisos."))
        }
        if parts.isEmpty { parts.append(L("Terminado, sin salida.")) }
        return ToolOutput(parts.joined(separator: "\n"), summary: result.timedOut ? L("Detenido por tiempo") : result.status == 0 ? L("Terminado") : LF("Terminó con código %@", "\(result.status)"))
    }
}

/// The rules macOS enforces on a command and everything it starts, whatever the command says.
struct TerminalSandbox: Sendable {
    static let program = "/usr/bin/sandbox-exec"
    var grants: [FileGrant]
    var protected: [URL] = []
    var home = NSHomeDirectory()
    var temporary = NSTemporaryDirectory()

    /// Paths travel as parameters, so a folder's name cannot add a rule.
    var arguments: [String] {
        let (profile, values) = profile()
        return values.enumerated().flatMap { ["-D", "P\($0)=\($1)"] } + ["-p", profile]
    }

    /// In a profile the last rule that matches decides.
    func profile() -> (text: String, values: [String]) {
        var values: [String] = []
        func path(_ value: String) -> String {
            let real = Self.real(value)
            let index = values.firstIndex(of: real) ?? values.count
            if index == values.count { values.append(real) }
            return "(subpath (param \"P\(index)\"))"
        }
        func rule(_ action: String, _ operations: String, _ filters: [String]) -> [String] { filters.isEmpty ? [] : ["(\(action) \(operations) \(filters.joined(separator: " ")))"] }
        let library = home + "/Library"
        let inside = grants.filter { Self.contains(library, $0.folder.path) }, outside = grants.filter { !Self.contains(library, $0.folder.path) }
        func opened(_ grants: [FileGrant]) -> [String] {
            rule("allow", "file-read*", grants.map { path($0.folder.path) }) + rule("allow", "file-write*", grants.filter(\.writable).map { path($0.folder.path) })
        }
        let caches = ["/Library/Caches", "/Library/Developer", "/Library/pnpm"].map { home + $0 }
        var rules = ["(version 1)", "(allow default)",
                     // Another app would act outside these rules.
                     "(deny appleevent-send)", "(deny lsopen)",
                     "(deny file-write*)"]
        rules += rule("allow", "file-write*", ["/private/tmp", "/private/var/tmp", temporary, home + "/.cache", home + "/.npm", home + "/.cargo/registry"].map(path) + ["(regex #\"^/dev/(null|zero|tty|stdout|stderr|dtracehelper|fd/.*|ttys[0-9]+|ptmx)$\")"])
        rules += opened(outside)
        // Mail, messages, browsers, calendars and the data of every app live in the Library folder.
        rules += rule("deny", "file-read-data file-write*", [path(library)])
        rules += rule("allow", "file-read* file-write*", caches.map(path))
        rules += opened(inside)
        rules += rule("deny", "file-read* file-write*", protected.map { path($0.path) })
        // Aster's own files folder may be inside its data folder.
        rules += opened(grants.filter { grant in protected.contains { Self.contains(Self.real($0.path), grant.folder.path) } })
        rules += rule("deny", "file-read-data file-write*", Self.secrets.map { "(regex #\"\($0)\")" })
        return (rules.joined(separator: "\n"), values)
    }
    /// The same files that Aster's file tools refuse to open.
    private static let secrets = [#"/\.(ssh|gnupg|aws|azure|kube|docker|aster-signing)(/|$)"#, #"/\.config/(gh|gcloud|op)(/|$)"#, #"/\.(netrc|npmrc|pypirc|git-credentials|zsh_history|bash_history)$"#, #"/\.env(\.[^/]*)?$"#]

    private static func contains(_ folder: String, _ path: String) -> Bool { path == folder || path.hasPrefix(folder + "/") }
    /// The sandbox compares real paths: "/tmp" and "/var" are links on a Mac.
    private static func real(_ path: String) -> String {
        guard let found = realpath(path, nil) else { return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path }
        defer { free(found) }
        return String(cString: found)
    }
}
