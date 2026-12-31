import AsterAgent
import AsterKit
import Foundation

/// The tools that act on this Mac and its apps. The engine asks for permission; these only do what they say.
public struct MacTools: ToolProviding {
    private let list: [any AgentTool]

    /// `events` is shared with the signals, so changes and reads use the same store.
    /// `protected`: folders with Aster's own data, closed to terminal commands.
    public init(files: FileAccess, events: EventStore, protected: [URL]) {
        let scripts = AppleScriptRunner()
        list = CalendarTools(service: events).tools + ReminderTools(service: events).tools + MailTools(service: AppleMail(scripts: scripts), files: files).tools
            + PeopleTools(contacts: ContactBook(), notes: AppleNotes(scripts: scripts)).tools + DesktopTools(files: files).tools + DocumentTools(files: files).tools
            + TerminalTool(files: files, protected: protected).tools
    }
    public func tools() async -> [any AgentTool] { list }
}
