import AsterAgent
import AsterAI
import AsterKit
import AsterPolicy
import Foundation

/// One task from start to finish: the same engine, tools and rules as the app, without a window.
struct RunCommand {
    private let request: String
    private let model: ModelRef?
    private let folder: URL?
    private let writable: Bool
    private let policy: ManagedPolicy
    private static let fileTools: Set<String> = ["write_file", "edit_file", "write_document", "write_spreadsheet"]

    init(_ arguments: inout Arguments) throws {
        if let name = try arguments.option("--model") {
            guard let ref = ModelRef(name) else { throw AsterError(.invalidInput, L("Escribe el modelo como conexión/modelo. Los verás con aster models.")) }
            model = ref
        } else { model = nil }
        folder = try arguments.option("--folder").map { URL(fileURLWithPath: $0).standardizedFileURL }
        writable = arguments.flag("--write")
        policy = try arguments.option("--policy").map { try PolicyFile($0).reading.policy } ?? ManagedPolicy()
        var text = try arguments.text()
        if text.isEmpty, !Terminal.isInteractive { text = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self) }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AsterError(.invalidInput, L("Di qué quieres que haga: aster run \"resume este texto\"")) }
        request = text
    }

    func run() async throws -> Int32 {
        let models = try await Models.fromEnvironment()
        let gate = PolicyEngine(mdm: policy)
        try await gate.load()
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("aster-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let grants = folder.map { [FileGrant(folder: $0, writable: writable)] } ?? []
        let tools = BuiltInTools(store: models.store, files: FileAccess(ownFolder: scratch, grants: { grants }),
                                 web: WebAccess(transport: URLSessionTransport(), guarding: { await gate.webGuard() }), managed: { await gate.managed() })
        // `--write` is the person's approval for the files of that folder, which FileAccess keeps to. A company that wants every change confirmed still gets it.
        let approvals = TerminalApprovals(granted: writable && policy.alwaysAskForWrites != true ? Self.fileTools : [])
        var options = AgentOptions()
        options.titles = false
        options.learning = false
        let engine = AgentEngine(models: ModelRouter(catalog: models.catalog, connections: models.connections, gate: gate), store: models.store, gate: gate,
                                 approvals: approvals, tools: [tools], options: options)
        let conversation = Conversation()
        try await models.store.save(conversation)
        let turn = AgentTurn(conversation: conversation.id, message: ChatMessage(role: .user, text: request), route: model.map { .exact($0) }, webSearch: true)
        return try await show(engine.run(turn))
    }

    private func show(_ events: AsyncThrowingStream<AgentEvent, Error>) async throws -> Int32 {
        var spent: Double?, tokens = 0, end = RunStatus.failed
        for try await event in events {
            switch event {
            case .text(_, let text): Terminal.write(text)
            case .toolStarted(_, let title): Terminal.note("· " + Terminal.plain(title))
            case .toolFinished(let result, _) where result.isError: Terminal.note("  " + Terminal.plain(String(result.output.prefix(300))))
            case .usage(let usage, let cost): tokens = usage.input + usage.output; spent = cost
            case .finished(let status): end = status
            default: break
            }
        }
        Terminal.write("\n")
        Terminal.note(spent.map { LF("%@ tokens, %@ dólares", String(tokens), String(format: "%.4f", $0)) } ?? LF("%@ tokens", String(tokens)))
        return end == .completed ? 0 : 1
    }
}
