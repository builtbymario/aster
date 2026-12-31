import AsterKit

/// What Aster knows about a vendor before the person connects it.
public struct ProviderPreset: Sendable, Hashable, Identifiable {
    public enum Auth: Sendable, Hashable {
        case none
        /// `Authorization: Bearer KEY`.
        case bearer
        /// The same, but the server may not need a key.
        case optionalBearer
        /// The key alone in this header.
        case header(String)
        /// The registered builder deals with it (browser sign-in, an installed app).
        case custom
        public var needsKey: Bool { switch self { case .bearer, .header: true; default: false } }
        public var acceptsKey: Bool { needsKey || self == .optionalBearer }
    }
    /// Something else the vendor needs in its address, replaced as `{id}` in the URLs.
    public struct Field: Sendable, Hashable, Identifiable {
        public var id: String
        public var label: String
        public var example: String
        public var value: String
        public init(_ id: String, label: String, example: String = "", value: String = "") { self.id = id; self.label = label; self.example = example; self.value = value }
    }
    public enum ModelList: Sendable, Hashable {
        /// Which of the known response shapes comes back from this path (relative to the base) or URL.
        case get(String, ListShape)
        /// Ollama's tags, plus a detail call for each model.
        case ollama
        /// The vendor has no list: the bundled catalog, plus names the person adds.
        case catalog
        /// Only names the person adds (deployments).
        case manual
    }
    public enum ListShape: Sendable, Hashable { case openAI, anthropic, gemini, xai, mistral, cohere, fireworks, lmStudio, huggingFace, priced(perToken: Bool), cloudflare, hub }
    public enum Quota: Sendable, Hashable { case none, openRouter, deepSeek, moonshot, vercel, miniMax, openCode, hub }

    public var id: String
    public var name: String
    public var kind: ConnectionKind
    public var wire: WireStyle
    /// May contain `{field}`.
    public var baseURL: String
    public var auth: Auth
    public var keyURL: String?
    public var docsURL: String?
    public var models: ModelList
    public var quota: Quota
    public var fields: [Field]
    /// Local ports where this server usually listens.
    public var ports: [Int]
    public var environmentKeys: [String]
    /// One line for the person: what it covers, what it costs, what to know.
    public var note: String
    /// The provider's key in the bundled catalog when it is not `id`.
    public var catalog: String?
    public init(_ id: String, _ name: String, kind: ConnectionKind = .apiKey, wire: WireStyle, baseURL: String, auth: Auth = .bearer, keyURL: String? = nil, docsURL: String? = nil,
                models: ModelList = .get("/models", .openAI), quota: Quota = .none, fields: [Field] = [], ports: [Int] = [], environmentKeys: [String] = [], note: String = "", catalog: String? = nil) {
        self.id = id; self.name = name; self.kind = kind; self.wire = wire; self.baseURL = baseURL; self.auth = auth; self.keyURL = keyURL; self.docsURL = docsURL
        self.models = models; self.quota = quota; self.fields = fields; self.ports = ports; self.environmentKeys = environmentKeys; self.note = note; self.catalog = catalog
    }
}
