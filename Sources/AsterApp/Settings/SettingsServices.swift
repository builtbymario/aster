import AsterAgent
import AsterAI
import AsterFlow
import AsterKit
import AsterMac
import AsterPolicy
import AsterPulse
import AsterStore
import Foundation

// What Settings, Lumi's section, Estela's bar and the welcome need from the modules below. Shaped
// like the real types, so that most of `AppCore.live()` is passing them on; `Preview/DemoServices.swift`
// answers with sample data.

// MARK: Lumi

/// `Lumi`, plus what it says about a sentence. The responsibilities themselves are read and written
/// through `WorkspaceStore`, whose changes Lumi follows.
nonisolated protocol LumiControlling: Sendable {
    func status() async -> LumiStatus
    func events() async -> AsyncStream<LumiEvent>
    func currentPreferences() async throws -> LumiPreferences
    func update(_ preferences: LumiPreferences) async throws
    func pause(until: Date?) async throws
    func resume() async throws
    /// Here, or in the company's Hub when it is the one that looks after it.
    func run(_ responsibility: UUID) async throws
    /// Turns one sentence into a responsibility for the person to review. Saves nothing.
    func draft(from sentence: String) async throws -> Responsibility
    /// Ready-made responsibilities that fit what the person already uses.
    func suggestions() async -> [Responsibility]
}

// MARK: Connections and plans

/// Something already installed or running on this Mac that Aster can use.
nonisolated struct FoundProvider: Identifiable, Hashable, Sendable {
    enum Way: Hashable, Sendable {
        /// A server that answers now; it connects as it is.
        case ready(Connection)
        /// The app of a plan the person may already have.
        case plan(PlanEntry)
    }
    var id: String
    var name: String
    var detail: String
    var way: Way
}
nonisolated protocol ConnectionManaging: Sendable {
    func discover() async -> [FoundProvider]
    /// Tries the connection without saving it and returns how many models it offers.
    func check(_ connection: Connection, key: String?) async throws -> Int
    func add(_ connection: Connection, key: String?) async throws
    func remove(_ id: String) async throws
    /// Every plan people ask about, with what is missing for each. The ones a vendor forbids say why.
    func plans() async -> [PlanEntry]
    /// Signs in through the vendor's own page or app; returns when it is connected.
    func signIn(plan: String) async throws
    /// Lets Lumi spend this plan with nobody in front. Off until the person says so.
    func setBackground(_ isAllowed: Bool, connection id: String) async throws
    /// The model the person fixed for each automatic choice; a missing one lets Aster choose.
    func tiers() async -> [ModelTier: ModelRef]
    func choose(_ ref: ModelRef?, for tier: ModelTier) async throws
    func settings() async -> ModelRouter.Settings
    func save(_ settings: ModelRouter.Settings) async throws
    func spentThisMonth() async throws -> Double
}

// MARK: Estela

/// The same as `FlowEngine`, which needs no adapter.
nonisolated protocol EstelaRunning: Sendable {
    /// Letting go of the stream stops the run.
    func run(_ command: String, caller: ActionState) -> AsyncStream<FlowEvent>
    func hear(partial text: String) async
    func hear(final text: String) async -> AsyncStream<FlowEvent>
    func stopHearing() async
    /// Every event of every run, also those a chat starts.
    func events() -> AsyncStream<FlowEvent>
    func answer(_ answer: FlowAnswer)
    func resume()
    func stop()
    /// Keeps the last task that worked, to repeat it with the same words.
    func saveLastTask() async throws -> Recipe
}
extension FlowEngine: EstelaRunning {}

nonisolated struct EstelaPreferences: Codable, Hashable, Sendable {
    var enabled = true
    /// Asks before every step that changes something.
    var asksFirst = false
    /// nil: every app except the blocked ones.
    var onlyApps: [AppRef]?
    var blockedApps: [AppRef] = []
    var learns = true
}
nonisolated protocol EstelaConfiguring: Sendable {
    func preferences() async -> EstelaPreferences
    func save(_ preferences: EstelaPreferences) async throws
    /// Installed apps, for the list of allowed ones.
    func apps() async -> [AppRef]
    var recipes: any RecipeStore { get }
}

// MARK: Permissions of macOS

typealias AccessState = Permission.Status
nonisolated enum AccessKind: String, CaseIterable, Identifiable, Hashable, Sendable {
    case accessibility, screenRecording, microphone, speech, calendar, reminders, contacts, mail, notifications
    var id: String { rawValue }
}
nonisolated protocol SystemAccess: Sendable {
    func state(_ kind: AccessKind) async -> AccessState
    /// Shows macOS's own question, or opens System Settings when it no longer asks.
    func request(_ kind: AccessKind) async -> AccessState
}

// MARK: The Mac

nonisolated enum GlobalShortcut: String, CaseIterable, Identifiable, Sendable { case estela, newChat; var id: String { rawValue } }
nonisolated protocol SystemIntegration: Sendable {
    func opensAtLogin() async -> Bool
    func setOpensAtLogin(_ on: Bool) async throws
    func shortcut(_ use: GlobalShortcut) async -> HotKey?
    /// Throws when macOS or another app already has it.
    func setShortcut(_ key: HotKey?, for use: GlobalShortcut) async throws
}

// MARK: Voice

nonisolated struct VoicePreferences: Codable, Hashable, Sendable {
    /// nil follows the language of Aster.
    var language: String?
    var voice: String?
    var pushToTalk = true
    var speakReplies = false
}
nonisolated struct VoiceChoice: Identifiable, Hashable, Sendable { var id: String; var name: String; var detail = "" }
nonisolated protocol VoiceControlling: Sendable {
    func preferences() async -> VoicePreferences
    func save(_ preferences: VoicePreferences) async throws
    /// Languages recognised here; `detail` says whether it works without a connection.
    func languages() async -> [VoiceChoice]
    func voices(language: String?) async -> [VoiceChoice]
    func speakSample(voice: String?) async
    /// `Dictation.start` in the chosen language. `holding` lasts until `finish`; otherwise a pause ends it.
    func listen(holding: Bool) -> AsyncThrowingStream<DictationUpdate, any Error>
    func finish()
    func cancel()
}

// MARK: Privacy

nonisolated struct PrivacyPreferences: Codable, Hashable, Sendable {
    /// Keys, passwords and card numbers.
    var hideSecrets = true
    /// Names of accounts, mail addresses, phones…
    var hidePersonalData = false
    /// nil keeps everything.
    var retentionDays: Int?
}
/// A folder the person opened to Aster.
nonisolated struct FolderGrant: Identifiable, Hashable, Sendable { var id = UUID(); var url: URL; var writable = false; var missing = false }
nonisolated protocol PrivacyManaging: Sendable {
    func preferences() async -> PrivacyPreferences
    func save(_ preferences: PrivacyPreferences) async throws
    func folders() async -> [FolderGrant]
    func addFolder(_ url: URL, writable: Bool) async throws
    func removeFolder(_ id: UUID) async throws
    /// What the person decided with «Permitir siempre», newest first.
    func rules() async -> [SavedRule]
    func revoke(_ id: SavedRule.ID) async throws
    func export(to url: URL) async throws
    func deleteEverything() async throws
}

// MARK: Connectors

nonisolated struct ConnectorTool: Identifiable, Hashable, Sendable {
    var name: String, summary: String, effect: ToolEffect
    /// What it said when the person accepted it, if it says something else now.
    var previous: String?
    var id: String { name }
}
nonisolated struct ConnectorInfo: Identifiable, Hashable, Sendable {
    enum Status: Hashable, Sendable { case ready, needsSignIn, failed(String) }
    var server: MCPServer
    var status = Status.ready
    /// The accepted ones, on or off.
    var tools: [ConnectorTool] = []
    /// New or changed: they do nothing until the person has seen them.
    var toReview: [ConnectorTool] = []
    var id: UUID { server.id }
}
nonisolated struct ConnectorOffer: Identifiable, Hashable, Sendable {
    enum Need: Hashable, Sendable {
        /// Nothing: the browser opens to sign in.
        case browser
        /// A personal token made in the service.
        case token
        /// The identifier and the secret of an application made in the service.
        case clientID
    }
    var id: String
    var name: String
    var summary: String
    var address: URL
    var needs = Need.browser
    /// What to prepare before connecting.
    var note: String?
    /// The vendor's page that explains it.
    var documentation: URL?
}
nonisolated protocol ConnectorManaging: Sendable {
    func connectors() async -> [ConnectorInfo]
    func catalogue() async -> [ConnectorOffer]
    /// Adds it and signs in. `secret` is the token or the application's secret; `clientID`, the application's identifier.
    func connect(_ offer: ConnectorOffer, secret: String?, clientID: String?) async throws
    /// The person has seen these tools as they are now.
    func approve(_ id: UUID, tools: Set<String>) async throws
    /// Inserts or replaces it, and connects again.
    func save(_ server: MCPServer) async throws
    /// Reads the `mcpServers` object other apps use and returns how many it added. Its secrets go to the keychain.
    func add(json: String) async throws -> Int
    func signIn(_ id: UUID) async throws
    func remove(_ id: UUID) async throws
}

/// The search of the models that have none of their own.
nonisolated protocol WebSearching: Sendable {
    /// nil while none is chosen.
    func service() async -> WebSearchService?
    /// `key` nil keeps the saved one.
    func save(_ service: WebSearchService?, key: String?) async throws
}

// MARK: iPhone

nonisolated struct PairedPhone: Identifiable, Hashable, Sendable { var id: String; var name: String; var lastSeen: Date? }
nonisolated struct PairingInvitation: Hashable, Sendable { var link: String; var expires: Date }
nonisolated protocol PhonePairing: Sendable {
    /// The address both devices meet at; it only sees encrypted data. nil until there is one.
    func relay() async -> String?
    func setRelay(_ address: String) async throws
    func phones() async -> [PairedPhone]
    /// A new single-use code; the previous one stops working.
    func invite() async throws -> PairingInvitation
    /// Ends when a phone joins.
    func waitForPhone() async throws -> PairedPhone
    func remove(_ id: String) async throws
}

// MARK: Company

nonisolated struct CompanyState: Hashable, Sendable {
    /// Only what the company decided, without the person's own limits: it is what Settings shows locked.
    var policy: ManagedPolicy
    /// nil when it is managed only by the settings installed on this Mac (MDM).
    var hub: URL?
    var person = ""
    var team = ""
    var checked: Date?
}
nonisolated protocol CompanyManaging: Sendable {
    /// nil when no company manages this Mac.
    func state() async -> CompanyState?
    func enroll(hub: URL, code: String) async throws
    /// Opens the company's sign-in page and returns when it ends.
    func signIn(hub: URL) async throws
    func refresh() async throws
    func leave() async throws
}

// MARK: Audit

/// `AuditDatabase`, which needs no adapter.
nonisolated protocol AuditReading: Sendable {
    /// Newest first; `before` is the sequence of the last entry of the previous page.
    func entries(_ filter: AuditFilter, limit: Int, before: Int?) async throws -> [AuditEntry]
    func verify() async throws -> AuditVerification
    @discardableResult func export(_ format: AuditExportFormat, to url: URL, filter: AuditFilter) async throws -> Int
}
extension AuditDatabase: AuditReading {}
