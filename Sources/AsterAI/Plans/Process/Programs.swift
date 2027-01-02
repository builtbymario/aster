import Foundation

/// Finds the programs the person has installed and gives them a small, clean environment.
struct Programs: Sendable {
    private let inherited: [String: String]
    let home: String

    init(environment: [String: String]) {
        inherited = environment
        home = environment["HOME"] ?? NSHomeDirectory()
    }

    /// An app opened from the Dock does not get the shell's PATH, so the usual places are added.
    private var folders: [String] {
        let known = ["/.local/bin", "/bin", "/.npm-global/bin", "/.bun/bin", "/.volta/bin", "/.grok/bin", "/.opencode/bin", "/.local/share/mise/shims", "/.asdf/shims"].map { home + $0 }
        let shared = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        // A relative entry would run whatever is in the current folder.
        let path = (inherited["PATH"] ?? "").split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        var seen: Set<String> = []
        return (path + known + nodeVersions() + shared).filter { seen.insert($0).inserted }
    }
    /// Newest first: nvm keeps the programs of each Node version apart.
    private func nodeVersions() -> [String] {
        let root = home + "/.nvm/versions/node"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
        return names.sorted { $0.compare($1, options: .numeric) == .orderedDescending }.map { "\(root)/\($0)/bin" }
    }
    func find(_ names: [String]) -> String? {
        let folders = folders
        for name in names { for folder in folders where Self.canRun(folder + "/" + name) { return folder + "/" + name } }
        return nil
    }
    static func canRun(_ path: String) -> Bool {
        var isFolder: ObjCBool = false
        return path.hasPrefix("/") && FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && !isFolder.boolValue && FileManager.default.isExecutableFile(atPath: path)
    }

    /// Never keys or tokens: an agent uses its own sign-in, and Aster's variables are not its business.
    private static let kept: Set<String> = ["HOME", "USER", "LOGNAME", "SHELL", "LANG", "TMPDIR", "CODEX_HOME", "COPILOT_HOME", "SSL_CERT_FILE", "SSL_CERT_DIR", "NODE_EXTRA_CA_CERTS",
                                            "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY", "http_proxy", "https_proxy", "all_proxy", "no_proxy"]
    func environment(for executable: String, adding more: [String: String] = [:]) -> [String: String] {
        var result = inherited.filter { Self.kept.contains($0.key) || $0.key.hasPrefix("LC_") }
        result["HOME"] = home
        // Many of these programs are scripts that look for `node` next to them.
        let own = (executable as NSString).deletingLastPathComponent
        result["PATH"] = ([own] + folders.filter { $0 != own && FileManager.default.fileExists(atPath: $0) }).joined(separator: ":")
        return result.merging(more) { $1 }
    }
}
