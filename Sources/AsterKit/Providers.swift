import Foundation

/// A model at a connection: "anthropic/claude-opus-5-6", "ollama/qwen3:8b".
public struct ModelRef: Sendable, Codable, Hashable, CustomStringConvertible {
    /// The connection's id, not the vendor's: a company can have two OpenAI connections.
    public var provider: String
    public var model: String
    public init(provider: String, model: String) { self.provider = provider; self.model = model }
    public init?(_ text: String) {
        guard let slash = text.firstIndex(of: "/"), slash != text.startIndex, text.index(after: slash) != text.endIndex else { return nil }
        self.init(provider: String(text[..<slash]), model: String(text[text.index(after: slash)...]))
    }
    public var description: String { provider + "/" + model }
}

public struct ModelPricing: Sendable, Codable, Hashable {
    /// US dollars per million tokens.
    public var input: Double
    public var output: Double
    public var cachedInput: Double?
    public var cacheWrite: Double?
    public init(input: Double, output: Double, cachedInput: Double? = nil, cacheWrite: Double? = nil) {
        self.input = input; self.output = output; self.cachedInput = cachedInput; self.cacheWrite = cacheWrite
    }
}

public struct ModelCapabilities: OptionSet, Sendable, Codable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let tools = Self(rawValue: 1 << 0)
    public static let vision = Self(rawValue: 1 << 1)
    public static let reasoning = Self(rawValue: 1 << 2)
    public static let webSearch = Self(rawValue: 1 << 3)
    public static let structuredOutput = Self(rawValue: 1 << 4)
    public static let files = Self(rawValue: 1 << 5)
    public static let audio = Self(rawValue: 1 << 6)
}

public struct ModelInfo: Sendable, Codable, Hashable, Identifiable {
    public var ref: ModelRef
    public var name: String
    public var contextWindow: Int?
    public var maxOutput: Int?
    public var capabilities: ModelCapabilities
    /// nil when unknown or when it is covered by a plan.
    public var pricing: ModelPricing?
    public var released: Date?
    /// Effort levels the model accepts; empty when it has no such control or it is unknown.
    public var efforts: [Effort]
    public var id: String { ref.description }
    public init(ref: ModelRef, name: String, contextWindow: Int? = nil, maxOutput: Int? = nil, capabilities: ModelCapabilities = [],
                pricing: ModelPricing? = nil, released: Date? = nil, efforts: [Effort] = []) {
        self.ref = ref; self.name = name; self.contextWindow = contextWindow; self.maxOutput = maxOutput
        self.capabilities = capabilities; self.pricing = pricing; self.released = released; self.efforts = efforts
    }
}

public struct TokenUsage: Sendable, Codable, Hashable {
    /// All input tokens, cached ones included.
    public var input: Int
    public var output: Int
    public var cachedInput: Int
    public var cacheWrite: Int
    public init(input: Int = 0, output: Int = 0, cachedInput: Int = 0, cacheWrite: Int = 0) {
        self.input = input; self.output = output; self.cachedInput = cachedInput; self.cacheWrite = cacheWrite
    }
    public static func + (a: Self, b: Self) -> Self {
        .init(input: a.input + b.input, output: a.output + b.output, cachedInput: a.cachedInput + b.cachedInput, cacheWrite: a.cacheWrite + b.cacheWrite)
    }
    public func cost(_ p: ModelPricing) -> Double {
        let fresh = Double(max(0, input - cachedInput - cacheWrite)) * p.input
        let cached = Double(cachedInput) * (p.cachedInput ?? p.input)
        let written = Double(cacheWrite) * (p.cacheWrite ?? p.input)
        let generated = Double(output) * p.output
        return (fresh + cached + written + generated) / 1_000_000
    }
}

/// What is left of a plan or a rate limit, as the provider itself reports it.
public struct QuotaWindow: Sendable, Codable, Hashable {
    /// "5 h", "Semana", "Peticiones/min"…
    public var label: String
    /// 0…1.
    public var used: Double
    public var resets: Date?
    public init(label: String, used: Double, resets: Date? = nil) { self.label = label; self.used = used; self.resets = resets }
}

public struct QuotaSnapshot: Sendable, Codable, Hashable {
    public var provider: String
    public var plan: String?
    public var windows: [QuotaWindow]
    /// Prepaid balance in US dollars, when the provider exposes it.
    public var balance: Double?
    public var date: Date
    public init(provider: String, plan: String? = nil, windows: [QuotaWindow] = [], balance: Double? = nil, date: Date = Date()) {
        self.provider = provider; self.plan = plan; self.windows = windows; self.balance = balance; self.date = date
    }
}

/// How the user pays for a connection.
public enum ConnectionKind: String, Sendable, Codable, Hashable {
    /// Pay-as-you-go API key.
    case apiKey
    /// A plan the user already has, through the vendor's official app or sign-in.
    case plan
    /// A server on this Mac or the local network.
    case local
    /// Apple's on-device model.
    case onDevice
    /// The company's Aster Hub.
    case hub
}

public protocol ModelProvider: Sendable {
    /// The connection id used in `ModelRef.provider`.
    var id: String { get }
    var kind: ConnectionKind { get }
    /// Every model this connection can use right now, asked live.
    func models() async throws -> [ModelInfo]
    /// Streams one model response. Cancelling the consuming task cancels the request.
    /// The stream ends with `.finished` or throws `AsterError`.
    func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, Error>
    /// The remaining plan or balance, when the provider exposes it.
    func quota() async throws -> QuotaSnapshot?
    /// Why this connection must not do this kind of work, for the person: some plans only cover
    /// interactive use. nil when it may. The router asks before every request.
    func refusal(for context: UsageContext) -> String?
}
extension ModelProvider {
    public func quota() async throws -> QuotaSnapshot? { nil }
    public func refusal(for context: UsageContext) -> String? { nil }
}

/// Picks a connection for each request, retries and falls back, records usage and enforces budgets.
/// The agent, the companion and the Mac control engine talk to models only through this.
public protocol ModelRouting: Sendable {
    func stream(_ request: ModelRequest, using route: ModelRoute, context: UsageContext) -> AsyncThrowingStream<ModelEvent, Error>
    func info(for ref: ModelRef) async -> ModelInfo?
    /// The model a route resolves to now.
    func resolve(_ route: ModelRoute) async throws -> ModelRef
    /// What kind of connection serves a model. nil when unknown, which is treated as a cloud one.
    func kind(of ref: ModelRef) async -> ConnectionKind?
}
extension ModelRouting {
    public func kind(of ref: ModelRef) async -> ConnectionKind? { nil }
}

/// Which model to use: an exact one, or the best available for a kind of work.
public enum ModelRoute: Sendable, Codable, Hashable {
    case exact(ModelRef)
    case automatic(ModelTier)
}

public enum ModelTier: String, Sendable, Codable, Hashable, CaseIterable {
    /// Lowest latency: Mac control, triage, titles.
    case fast
    /// Everyday chat.
    case balanced
    /// Missions, planning, review.
    case deep
    /// Never leaves this Mac.
    case onDevice
}

public struct UsageContext: Sendable, Codable, Hashable {
    /// "chat", "mission", "lumi", "flow", "system".
    public var feature: String
    public var conversation: UUID?
    public var project: UUID?
    public init(feature: String, conversation: UUID? = nil, project: UUID? = nil) { self.feature = feature; self.conversation = conversation; self.project = project }
}
