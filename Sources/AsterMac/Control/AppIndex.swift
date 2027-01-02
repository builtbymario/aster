import AppKit
import AsterFlow
import Foundation

/// The apps of this Mac by every name a person may use for them. Built once, off the main thread, and
/// checked against the modification dates of the folders: installing or removing an app changes them,
/// so nothing has to watch the disk.
actor AppIndex {
    struct App: Sendable, Hashable { var bundleID: String; var name: String; var path: String; var aliases: Set<String> }
    private let folders: [String]
    private var apps: [App] = []
    private var stamps: [String: Date] = [:]

    static var standardFolders: [String] {
        ["/Applications", "/System/Applications", "/System/Library/CoreServices/Applications", FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path]
    }
    init(folders: [String] = AppIndex.standardFolders) { self.folders = folders }

    func all() -> [App] {
        if stamps.isEmpty || stamps.contains(where: { Self.date($0.key) != $0.value }) { build() }
        return apps
    }

    /// Installed and running apps, the running ones with their process.
    func references() -> [AppRef] {
        var running = Dictionary(Self.running().map { ($0.bundleID, $0) }, uniquingKeysWith: { a, _ in a })
        var result = all().map { AppRef(bundleID: $0.bundleID, name: $0.name, pid: running.removeValue(forKey: $0.bundleID)?.pid ?? 0) }
        result += running.values.sorted { $0.name < $1.name }
        return result
    }
    static func running() -> [AppRef] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, app.processIdentifier != getpid(), let id = app.bundleIdentifier else { return nil }
            return AppRef(bundleID: id, name: app.localizedName ?? id, pid: app.processIdentifier)
        }
    }

    /// By bundle id, by name in any of its languages, or by a beginning that only one app has.
    func find(_ name: String) -> App? {
        let apps = all(), key = Self.key(name)
        guard !key.isEmpty else { return nil }
        if let app = apps.first(where: { $0.bundleID.caseInsensitiveCompare(name) == .orderedSame }) { return app }
        let exact = apps.filter { $0.aliases.contains(key) }
        if let app = exact.first { return app }
        let beginning = apps.filter { $0.aliases.contains { $0.hasPrefix(key + " ") } }
        return beginning.count == 1 ? beginning[0] : nil
    }
    static func key(_ name: String) -> String {
        let key = AXText.key(name)
        return key.hasSuffix(".app") ? String(key.dropLast(4)) : key
    }

    // MARK: Reading the disk

    private static func date(_ folder: String) -> Date? { (try? FileManager.default.attributesOfItem(atPath: folder))?[.modificationDate] as? Date }

    private func build() {
        stamps = [:]
        var found: [App] = [], seen = Set<String>()
        func scan(_ folder: String, depth: Int) {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return }
            stamps[folder] = Self.date(folder)
            for name in names where !name.hasPrefix(".") {
                let path = folder + "/" + name
                if name.hasSuffix(".app") {
                    if let app = Self.read(path), seen.insert(app.bundleID).inserted { found.append(app) }
                } else if depth < 1, (try? FileManager.default.attributesOfItem(atPath: path))?[.type] as? FileAttributeType == .typeDirectory { scan(path, depth: depth + 1) }
            }
        }
        folders.forEach { scan($0, depth: 0) }
        for path in ["/System/Library/CoreServices/Finder.app", "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"] {
            if let app = Self.read(path), seen.insert(app.bundleID).inserted { found.append(app) }
        }
        apps = found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func read(_ path: String) -> App? {
        let contents = URL(fileURLWithPath: path).appendingPathComponent("Contents")
        guard let info = dictionary(contents.appendingPathComponent("Info.plist")), let id = info["CFBundleIdentifier"] as? String, !id.isEmpty else { return nil }
        // Background helpers have no windows to control.
        guard info["LSBackgroundOnly"] as? Bool != true, info["LSBackgroundOnly"] as? String != "1" else { return nil }
        let shown = FileManager.default.displayName(atPath: path)
        let name = shown.hasSuffix(".app") ? String(shown.dropLast(4)) : shown
        var names = [name, (path as NSString).lastPathComponent]
        func add(_ table: [String: Any]) { for key in ["CFBundleDisplayName", "CFBundleName"] { if let text = table[key] as? String { names.append(text) } } }
        add(info)
        let resources = contents.appendingPathComponent("Resources")
        // People say "Calculadora" on a Mac in English and "Calculator" on one in Spanish.
        if let table = dictionary(resources.appendingPathComponent("InfoPlist.loctable")) {
            for language in ["es", "en"] { if let names = table[language] as? [String: Any] { add(names) } }
        } else {
            for language in ["es", "en"] { if let names = dictionary(resources.appendingPathComponent("\(language).lproj/InfoPlist.strings")) { add(names) } }
        }
        return App(bundleID: id, name: name, path: path, aliases: Set(names.map(key)).subtracting([""]))
    }
    private static func dictionary(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }
}

/// The app in front, never Aster itself: with Aster's bar open, the person means the app behind it.
enum FrontApp {
    /// The workspace can go on naming the previous app for seconds after another one came to the front.
    /// The window server and the app itself know at once.
    static func current() -> AppRef? {
        let named = NSWorkspace.shared.frontmostApplication.flatMap(reference)
        guard let seen = ownerOfFirstWindow(), seen.pid != named?.pid else { return named }
        guard let named else { return seen }
        return isActive(seen) ? seen : named
    }
    /// Whether the app has the keyboard, and not only the first window behind Aster's.
    static func isInFront(_ bundleID: String) -> Bool {
        guard let app = current(), app.bundleID == bundleID else { return false }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == app.pid || isActive(app)
    }
    /// An app can be active without windows, like Finder on an empty desktop: a window in front is not enough.
    private static func isActive(_ app: AppRef) -> Bool { AXElement.application(app.pid).read("AXFrontmost").bool("AXFrontmost") == true }
    private static func ownerOfFirstWindow() -> AppRef? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for window in windows where window[kCGWindowLayer as String] as? Int == 0 {
            if let pid = window[kCGWindowOwnerPID as String] as? pid_t, let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular, let ref = reference(app) { return ref }
        }
        return nil
    }
    static func reference(_ app: NSRunningApplication) -> AppRef? {
        guard app.processIdentifier > 0, app.processIdentifier != getpid() else { return nil }
        let id = app.bundleIdentifier ?? ""
        return AppRef(bundleID: id, name: app.localizedName ?? id, pid: app.processIdentifier)
    }
}
