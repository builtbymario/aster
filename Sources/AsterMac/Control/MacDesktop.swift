import AppKit
import AsterFlow
import AsterKit
import Foundation
import os

/// The Mac as Estela sees and touches it: controls through Accessibility, events only for what that
/// cannot reach, and pictures only on request.
public final class MacDesktop: DesktopDriver {
    private let hub: EventHub
    private let reader: AXReader
    private let index: AppIndex
    private let capture = ScreenCapture()
    private let watch: Watch

    public init() {
        let hub = EventHub(), reader = AXReader(hub: hub)
        self.hub = hub; self.reader = reader; index = AppIndex()
        let watch = Watch(hub: hub, reader: reader)
        self.watch = watch
        hub.onChange { [weak watch] in watch?.update() }
    }

    // MARK: Seeing

    public func frontmost() async -> AppRef? { FrontApp.current() }
    public func apps() async -> [AppRef] { await index.references() }
    public func events() -> AsyncStream<DesktopEvent> { hub.stream() }

    public func snapshot(of app: AppRef?, options: SnapshotOptions) async throws -> UISnapshot {
        try await reader.snapshot(of: try resolve(app), options: options)
    }

    public func screenshot(maximumSide: Int) async throws -> Blob {
        guard let app = FrontApp.current() else { throw AsterFailure.noApp }
        return try ScreenCapture.encode(try await capture.frontWindow(of: app.pid, maximumSide: maximumSide).image)
    }

    public func recognizeText() async throws -> [UINode] {
        guard let app = FrontApp.current() else { throw AsterFailure.noApp }
        let picture = try await capture.frontWindow(of: app.pid, maximumSide: 2560)
        return await reader.remember(pictures: try await ScreenText.lines(in: picture))
    }

    /// Where the control is now, for the overlay. Use `ScreenGeometry` to place a window there.
    public func frame(of node: NodeID) async -> UIRect? { await reader.frame(of: node) }

    /// Turns off what Aster switched on in other apps. Call it before quitting.
    public func shutdown() async { await reader.releaseAll() }

    /// Areas of the front window whose pixels change, for apps without accessibility. It keeps the
    /// screen capture on while somebody listens: use it for one task, never at rest.
    public func screenChanges(framesPerSecond: Double = 4) -> AsyncThrowingStream<[UIRect], any Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(8)) { continuation in
            let task = Task {
                do {
                    guard let app = FrontApp.current() else { throw AsterFailure.noApp }
                    let stop = try await ScreenChanges.start(pid: app.pid, framesPerSecond: framesPerSecond) { rects, _ in if !rects.isEmpty { continuation.yield(rects) } }
                    // Waits until the listener leaves.
                    while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
                    await stop()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func resolve(_ app: AppRef?) throws -> AppRef {
        guard let app else {
            guard let front = FrontApp.current() else { throw AsterFailure.noApp }
            return front
        }
        if app.pid > 0 { return app }
        guard let running = NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).first.flatMap(FrontApp.reference) else { throw AsterFailure.appMissing(app.name) }
        return running
    }

    // MARK: Acting

    public func perform(_ action: DriverAction) async throws {
        try Task.checkCancellation()
        switch action {
        case .openApp(let name): try await open(app: name)
        case .openURL(let text): try await open(url: text)
        case .openFile(let path): try await open(file: path)
        case .press(let id): try await finish(await reader.press(id), id: id)
        case .showMenu(let id): try await finish(await reader.showMenu(id), id: id)
        case .focus(let id): try await finish(await reader.focus(id), id: id)
        case .setValue(let id, let text): try await finish(await reader.setValue(id, text), id: id)
        case .menu(let path): try await reader.menu(path, in: try resolve(nil))
        case .type(let text): if try await reader.insert(text, in: try resolve(nil)) == .type { try await poster().type(text) }
        case .key(let chord): try await press(chord)
        case .scroll(let id, let direction, let pages): try await finish(await reader.scroll(id, direction, pages: pages, in: try resolve(nil)), id: id)
        case .click(let point, let count, let secondary): try await click(point, count: count, secondary: secondary)
        case .drag(let from, let to): try await avoidOwnWindows(from); try await avoidOwnWindows(to); try await poster().drag(from: from, to: to)
        case .closeWindow: if try await !reader.closeWindow(of: try resolve(nil)) { try await press(KeyChord("w", .command)) }
        case .quitApp(let name): try await quit(name)
        }
    }

    private func finish(_ leftover: AXReader.Leftover, id: NodeID?) async throws {
        switch leftover {
        case .done: return
        case .click(let point, let secondary): try await click(point, count: 1, secondary: secondary)
        case .wheel(let point, let dx, let dy): try await avoidOwnWindows(point); try await poster().scroll(at: point, dx: dx, dy: dy)
        case .type(let text):
            // The old contents are selected: typing replaces them and an empty text deletes them.
            if text.isEmpty { try await press(KeyChord("delete")) } else { try await poster().type(text) }
            if let id, await !reader.confirms(id, holds: text, within: .milliseconds(600)) { throw AsterError(.unsupported, L("El campo no aceptó el texto. Escríbelo tú.")) }
        }
    }

    private func press(_ chord: KeyChord) async throws {
        guard let stroke = await KeyMap.current().stroke(for: chord) else { throw AsterError(.invalidInput, LF("No hay ninguna tecla «%@» en este teclado.", chord.key)) }
        try poster().press(stroke)
    }
    private func click(_ point: UIPoint, count: Int, secondary: Bool) async throws {
        try await avoidOwnWindows(point)
        try poster().click(point, count: count, secondary: secondary)
    }

    /// Events stop as soon as the person touches the mouse or the keyboard after this moment.
    private func poster() throws -> EventPoster {
        guard CGPreflightPostEventAccess() else { throw AsterFailure.noAccess }
        let start = ProcessInfo.processInfo.systemUptime, watch = watch
        return EventPoster { watch.lastAct < start }
    }

    /// A click meant for the app must not land on Aster's bar in front of it.
    private func avoidOwnWindows(_ point: UIPoint) async throws {
        let covers = await MainActor.run {
            let screens = ScreenGeometry.current()
            return (NSApp?.windows ?? []).contains { $0.isVisible && !$0.ignoresMouseEvents && screens.screen($0.frame).contains(point) }
        }
        if covers { throw AsterError(.unsupported, L("La barra de Aster tapa ese punto. Muévela y repite la orden.")) }
    }

    // MARK: Apps and documents

    private func open(app name: String) async throws {
        let running = AppIndex.running(), key = AppIndex.key(name)
        let installed = await index.find(name)
        if let app = running.first(where: { $0.bundleID.caseInsensitiveCompare(name) == .orderedSame || $0.bundleID == installed?.bundleID || AppIndex.key($0.name) == key }) {
            if FrontApp.current()?.pid == app.pid, try await reader.bringForward(app) { return }
            // Already open: no need for the launch service.
            if try await reader.bringForward(app), await FrontWait.wait(for: app.bundleID, limit: .milliseconds(400)) { return }
        }
        let path = installed?.path ?? running.first { AppIndex.key($0.name) == key }.flatMap { NSRunningApplication(processIdentifier: $0.pid)?.bundleURL?.path }
        guard let path else { throw AsterFailure.appMissing(name) }
        let id = try await launch(URL(fileURLWithPath: path))
        guard await FrontWait.wait(for: id, limit: .seconds(10)) else { throw AsterFailure.hung(installed?.name ?? name) }
        await reader.follow(FrontApp.current())
    }
    private func launch(_ url: URL) async throws -> String {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true; configuration.addsToRecentItems = false
        return try await withCheckedThrowingContinuation { continuation in
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { app, error in
                if let id = app?.bundleIdentifier { continuation.resume(returning: id) } else {
                    continuation.resume(throwing: AsterError(.notFound, error?.localizedDescription ?? L("No se pudo abrir la app.")))
                }
            }
        }
    }

    private func open(url text: String) async throws {
        guard let url = Self.webAddress(text) else { throw AsterError(.invalidInput, LF("«%@» no es una dirección que pueda abrir.", text)) }
        try await open(url)
    }
    /// Adds https when it is missing. Addresses that point to files or run code are not for this action.
    static func webAddress(_ text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        let hasScheme = text.range(of: "^[a-zA-Z][a-zA-Z0-9+.-]*:(?![0-9]+(/|$))", options: .regularExpression) != nil
        guard let url = URL(string: hasScheme ? text : "https://" + text), let scheme = url.scheme?.lowercased() else { return nil }
        if ["file", "javascript", "data", "vbscript", "applescript", "blob"].contains(scheme) { return nil }
        if ["http", "https"].contains(scheme) { guard let host = url.host(), !host.isEmpty, hasScheme || host.contains(".") || host == "localhost" else { return nil } }
        return url
    }

    private func open(file path: String) async throws {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path) else { throw AsterError(.notFound, LF("No encuentro el archivo «%@».", url.lastPathComponent)) }
        guard !Self.runsCode(url) else { throw AsterError(.denied, LF("«%@» es un programa. Ábrelo tú si confías en él.", url.lastPathComponent)) }
        try await open(url)
    }
    /// Opening these runs or installs something instead of showing a document. Links are followed first.
    static func runsCode(_ url: URL) -> Bool {
        let real = url.resolvingSymlinksInPath()
        if ["app", "command", "tool", "terminal", "pkg", "mpkg", "workflow", "action", "scptd", "scpt", "applescript", "jar", "inetloc", "fileloc", "webloc", "shortcut", "prefpane", "mobileconfig"].contains(real.pathExtension.lowercased()) { return true }
        var isFolder: ObjCBool = false
        FileManager.default.fileExists(atPath: real.path, isDirectory: &isFolder)
        // Without an extension, an executable file opens in Terminal and runs.
        return !isFolder.boolValue && real.pathExtension.isEmpty && FileManager.default.isExecutableFile(atPath: real.path)
    }
    private func open(_ url: URL) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let id: String? = try await withCheckedThrowingContinuation { continuation in
            NSWorkspace.shared.open(url, configuration: configuration) { app, error in
                if let error { continuation.resume(throwing: AsterError(.notFound, error.localizedDescription)) } else { continuation.resume(returning: app?.bundleIdentifier) }
            }
        }
        if let id { _ = await FrontWait.wait(for: id, limit: .seconds(5)) }
        await reader.follow(FrontApp.current())
    }

    /// Asks the app to quit, so it can offer to save. It may stay open with that question.
    private func quit(_ name: String) async throws {
        let key = AppIndex.key(name), installed = await index.find(name)
        guard let app = NSWorkspace.shared.runningApplications.first(where: { app in
            app.activationPolicy == .regular && app.processIdentifier != getpid()
                && (app.bundleIdentifier == name || app.bundleIdentifier == installed?.bundleID || AppIndex.key(app.localizedName ?? "") == key)
        }) else { throw AsterError(.notFound, LF("%@ no está abierta.", name)) }
        guard app.terminate() else { throw AsterFailure.hung(app.localizedName ?? name) }
    }
}

/// Waits for an app to come to the front.
private enum FrontWait {
    static func wait(for bundleID: String, limit: Duration) async -> Bool {
        let shot = OneShot<Bool>(), center = NSWorkspace.shared.notificationCenter
        let token = Token(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: nil) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.bundleIdentifier == bundleID { shot.resolve(true) }
        })
        defer { center.removeObserver(token.raw) }
        // The notification can come late or not at all while the Mac is busy opening an app.
        let looking = Task {
            while !Task.isCancelled {
                if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleID { return shot.resolve(true) }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        defer { looking.cancel() }
        return await shot.wait(limit, else: false)
    }
}
/// An observer token: an opaque object that is only given back to its notification center.
private struct Token: @unchecked Sendable { let raw: any NSObjectProtocol; init(_ raw: any NSObjectProtocol) { self.raw = raw } }

/// What is on only while somebody listens to `events()`: app changes, the person's hands and the
/// front app's notifications.
private final class Watch: Sendable {
    private struct State { var tokens: [Token] = []; var person: PersonWatch? }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let hub: EventHub
    private let reader: AXReader
    init(hub: EventHub, reader: AXReader) { self.hub = hub; self.reader = reader }

    /// When the person last used the mouse or the keyboard, in system uptime; long ago when nobody listens.
    var lastAct: Double { state.withLock { $0.person }?.lastAct ?? -.infinity }

    /// Brings what runs in line with whether somebody listens.
    func update() {
        let hub = hub, reader = reader
        let isStarting = state.withLock { state -> Bool in
            if hub.isActive, state.tokens.isEmpty {
                let center = NSWorkspace.shared.notificationCenter
                state.tokens = [Token(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: nil) { note in
                    guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, let ref = FrontApp.reference(app) else { return }
                    hub.send(.appActivated(ref))
                    Task { await reader.follow(ref) }
                })]
                return true
            } else if !hub.isActive, !state.tokens.isEmpty {
                state.tokens.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0.raw) }
                state = State()
            }
            return false
        }
        Task { await reader.follow(FrontApp.current()) }
        guard isStarting else { return }
        // Asking the system for the tap may take a while: the other events do not wait for it.
        DispatchQueue.global(qos: .userInitiated).async { [state] in
            let person = PersonWatch { hub.send(.personActed) }
            state.withLock { if !$0.tokens.isEmpty { $0.person = person } }
        }
    }
}
