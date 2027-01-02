import AsterAgent
import AsterKit
import AsterMac
import Foundation

/// Runs a conversation: a chat goes to the agent and a mission to the engine that plans and shares it out.
nonisolated struct LiveAgent: AgentRunning {
    let agent: LumiTurns, missions: MissionEngine, store: any WorkspaceStore, voice: LiveVoice

    func run(_ turn: AgentTurn) -> AsyncThrowingStream<AgentEvent, Error> {
        guard turn.feature == "mission" else { return voice.readsReplies ? voice.reading(agent.run(turn)) : agent.run(turn) }
        return AsyncThrowingStream { feed in
            let work = Task {
                do { try await follow(turn) { feed.yield($0) }; feed.finish() } catch { feed.finish(throwing: error) }
            }
            feed.onTermination = { reason in
                guard case .cancelled = reason else { return }
                work.cancel()
                Task { await stop(conversation: turn.conversation) }
            }
        }
    }
    func stop(conversation: UUID) async {
        if let mission = try? await missions.mission(conversation), [.planning, .planned, .running, .paused].contains(mission.status) { try? await missions.stop(conversation) }
        await agent.stop(conversation: conversation)
    }

    private func follow(_ turn: AgentTurn, _ send: @Sendable (AgentEvent) -> Void) async throws {
        let id = turn.conversation
        if let mission = try await missions.mission(id) {
            switch mission.status {
            case .planning, .planned, .running, .paused:
                if let text = turn.message?.text { try await missions.steer(id, text) }
                if mission.status == .planned || mission.status == .paused { try await missions.start(id) }
            case .completed, .stopped, .failed:
                // Once it has ended, what the person writes is a question about the result.
                guard turn.message == nil else {
                    var turn = turn
                    turn.feature = "chat"
                    for try await event in agent.run(turn) { send(event) }
                    return
                }
                try await missions.start(id)
            }
        } else {
            let project = try await store.conversation(id)?.project
            _ = try await missions.create(goal: turn.message?.text ?? "", conversation: id, message: turn.message, project: project, route: turn.route, webSearch: turn.webSearch, start: true)
        }
        for await event in await missions.events(id) {
            try Task.checkCancellation()
            switch event {
            case .agent(nil, .finished): break
            case .agent(nil, let event): send(event)
            case .activity(_, let text): send(.activity(text))
            case .waiting(_, let request): send(.waiting(request))
            case .mission(let mission):
                guard let status = mission.status.ended else { continue }
                send(.finished(status))
                return
            case .agent, .item, .spent: break
            }
        }
    }
}
nonisolated extension Mission.Status {
    /// How the run ended, or nil while something can still happen by itself.
    var ended: RunStatus? {
        switch self { case .planning, .planned, .running: nil; case .paused: .idle; case .completed: .completed; case .stopped: .stopped; case .failed: .failed }
    }
}

nonisolated struct LiveMissions: MissionControlling {
    let missions: MissionEngine
    /// Where Aster leaves the files it makes.
    let folder: URL

    func plan(of conversation: UUID) async -> MissionPlan? {
        guard let mission = try? await missions.mission(conversation) else { return nil }
        let steps = mission.items.map { MissionStep(id: $0.id, title: $0.title, assignee: $0.model?.model ?? $0.tier.name, status: $0.state.run, cost: $0.spent.cost) }
        let end = mission.ended?.addingTimeInterval(60) ?? .distantFuture
        let files = FolderShelf.entries(in: folder).filter { $0.modified >= mission.created && $0.modified <= end }
        return MissionPlan(steps: steps, cost: mission.spent.cost, budget: mission.budget.usd, files: files, paused: mission.status == .paused, notice: mission.notice)
    }
    func changes(of conversation: UUID) -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { feed in
            let work = Task {
                for await event in await missions.events(conversation) {
                    switch event { case .mission, .item, .spent: feed.yield(); case .activity, .waiting, .agent: break }
                }
                feed.finish()
            }
            feed.onTermination = { _ in work.cancel() }
        }
    }
    func pause(_ conversation: UUID) async { try? await missions.pause(conversation) }
    func resume(_ conversation: UUID) async { try? await missions.start(conversation) }
    func limit(_ conversation: UUID, to budget: Double?) async { try? await missions.setBudget(conversation, MissionBudget(usd: budget)) }
}
nonisolated extension MissionItem.State {
    var run: RunStatus {
        switch self {
        case .pending: .idle
        case .running, .reviewing: .running
        case .waiting: .waitingForUser
        case .done, .flawed: .completed
        case .failed: .failed
        case .skipped, .stopped: .stopped
        }
    }
}

nonisolated struct LiveSkills: SkillListing {
    let library: SkillLibrary, connectors: MCPManager
    func skills() async -> [SkillInfo] { await library.skills().map { SkillInfo(id: $0.name, title: $0.title, summary: $0.summary) } }
    func instructions(for skill: String) async -> String? { await library.instructions(for: skill) }
    func requests() async -> [ReadyRequest] {
        var found: [ReadyRequest] = []
        for status in await connectors.status() where status.server.enabled {
            found += ((try? await connectors.prompts(status.id)) ?? []).map { ReadyRequest(connector: $0.server, name: $0.name, title: $0.title, summary: status.server.name) }
        }
        return found
    }
    func text(of request: ReadyRequest) async throws -> String { try await connectors.text(of: request.name, from: request.connector) }
}

nonisolated struct LiveAgenda: AgendaProviding {
    let events: EventStore
    func events(from: Date, to: Date) async -> [AgendaItem]? {
        guard Permission.calendar.status == .granted else { return nil }
        return try? await events.events(from: from, to: to).map {
            AgendaItem(id: $0.id, title: $0.title, start: $0.start, end: $0.end, allDay: $0.allDay, place: $0.location, link: Self.link($0.url))
        }
    }
    func changes() -> AsyncStream<Void> { events.changes() }
    /// Whoever sent the invitation wrote the address: only a web page may open.
    private static func link(_ text: String) -> URL? { URL(string: text).flatMap { ["https", "http"].contains($0.scheme?.lowercased()) ? $0 : nil } }
}

/// Tells the agent which files the project has and where they are.
nonisolated struct ProjectFilesHook: TurnHook {
    let shelf: FolderShelf, root: URL
    func prepare(_ turn: AgentTurn, conversation: Conversation) async -> TurnAddition? {
        guard let project = conversation.project else { return nil }
        let files = await shelf.files(project: project)
        guard !files.isEmpty else { return nil }
        let names = files.prefix(40).map { "- " + $0.name.replacingOccurrences(of: "\n", with: " ") }.joined(separator: "\n")
        return TurnAddition(instructions: "The project's files are in \(root.appending(path: project.uuidString).path):\n\(names)" + (files.count > 40 ? "\n…and \(files.count - 40) more." : ""))
    }
}

/// The microphone of the composer.
nonisolated struct LiveDictation: Dictating {
    let voice: LiveVoice
    func listen() -> AsyncThrowingStream<String, Error> {
        let updates = voice.listen(holding: false)
        return AsyncThrowingStream { feed in
            let work = Task {
                do {
                    for try await update in updates { switch update { case .text(let text), .finished(let text): feed.yield(text); case .preparing, .listening, .level: break } }
                    feed.finish()
                } catch { feed.finish(throwing: error) }
            }
            feed.onTermination = { _ in work.cancel() }
        }
    }
    func stop() async { voice.finish() }
}
