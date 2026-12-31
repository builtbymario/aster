import AsterKit
import Foundation

extension AgentRun {
    /// A call that was reviewed and may run.
    private struct Ready: Sendable { var call: ToolCall; var tool: any AgentTool; var spec: ToolSpec; var title: String }
    private struct Finished: Sendable { var ready: Ready; var output: Result<ToolOutput, Error>; var milliseconds: Double }

    /// Runs the calls of one answer: neighbouring reads together, everything that changes something alone and in order.
    func run(_ calls: [ToolCall]) async throws {
        var index = 0
        while index < calls.count {
            var batch: [Ready] = []
            while index < calls.count {
                try Task.checkCancellation()
                let call = calls[index], reads = known[call.name].map { Self.reads(Self.spec(of: $0, call.arguments).effect) } ?? true
                if !reads, !batch.isEmpty { break }
                if let ready = try await review(call) { batch.append(ready) }
                index += 1
                if !reads { break }
            }
            try await execute(batch)
        }
    }

    private static func reads(_ effect: ToolEffect) -> Bool { effect == .readLocal || effect == .readExternal }
    /// The spec with the effect of this exact call, which may be stricter than the tool's usual one but never milder.
    private static func spec(of tool: any AgentTool, _ arguments: JSONValue) -> ToolSpec {
        let order: [ToolEffect] = [.readLocal, .readExternal, .writeLocal, .control, .writeExternal, .irreversible]
        var spec = tool.spec
        let exact = tool.effect(arguments)
        if let now = order.firstIndex(of: exact), let usual = order.firstIndex(of: spec.effect), now > usual { spec.effect = exact }
        return spec
    }

    // MARK: Review

    /// Decides one call. nil when it was answered without running.
    private func review(_ call: ToolCall) async throws -> Ready? {
        guard let tool = known[call.name], turn.tools?.contains(call.name) ?? true || call.name == ReadOutputTool.name else {
            return try await refuse(call, title: call.name, "There is no tool called \(call.name.shortened(to: 80)) here. Use only the tools you were given.")
        }
        let problems = SchemaCheck.problems(call.arguments, tool.spec.parameters)
        guard problems.isEmpty else { return try await refuse(call, title: call.name, "Not run, the arguments are wrong: " + problems.prefix(6).joined(separator: "; ") + ". Correct them and try again.") }
        let ready = Ready(call: call, tool: tool, spec: Self.spec(of: tool, call.arguments), title: tool.describe(call.arguments))
        if let text = loopGuard.refusal(call) { return try await refuse(call, title: ready.title, text) }

        events.yield(.toolStarted(call, title: ready.title))
        switch await env.gate.review(ready.spec, arguments: call.arguments, state: state) {
        case .allow: break
        case .ask(let reason, let canRemember):
            guard try await approve(ready, reason: reason, canRemember: canRemember) else {
                try await record(.problem(call, "The person said no. Do not try it again or look for another way to do it."), summary: L("Denegado"))
                return nil
            }
        case .handOff(let reason):
            await audit("policy.handoff", ready.spec, "handOff")
            try await record(.problem(call, "Only the person can do this step: \(reason). Tell them exactly what to do and wait."), summary: L("Te toca a ti"))
            return nil
        case .block(let reason):
            await audit("policy.block", ready.spec, "blocked")
            try await record(.problem(call, "Blocked by policy: \(reason). Do not look for another way to do it."), summary: L("Bloqueado"))
            return nil
        }
        // Before it runs, so that there is no moment, not even after a crash, in which it was read and not marked.
        if tool.returnsExternalContent { try await markExposed() }
        return ready
    }
    private func refuse(_ call: ToolCall, title: String, _ text: String) async throws -> Ready? {
        events.yield(.toolStarted(call, title: title))
        try await record(.problem(call, text))
        return nil
    }

    /// Asks the person. The question is saved first: after a restart the same one is asked again.
    private func approve(_ ready: Ready, reason: String, canRemember: Bool) async throws -> Bool {
        let question = approval.flatMap { $0.callID == ready.call.id ? $0.request : nil }
            ?? ApprovalRequest(date: env.clock.now(), conversation: conversation.id, title: ready.title, detail: Self.detail(ready.call.arguments), tool: ready.spec.name,
                               effect: ready.spec.effect, reason: reason, canRemember: canRemember && ready.spec.effect != .irreversible && !conversation.exposed)
        let pending = RunState.Approval(callID: ready.call.id, request: question)
        approval = pending
        try await env.registry.update(conversation.id) { $0.approval = pending }
        try await setStatus(.waitingForUser)
        events.yield(.waiting(question))
        let center = env.approvals
        let decision = try await abandonable { await center.ask(question) }
        await audit("approval.decision", ready.spec, decision.rawValue, actor: "user")
        if decision == .allowAlways, question.canRemember { await env.gate.remember(question) }
        approval = nil
        try await env.registry.update(conversation.id) { $0.approval = nil }
        try await setStatus(.running)
        events.yield(.resumed)
        return decision != .deny
    }
    /// Every argument in full, one per line: what the person approves is exactly what runs.
    static func detail(_ arguments: JSONValue) -> String {
        guard let object = arguments.object else { return arguments.text() }
        return object.sorted { $0.key < $1.key }.map { $0.key + ": " + ($0.value.string ?? $0.value.text()) }.joined(separator: "\n")
    }

    // MARK: Execution

    /// What the gate judges every action of this run by.
    private var state: ActionState {
        ActionState(feature: turn.feature, conversation: conversation.id, exposed: conversation.exposed, autonomy: turn.autonomy, request: request)
    }

    private func execute(_ batch: [Ready]) async throws {
        guard let first = batch.first else { return }
        let changes = !Self.reads(first.spec.effect)
        for ready in batch { begun[ready.call.id] = changes }
        if changes { try await env.registry.update(conversation.id) { $0.running.insert(first.call.id) } }
        try await withThrowingTaskGroup(of: Finished.self) { group in
            var waiting = batch.makeIterator()
            for _ in 0..<8 { if let next = waiting.next() { add(next, to: &group) } }
            while let done = try await group.next() {
                try await conclude(done)
                if let next = waiting.next() { add(next, to: &group) }
            }
        }
        if changes { try await env.registry.update(conversation.id) { $0.running.remove(first.call.id) } }
    }
    private func add(_ ready: Ready, to group: inout ThrowingTaskGroup<Finished, Error>) {
        let events = events, clock = env.clock
        let context = ToolContext(conversation: conversation.id, project: conversation.project, feature: turn.feature, state: state) { events.yield(.toolProgress(callID: ready.call.id, $0)) }
        let timeout = ready.spec.effect == .control ? nil : limits.toolTimeout
        group.addTask {
            let start = ContinuousClock.now
            var output: Result<ToolOutput, Error>
            do { output = .success(try await abandonable(timeout: timeout, clock: clock) { try await ready.tool.run(ready.call.arguments, context: context) }) } catch { output = .failure(error) }
            // Only the person's stop ends the run; a tool that gives up by itself has just failed.
            if Task.isCancelled { throw CancellationError() }
            if case .failure(is CancellationError) = output { output = .failure(AsterError(.internalError, L("La herramienta se ha interrumpido."))) }
            return Finished(ready: ready, output: output, milliseconds: start.duration(to: .now).milliseconds)
        }
    }

    private func conclude(_ done: Finished) async throws {
        let call = done.ready.call
        let result: ToolResult, summary: String?
        switch done.output {
        case .success(let output):
            let text = try await env.archive.shorten(output.text, call: call, conversation: conversation.id, limit: resultLimit)
            result = ToolResult(callID: call.id, name: call.name, output: text.isEmpty ? "(no output)" : text, images: output.images)
            summary = output.summary
        case .failure(let error):
            result = .problem(call, asterError(error).message)
            summary = nil
        }
        loopGuard.record(call, output: result.output)
        try await record(result, summary: summary)
        await audit("tool.run", done.ready.spec, result.isError ? "error" : "ok", milliseconds: done.milliseconds)
    }
    private func audit(_ action: String, _ spec: ToolSpec, _ outcome: String, milliseconds: Double? = nil, actor: String? = nil) async {
        var detail = ["effect": spec.effect.rawValue, "feature": turn.feature, "conversation": conversation.id.uuidString, "exposed": String(conversation.exposed)]
        if let milliseconds { detail["ms"] = String(Int(milliseconds)) }
        await env.audit.append(AuditEvent(date: env.clock.now(), action: action, actor: actor ?? (turn.autonomy == nil ? "aster" : "lumi"), target: spec.name, outcome: outcome, detail: detail))
    }
}
