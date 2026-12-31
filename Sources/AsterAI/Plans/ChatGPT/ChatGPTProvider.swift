import AsterKit
import Foundation

/// Models paid with the person's ChatGPT plan, through OpenAI's public API and nothing else.
struct ChatGPTProvider: ModelProvider, ModelListing {
    static let preset = ProviderPreset("chatgpt", "ChatGPT", kind: .plan, wire: .custom, baseURL: "", auth: .custom, docsURL: "https://openai.com/policies/sign-in-with-chatgpt-terms/",
                                       models: .manual, note: "Usa tu plan de ChatGPT. Los límites son los de tu plan y se comparten con el resto de apps.", catalog: "openai")
    /// Functions travel inside a namespace on this route.
    private static let namespace = "aster"

    let id: String
    let kind = ConnectionKind.plan
    private let session: ChatGPTSession
    private let transport: any HTTPTransport
    private let directory: ModelDirectory
    private let userAgent: String
    private let allowsBackground: Bool
    private let codec: ResponsesCodec

    init(_ context: ProviderFactory.Context, session: ChatGPTSession) {
        id = context.connection.id
        self.session = session
        transport = context.transport; directory = context.directory; userAgent = context.userAgent
        allowsBackground = context.connection.allowsBackground
        codec = ResponsesCodec(quirks: .init { $0.maxOutputTokens = false; $0.cacheKey = false }, provider: context.connection.id)
    }

    func refusal(for context: UsageContext) -> String? { PlanRules.background(context, isAllowed: allowsBackground, name: "ChatGPT") }

    // MARK: Models

    func models() async throws -> [ModelInfo] { try await list(etag: nil).records?.map(\.info) ?? [] }
    func list(etag: String?) async throws -> ModelList {
        let (_, chunks) = try await open(model: "") { HTTPRequest("GET", try ChatGPT.url(ChatGPT.api + "/models"), headers: $0, idleTimeout: 60) }
        let answer = try JSONValue(parsing: try await WireProvider.read(chunks, limit: 8 << 20))
        guard let models = answer["models"]?.array else { throw AsterError(.invalidResponse, L("ChatGPT ha respondido algo que Aster no entiende. Actualiza Aster.")) }
        return ModelList(records: models.compactMap { model in
            guard let slug = model["slug"]?.string, model["visibility"] == "list" else { return nil }
            return ModelRecord(ModelInfo(ref: ModelRef(provider: id, model: slug), name: model["display_name"]?.string ?? ModelNames.readable(slug)), isDescribed: false)
        })
    }

    // MARK: Answers

    func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, Error> {
        AsyncThrowingStream { continuation in
            let work = Task {
                do { try await run(request) { continuation.yield($0) }; continuation.finish() }
                catch let failure as ProviderFailure { continuation.finish(throwing: Self.explain(failure, model: request.model)) }
                catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }
    private func run(_ request: ModelRequest, _ emit: (ModelEvent) -> Void) async throws {
        let body = Self.grouped(try codec.encode(request, record: directory.record(ModelRef(provider: id, model: request.model)), continues: false))
        let (_, chunks) = try await open(model: request.model) {
            var call = HTTPRequest.json("POST", try ChatGPT.url(ChatGPT.api + codec.path), headers: $0.merging(["Accept": "text/event-stream"]) { $1 }, body)
            call.idleTimeout = 300
            return call
        }
        var decoder = codec.decoder()
        for try await event in chunks.serverSentEvents() { try decoder.read(event, emit) }
        try decoder.finish(emit)
    }
    /// Sends with a valid token; if the API refuses it all the same, renews it once.
    private func open(model: String, _ build: ([String: String]) throws -> HTTPRequest) async throws -> (HTTPResponse, AsyncThrowingStream<Data, Error>) {
        var rejected: String?
        while true {
            let token = try await session.token(rejected: rejected)
            let (response, chunks) = try await transport.open(try build(["Authorization": "Bearer " + token, "User-Agent": userAgent]))
            if (200..<300).contains(response.status) { return (response, chunks) }
            let text = try await WireProvider.read(chunks, limit: 1 << 18)
            let failure = ProviderFailure(status: response.status, headers: response.headers, body: try? JSONValue(parsing: text), now: Date())
            guard response.status == 401, rejected == nil, !failure.codes.contains("subscription_sharing_invalid_user") else { throw failure }
            rejected = token
        }
    }

    /// Puts the functions, and the calls already made, inside Aster's namespace.
    static func grouped(_ body: JSONValue) -> JSONValue {
        let tools = body["tools"]?.array ?? [], functions = tools.filter { $0["type"] == "function" }
        guard !functions.isEmpty || body["input"]?.array?.contains(where: { $0["type"] == "function_call" }) == true else { return body }
        var result = body
        if !functions.isEmpty {
            let group: JSONValue = ["type": "namespace", "name": .string(namespace), "description": "Tools of the app the person is using.", "tools": .array(functions)]
            result = result.setting("tools", .array([group] + tools.filter { $0["type"] != "function" }))
        }
        return result.setting("input", .array((body["input"]?.array ?? []).map { $0["type"] == "function_call" ? $0.setting("namespace", .string(namespace)) : $0 }))
    }

    /// The errors of this route, which are about the plan and not about a key.
    static func explain(_ failure: ProviderFailure, model: String) -> AsterError {
        func has(_ name: String) -> Bool { failure.codes.contains("subscription_sharing_" + name) }
        if has("usage_limit_exceeded") {
            return AsterError(.quotaExceeded, LF("Has llegado al límite de tu plan de ChatGPT. Mira cuándo se renueva en %@ o elige otro modelo.", ChatGPT.usagePage), retryAfter: failure.retryAfter)
        }
        if has("user_not_eligible") || failure.codes.contains(where: { $0.hasPrefix("chatpass_v2_") }) {
            return AsterError(.denied, L("Tu cuenta o tu organización de ChatGPT no permite usar el plan en otras apps. Usa una clave de API u otra conexión."))
        }
        if has("usage_unavailable") || has("user_unavailable") { return AsterError(.server, L("ChatGPT no puede comprobar tu plan ahora mismo. Vuelve a intentarlo en unos minutos.")) }
        if has("unsupported_capability") || has("route_not_supported") { return AsterError(.unsupported, LF("El plan de ChatGPT no admite esta petición con %@. Prueba con otro modelo o con una clave de API.", model)) }
        if has("invalid_user") || failure.status == 401 { return AsterError(.unauthorized, L("La sesión de ChatGPT ha terminado. Vuelve a entrar en Ajustes › Modelos y planes.")) }
        if failure.status == 403 { return AsterError(.denied, L("ChatGPT no permite esta petición con tu cuenta, tu plan o tu región. Usa una clave de API u otra conexión.")) }
        return failure.error(provider: "ChatGPT", model: model)
    }
}
