import AppKit
import AsterKit
import Foundation

/// Apple Mail through AppleScript, with the accounts the person already has there.
struct AppleMail: MailService {
    var scripts: any ScriptRunning = AppleScriptRunner()
    var isRunning: @Sendable () -> Bool = { !NSRunningApplication.runningApplications(withBundleIdentifier: AppleMail.bundle).isEmpty }
    static let bundle = "com.apple.mail"
    private static let app = "Mail"
    static let mostResults = 60

    private func run(_ script: String, timeout: Duration = .seconds(90)) async throws -> String { try await scripts.run(MailScript.boxHandler + script, app: Self.app, timeout: timeout) }

    func newest(limit: Int) async throws -> [MailHeader] {
        // Reading in the background must not open an app the person closed.
        guard isRunning() else { return [] }
        return Self.newestFirst(MailScript.headers(try await run(MailScript.newest(limit: limit), timeout: .seconds(50)), in: .inbox))
    }
    func search(_ text: String, in box: MailBox, days: Int, unread: Bool) async throws -> [MailHeader] {
        Self.newestFirst(MailScript.headers(try await run(MailScript.search(text, in: box, days: days, unread: unread, limit: Self.mostResults)), in: box))
    }
    func read(_ id: MailID) async throws -> MailContent {
        guard let content = MailScript.content(try await run(MailScript.read(id)), id: id) else { throw AsterError(.invalidResponse, L("Mail ha devuelto un mensaje que no se puede leer.")) }
        return content
    }
    func excerpts(_ ids: [MailID], length: Int) async throws -> [MailID: String] {
        guard !ids.isEmpty, isRunning() else { return [:] }
        let rows = AppleScript.rows(try await run(MailScript.excerpts(ids, length: length), timeout: .seconds(50)), fields: 2)
        return Dictionary(rows.compactMap { row in MailID(row[0]).map { ($0, row[1]) } }, uniquingKeysWith: { first, _ in first })
    }
    func draft(_ mail: OutgoingMail, shown: Bool) async throws { _ = try await run(MailScript.compose(try mail.checked(), finish: shown ? .show : .save)) }
    func draftReply(to id: MailID, body: String, all: Bool, attachments: [String]) async throws { _ = try await run(MailScript.reply(to: id, body: body, all: all, attachments: attachments)) }
    func send(_ mail: OutgoingMail) async throws {
        let mail = try mail.checked()
        guard !mail.to.isEmpty else { throw AsterError(.invalidInput, L("Falta el destinatario del correo.")) }
        _ = try await run(MailScript.compose(mail, finish: .send))
    }

    private static func newestFirst(_ list: [MailHeader]) -> [MailHeader] { list.sorted { ($0.date ?? .distantPast, $0.id.number) > ($1.date ?? .distantPast, $1.id.number) } }

    // MARK: New mail

    /// With Full Disk Access, the arrival of a message file. Without it, the moments when Mail is
    /// opened, brought to the front or left: macOS tells other apps nothing about new mail.
    func changes() -> AsyncStream<Void> { Permission.fullDisk.status == .granted ? Self.arrivals() : Self.activity.stream() }

    private static func arrivals() -> AsyncStream<Void> {
        let files = FileWatcher(paths: { [NSHomeDirectory() + "/Library/Mail"] }, latency: 10).changes()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task {
                for await paths in files where paths.contains(where: isMessage) { continuation.yield() }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
    static func isMessage(_ path: String) -> Bool { path.hasSuffix(".emlx") }

    private static let activity = Broadcaster<Void> { emit in
        let center = NSWorkspace.shared.notificationCenter
        let names = [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didActivateApplicationNotification, NSWorkspace.didDeactivateApplicationNotification]
        let tokens = Protected(names.map { name in
            center.addObserver(forName: name, object: nil, queue: nil) { note in
                if (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier == bundle { emit(()) }
            }
        })
        return { tokens.withLock { tokens in tokens.forEach(center.removeObserver); tokens = [] } }
    }
}
