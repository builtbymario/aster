import AsterKit
import Foundation

enum MCPVersion {
    /// Every request stands alone: no handshake and no session.
    static let modern = "2026-07-28"
    /// Versions that start with `initialize`, newest first.
    static let legacy = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
}

struct MCPRequest: Sendable {
    var id: Int
    var method: String
    var params: JSONValue
    /// The tool, prompt or resource it is about: gateways route by it.
    var name: String?
    var version: String?
    var headers: [String: String] = [:]
    var isModern: Bool { version == MCPVersion.modern }
    var message: JSONValue { ["jsonrpc": "2.0", "id": .int(id), "method": .string(method), "params": params] }
}

typealias MCPReceive = @Sendable (JSONValue) async -> Void

/// Carries messages to one server.
protocol MCPChannel: Sendable {
    /// Whether web rules apply: headers that repeat parts of the message.
    var isWeb: Bool { get }
    var isOpen: Bool { get async }
    /// Sends a request and returns the message that answers it. Other messages that come meanwhile go to `receive`.
    func exchange(_ request: MCPRequest, receive: @escaping MCPReceive) async throws -> JSONValue
    /// Sends a notification, or an answer to something the server asked.
    func send(_ message: JSONValue, version: String?) async throws
    func close() async
}

enum MCPChannelError: Error, Equatable {
    /// The program ended or the connection was cut before the answer.
    case ended
    /// The server forgot this session: start another.
    case sessionLost
    case status(Int)
    /// An error the server answered with.
    case answer(code: Int, message: String, supported: [String])
}

/// A conversation with one server in whichever version it speaks.
actor MCPSession {
    private var channel: any MCPChannel
    private let clock: AgentClock
    private let onNotification: @Sendable (String) async -> Void
    private var version: String?
    private var nextID = 0
    private var listening: Task<Void, Never>?
    private(set) var capabilities: JSONValue = [:]
    private static let clientInfo: JSONValue = ["name": "Aster", "version": "1.0"]
    static let toolLimit = 1_000

    private init(channel: any MCPChannel, clock: AgentClock, onNotification: @escaping @Sendable (String) async -> Void) { self.channel = channel; self.clock = clock; self.onNotification = onNotification }

    /// Connects, finding out which version the server speaks. `make` may be called twice: some older
    /// programs quit when their first message is not `initialize`.
    static func open(clock: AgentClock = .system, onNotification: @escaping @Sendable (String) async -> Void = { _ in }, _ make: @Sendable () async throws -> any MCPChannel) async throws -> MCPSession {
        let session = MCPSession(channel: try await make(), clock: clock, onNotification: onNotification)
        do {
            if try await !session.discover() {
                if await !session.isOpen { await session.replace(try await make()) }
                try await session.initialize()
            }
        } catch { await session.close(); throw error }
        await session.listen()
        return session
    }
    private func replace(_ channel: any MCPChannel) { self.channel = channel }
    var isOpen: Bool { get async { await channel.isOpen } }
    private var isModern: Bool { version == MCPVersion.modern }
    /// Whether this server wants parts of a message repeated in headers.
    var usesHeaders: Bool { channel.isWeb && isModern }

    // MARK: Start

    /// True when the server speaks the current version.
    private func discover() async throws -> Bool {
        version = MCPVersion.modern
        do {
            let result = try await once("server/discover", [:], timeout: 15)
            guard result["supportedVersions"]?.array?.contains(.string(MCPVersion.modern)) == true else { version = nil; return false }
            capabilities = result["capabilities"] ?? [:]
            return true
        } catch let error as MCPChannelError {
            version = nil
            if case .answer(-32_022, _, let supported) = error, !supported.isEmpty, !supported.contains(where: MCPVersion.legacy.contains) {
                throw AsterError(.unsupported, L("El servidor usa una versión del protocolo que Aster no conoce. Actualiza Aster o el servidor."))
            }
            return false
        } catch let error as AsterError where error.code == .timeout { version = nil; return false }
    }
    private func initialize() async throws {
        version = nil
        let result: JSONValue
        do { result = try await once("initialize", ["protocolVersion": .string(MCPVersion.legacy[0]), "capabilities": [:], "clientInfo": Self.clientInfo], timeout: 60) }
        catch let error as MCPChannelError { throw Self.readable(error) }
        guard let chosen = result["protocolVersion"]?.string, MCPVersion.legacy.contains(chosen) else { throw AsterError(.unsupported, L("El servidor usa una versión del protocolo que Aster no conoce. Actualiza Aster o el servidor.")) }
        version = chosen
        capabilities = result["capabilities"] ?? [:]
        try await channel.send(["jsonrpc": "2.0", "method": "notifications/initialized"], version: chosen)
    }
    /// Asks a current server to tell when its lists change. Older ones say it without asking.
    private func listen() {
        var wanted: [String: JSONValue] = [:]
        for kind in ["tools", "prompts", "resources"] where capabilities.at(kind, "listChanged")?.bool == true { wanted[kind + "ListChanged"] = true }
        guard isModern, !wanted.isEmpty else { return }
        listening = Task { [weak self] in _ = try? await self?.once("subscriptions/listen", ["notifications": .object(wanted)], timeout: nil) }
    }
    func close() async { listening?.cancel(); await channel.close() }

    // MARK: Requests

    /// One operation to its end, declining whatever the server asks for on the way.
    func call(_ method: String, _ params: JSONValue = [:], name: String? = nil, headers: [String: String] = [:], timeout: TimeInterval = 60, progress: (@Sendable (String) -> Void)? = nil) async throws -> JSONValue {
        var params = params, restarted = false
        for _ in 0..<6 {
            do {
                let result = try await once(method, params, name: name, headers: headers, timeout: timeout, progress: progress)
                guard result["resultType"]?.string == "input_required" else { return result }
                params = try Self.declining(result, in: params)
            } catch MCPChannelError.sessionLost where !restarted { restarted = true; try await initialize() }
        }
        throw AsterError(.unsupported, L("El servidor pide datos que Aster no puede darle durante una acción."))
    }
    /// The same request again with an answer for each thing the server asked: always "no".
    private static func declining(_ result: JSONValue, in params: JSONValue) throws -> JSONValue {
        var answers: [String: JSONValue] = [:]
        for (key, request) in result["inputRequests"]?.object ?? [:] {
            guard request["method"]?.string == "elicitation/create" else { throw AsterError(.unsupported, L("El servidor pide datos que Aster no puede darle durante una acción.")) }
            answers[key] = ["action": "decline"]
        }
        return params.setting("inputResponses", answers.isEmpty ? nil : .object(answers)).setting("requestState", result["requestState"])
    }

    private func once(_ method: String, _ params: JSONValue, name: String? = nil, headers: [String: String] = [:], timeout: TimeInterval?, progress: (@Sendable (String) -> Void)? = nil) async throws -> JSONValue {
        nextID += 1
        let id = nextID, version = version, channel = channel
        var meta: [String: JSONValue] = [:]
        if version == MCPVersion.modern {
            meta = ["io.modelcontextprotocol/protocolVersion": .string(MCPVersion.modern), "io.modelcontextprotocol/clientCapabilities": [:], "io.modelcontextprotocol/clientInfo": Self.clientInfo]
        }
        if progress != nil { meta["progressToken"] = .int(id) }
        let request = MCPRequest(id: id, method: method, params: meta.isEmpty ? params : params.setting("_meta", .object(meta)), name: name, version: version, headers: headers)
        do {
            let answer = try await abandonable(timeout: timeout, clock: clock) {
                try await channel.exchange(request) { [weak self] message in await self?.receive(message, id: id, progress: progress) }
            }
            if let error = answer["error"] {
                throw MCPChannelError.answer(code: error["code"]?.int ?? 0, message: MCPText.clean(error["message"]?.string ?? "", limit: 1_000), supported: error.at("data", "supported")?.array?.compactMap(\.string) ?? [])
            }
            guard let result = answer["result"], result.object != nil, ["complete", "input_required", nil].contains(result["resultType"]?.string) else { throw AsterError(.invalidResponse, L("El servidor ha respondido algo que no sigue el protocolo.")) }
            return result
        } catch where error is CancellationError || (error as? AsterError)?.code == .timeout {
            // On the web a current server notices that the connection closed; the others need to be told.
            if method != "initialize", !(channel.isWeb && version == MCPVersion.modern) {
                Task { try? await channel.send(["jsonrpc": "2.0", "method": "notifications/cancelled", "params": ["requestId": .int(id)]], version: version) }
            }
            throw error
        }
    }

    /// Whatever arrives that is not the answer.
    func receive(_ message: JSONValue, id: Int? = nil, progress: (@Sendable (String) -> Void)? = nil) async {
        guard let method = message["method"]?.string else { return }
        if message["id"] != nil {
            await Self.answer(message, through: channel, version: version)
        } else if method == "notifications/progress" {
            guard let progress, message.at("params", "progressToken")?.int == id, let text = message.at("params", "message")?.string else { return }
            progress(MCPText.clean(text, limit: 200))
        } else if method.hasSuffix("/list_changed") { await onNotification(method) }
    }

    /// Only servers of earlier versions ask for things. Elicitation and sampling were never offered, so the answer is no.
    static func answer(_ message: JSONValue, through channel: (any MCPChannel)?, version: String? = nil) async {
        var answer: JSONValue = ["jsonrpc": "2.0", "id": message["id"] ?? .null]
        switch message["method"]?.string {
        case "ping": answer = answer.setting("result", [:])
        case "elicitation/create": answer = answer.setting("result", ["action": "decline"])
        default: answer = answer.setting("error", ["code": -32_601, "message": "Not supported"])
        }
        try? await channel?.send(answer, version: version)
    }

    /// All the pages of a list.
    func list(_ method: String, _ key: String, limit: Int = toolLimit) async throws -> (items: [JSONValue], lifetime: TimeInterval?) {
        var items: [JSONValue] = [], cursor: JSONValue?, seen: Set<JSONValue> = [], lifetime: TimeInterval?
        repeat {
            let page = try await call(method, cursor.map { ["cursor": $0] } ?? [:])
            items += page[key]?.array ?? []
            lifetime = page["ttlMs"]?.number.map { $0 / 1_000 }
            cursor = page["nextCursor"].flatMap { $0.string == nil ? nil : $0 }
            // A server that repeats a cursor would keep us here for ever.
            if let next = cursor, !seen.insert(next).inserted { break }
        } while cursor != nil && items.count < limit
        return (Array(items.prefix(limit)), lifetime)
    }

    static func readable(_ error: any Error) -> any Error {
        guard let error = error as? MCPChannelError else { return error }
        return switch error {
        case .ended: AsterError(.network, L("El servidor se ha cerrado antes de responder."))
        case .sessionLost: AsterError(.network, L("El servidor ha cerrado la sesión. Vuelve a intentarlo."))
        case .status(let status): AsterError(status >= 500 ? .server : .invalidResponse, LF("El servidor ha respondido con el error %@.", "\(status)"))
        case .answer(let code, let message, _): AsterError(code == -32_602 ? .invalidInput : .server, LF("El servidor dice: %@", message.isEmpty ? "error \(code)" : message))
        }
    }
}

enum MCPText {
    /// Text written by a server: short, and without characters a person cannot see but a model reads.
    static func clean(_ text: String, limit: Int) -> String {
        let visible = text.unicodeScalars.filter { scalar in
            switch scalar.properties.generalCategory {
            case .control: scalar == "\n" || scalar == "\t"
            case .format, .privateUse, .unassigned, .surrogate: false
            default: true
            }
        }
        return String(String.UnicodeScalarView(visible)).clipped(limit)
    }
}
