import AsterKit
import Foundation

/// Asks another app for something with AppleScript.
protocol ScriptRunning: Sendable {
    /// `app` is only for the messages the person reads.
    func run(_ source: String, app: String, timeout: Duration) async throws -> String
}

/// Runs scripts in `osascript`, never inside Aster: a slow app cannot freeze the interface, and a
/// script can be stopped by ending its process. macOS still attributes it to Aster, so the person
/// gives the permission once, to Aster.
///
/// The script travels through standard input. In the arguments, any user of the Mac could read it.
struct AppleScriptRunner: ScriptRunning {
    func run(_ source: String, app: String, timeout: Duration = .seconds(90)) async throws -> String {
        let command = ProcessRequest(executable: "/usr/bin/osascript", arguments: ["-"], input: Data((AppleScript.prelude + source).utf8), timeout: timeout, outputLimit: 4_000_000)
        let result = try await ProcessRunner.run(command)
        if result.timedOut { throw AsterError(.timeout, LF("%@ no ha respondido a tiempo. Ábrela y vuelve a intentarlo.", app)) }
        guard result.status == 0 else { throw AppleScript.error(result.errorText, app: app) }
        return result.text.hasSuffix("\n") ? String(result.text.dropLast()) : result.text
    }
}
