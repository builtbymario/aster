import Foundation

/// What a company allows. Comes from MDM (managed preferences) or from Aster Hub; the strictest
/// value of each field wins and the person cannot loosen it. A nil field sets no limit.
public struct ManagedPolicy: Sendable, Codable, Hashable {
    public var organization: String?
    /// Connection vendor ids ("anthropic", "openai", "ollama", "hub"…).
    public var allowedProviders: [String]?
    /// Patterns over "provider/model" with `*`.
    public var allowedModels: [String]?
    public var blockedModels: [String]?
    public var allowPersonalKeys: Bool?
    public var allowPlans: Bool?
    /// Require models that run on this Mac or on the Hub.
    public var localOnly: Bool?
    public var allowMacControl: Bool?
    /// Bundle ids Flow may or may not operate.
    public var allowedApps: [String]?
    public var blockedApps: [String]?
    public var allowedWebHosts: [String]?
    public var blockedWebHosts: [String]?
    public var allowMCPServers: Bool?
    public var allowedMCPServers: [String]?
    public var allowLumi: Bool?
    public var maximumAutonomy: Autonomy?
    /// Every tool that changes something outside Aster asks, with no "always allow".
    public var alwaysAskForWrites: Bool?
    /// Hide personal data and secrets before anything is sent to a cloud model.
    public var redactPersonalData: Bool?
    public var monthlyBudgetUSD: Double?
    public var retentionDays: Int?
    public var allowRemote: Bool?
    public var hubURL: String?
    public init() {}
}

/// What the person decided for one kind of action. A company's policy can only make it stricter.
public enum ActionRule: String, Sendable, Codable, Hashable, CaseIterable {
    case allow
    /// Only when the person asked for that action in this conversation; otherwise ask.
    case allowWhenRequested
    case ask
    /// Aster never does it: it hands the step to the person.
    case handOff
}
