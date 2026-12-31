import AsterKit
import Foundation

/// The providers the person has connected. Keys go to the `SecretStore`; the rest, to the workspace.
public actor ConnectionStore {
    /// What a connection answered when it was tried.
    public struct Check: Sendable, Hashable {
        public var models: Int
        public var quota: QuotaSnapshot?
    }
    /// A model server found running on this Mac.
    public struct LocalServer: Sendable, Hashable, Identifiable {
        public var connection: Connection
        public var models: Int
        public var id: String { connection.id }
    }
    /// A key the person already has in their environment. Says where, never the value.
    public struct EnvironmentKey: Sendable, Hashable, Identifiable {
        public var preset: String
        public var variable: String
        public var id: String { variable }
    }

    public nonisolated let factory: ProviderFactory
    let storage: ModelStorage
    private var connections: [Connection]?
    private var providers: [String: any ModelProvider] = [:]
    private var lastWrite: Task<Void, Error>?
    private let broadcast = Broadcast<[Connection]>()
    private static let key = "ai.connections"

    public init(store: any WorkspaceStore, factory: ProviderFactory) { self.init(storage: ModelStorage(store), factory: factory) }
    init(storage: ModelStorage, factory: ProviderFactory) { self.storage = storage; self.factory = factory }

    // MARK: Read

    public func all() async throws -> [Connection] {
        if let connections { return connections }
        let stored = try await storage.value([Connection].self, for: Self.key) ?? []
        // Another call may have loaded, and even changed, the list while this one waited.
        if connections == nil { connections = stored }
        return connections ?? stored
    }
    public func connection(_ id: String) async throws -> Connection? { try await all().first { $0.id == id } }
    /// The list after each change.
    public nonisolated func changes() -> AsyncStream<[Connection]> { broadcast.stream() }
    /// Built once per connection, so its state (an app's session, a tunnel) is kept.
    public func provider(_ id: String) async throws -> any ModelProvider {
        guard let connection = try await connection(id) else { throw AsterError(.notConfigured, L("Esa conexión ya no existe. Elige otro modelo.")) }
        guard connection.enabled else { throw AsterError(.notConfigured, LF("La conexión «%@» está desactivada. Actívala en Ajustes › Modelos y planes.", connection.name)) }
        if let provider = providers[id] { return provider }
        let provider = try factory.provider(for: connection)
        providers[id] = provider
        return provider
    }

    // MARK: Change

    /// Saves a new connection under a free id and returns it as saved.
    @discardableResult public func add(_ connection: Connection, key: String? = nil) async throws -> Connection {
        let taken = Set(try await all().map(\.id))
        var connection = connection
        // The id is the first half of "connection/model".
        let base = String(connection.id.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") ? $0 : "-" })
        var number = 1
        connection.id = base.isEmpty ? connection.preset : base
        let root = connection.id
        while taken.contains(connection.id) { number += 1; connection.id = "\(root)-\(number)" }
        return try await save(connection, key: key)
    }
    /// Replaces a connection. A nil key keeps the one it has.
    public func update(_ connection: Connection, key: String? = nil) async throws {
        guard try await self.connection(connection.id) != nil else { throw AsterError(.notFound, L("Esa conexión ya no existe.")) }
        try await save(connection, key: key)
    }
    public func remove(_ id: String) async throws {
        guard let connection = try await connection(id) else { return }
        try await change { $0.removeAll { $0.id == id } }
        providers[id] = nil
        factory.directory.remove(connection: id)
        try await storage.set(Optional<ModelCatalog.CachedList>.none, for: ModelCatalog.cacheKey(id))
        // A key that something else manages is not ours to delete.
        if connection.secretAccount == nil { try await factory.secrets.setSecret(nil, for: connection.keyAccount) }
        try await factory.secrets.setSecret(nil, for: connection.headersAccount)
    }

    /// Returns the connection as it was kept: without credentials.
    @discardableResult private func save(_ connection: Connection, key: String?) async throws -> Connection {
        let (connection, secrets) = Self.separate(connection)
        // An address that cannot be used is refused before anything is written.
        _ = try factory.provider(for: connection)
        if let key { try await factory.secrets.setSecret(key.trimmingCharacters(in: .whitespacesAndNewlines), for: connection.keyAccount) }
        if !secrets.isEmpty {
            let kept = try await factory.secrets.secret(connection.headersAccount).flatMap { try? JSONValue(parsing: $0).object } ?? [:]
            try await factory.secrets.setSecret(JSONValue.object(kept.merging(secrets) { $1 }).text(), for: connection.headersAccount)
        }
        let old = try await self.connection(connection.id)
        if old?.baseURL != connection.baseURL || old?.fields != connection.fields || key != nil {
            try await storage.set(Optional<ModelCatalog.CachedList>.none, for: ModelCatalog.cacheKey(connection.id))
        }
        providers[connection.id] = nil
        try await change { list in
            if let index = list.firstIndex(where: { $0.id == connection.id }) { list[index] = connection } else { list.append(connection) }
        }
        return connection
    }

    /// Changes memory at once and writes in order, so two changes never overwrite each other.
    private func change(_ body: (inout [Connection]) -> Void) async throws {
        var list = try await all()
        body(&list)
        connections = list
        let previous = lastWrite, storage = storage, saved = list
        let write = Task { _ = await previous?.result; try await storage.set(saved, for: Self.key) }
        lastWrite = write
        broadcast.send(list)
        try await write.value
    }

    private static func looksSecret(_ header: String) -> Bool { ["auth", "key", "token", "secret", "cookie", "password"].contains { header.lowercased().contains($0) } }
    /// Takes credentials out of the headers. An empty value keeps the one already stored.
    static func separate(_ connection: Connection) -> (Connection, secrets: [String: JSONValue]) {
        var connection = connection, secrets: [String: JSONValue] = [:]
        for (name, value) in connection.headers where looksSecret(name) && !value.isEmpty { secrets[name] = .string(value); connection.headers[name] = "" }
        return (connection, secrets)
    }

    // MARK: Try

    /// Asks for the models, and for a word when the list alone does not prove the key. Saves nothing.
    public func check(_ connection: Connection, key: String? = nil) async throws -> Check {
        let (connection, headers) = Self.separate(connection)
        var staged: [String: String] = [:]
        if let key { staged[connection.keyAccount] = key }
        if !headers.isEmpty { staged[connection.headersAccount] = JSONValue.object(headers).text() }
        let provider = try factory.provider(for: connection, secrets: StagedSecrets(base: factory.secrets, staged: staged))
        guard let preset = factory.preset(connection.preset) else { throw AsterError(.notConfigured, L("Aster no conoce ese proveedor.")) }
        var names = try await provider.models().map(\.ref.model)
        if case .catalog = preset.models { names = BundledCatalog.shared.records(preset.catalog ?? preset.id).filter { !$0.deprecated }.map(\.info.ref.model) }
        names += connection.models
        let quota = try await provider.quota()
        if preset.auth.needsKey, !preset.listProvesKey {
            let model = names.min { (BundledCatalog.shared.pattern(for: $0, tier: .fast)?.index ?? .max) < (BundledCatalog.shared.pattern(for: $1, tier: .fast)?.index ?? .max) }
            guard let model else { throw AsterError(.invalidInput, LF("Añade el nombre de al menos un modelo para probar «%@».", connection.name)) }
            do { for try await event in provider.stream(ModelRequest(model: model, messages: [ChatMessage(role: .user, text: "Hi")], maxOutputTokens: 16)) { if case .text = event { break } } }
            // Any other problem is about that model, not about the key.
            catch let error as AsterError where [.unauthorized, .quotaExceeded, .notConfigured, .network, .timeout].contains(error.code) { throw error }
            catch is AsterError {}
        }
        return Check(models: names.count, quota: quota)
    }

    // MARK: Find

    /// Looks for model servers on this Mac. Only when the person asks: it knocks on several ports.
    public func findLocalServers() async -> [LocalServer] {
        let factory = factory
        let known = Set(((try? await all()) ?? []).compactMap { connection in (connection.baseURL ?? factory.preset(connection.preset)?.baseURL).flatMap { URL(string: $0)?.port } })
        let places = factory.presets.filter { $0.kind == .local }.flatMap { preset in preset.ports.map { (preset, $0) } }.filter { !known.contains($0.1) }
        let found = await withTaskGroup(of: LocalServer?.self) { group in
            for (preset, port) in places { group.addTask { await Self.knock(preset, port: port, factory: factory) } }
            return await group.reduce(into: [LocalServer]()) { if let server = $1 { $0.append(server) } }
        }
        // One server can answer to two presets that share a protocol: keep the first by catalog order.
        let order = Dictionary(places.enumerated().map { ("\($1.0.id):\($1.1)", $0) }, uniquingKeysWith: { a, _ in a })
        var ports: Set<Int> = []
        return found.sorted { (order[$0.id] ?? 0) < (order[$1.id] ?? 0) }.filter { ports.insert(URL(string: $0.connection.baseURL ?? "")?.port ?? 0).inserted }
    }
    private static func knock(_ preset: ProviderPreset, port: Int, factory: ProviderFactory) async -> LocalServer? {
        var connection = Connection(preset: preset, id: "\(preset.id):\(port)")
        guard var address = URLComponents(string: preset.baseURL) else { return nil }
        address.port = port
        connection.baseURL = address.string
        guard let models = try? await factory.provider(for: connection, secrets: StagedSecrets(base: nil, staged: [:])).models() else { return nil }
        // Any web server may answer on a common port: only Ollama is believed without models.
        return models.isEmpty && preset.models != .ollama ? nil : LocalServer(connection: connection, models: models.count)
    }
    /// Which known variables hold a key. Only when the person asks.
    public nonisolated func environmentKeys(in environment: [String: String] = ProcessInfo.processInfo.environment) -> [EnvironmentKey] {
        factory.presets.compactMap { preset in
            preset.environmentKeys.first { environment[$0]?.isEmpty == false }.map { EnvironmentKey(preset: preset.id, variable: $0) }
        }
    }
}

extension ProviderPreset {
    /// Some vendors answer the model list to anyone, so it says nothing about the key.
    var listProvesKey: Bool {
        switch models {
        case .catalog, .manual: false
        case .get, .ollama: !["perplexity", "huggingface", "nvidia", "sambanova", "opencode-go", "minimax", "minimax-plan"].contains(id)
        }
    }
}

/// A key that is being tried and is not saved yet.
struct StagedSecrets: SecretStore {
    let base: (any SecretStore)?
    let staged: [String: String]
    func secret(_ account: String) async throws -> String? {
        if let value = staged[account] { return value }
        return try await base?.secret(account)
    }
    func setSecret(_ value: String?, for account: String) async throws { try await base?.setSecret(value, for: account) }
}
