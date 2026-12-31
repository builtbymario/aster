import AsterAI
import AsterKit
import AsterPolicy
import AsterStore
import Foundation

/// The connections this run can use: keys from the environment and servers on this computer. Nothing is saved.
struct Models {
    let store: WorkspaceDatabase
    let connections: ConnectionStore
    let catalog: ModelCatalog

    static func fromEnvironment() async throws -> Models {
        let environment = ProcessInfo.processInfo.environment
        let store = try WorkspaceDatabase.inMemory()
        let factory = ProviderFactory(transport: URLSessionTransport(), secrets: SessionSecrets())
        let connections = ConnectionStore(store: store, factory: factory)
        for key in connections.environmentKeys(in: environment) {
            guard let preset = factory.preset(key.preset) else { continue }
            try await connections.add(Connection(preset: preset), key: environment[key.variable])
        }
        for server in await connections.findLocalServers() { try await connections.add(server.connection) }
        guard try await !connections.all().isEmpty else {
            throw AsterError(.notConfigured, L("No hay ningún modelo disponible. Define una clave, como ANTHROPIC_API_KEY, o abre Ollama."))
        }
        let catalog = ModelCatalog(connections: connections)
        await catalog.refresh()
        return Models(store: store, connections: connections, catalog: catalog)
    }
}

private actor SessionSecrets: SecretStore {
    private var values: [String: String] = [:]
    func secret(_ account: String) -> String? { values[account] }
    func setSecret(_ value: String?, for account: String) { values[account] = value }
}

struct ModelsCommand {
    private let everything: Bool
    init(_ arguments: inout Arguments) throws { everything = arguments.flag("--all"); _ = try arguments.text() }

    func run() async throws -> Int32 {
        for listing in await (try Models.fromEnvironment()).catalog.all(everything: everything) {
            Terminal.line("\(listing.connection.name) (\(listing.models.count))")
            if let problem = listing.problem { Terminal.note("  " + problem.message) }
            for model in listing.models { Terminal.line("  " + Self.row(model.info)) }
        }
        return 0
    }
    private static func row(_ model: ModelInfo) -> String {
        var facts: [String] = []
        if let window = model.contextWindow { facts.append(LF("%@ mil tokens", String(window / 1000))) }
        if let price = model.pricing { facts.append(String(format: "$%.2f / $%.2f", price.input, price.output)) }
        return ([model.ref.description] + facts).joined(separator: "  ·  ")
    }
}
