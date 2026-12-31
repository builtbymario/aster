import AsterKit
import Foundation

/// What the other side answered instead of a result.
struct RPCError: Error, Sendable, Hashable {
    var code: Int
    var message: String
    var data: JSONValue?
    static func methodNotFound(_ method: String) -> RPCError { .init(code: -32601, message: "Method not found: \(method)") }
}

/// JSON-RPC over the standard streams of a program, one message per line. Messages are delivered in
/// the order they came, answers included; requests from the program run on their own, so one that
/// waits for the person does not hold up the rest.
///
/// Keeps itself alive while the program runs: whoever starts it must call `stop`.
final class JSONRPCProcess: Sendable {
    struct Options: Sendable {
        /// For messages to the person: "Codex".
        var name: String
        /// Agent Client Protocol wants `"jsonrpc":"2.0"` in every message; Codex leaves it out.
        var writesVersion = true
        var lineLimit = 64 << 20
        /// Unread messages that make the program wait.
        var capacity = 256
        /// Time given to leave by itself before each stronger signal.
        var grace = Duration.seconds(2)
        var clock: any Clock<Duration> = ContinuousClock()
    }
    struct Handlers: Sendable {
        var notification: @Sendable (_ method: String, _ params: JSONValue) async -> Void = { _, _ in }
        /// Throw `RPCError` to answer with that error.
        var request: @Sendable (_ method: String, _ params: JSONValue) async throws -> JSONValue = { method, _ in throw RPCError.methodNotFound(method) }
        /// Runs once, when the program is gone, before the requests in flight fail.
        var closed: @Sendable () -> Void = {}
    }

    private struct Pending { var continuation: CheckedContinuation<JSONValue, Error>; var timer: Task<Void, Never>? }
    private struct State {
        var lastID = 0
        var pending: [Int: Pending] = [:]
        var answering: [Int: Task<Void, Never>] = [:]
        var failure: AsterError?
        var stopping: Task<Void, Never>?
    }
    private let options: Options
    private let handlers: Handlers
    private let child: ChildProcess
    private let lines: Mailbox<Data>
    private let tail = ErrorTail()
    private let exit = Latch<Int32>()
    /// Its error output has been read to the end.
    private let hasSaidAll = Latch<Void>()
    private let state = Locked(State())
    /// Writing may block while the program is busy, so it never happens on Swift's shared threads.
    private let writer: DispatchQueue

    init(_ launch: ProcessLaunch, options: Options, handlers: Handlers) throws {
        self.options = options; self.handlers = handlers
        lines = Mailbox(capacity: options.capacity)
        writer = DispatchQueue(label: "aster.rpc." + options.name)
        let exit = exit, lines = lines, tail = tail, hasSaidAll = hasSaidAll
        child = try ChildProcess(launch) { exit.resolve($0) }
        PipeReader.start(child.errors, name: "aster.rpc.errors", receive: { tail.append($0); return true }, end: { hasSaidAll.resolve(()) })
        let splitter = Locked(LineSplitter(limit: options.lineLimit))
        PipeReader.start(child.output, name: "aster.rpc.output", receive: { bytes in
            var ready: [Data] = []
            do { try splitter.withLock { try $0.feed(bytes) { ready.append($0) } } } catch { return false }
            return ready.allSatisfy(lines.put)
        }, end: {
            splitter.withLock { $0.finish { _ = lines.put($0) } }
            lines.close()
        })
        Task { await self.run() }
    }

    /// How many calls have been numbered.
    var sent: Int { state.withLock { $0.lastID } }

    // MARK: Sending

    /// `timeout` nil waits as long as it takes: a turn may think for many minutes.
    func request(_ method: String, _ params: JSONValue = [:], timeout: Duration? = .seconds(60)) async throws -> JSONValue {
        let id = state.withLock { $0.lastID += 1; return $0.lastID }
        let line = message(["id": .int(id), "method": .string(method), "params": params])
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let failure: AsterError? = state.withLock {
                    if $0.failure == nil { $0.pending[id] = Pending(continuation: continuation, timer: timeout.map { timer(id, method, $0) }) }
                    return $0.failure
                }
                if let failure { return continuation.resume(throwing: failure) }
                // Cancelled before the entry existed: the handler below found nothing to settle.
                if Task.isCancelled { return settle(id, .failure(CancellationError())) }
                writer.async { [self] in _ = child.write(line) }
            }
        } onCancel: { settle(id, .failure(CancellationError())) }
    }
    func notify(_ method: String, _ params: JSONValue? = nil) {
        send(["method": .string(method)].merging(params.map { ["params": $0] } ?? [:]) { $1 })
    }
    private func send(_ fields: [String: JSONValue]) {
        let line = message(fields)
        // A failed write needs no answer here: the program has gone, and `run` tells everyone.
        writer.async { [self] in _ = child.write(line) }
    }
    private func message(_ fields: [String: JSONValue]) -> Data {
        var fields = fields
        if options.writesVersion { fields["jsonrpc"] = "2.0" }
        var line = JSONValue.object(fields).data()
        line.append(0x0A)
        return line
    }
    private func timer(_ id: Int, _ method: String, _ limit: Duration) -> Task<Void, Never> {
        Task { [weak self, clock = options.clock, name = options.name] in
            guard (try? await clock.sleep(for: limit)) != nil else { return }
            self?.settle(id, .failure(AsterError(.timeout, LF("«%@» no responde. Vuelve a intentarlo; si sigue igual, ábrelo por separado para ver qué le pasa.", name))))
        }
    }
    private func settle(_ id: Int, _ result: Result<JSONValue, Error>) {
        guard let pending = state.withLock({ $0.pending.removeValue(forKey: id) }) else { return }
        pending.timer?.cancel()
        pending.continuation.resume(with: result)
    }

    // MARK: Receiving

    private func run() async {
        let unread = Task { [exit, lines, clock = options.clock, grace = options.grace] in
            // A helper that escaped the group can keep the pipe open after the program has gone.
            _ = await exit.wait()
            try? await clock.sleep(for: grace)
            lines.close()
        }
        while let line = await lines.next() { await receive(line) }
        unread.cancel()
        // Without output there is nothing left to talk to, even if it still runs.
        stop()
        _ = await exit.wait()
        // Its last words explain why it went, and they come through another pipe.
        let patience = Task { [hasSaidAll, clock = options.clock, grace = options.grace] in
            try? await clock.sleep(for: grace)
            hasSaidAll.resolve(())
        }
        await hasSaidAll.wait()
        patience.cancel()
        close()
    }
    private func receive(_ line: Data) async {
        guard let value = try? JSONValue(parsing: line), value.object != nil else {
            // Some programs print a greeting or a plain error before or between messages.
            line.withUnsafeBytes { tail.append($0) }
            tail.newline()
            return
        }
        guard let method = value["method"]?.string else { return answer(value) }
        let params = value["params"] ?? [:]
        guard let id = value["id"], !id.isNull else { return await handlers.notification(method, params) }
        serve(id, method, params)
    }
    private func answer(_ value: JSONValue) {
        guard let id = value["id"]?.int else { return }
        if let error = value["error"], !error.isNull {
            settle(id, .failure(RPCError(code: error["code"]?.int ?? 0, message: error["message"]?.string ?? "", data: error["data"])))
        } else { settle(id, .success(value["result"] ?? .null)) }
    }
    private func serve(_ id: JSONValue, _ method: String, _ params: JSONValue) {
        state.withLock { state in
            guard state.failure == nil else { return }
            state.lastID += 1
            let key = state.lastID
            state.answering[key] = Task {
                var reply: [String: JSONValue] = ["id": id]
                do { reply["result"] = try await handlers.request(method, params) } catch {
                    let problem = error as? RPCError ?? RPCError(code: -32603, message: "Internal error")
                    reply["error"] = ["code": .int(problem.code), "message": .string(problem.message)]
                }
                if self.state.withLock({ $0.answering.removeValue(forKey: key) }) != nil { send(reply) }
            }
        }
    }

    // MARK: Ending

    /// Closes the program's input so it leaves by itself, then asks, then insists. Returns at once.
    func stop() {
        state.withLock { state in
            guard state.stopping == nil, child.exitStatus == nil else { return }
            writer.async { [child] in child.closeInput() }
            state.stopping = Task { [child, clock = options.clock, grace = options.grace] in
                for force in [false, true] {
                    guard (try? await clock.sleep(for: grace)) != nil else { return }
                    child.signal(force: force)
                }
            }
        }
    }
    /// Waits until the program has gone and every call has been answered.
    func waitUntilClosed() async { await closed.wait() }
    private let closed = Latch<Void>()

    private func close() {
        let failure = AsterError(.server, closingMessage())
        let (pending, answering, stopping) = state.withLock { state in
            defer { state.pending = [:]; state.answering = [:]; state.failure = failure }
            return (state.pending.values, state.answering.values, state.stopping)
        }
        stopping?.cancel()
        writer.async { [child] in child.closeInput() }
        answering.forEach { $0.cancel() }
        handlers.closed()
        for call in pending { call.timer?.cancel(); call.continuation.resume(throwing: failure) }
        closed.resolve(())
    }
    private func closingMessage() -> String {
        guard let reason = tail.lastLine else { return LF("«%@» se ha cerrado antes de responder. Vuelve a intentarlo.", options.name) }
        return LF("«%@» se ha cerrado antes de responder. Dice: %@", options.name, reason)
    }
}
