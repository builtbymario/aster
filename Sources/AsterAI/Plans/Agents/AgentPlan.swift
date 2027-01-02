import AsterKit

/// A plan used through its vendor's own program, which signs in by itself and keeps its own tokens.
/// Aster never reads them.
struct AgentPlan: Sendable, Hashable, Identifiable {
    enum Dialect: Sendable { case codex, acp }
    enum SignIn: Sendable, Hashable {
        /// The program opens the browser; Aster waits for it.
        case browser
        /// The same, through this ACP sign-in method.
        case method(String)
        /// Arguments of the command to run in a terminal.
        case terminal([String])
    }
    var id: String
    /// The program: "Codex".
    var name: String
    /// What the person pays for: "Tu plan de ChatGPT".
    var plan: String
    var dialect = Dialect.acp
    var executables: [String]
    var arguments: [String]
    var environment: [String: String] = [:]
    var signIn: SignIn
    var installURL: String
    /// The vendor's page that allows this use.
    var policyURL: String
    var note: String
    /// The vendor's terms only cover someone at the keyboard.
    var isInteractiveOnly = false
    /// ACP method to call before the first session when the program is already signed in.
    var savedSignIn: String?
    /// Sends the end of a text after saying that the turn is over.
    var hasLateUpdates = false

    static let executableField = "executable"
    var preset: ProviderPreset {
        ProviderPreset(id, name, kind: .plan, wire: .custom, baseURL: "", auth: .custom, docsURL: installURL, models: .manual,
                       fields: [.init(Self.executableField, label: "Ruta del programa (si no está en el sitio habitual)", example: "/opt/homebrew/bin/" + (executables.first ?? id))], note: note)
    }
}
