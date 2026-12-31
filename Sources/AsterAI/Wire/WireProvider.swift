import AsterKit
import Foundation

/// Models that also say what is known about each one, for the catalog.
protocol ModelListing: Sendable {
    func list(etag: String?) async throws -> ModelList
}
struct ModelList: Sendable {
    /// nil: nothing changed since the given etag.
    var records: [ModelRecord]?
    var etag: String?
}

/// Any connection that speaks one of the known protocols over HTTP.
struct WireProvider: ModelProvider, ModelListing {
    let id: String
    let kind: ConnectionKind
    private let context: ProviderFactory.Context
    private let endpoint: Endpoint

    init(_ context: ProviderFactory.Context) throws {
        id = context.connection.id
        self.context = context
        endpoint = try Endpoint(context)
        kind = endpoint.kind
    }

    func models() async throws -> [ModelInfo] { try await list(etag: nil).records?.map(\.info) ?? [] }
    func list(etag: String?) async throws -> ModelList { try await ModelLister(endpoint: endpoint).list(etag: etag) }
    func quota() async throws -> QuotaSnapshot? { try await QuotaReader(endpoint: endpoint).read() }

    func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, Error> {
        let scope = RequestScope.context
        return AsyncThrowingStream { continuation in
            let work = Task {
                do {
                    try await RequestScope.$context.withValue(scope) { try await run(request) { continuation.yield($0) } }
                    continuation.finish()
                } catch let failure as ProviderFailure {
                    continuation.finish(throwing: failure.error(provider: endpoint.name, model: request.model))
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }

    // MARK: One answer

    /// Rounds a provider may pause to go on with its own tools.
    private static let maximumRounds = 8

    private func run(_ original: ModelRequest, _ emit: (ModelEvent) -> Void) async throws {
        var request = original
        let record = context.directory.record(ModelRef(provider: id, model: request.model))
        let (codec, prefix) = try codec(for: record)
        var spent = TokenUsage(), round = TokenUsage(), written: [ContentPart] = []
        for turn in 0..<Self.maximumRounds {
            let chunks = try await open(&request, codec: codec, prefix: prefix, record: record, continues: turn > 0, emit)
            var decoder = codec.decoder()
            let forward: (ModelEvent) -> Void = { event in
                if case .usage(let usage) = event { round = usage; emit(.usage(spent + usage)) } else { emit(event) }
                if original.webSearch { Self.keep(event, in: &written) }
            }
            for try await event in chunks.serverSentEvents() { try decoder.read(event, forward) }
            guard decoder.wantsContinuation else { return try decoder.finish(forward) }
            spent = spent + round; round = TokenUsage()
            request.messages = original.messages + [ChatMessage(role: .assistant, parts: written)]
        }
        emit(.finished(.length))
    }
    /// The turn so far, to hand it back when the provider pauses.
    private static func keep(_ event: ModelEvent, in parts: inout [ContentPart]) {
        switch event {
        case .text(let text): if case .text(let earlier)? = parts.last { parts[parts.count - 1] = .text(earlier + text) } else { parts.append(.text(text)) }
        case .opaque(let provider, let value): parts.append(.opaque(provider: provider, value))
        case .toolCall(let call): parts.append(.toolCall(call))
        default: break
        }
    }

    private func codec(for record: ModelRecord?) throws -> (any WireCodec, prefix: String) {
        switch context.preset.wire {
        case .anthropic(let quirks): (AnthropicCodec(quirks: quirks, provider: id), "")
        case .responses(let quirks): (ResponsesCodec(quirks: quirks, provider: id), "")
        case .chat(let quirks): (ChatCodec(quirks: quirks, provider: id), "")
        case .gemini: (GeminiCodec(provider: id), "")
        case .hub: HubProtocol.codec(vendor: record?.vendor, provider: id)
        case .custom: throw AsterError(.unsupported, LF("«%@» no se puede usar en esta versión de Aster.", endpoint.name))
        }
    }

    private func open(_ request: inout ModelRequest, codec: any WireCodec, prefix: String, record: ModelRecord?, continues: Bool, _ emit: (ModelEvent) -> Void) async throws -> AsyncThrowingStream<Data, Error> {
        let identity = try await endpoint.headers()
        while true {
            var headers = codec.headers(for: request).merging(["Accept": "text/event-stream"]) { own, _ in own }
            if context.preset.wire == .hub { headers.merge(HubProtocol.headers) { $1 } }
            headers.merge(identity) { $1 }
            let body = try codec.encode(request, record: record, continues: continues)
            var call = HTTPRequest.json("POST", try endpoint.url(prefix + codec.path), headers: headers, body)
            // A local server may spend minutes loading a model or reading a long prompt in silence.
            call.idleTimeout = kind == .local ? 900 : 300
            let (response, chunks) = try await context.transport.open(call)
            let now = Date()
            if (200..<300).contains(response.status) {
                if let quota = RateLimitHeaders.snapshot(response.headers, provider: id, now: now) { emit(.quota(quota)) }
                return response.headers["content-type"]?.lowercased().contains("application/json") == true ? try await Self.asEvent(chunks) : chunks
            }
            let text = try await Self.read(chunks, limit: 1 << 18)
            let failure = ProviderFailure(status: response.status, headers: response.headers, body: (try? JSONValue(parsing: text)) ?? .string(String(decoding: text.prefix(300), as: UTF8.self)), now: now)
            // A block the provider no longer accepts (another account, an edited history) must not
            // lock the conversation: send it once more without them.
            guard response.status == 400, failure.code == .invalidInput, !continues, request.removeBlocks(of: id) else { throw failure }
        }
    }
    /// Some servers ignore `stream` and answer with one document.
    private static func asEvent(_ chunks: AsyncThrowingStream<Data, Error>) async throws -> AsyncThrowingStream<Data, Error> {
        let body = try JSONValue(parsing: try await read(chunks, limit: 32 << 20)).data()
        return AsyncThrowingStream { $0.yield(Data("data: ".utf8) + body + Data("\n\n".utf8)); $0.finish() }
    }
    static func read(_ chunks: AsyncThrowingStream<Data, Error>, limit: Int) async throws -> Data {
        var data = Data()
        for try await chunk in chunks { data.append(chunk); if data.count >= limit { break } }
        return data
    }
}

extension ModelRequest {
    /// Removes a provider's own blocks from the history. Returns whether there were any.
    mutating func removeBlocks(of provider: String) -> Bool {
        var found = false
        for index in messages.indices {
            messages[index].parts.removeAll { if case .opaque(provider, _) = $0 { found = true; return true }; return false }
        }
        return found
    }
}

/// Aster Hub forwards each request to the vendor that serves the model, so the protocol follows the vendor.
enum HubProtocol {
    static func codec(vendor: String?, provider: String) -> (any WireCodec, prefix: String) {
        switch vendor {
        case "anthropic": (AnthropicCodec(provider: provider), "")
        case "openai", "azure": (ResponsesCodec(provider: provider), "/v1")
        case "xai": (ResponsesCodec(quirks: .init { $0.reasoningSummary = false }, provider: provider), "/v1")
        default: (ChatCodec(provider: provider), "/v1")
        }
    }
    static var headers: [String: String] {
        guard let context = RequestScope.context else { return [:] }
        var headers = ["x-aster-feature": context.feature]
        if let project = context.project { headers["x-aster-project"] = project.uuidString.lowercased() }
        return headers
    }
}
