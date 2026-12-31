import AsterKit
import Foundation

/// Turns connections into providers. Knows the built-in presets; plans, agents and on-device models
/// add theirs with `register`.
public final class ProviderFactory: Sendable {
    /// What a builder has to work with.
    public struct Context: Sendable {
        public let connection: Connection
        public let preset: ProviderPreset
        public let transport: any HTTPTransport
        public let secrets: any SecretStore
        public let directory: ModelDirectory
        /// "aster/1.0.0". Several vendors require the application's real name.
        public let userAgent: String
        public func key() async throws -> String? { try await secrets.secret(connection.keyAccount) }
    }
    public typealias Builder = @Sendable (Context) throws -> any ModelProvider

    public let transport: any HTTPTransport
    public let secrets: any SecretStore
    /// What is known about each model, shared by the catalog (writes) and the providers (read).
    public let directory: ModelDirectory
    public let userAgent: String
    private let entries: Locked<(order: [String], presets: [String: ProviderPreset], builders: [String: Builder])>

    public init(transport: any HTTPTransport, secrets: any SecretStore, directory: ModelDirectory = ModelDirectory(), userAgent: String = "aster/1.0", presets: [ProviderPreset] = ProviderPreset.builtIn) {
        self.transport = transport; self.secrets = secrets; self.directory = directory; self.userAgent = userAgent
        entries = Locked((presets.map(\.id), Dictionary(presets.map { ($0.id, $0) }, uniquingKeysWith: { $1 }), [:]))
    }

    /// Adds a preset, or replaces the one with the same id. Call it while the app starts.
    public func register(_ preset: ProviderPreset, build: @escaping Builder) {
        entries.withLock {
            if $0.presets.updateValue(preset, forKey: preset.id) == nil { $0.order.append(preset.id) }
            $0.builders[preset.id] = build
        }
    }
    public var presets: [ProviderPreset] { entries.withLock { all in all.order.compactMap { all.presets[$0] } } }
    public func preset(_ id: String) -> ProviderPreset? { entries.withLock { $0.presets[id] } }

    public func provider(for connection: Connection) throws -> any ModelProvider { try provider(for: connection, secrets: secrets) }
    func provider(for connection: Connection, secrets: any SecretStore) throws -> any ModelProvider {
        let (preset, builder) = entries.withLock { ($0.presets[connection.preset], $0.builders[connection.preset]) }
        guard let preset else { throw AsterError(.notConfigured, LF("Esta versión de Aster no conoce el proveedor «%@». Actualiza Aster o quita la conexión.", connection.preset)) }
        let context = Context(connection: connection, preset: preset, transport: transport, secrets: secrets, directory: directory, userAgent: userAgent)
        if let builder { return try builder(context) }
        return try WireProvider(context)
    }
    /// Who the company's policy sees behind a connection. An allowed vendor's preset sent to another
    /// address counts as that address, so changing the URL does not get around the list.
    func vendor(for connection: Connection) -> String {
        guard connection.kind == .apiKey || connection.kind == .plan, let address = connection.baseURL, let host = URL(string: address)?.host?.lowercased(),
              let preset = preset(connection.preset), !preset.baseURL.isEmpty else { return connection.preset }
        // Fields such as {region} stand for one label of the name.
        let own = preset.baseURL.replacingOccurrences(of: "{", with: "").replacingOccurrences(of: "}", with: "")
        let expected = URL(string: own)?.host?.split(separator: ".") ?? [], actual = host.split(separator: ".")
        let isSame = expected.count == actual.count && zip(expected, actual).allSatisfy { part, real in part == real || preset.fields.contains { part.contains($0.id) } }
        return isSame ? connection.preset : host
    }
}
