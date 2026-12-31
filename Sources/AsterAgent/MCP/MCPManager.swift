import AsterKit
import AsterPolicy
import Foundation

public struct MCPPrompt: Sendable, Hashable {
    public struct Argument: Sendable, Hashable { public var name: String, description: String, required: Bool }
    public var server: UUID, name: String, title: String, description: String, arguments: [Argument]
}

public struct MCPStatus: Sendable, Hashable, Identifiable {
    public enum State: Sendable, Hashable { case off, idle, connecting, ready, needsSignIn, failed(String) }
    public var id: UUID { server.id }
    public var server: MCPServer, state: State, tools: [MCPToolInfo]
    /// Tools that wait until the person looks at them: new ones, and those whose description changed.
    public var toReview: [MCPToolInfo] { tools.filter { $0.review != .approved } }
}

/// The servers the person connected and the tools they give. A server starts when one of its tools is used
/// or its list is due, and what it offers is remembered, so a slow server never delays a conversation.
public actor MCPManager: ToolProviding {
    private struct Catalog: Codable, Sendable { var tools: [MCPToolInfo]; var hasResources = false; var hasPrompts = false }
    private struct Setback { var count: Int; var until: Date; var error: AsterError }
    public struct Services: Sendable {
        public var store: any WorkspaceStore, secrets: any SecretStore, transport: any HTTPTransport
        public var rules: AddressRules
        /// Why the company does not allow a server, or nil: `PolicyEngine.refusal(mcpServer:address:)`.
        public var refusal: @Sendable (_ name: String, _ address: String?) async -> String?
        public var browser: (any SignInBrowser)?
        /// The public document that describes Aster to sign-in servers, if there is one.
        public var clientDocument: URL?
        /// Called with the names of tools whose description changed, to withdraw any "always allow".
        public var toolsChanged: @Sendable ([String]) async -> Void
        var clock = AgentClock.system
        var resolve: @Sendable (String) async -> [String] = HostNames.addresses
        public init(store: any WorkspaceStore, secrets: any SecretStore, transport: any HTTPTransport, rules: @escaping AddressRules, refusal: @escaping @Sendable (_ name: String, _ address: String?) async -> String?,
                    browser: (any SignInBrowser)? = nil, clientDocument: URL? = nil, toolsChanged: @escaping @Sendable ([String]) async -> Void = { _ in }) {
            self.store = store; self.secrets = secrets; self.transport = transport; self.rules = rules; self.refusal = refusal; self.browser = browser; self.clientDocument = clientDocument; self.toolsChanged = toolsChanged
        }
    }

    private let services: Services
    private let authorizer: MCPAuthorizer
    private var servers: [MCPServer]?
    private var catalogs: [UUID: Catalog] = [:]
    private var sessions: [UUID: Task<MCPSession, any Error>] = [:]
    private var states: [UUID: MCPStatus.State] = [:]
    private var setbacks: [UUID: Setback] = [:]
    private var challenges: [UUID: String] = [:]
    private var logs: [UUID: ProcessLog] = [:]
    private var due: [UUID: Date] = [:]
    private var refreshing: [UUID: Task<Void, any Error>] = [:]
    private var lastNotice: [UUID: Date] = [:]
    private var watchers: [UUID: AsyncStream<Void>.Continuation] = [:]
    private static let serversKey = "mcp.servers"

    public init(_ services: Services) {
        self.services = services
        authorizer = MCPAuthorizer(secrets: services.secrets, transport: services.transport, rules: services.rules, resolve: services.resolve, clock: services.clock, clientDocument: services.clientDocument)
    }

    // MARK: Servers

    /// Fails rather than forget: with an empty list in memory, the next save would erase the servers.
    private func load() async throws -> [MCPServer] {
        if let servers { return servers }
        let saved = try await services.store.value([MCPServer].self, for: Self.serversKey) ?? []
        var found: [UUID: Catalog] = [:]
        for server in saved {
            // Without what the person approved, every tool waits for them again. No catalog at all is a server never used.
            do { found[server.id] = try await services.store.value(Catalog.self, for: Self.catalogKey(server.id)) } catch { found[server.id] = Catalog(tools: []) }
        }
        if let servers { return servers }
        servers = saved; catalogs = found
        return saved
    }
    private static func catalogKey(_ id: UUID) -> String { "mcp.catalog.\(id.uuidString)" }
    private func server(_ id: UUID) async throws -> MCPServer {
        guard let server = try await load().first(where: { $0.id == id }) else { throw AsterError(.notFound, L("Esa conexión ya no existe.")) }
        return server
    }

    /// Adds or changes a server. `values` are the new values of its variables; the ones left out stay as they were.
    public func save(_ server: MCPServer, values: [String: String] = [:], clientSecret: String? = nil) async throws {
        var all = try await load()
        let name = server.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw AsterError(.invalidInput, L("Escribe un nombre para la conexión.")) }
        guard !all.contains(where: { $0.id != server.id && $0.prefix == server.prefix }) else { throw AsterError(.invalidInput, LF("Ya hay una conexión que se llama como «%@». Usa otro nombre.", name)) }
        try await check(server)
        let before = all.first { $0.id == server.id }
        for (variable, value) in values { try await services.secrets.setSecret(value, for: server.account(variable: variable)) }
        for old in before?.variables ?? [] where !server.variables.contains(old) { try await services.secrets.setSecret(nil, for: server.account(variable: old)) }
        if let clientSecret { try await services.secrets.setSecret(clientSecret.isEmpty ? nil : clientSecret, for: server.clientSecretAccount) }
        if let index = all.firstIndex(where: { $0.id == server.id }) { all[index] = server } else { all.append(server) }
        servers = all
        try await services.store.set(all, for: Self.serversKey)
        if before?.connection != server.connection {
            // Another program or address: nothing the person approved applies to it.
            if before != nil { catalogs[server.id] = nil; try await services.store.set(nil as Catalog?, for: Self.catalogKey(server.id)); try await authorizer.signOut(server) }
        }
        await disconnect(server.id)
    }
    public func remove(_ id: UUID) async throws {
        let server = try await server(id)
        await disconnect(id)
        servers?.removeAll { $0.id == id }; catalogs[id] = nil
        try await services.store.set(servers, for: Self.serversKey)
        try await services.store.set(nil as Catalog?, for: Self.catalogKey(id))
        for account in server.variables.map(server.account) + [server.clientSecretAccount, server.grantAccount] { try await services.secrets.setSecret(nil, for: account) }
        changed()
    }
    public func status() async -> [MCPStatus] {
        ((try? await load()) ?? []).map { MCPStatus(server: $0, state: $0.enabled ? states[$0.id] ?? .idle : .off, tools: catalogs[$0.id]?.tools ?? []) }
    }
    /// What a program wrote to its error output, to understand why it fails.
    public func log(_ id: UUID) -> String { logs[id]?.text ?? "" }
    public func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1)), id = UUID()
        watchers[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { await self?.stopWatching(id) } }
        return stream
    }
    private func stopWatching(_ id: UUID) { watchers[id] = nil }
    private func changed() { for watcher in watchers.values { watcher.yield() } }

    /// Connects now and reads its tools: after adding a server, or to try again.
    public func connect(_ id: UUID) async throws { setbacks[id] = nil; try await refresh(try await server(id)) }
    public func signIn(_ id: UUID) async throws {
        let server = try await server(id)
        guard let browser = services.browser else { throw AsterError(.unsupported, L("Aquí no puedo abrir la página de inicio de sesión.")) }
        try await check(server)
        // The refusal says where to sign in; without one, ask for it.
        if challenges[id] == nil { do { try await connect(id); return } catch let error as AsterError where error.code == .unauthorized {} }
        try await authorizer.signIn(server, challenge: challenges[id] ?? "", browser: browser)
        challenges[id] = nil
        await disconnect(id)
        try await connect(id)
    }
    public func signOut(_ id: UUID) async throws { try await authorizer.signOut(try await server(id)); await disconnect(id) }
    /// The person has read these descriptions and accepts them.
    public func approve(_ id: UUID, tools names: Set<String>) async throws {
        guard var catalog = catalogs[id] else { return }
        for index in catalog.tools.indices where names.contains(catalog.tools[index].name) {
            catalog.tools[index].review = .approved; catalog.tools[index].approvedFingerprint = catalog.tools[index].fingerprint; catalog.tools[index].previousDescription = nil
        }
        try await keep(catalog, id)
    }
    /// Ends every program. Call it before quitting.
    public func stop() async { for id in Array(sessions.keys) { await disconnect(id) } }

    // MARK: Connections

    private func check(_ server: MCPServer) async throws {
        if let reason = await services.refusal(server.name, server.address?.absoluteString) { throw AsterError(.blockedByPolicy, reason) }
        guard let address = server.address else { return }
        let host = address.host(percentEncoded: false) ?? "", inside = await services.rules([]).refusal(address) != nil
        _ = try await services.rules([host]).check(address.absoluteString)
        guard address.scheme?.lowercased() == "https" || inside else { throw AsterError(.invalidInput, L("La dirección debe empezar por https://.")) }
    }
    private func disconnect(_ id: UUID) async {
        let session = sessions.removeValue(forKey: id)
        states[id] = nil; setbacks[id] = nil; due[id] = nil
        changed()
        if let session { await (try? session.value)?.close() }
    }
    private func session(_ server: MCPServer) async throws -> MCPSession {
        let id = server.id
        try await check(server)
        if let running = sessions[id] {
            let session = try await running.value
            if await session.isOpen { return session }
            if sessions[id] == running { sessions[id] = nil }
        }
        if let running = sessions[id] { return try await running.value }
        if let setback = setbacks[id], setback.until > services.clock.now() { throw setback.error }
        let work = Task { try await open(server) }
        sessions[id] = work; states[id] = .connecting; changed()
        do {
            let session = try await work.value
            if sessions[id] == work { setbacks[id] = nil; states[id] = .ready; changed() }
            return session
        } catch {
            if sessions[id] == work { sessions[id] = nil }
            throw fail(id, error)
        }
    }
    /// Waits longer after each failure in a row, up to five minutes, so a broken server is not started over and over.
    private func fail(_ id: UUID, _ error: any Error) -> any Error {
        guard let error = MCPSession.readable(error) as? AsterError else { return error }
        if error.code == .unauthorized { states[id] = .needsSignIn; changed(); return error }
        let count = (setbacks[id]?.count ?? 0) + 1
        setbacks[id] = Setback(count: count, until: services.clock.now().addingTimeInterval(min(300, pow(2, Double(count)))), error: error)
        states[id] = .failed(error.message); changed()
        return error
    }
    private func open(_ server: MCPServer) async throws -> MCPSession {
        var values: [String: String] = [:]
        for variable in server.variables {
            guard let value = try await services.secrets.secret(server.account(variable: variable)) else { throw AsterError(.notConfigured, LF("Falta el valor de «%@» en la conexión %@.", variable, server.name)) }
            values[variable] = value
        }
        let id = server.id, notified: @Sendable (String) async -> Void = { [weak self] _ in await self?.listChanged(id) }
        switch server.connection {
        case .web(let url):
            let headers = values, transport = services.transport, authorizer = authorizer, hasOwnKey = headers.keys.contains { $0.lowercased() == "authorization" }
            return try await MCPSession.open(clock: services.clock, onNotification: notified) {
                MCPWebChannel(url: url, headers: headers, transport: transport, authorize: { rejected in hasOwnKey ? nil : try await authorizer.token(for: server, rejected: rejected) }, challenged: { [weak self] in await self?.remember(challenge: $0, id) })
            }
        case .process(let command, let arguments, let folder):
            let log = ProcessLog(), environment = ProgramFinder.environment(adding: values)
            logs[id] = log
            return try await MCPSession.open(clock: services.clock, onNotification: notified) {
                // Programs of earlier versions announce changes and ask things outside any request.
                let session = Locked<MCPProcessChannel?>(nil)
                let channel = try MCPProcessChannel(command: command, arguments: arguments, environment: environment, folder: folder, log: log) { message in
                    guard let method = message["method"]?.string else { return }
                    if message["id"] != nil { await MCPSession.answer(message, through: session.current) } else if method.hasSuffix("/list_changed") { await notified(method) }
                }
                session.withLock { $0 = channel }
                return channel
            }
        }
    }
    private func remember(challenge: String, _ id: UUID) { challenges[id] = challenge }
    private func listChanged(_ id: UUID) async {
        let now = services.clock.now(), soon = (lastNotice[id] ?? .distantPast).addingTimeInterval(10)
        // A server that announces changes without end gets its list read when the tools are next needed.
        guard soon <= now else { due[id] = soon; return }
        lastNotice[id] = now
        if let server = try? await server(id) { refreshSoon(server) }
    }

    // MARK: Tools

    public func tools() async -> [any AgentTool] {
        var result: [any AgentTool] = [], withResources: [MCPServer] = []
        for server in (try? await load()) ?? [] where server.enabled {
            guard await services.refusal(server.name, server.address?.absoluteString) == nil else { continue }
            if (due[server.id] ?? .distantPast) <= services.clock.now() { refreshSoon(server) }
            guard let catalog = catalogs[server.id] else { continue }
            if catalog.hasResources { withResources.append(server) }
            for tool in catalog.tools where tool.review == .approved && !server.disabledTools.contains(tool.name) {
                result.append(MCPTool(tool, server: server) { [weak self] arguments, progress in
                    guard let self else { throw AsterError(.internalError, L("Aster se está cerrando.")) }
                    return try await self.call(tool, on: server.id, arguments, progress)
                })
            }
        }
        return result + (withResources.isEmpty ? [] : resourceTools(withResources))
    }
    private func call(_ tool: MCPToolInfo, on id: UUID, _ arguments: JSONValue, _ progress: @escaping @Sendable (String) -> Void) async throws -> ToolOutput {
        let server = try await server(id)
        // What the model saw must still be what the person approved.
        guard server.enabled, catalogs[id]?.tools.first(where: { $0.name == tool.name })?.approvedFingerprint == tool.fingerprint, !server.disabledTools.contains(tool.name) else {
            throw AsterError(.denied, LF("La herramienta «%@» ha cambiado o ya no está activa. Revísala en Ajustes › Modelos y planes.", tool.name))
        }
        let session = try await session(server)
        let headers = await session.usesHeaders ? MCPHeader.values(tool.schema, arguments) : [:]
        do {
            return MCPTool.output(try await session.call("tools/call", ["name": .string(tool.name), "arguments": arguments], name: tool.name, headers: headers, timeout: 600, progress: progress))
        } catch {
            // The server expects headers from a newer description: read it again, for the person to see it.
            if case MCPChannelError.answer(-32_020, _, _) = error { refreshSoon(server) }
            throw note(id, error)
        }
    }
    private func note(_ id: UUID, _ error: any Error) -> any Error {
        if (error as? AsterError)?.code == .unauthorized { states[id] = .needsSignIn; changed() }
        return MCPSession.readable(error)
    }

    private func refreshSoon(_ server: MCPServer) {
        // Not again until this one ends, or for a while if it fails.
        due[server.id] = services.clock.now().addingTimeInterval(600)
        Task { try? await refresh(server) }
    }
    private func refresh(_ server: MCPServer) async throws {
        if let running = refreshing[server.id] { return try await running.value }
        let work = Task { try await read(server) }
        refreshing[server.id] = work
        defer { refreshing[server.id] = nil }
        try await work.value
    }
    private func read(_ server: MCPServer) async throws {
        let session = try await session(server), id = server.id, capabilities = await session.capabilities, usesHeaders = await session.usesHeaders
        do {
            let (items, lifetime) = capabilities["tools"] == nil ? ([], nil) : try await session.list("tools/list", "tools")
            let known = catalogs[id]?.tools, tools = MCPToolInfo.merge(items.compactMap { MCPToolInfo($0, isWeb: usesHeaders) }, over: known)
            let turned = tools.filter { tool in tool.review == .changed && known?.first { $0.name == tool.name }?.fingerprint != tool.fingerprint }
            try await keep(Catalog(tools: tools, hasResources: capabilities["resources"] != nil, hasPrompts: capabilities["prompts"] != nil), id)
            due[id] = services.clock.now().addingTimeInterval(min(3_600, max(60, lifetime ?? 600)))
            if !turned.isEmpty { await services.toolsChanged(turned.map { ToolName.make(server.prefix, $0.name) }) }
        } catch { throw note(id, error) }
    }
    private func keep(_ catalog: Catalog, _ id: UUID) async throws {
        // The person may have removed it while its list was on the way.
        guard servers?.contains(where: { $0.id == id }) == true else { return }
        catalogs[id] = catalog
        try await services.store.set(catalog, for: Self.catalogKey(id))
        changed()
    }

    // MARK: Resources and prompts

    private func resourceTools(_ servers: [MCPServer]) -> [any AgentTool] {
        let names = servers.map(\.name)
        @Sendable func pick(_ arguments: Arguments) throws -> UUID {
            guard let server = servers.first(where: { $0.name == arguments.text("server") }) else { throw AsterError(.invalidInput, LF("«%@» debe ser uno de: %@.", "server", names.joined(separator: ", "))) }
            return server.id
        }
        return [
            LocalTool("list_service_resources", "Lista los documentos y datos que ofrece un servicio conectado.", effect: .readExternal, [.choice("server", "Servicio", names)], title: { LF("Ver los recursos de %@", $0.text("server")) }) { [weak self] arguments, _ in
                let items = try await self?.resources(try pick(arguments)) ?? []
                let lines = items.prefix(200).map { "- \(MCPText.clean($0["title"]?.string ?? $0["name"]?.string ?? "", limit: 120).oneLine): \($0["uri"]?.string ?? "")" + ($0["description"]?.string.map { " · " + MCPText.clean($0, limit: 200).oneLine } ?? "") }
                return ToolOutput(lines.isEmpty ? L("No ofrece ninguno.") : lines.joined(separator: "\n"), summary: LF("%@ recursos", "\(items.count)"))
            },
            LocalTool("read_service_resource", "Lee un recurso de un servicio conectado por su dirección (uri).", effect: .readExternal, [.choice("server", "Servicio", names), .text("uri", "La uri de la lista")], title: { LF("Leer %@ de %@", $0.text("uri"), $0.text("server")) }) { [weak self] arguments, _ in
                let uri = try arguments.required("uri"), contents = try await self?.request(try pick(arguments), "resources/read", ["uri": .string(uri)], name: uri)["contents"]?.array ?? []
                return ToolOutput(contents.map(MCPTool.resource).joined(separator: "\n\n"), summary: uri.clipped(80))
            }]
    }
    private func resources(_ id: UUID) async throws -> [JSONValue] {
        do { return try await session(try await server(id)).list("resources/list", "resources").items } catch { throw note(id, error) }
    }
    private func request(_ id: UUID, _ method: String, _ params: JSONValue, name: String) async throws -> JSONValue {
        do { return try await session(try await server(id)).call(method, params, name: name) } catch { throw note(id, error) }
    }
    /// The ready-made requests of a server, for the person to pick from the `/` menu.
    public func prompts(_ id: UUID) async throws -> [MCPPrompt] {
        guard catalogs[id]?.hasPrompts == true else { return [] }
        let items: [JSONValue]
        do { items = try await session(try await server(id)).list("prompts/list", "prompts", limit: 200).items } catch { throw note(id, error) }
        return items.compactMap { item in
            guard let name = item["name"]?.string else { return nil }
            let arguments = item["arguments"]?.array?.compactMap { argument in argument["name"]?.string.map { MCPPrompt.Argument(name: $0, description: MCPText.clean(argument["description"]?.string ?? "", limit: 200), required: argument["required"]?.bool == true) } } ?? []
            return MCPPrompt(server: id, name: name, title: MCPText.clean(item["title"]?.string ?? name, limit: 80).oneLine, description: MCPText.clean(item["description"]?.string ?? "", limit: 300), arguments: arguments)
        }
    }
    /// The text of one of them, to put in the message box: the person reads it before sending it.
    public func text(of prompt: MCPPrompt, arguments: [String: String]) async throws -> String {
        let result = try await request(prompt.server, "prompts/get", ["name": .string(prompt.name), "arguments": .object(arguments.mapValues(JSONValue.string))], name: prompt.name)
        return MCPText.clean((result["messages"]?.array ?? []).compactMap { $0.at("content", "text")?.string }.joined(separator: "\n\n"), limit: 20_000)
    }
}
