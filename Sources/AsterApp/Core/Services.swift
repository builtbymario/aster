import AsterKit
import Foundation

/// Everything the interface talks to, as protocols.
struct Services {
    var store: any WorkspaceStore
    var router: any ModelRouting
    var policy: any PolicyGate
    var agent: any AgentRunning
    var audit: any AuditLog
    var secrets: any SecretStore
    var models: any ModelDirectory
    var missions: any MissionControlling
    var agenda: any AgendaProviding
    var files: any FileShelf
    var skills: any SkillListing
    /// nil hides the microphone.
    var dictation: (any Dictating)?
    /// The sentence shown for a tool call read from history.
    var describe: @Sendable (ToolCall) -> String
}
