import AsterKit
import Foundation

/// Answers go to standard output and everything else to standard error, so `aster run … > file` keeps only the answer.
enum Terminal {
    static var isInteractive: Bool { isatty(STDIN_FILENO) == 1 }

    static func line(_ text: String) { write(text + "\n") }
    static func write(_ text: String) { FileHandle.standardOutput.write(Data(text.utf8)) }
    static func note(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }
    static func complain(_ text: String) { note(LF("Error: %@", text)) }

    /// Text from others may carry escape codes that rewrite the screen and hide what is being approved.
    static func plain(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { $0 == "\n" || $0 == "\t" || $0.properties.generalCategory != .control && $0.properties.generalCategory != .format }))
    }
}

/// Asks on the terminal. When nobody is there to answer, the answer is no.
struct TerminalApprovals: ApprovalCenter {
    /// Tools the person already approved when starting the command.
    let granted: Set<String>

    func ask(_ request: ApprovalRequest) async -> ApprovalDecision {
        if granted.contains(request.tool), request.effect != .irreversible { return .allowOnce }
        Terminal.note("\n" + Terminal.plain(request.title) + "\n" + Terminal.plain(request.detail) + "\n" + request.reason)
        guard Terminal.isInteractive else {
            Terminal.note(L("No se hace: no hay nadie para aprobarlo."))
            return .deny
        }
        Terminal.note(L("¿Lo hago? Escribe «sí» para continuar."))
        let answer = readLine()?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        return ["s", "si", "sí", "y", "yes"].contains(answer) ? .allowOnce : .deny
    }
}
