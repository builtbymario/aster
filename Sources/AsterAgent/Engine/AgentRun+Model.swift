import AsterKit
import AsterPolicy
import Foundation

extension AgentRun {
    private struct Prepared { var request: ModelRequest; var route: ModelRoute; var restorer: StreamRestorer; var estimated: Int }
    private struct Ending { var reason: FinishReason?; var error: Error?; var usage = TokenUsage() }

    /// Asks the model once and saves what it answers. An answer cut by its length or by the network goes
    /// on inside the same message, so the person sees one answer.
    func respond(nudge first: String?) async throws -> Reply {
        let route = turn.route ?? conversation.route ?? .automatic(turn.feature == "mission" ? .deep : .balanced)
        var nudge = first, effort = turn.effort ?? conversation.effort
        var cuts = 0, breaks = 0, compacted = false
        var reply: Reply?
        let date = nextDate()
        while true {
            try Task.checkCancellation()
            let models = env.models
            let model = try await abandonable { try await models.resolve(route) }
            let info = await models.info(for: model)
            var current = reply ?? Reply(model: model)
            if reply == nil { events.yield(.started(message: current.id, model: model)) }
            let before = current
            let prepared = try await prepare(model, info, route: route, partial: current, nudge: nudge, effort: effort, compact: compacted && reply == nil)
            let end = await consume(prepared, into: &current, date: date)
            current.close()
            spending.add(end.usage, cost: end.usage == TokenUsage() ? 0 : info?.pricing.map(end.usage.cost))
            env.readings.counted(model, estimated: prepared.estimated, real: end.usage.input)
            if end.usage != TokenUsage() { events.yield(.usage(spending.usage, cost: spending.cost)) }

            if Task.isCancelled { try await savePartial(current, date); throw CancellationError() }
            if let error = end.error {
                let problem = asterError(error)
                if problem.code == .contextTooLong, !compacted {
                    env.readings.refused(model, tokens: prepared.estimated)
                    compacted = true
                    reply = nil
                    continue
                }
                if problem.isTransient, current.hasText, breaks < 2 {
                    breaks += 1
                    current.keepReadable()
                    reply = current; nudge = Prompts.continueCut
                    try await env.clock.sleep(min(problem.retryAfter ?? 1, 30))
                    continue
                }
                try await savePartial(current, date)
                throw problem
            }
            if end.reason == .refusal { try await savePartial(current, date); throw AsterError.refused }
            if end.reason == .length, current.calls.isEmpty, cuts < 3 {
                cuts += 1
                let wrote = current.readable != before.readable && current.hasText
                reply = wrote ? current : before
                nudge = wrote ? Prompts.continueCut : Prompts.answerShorter
                if !wrote { effort = effort?.lower ?? .low }
                continue
            }
            if end.reason == .length, current.calls.isEmpty { current.append(text: "\n\n" + L("(La respuesta se ha cortado por su longitud. Escribe «sigue» para continuar.)")); current.close() }
            // An answer with nothing to read or run is not stored: replaying it would be refused.
            if current.hasText || !current.calls.isEmpty { try await append(ChatMessage(id: current.id, role: .assistant, parts: current.parts, date: date, model: model)) }
            return current
        }
    }

    private func savePartial(_ reply: Reply, _ date: Date) async throws {
        guard reply.hasText else { return }
        let message = ChatMessage(id: reply.id, role: .assistant, parts: reply.readable, date: date, model: reply.model)
        await shielded { try? await self.append(message) }
    }

    // MARK: The request

    private func prepare(_ model: ModelRef, _ info: ModelInfo?, route: ModelRoute, partial: Reply, nudge: String?, effort: Effort?, compact: Bool) async throws -> Prepared {
        let policy = await env.gate.managed()
        let capabilities = info?.capabilities ?? []
        let tools = await offered(capabilities, policy)
        let budget = ContextBudget(info, learned: env.readings.window(model))
        resultLimit = budget.toolResult
        let scale = env.readings.scale(model)
        let fixed = Tokens.estimate(instructions) + Tokens.estimate(tools)
        func messages() async -> [ChatMessage] {
            var view = transcript
            if !partial.parts.isEmpty { view.messages.append(ChatMessage(id: partial.id, role: .assistant, parts: partial.parts, date: nextDate(), model: model)) }
            return await attachments.readable(view.rendered(isExternal: isExternal, capabilities: capabilities, nudge: nudge), opensPDF: capabilities.contains(.files))
        }
        var outgoing = await messages(), estimated = fixed + Tokens.estimate(outgoing)
        if compact || Double(estimated) * scale > Double(budget.limit) {
            try await shorten(keep: max(500, Int(Double(budget.recent) / scale) - fixed))
            outgoing = await messages(); estimated = fixed + Tokens.estimate(outgoing)
        }
        if Double(estimated) * scale > Double(budget.usable) {
            outgoing = ContextBuilder.fit(outgoing, tokens: max(500, Int(Double(budget.usable) / scale) - fixed))
            estimated = fixed + Tokens.estimate(outgoing)
        }
        let local = await env.models.isLocal(model)
        var system = instructions
        if !local { system = await redactor.redact(system); outgoing = await redactor.redact(outgoing) }
        let request = ModelRequest(model: model.model, instructions: system, messages: outgoing, tools: tools, effort: effort,
                                   // The provider searches on its side, where a list of allowed sites cannot be enforced.
                                   webSearch: turn.webSearch && policy.allowedWebHosts == nil && policy.blockedWebHosts == nil,
                                   cacheKey: conversation.id.uuidString)
        // A local model is asked by name, so that nothing unredacted can fall back to a cloud one.
        return Prepared(request: request, route: local ? .exact(model) : route, restorer: StreamRestorer(local ? [:] : await redactor.originals), estimated: estimated)
    }

    private func shorten(keep: Int) async throws {
        events.yield(.activity(L("Resumiendo lo anterior")))
        let compactor = Compactor(quick: env.quick, store: env.store, attachments: env.attachments)
        let context = UsageContext(feature: "system", conversation: conversation.id, project: conversation.project)
        guard let done = try await compactor.compact(transcript, of: conversation.id, keep: keep, isExternal: isExternal, context: context) else { return }
        transcript = done.transcript
        for answer in done.answers { spending.add(answer.usage, cost: answer.cost, isStep: false) }
    }

    /// The tools to offer now, by name so that equal sets give equal requests.
    private func offered(_ capabilities: ModelCapabilities, _ policy: ManagedPolicy) async -> [ToolSpec] {
        guard capabilities.isEmpty || capabilities.contains(.tools) else { return [] }
        var specs: [String: ToolSpec] = [:]
        for provider in env.providers {
            // A named set is looked up among all of them: the short list may not include it.
            let listed = turn.tools == nil ? await provider.tools(feature: turn.feature, conversation: conversation.id) : await provider.tools()
            for tool in listed where specs[tool.spec.name] == nil && allows(tool.spec, policy) {
                specs[tool.spec.name] = tool.spec
                known[tool.spec.name] = tool
            }
        }
        if !specs.isEmpty, let reader = known[ReadOutputTool.name] { specs[ReadOutputTool.name] = reader.spec }
        return specs.values.sorted { $0.name < $1.name }
    }
    /// Leaves out what the gate would always refuse. The gate still decides every call.
    private func allows(_ spec: ToolSpec, _ policy: ManagedPolicy) -> Bool {
        if let chosen = turn.tools, !chosen.contains(spec.name) { return false }
        if spec.effect == .control, policy.allowMacControl == false { return false }
        return switch turn.autonomy {
        case .observe: spec.effect == .readLocal || spec.effect == .readExternal
        case .prepare: spec.effect == .readLocal || spec.effect == .readExternal || spec.effect == .writeLocal
        default: true
        }
    }

    // MARK: The answer

    private func consume(_ prepared: Prepared, into reply: inout Reply, date: Date) async -> Ending {
        var restorer = prepared.restorer, end = Ending()
        let context = UsageContext(feature: turn.feature, conversation: conversation.id, project: conversation.project)
        do {
            for try await event in env.models.stream(prepared.request, using: prepared.route, context: context) {
                switch event {
                case .text(let piece): write(restorer.push(piece), to: &reply)
                case .reasoning(let piece):
                    let shown = restorer.restore(piece)
                    reply.append(reasoning: shown)
                    events.yield(.reasoning(message: reply.id, shown))
                case .toolCallStarted: events.yield(.activity(L("Preparando una acción")))
                case .toolCall(let call):
                    write(restorer.flush(), to: &reply)
                    reply.append(.toolCall(cleaned(call, restorer)))
                case .citation(let citation): write(restorer.flush(), to: &reply); reply.append(.citation(citation))
                case .activity(let text): events.yield(.activity(text))
                case .external: try await markExposed()
                case .opaque: write(restorer.flush(), to: &reply); if case .opaque(let provider, let value) = event { reply.append(.opaque(provider: provider, value)) }
                case .usage(let latest): end.usage = end.usage.merged(latest)
                case .finished(let reason): end.reason = reason
                case .toolCallDelta, .quota: break
                }
                // Long answers are saved now and then, so that a crash loses little.
                if reply.unsaved > 4_000, reply.hasText {
                    reply.markSaved()
                    try await env.store.save(ChatMessage(id: reply.id, role: .assistant, parts: reply.readable, date: date, model: reply.model), in: conversation.id)
                }
            }
            if end.reason == nil, !Task.isCancelled { throw AsterError(.network, L("La respuesta del modelo se ha interrumpido. Inténtalo de nuevo.")) }
        } catch { end.error = error }
        write(restorer.flush(), to: &reply)
        return end
    }
    private func write(_ text: String, to reply: inout Reply) {
        guard !text.isEmpty else { return }
        reply.append(text: text)
        events.yield(.text(message: reply.id, text))
    }
    /// Results are matched by id, and some local servers repeat or omit them.
    private func cleaned(_ call: ToolCall, _ restorer: StreamRestorer) -> ToolCall {
        var call = call
        call.arguments = call.arguments.isNull ? .object([:]) : restorer.restore(call.arguments)
        if call.id.isEmpty || usedCallIDs.contains(call.id) { call.id = "call_" + UUID().uuidString.lowercased().filter { $0 != "-" }.prefix(20) }
        usedCallIDs.insert(call.id)
        return call
    }
}

extension Effort {
    var lower: Effort? { Self.allCases.firstIndex(of: self).flatMap { $0 > 0 ? Self.allCases[$0 - 1] : nil } }
}
