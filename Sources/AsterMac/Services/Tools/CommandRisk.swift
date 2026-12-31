import AsterKit
import Foundation

/// Decides whether a shell command can be undone, before it runs.
///
/// It reads the command as a shell would split it and looks at every program in it, inside pipes,
/// substitutions and wrappers such as `sudo` or `xargs`. What it cannot read counts as dangerous:
/// a variable as the program, `eval`, or a script passed to an interpreter.
struct CommandRisk: Sendable, Hashable {
    /// Why it asks every time. nil when the worst it can do is an ordinary write.
    var reason: String?
    var isIrreversible: Bool { reason != nil }

    init(_ command: String) { reason = Self.reason(command, depth: 0) }

    private static func reason(_ command: String, depth: Int) -> String? {
        guard depth < 6, let commands = ShellSplitter.commands(command) else { return L("no se puede analizar con seguridad") }
        for command in commands {
            if let reason = judge(command.words, readsInput: command.readsInput, depth: depth) { return reason }
            for inner in command.substitutions { if let reason = reason(inner, depth: depth + 1) { return reason } }
        }
        return nil
    }

    private static func judge(_ words: [String], readsInput: Bool = false, depth: Int) -> String? {
        var words = words[...]
        while let first = words.first, first.wholeMatch(of: assignment) != nil { words.removeFirst() }
        guard let first = words.first else { return nil }
        let name = (first as NSString).lastPathComponent.lowercased(), arguments = Array(words.dropFirst())
        if keywords.contains(name) { return judge(arguments, readsInput: readsInput, depth: depth) }
        // A variable, a pattern or a brace list in place of the program: the shell decides later what it is.
        guard first.wholeMatch(of: plainName) != nil else { return L("no se puede saber qué programa ejecuta") }
        if privileged.contains(name) { return L("pide permisos de administrador") }
        if evaluators.contains(name) { return L("ejecuta texto como código") }
        if let reason = always[name] { return L(reason) }
        if name == "command", ["-v", "-V"].contains(arguments.first) { return nil }
        if wrappers.contains(name) { return wrapped(arguments, depth: depth) }
        if name.wholeMatch(of: interpreters) != nil { return interpreter(name, arguments, readsInput: readsInput, depth: depth) }
        if arguments.first?.contains("$") == true, choosesByVerb.contains(name) { return L("no se puede saber qué programa ejecuta") }
        switch name {
        case "git": return git(arguments)
        case "find": return find(arguments, depth: depth)
        case "curl", "wget", "http", "https": return transfer(arguments)
        case "chmod", "chown", "chgrp", "chflags", "xattr": return arguments.contains { flag($0, "R") || flag($0, "r") } ? L("cambia permisos de muchos archivos a la vez") : nil
        case "rsync":
            if arguments.contains(where: { $0.hasPrefix("--delete") || $0.hasPrefix("--remove") }) { return L("borra archivos") }
            return arguments.contains { $0.contains(":") } ? L("envía archivos a otro equipo") : nil
        case "docker", "podman": return arguments.contains { ["rm", "rmi", "prune", "push", "kill", "down"].contains($0) } ? L("borra o publica contenedores") : nil
        case "npm", "pnpm", "yarn", "cargo", "gem", "pod", "twine", "poetry", "uv": return arguments.contains { ["publish", "upload", "push", "unpublish", "yank"].contains($0) } ? L("publica un paquete") : nil
        case "brew", "pip", "pip3": return arguments.contains { ["uninstall", "remove", "rm", "autoremove", "cleanup", "zap"].contains($0) } ? L("desinstala programas") : nil
        case "defaults", "plutil", "pmset", "scutil", "networksetup", "systemsetup", "tmutil", "launchctl", "security", "diskutil", "hdiutil", "csrutil", "spctl", "tccutil", "nvram", "profiles", "dscl", "crontab", "at":
            return arguments.first.map { ["read", "list", "info", "print", "help", "-g", "-p", "-l", "status", "listbackups", "destinationinfo", "imageinfo"].contains($0) } == true ? nil : L("cambia la configuración o los datos del sistema")
        case "sqlite3", "psql", "mysql", "mariadb", "mongosh", "redis-cli":
            return arguments.contains { $0.range(of: #"(?i)\b(drop|delete|truncate|update|flushall|flushdb|alter)\b"#, options: .regularExpression) != nil } ? L("borra o cambia datos de una base de datos") : nil
        case "awk", "gawk", "mawk": return arguments.contains { $0.contains("system") || $0.contains("|") } ? L("ejecuta texto como código") : nil
        default: return nil
        }
    }

    // Regular expressions are not marked as sendable; these are constants.
    nonisolated(unsafe) private static let assignment = #/[A-Za-z_][A-Za-z0-9_]*\+?=.*/#.dotMatchesNewlines()
    nonisolated(unsafe) private static let plainName = #/[A-Za-z0-9_.\/~+@:-]+|\[\[?|\]\]?/#
    nonisolated(unsafe) private static let interpreters = #/(sh|bash|zsh|dash|ksh|fish|tcsh|csh|python|ruby|perl|node|php|osascript|deno|bun|lua|tclsh|expect)[0-9.]*/#
    private static let keywords: Set<String> = ["if", "then", "else", "elif", "do", "while", "until", "!", "{", "}", "(", ")", "time", "coproc", "fi", "done"]
    private static let privileged: Set<String> = ["sudo", "su", "doas"]
    private static let wrappers: Set<String> = ["env", "nohup", "command", "builtin", "exec", "xargs", "nice", "ionice", "caffeinate", "timeout", "gtimeout", "stdbuf", "script", "arch", "noglob", "nocorrect", "-", "parallel", "watch"]
    private static let evaluators: Set<String> = ["eval", "source", ".", "trap", "alias", "function", "autoload", "zmodload", "emulate"]
    private static let choosesByVerb: Set<String> = ["git", "docker", "podman", "npm", "pnpm", "yarn", "cargo", "brew", "pip", "pip3", "curl", "wget", "defaults", "launchctl", "security", "diskutil"]
    private static let always: [String: String] = [
        "rm": "borra archivos", "rmdir": "borra carpetas", "unlink": "borra archivos", "srm": "borra archivos", "shred": "borra archivos", "trash": "mueve archivos a la papelera",
        "dd": "puede sobrescribir un disco", "truncate": "vacía archivos", "mkfs": "formatea un disco", "newfs_apfs": "formatea un disco", "newfs_hfs": "formatea un disco", "gpt": "cambia las particiones", "fdisk": "cambia las particiones", "asr": "sobrescribe un disco",
        "kill": "cierra programas", "killall": "cierra programas", "pkill": "cierra programas", "shutdown": "apaga el Mac", "reboot": "reinicia el Mac", "halt": "apaga el Mac",
        "ssh": "trabaja en otro equipo", "scp": "envía archivos a otro equipo", "sftp": "envía archivos a otro equipo", "ftp": "envía archivos a otro equipo", "nc": "abre una conexión de red", "ncat": "abre una conexión de red", "telnet": "abre una conexión de red",
        "mail": "envía correo", "mailx": "envía correo", "sendmail": "envía correo", "shortcuts": "ejecuta un atajo", "automator": "ejecuta una automatización",
        "gh": "cambia datos en GitHub", "glab": "cambia datos en GitLab", "hub": "cambia datos en GitHub",
        "kubectl": "cambia un servidor", "helm": "cambia un servidor", "terraform": "cambia un servidor", "tofu": "cambia un servidor", "pulumi": "cambia un servidor", "ansible": "cambia un servidor", "ansible-playbook": "cambia un servidor",
        "aws": "cambia un servicio en la nube", "gcloud": "cambia un servicio en la nube", "az": "cambia un servicio en la nube", "gsutil": "cambia un servicio en la nube", "heroku": "cambia un servicio en la nube", "vercel": "cambia un servicio en la nube", "netlify": "cambia un servicio en la nube", "wrangler": "cambia un servicio en la nube", "fly": "cambia un servicio en la nube", "flyctl": "cambia un servicio en la nube", "firebase": "cambia un servicio en la nube", "supabase": "cambia un servicio en la nube", "stripe": "cambia un servicio de pagos",
    ]

    /// `-rf`, but not `--recursive-something`.
    private static func flag(_ word: String, _ letter: Character) -> Bool { word.hasPrefix("-") && !word.hasPrefix("--") && word.contains(letter) || word == "--recursive" }

    /// The program after the wrapper's own options: "env -i FOO=1 rm x", "xargs -n 1 rm".
    private static func wrapped(_ arguments: [String], depth: Int) -> String? {
        guard depth < 6 else { return L("no se puede analizar con seguridad") }
        // The wrapper's options may take a value, so every word is tried as the program.
        for index in arguments.indices where !arguments[index].hasPrefix("-") {
            if let reason = judge(Array(arguments[index...]), depth: depth + 1) { return reason }
        }
        return nil
    }
    private static func interpreter(_ name: String, _ arguments: [String], readsInput: Bool, depth: Int) -> String? {
        if name.hasPrefix("osascript") { return L("controla otras apps") }
        let shell = ["sh", "bash", "zsh", "dash", "ksh"].contains(name)
        if shell, let index = arguments.firstIndex(where: { $0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("c") }), arguments.indices.contains(index + 1) {
            return reason(arguments[index + 1], depth: depth + 1)
        }
        // Without a file it runs whatever arrives through the pipe: "curl … | sh".
        let takesCode = arguments.contains { ["-", "-c", "-e", "-r", "-E", "-ne", "-pe", "-i", "eval", "--eval", "-s"].contains($0) || $0.hasPrefix("-i") }
        let file = arguments.contains { !$0.hasPrefix("-") }
        return takesCode || (!file && (readsInput || !arguments.contains { $0.hasPrefix("-") })) ? L("ejecuta texto como código") : nil
    }
    private static func git(_ arguments: [String]) -> String? {
        var rest = arguments[...]
        while let option = rest.first, option.hasPrefix("-") {
            rest.removeFirst()
            if option == "-c" || option.hasPrefix("--exec-path") || option.hasPrefix("--config-env") { return L("cambia cómo funciona git") }
            if ["-C", "--git-dir", "--work-tree", "--namespace"].contains(option) { rest = rest.dropFirst() }
        }
        guard let action = rest.first else { return nil }
        let options = Array(rest.dropFirst())
        func has(_ names: String...) -> Bool { options.contains { option in names.contains { option == $0 || option.hasPrefix($0 + "=") } } }
        switch action {
        case "push", "send-email", "svn": return L("envía cambios a otro servidor")
        case "clean", "filter-branch", "filter-repo", "prune", "gc", "update-ref", "restore": return L("descarta trabajo que no se puede recuperar")
        case "reset": return has("--hard", "--merge", "--keep") ? L("descarta trabajo que no se puede recuperar") : nil
        case "checkout", "switch": return has("--", "-f", "--force", "--discard-changes", ".") ? L("descarta trabajo que no se puede recuperar") : nil
        case "branch", "tag": return has("-D", "-d", "--delete", "-f", "--force") ? L("borra ramas o etiquetas") : nil
        case "stash": return ["drop", "clear"].contains(options.first ?? "") ? L("descarta trabajo que no se puede recuperar") : nil
        case "reflog": return ["expire", "delete"].contains(options.first ?? "") ? L("descarta trabajo que no se puede recuperar") : nil
        case "rm": return L("borra archivos")
        case "worktree", "remote", "submodule": return options.contains { ["remove", "rm", "prune", "deinit"].contains($0) } ? L("borra parte del repositorio") : nil
        case "commit": return has("--amend") ? L("reescribe el historial") : nil
        case "rebase": return L("reescribe el historial")
        default: return nil
        }
    }
    private static func find(_ arguments: [String], depth: Int) -> String? {
        if arguments.contains(where: { ["-delete", "-fprint", "-fprintf", "-fls"].contains($0) }) { return L("borra archivos") }
        for (index, word) in arguments.enumerated() where ["-exec", "-execdir", "-ok", "-okdir"].contains(word) {
            if let reason = judge(Array(arguments[(index + 1)...]), depth: depth + 1) { return reason }
        }
        return nil
    }
    /// Reading a page is an ordinary command; sending something is not.
    private static func transfer(_ arguments: [String]) -> String? {
        let sends = arguments.enumerated().contains { index, word in
            if ["--data", "--form", "--upload-file", "--json", "--post", "--body", "--method=P", "--method=D", "--url-query"].contains(where: word.hasPrefix) { return true }
            if word == "-X" || word == "--request" || word == "--method" { return !["GET", "HEAD"].contains(arguments.dropFirst(index + 1).first?.uppercased() ?? "") }
            if word.hasPrefix("-X") { return !["GET", "HEAD"].contains(word.dropFirst(2).uppercased()) }
            return word.hasPrefix("-") && !word.hasPrefix("--") && word.dropFirst().contains { "dFT".contains($0) }
        }
        return sends ? L("envía datos a internet") : nil
    }
}

/// Splits a shell line into its simple commands. It does not expand anything.
enum ShellSplitter {
    struct Command: Hashable {
        var words: [String] = []
        /// The contents of "$(…)" and "`…`", commands in their own right.
        var substitutions: [String] = []
        /// It has a "<", "<<" or "<<<".
        var readsInput = false
    }

    /// nil when quotes or brackets do not close.
    static func commands(_ text: String) -> [Command]? {
        var scanner = Scanner(Array(text.replacingOccurrences(of: "\\\n", with: "")))
        return scanner.run()
    }

    private struct Scanner {
        let characters: [Character]
        var index = 0
        var commands: [Command] = [], current = Command(), word = "", hasWord = false
        /// The next word is the file of a redirection, not an argument.
        var redirects = false
        init(_ characters: [Character]) { self.characters = characters }

        mutating func run() -> [Command]? {
            while index < characters.count {
                let character = characters[index]
                switch character {
                case "\\":
                    index += 1
                    if index < characters.count { word.append(characters[index]); hasWord = true }
                case "'":
                    guard let end = characters[(index + 1)...].firstIndex(of: "'") else { return nil }
                    word += String(characters[(index + 1)..<end]); hasWord = true; index = end
                case "\"": guard quoted() else { return nil }
                case "`", "$": guard substitution() else { return nil }
                case "#" where !hasWord:
                    while index + 1 < characters.count, characters[index + 1] != "\n" { index += 1 }
                case " ", "\t": endWord()
                case "\n", ";", "|", "&", "(", ")": endCommand()
                case "<", ">":
                    // The number in "2>file" belongs to the redirection. "<(…)" still runs a command, and "2>&1" does not separate two.
                    if word.allSatisfy(\.isNumber) { word = ""; hasWord = false }
                    endWord()
                    if character == "<" { current.readsInput = true }
                    if index + 1 < characters.count, "&|".contains(characters[index + 1]) { index += 1 }
                    redirects = true
                default: word.append(character); hasWord = true
                }
                index += 1
            }
            endCommand()
            return commands
        }
        private mutating func endWord() {
            if hasWord, !redirects { current.words.append(word) }
            if hasWord { redirects = false }
            word = ""; hasWord = false
        }
        private mutating func endCommand() {
            endWord(); redirects = false
            if !current.words.isEmpty || !current.substitutions.isEmpty { commands.append(current) }
            current = Command()
        }
        private mutating func quoted() -> Bool {
            index += 1; hasWord = true
            while index < characters.count {
                switch characters[index] {
                case "\"": return true
                case "\\": index += 1; if index < characters.count { word.append(characters[index]) }
                case "`", "$": guard substitution() else { return false }
                default: word.append(characters[index])
                }
                index += 1
            }
            return false
        }
        /// "$(…)" and "`…`" run a command of their own. The word keeps a "$" so it is never taken for a plain name.
        private mutating func substitution() -> Bool {
            hasWord = true
            if characters[index] == "`" {
                guard let end = characters[(index + 1)...].firstIndex(of: "`") else { return false }
                current.substitutions.append(String(characters[(index + 1)..<end])); word += "$"; index = end
                return true
            }
            word += "$"
            guard index + 1 < characters.count, characters[index + 1] == "(" else { return true }
            var depth = 0, end = index + 1
            while end < characters.count {
                if characters[end] == "(" { depth += 1 } else if characters[end] == ")" { depth -= 1; if depth == 0 { break } }
                end += 1
            }
            guard end < characters.count else { return false }
            current.substitutions.append(String(characters[(index + 2)..<end])); index = end
            return true
        }
    }
}
