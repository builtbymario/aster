import AsterKit
import Foundation
import Observation

/// One conversation on screen: its messages in pages, the turn in progress and what the person can do.
@Observable final class ChatModel: Identifiable {
    let id: UUID
    private(set) var conversation: Conversation
    private(set) var rows: [TranscriptRow] = []
    private(set) var hasOlder = false
    private(set) var loaded = false
    private(set) var isRunning = false
    private(set) var stopping = false
    /// Steps, cost and files, for a mission.
    private(set) var plan: MissionPlan?
    /// Asks the transcript to move; it goes back to nil once done.
    var scrollRequest: ScrollRequest?
    let composer: ComposerModel
    let live: LiveText
    nonisolated enum ScrollRequest: Sendable { case top, bottom }

    static let page = 60
    @ObservationIgnored private(set) var messages: [ChatMessage] = []
    @ObservationIgnored private let core: AppCore
    @ObservationIgnored private var builder: TranscriptBuilder
    @ObservationIgnored private var activity: String?
    @ObservationIgnored private var failure: TurnFailure?
    /// Turns in progress: the one that answers and those of messages sent meanwhile.
    @ObservationIgnored private var runs: [UUID: Task<Void, Never>] = [:]
    /// Sent while Aster was working; each one moves to `messages` when the agent takes it.
    @ObservationIgnored private var queued: [ChatMessage] = []
    @ObservationIgnored private var following: Task<Void, Never>?
    @ObservationIgnored private var loadingOlder = false
    @ObservationIgnored private var saved = true
    /// What the mission had cost before this turn; the agent reports the whole turn each time.
    @ObservationIgnored private var costBefore = 0.0

    init(id: UUID, core: AppCore, live: LiveText = LiveText()) {
        self.id = id; self.core = core; self.live = live
        conversation = core.library.conversation(id) ?? Conversation(id: id)
        composer = ComposerModel(core: core)
        builder = TranscriptBuilder(describe: core.services.describe)
    }

    var title: String { conversation.title.isEmpty ? (conversation.kind == .mission ? L("Misión nueva") : L("Chat nuevo")) : conversation.title }
    var isEmpty: Bool { loaded && rows.isEmpty }
    var isMission: Bool { conversation.kind == .mission }

    // MARK: Loading

    /// A conversation that is not in the store until its first message.
    func begin(_ conversation: Conversation) {
        self.conversation = conversation
        saved = false; loaded = true
        composer.mission = conversation.kind == .mission
    }
    func load() async {
        guard !loaded else { return }
        await reload()
        if isMission { followPlan() }
    }
    private func reload() async {
        do {
            if let fresh = try await core.services.store.conversation(id) { conversation = fresh }
            let newest = try await core.services.store.messages(in: id, limit: Self.page, before: nil)
            guard !isRunning else { return }
            // Keeps older pages already on screen.
            let first = newest.first?.date ?? .distantFuture
            let known = Set(newest.map(\.id))
            let older = messages.filter { $0.date < first && !known.contains($0.id) }
            if older.isEmpty { hasOlder = newest.count == Self.page }
            messages = older + newest
            composer.route = conversation.route; composer.effort = conversation.effort
        } catch { failure = TurnFailure(error) }
        loaded = true
        rebuild()
    }
    func loadOlder() async {
        guard hasOlder, !loadingOlder, let first = messages.first else { return }
        loadingOlder = true; defer { loadingOlder = false }
        do {
            // Asks a hair past the first date and drops repeats, so equal dates are never skipped.
            let page = try await core.services.store.messages(in: id, limit: Self.page, before: first.date.addingTimeInterval(0.001))
            let known = Set(messages.map(\.id))
            let older = page.filter { !known.contains($0.id) }
            hasOlder = page.count == Self.page && !older.isEmpty
            messages = older + messages
            rebuild()
        } catch { core.library.report(error) }
    }
    /// Another part of Aster wrote here (Lumi, the iPhone, the command line).
    func storeChanged() { if loaded, saved, !isRunning { Task { await reload() } } }

    private func rebuild() {
        let next = builder.rows(messages, running: isRunning, activity: activity, failure: failure, queued: queued)
        if next != rows { rows = next }
    }

    // MARK: Sending

    func send() {
        // While Aster works, correcting an old message would pull the ground from under it.
        guard composer.canSend, !(isRunning && composer.draft.editing != nil) else { return }
        let draft = composer.take()
        var parts: [ContentPart] = draft.attachments.map { $0.isImage ? .image($0.blob) : .file($0.blob) }
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { parts.append(.text(text)) }
        let message = ChatMessage(role: .user, parts: parts)
        guard !isRunning else {
            queued.append(message); scrollRequest = .bottom; rebuild()
            launch(message, draft: draft) {}
            return
        }
        let replaced = draft.editing.flatMap { id in messages.firstIndex { $0.id == id } }.map { Array(messages[$0...]) } ?? []
        messages.removeAll { message in replaced.contains { $0.id == message.id } }
        messages.append(message)
        start(removing: replaced.map(\.id), message: message, draft: draft)
    }
    /// Answers the last message again, dropping the answer it had.
    func retry() {
        guard !isRunning, let asked = messages.lastIndex(where: \.isFromPerson) else { return }
        let dropped = messages[(asked + 1)...].map(\.id)
        messages.removeSubrange((asked + 1)...)
        start(removing: dropped, message: nil, draft: nil)
    }
    func resume() { if !isRunning { start(removing: [], message: nil, draft: nil) } }

    private func start(removing: [UUID], message: ChatMessage?, draft: ComposerDraft?) {
        isRunning = true; stopping = false; failure = nil; activity = L("Pensando…"); scrollRequest = .bottom; costBefore = plan?.cost ?? 0
        rebuild()
        launch(message, draft: draft) { [self] in try await prepare(message, removing: removing) }
    }
    /// Runs a turn and shows what it says. The agent queues the message of a second one and ends that stream when it takes it.
    private func launch(_ message: ChatMessage?, draft: ComposerDraft?, after prepare: @escaping () async throws -> Void) {
        let key = UUID()
        runs[key] = Task {
            do {
                try await prepare()
                let instructions = await instructions(for: draft)
                let turn = AgentTurn(conversation: id, message: message, route: composer.currentRoute, effort: composer.currentEffort, instructions: instructions,
                                     tools: core.preferences.useTools ? nil : [], webSearch: core.preferences.webSearch, feature: isMission ? "mission" : "chat")
                for try await event in core.services.agent.run(turn) { handle(event) }
            } catch { if !(error is CancellationError) && !stopping { failure = TurnFailure(error) } }
            runs[key] = nil
            if runs.isEmpty { finish() }
        }
    }
    private func prepare(_ message: ChatMessage?, removing: [UUID]) async throws {
        if !removing.isEmpty { try await core.services.store.deleteMessages(removing, in: id) }
        if composer.mission { conversation.kind = .mission }
        conversation.route = composer.route; conversation.effort = composer.effort
        if conversation.title.isEmpty, let message { conversation.title = Self.title(from: message) }
        conversation.status = .running; conversation.updated = Date()
        try await core.services.store.save(conversation)
        saved = true
        if isMission { followPlan() }
    }
    /// The first line, cut at a word.
    nonisolated static func title(from message: ChatMessage) -> String {
        let line = message.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        guard !line.isEmpty else {
            for case .image(let blob) in message.parts { return blob.name }
            for case .file(let blob) in message.parts { return blob.name }
            return L("Chat nuevo")
        }
        guard line.count > 60 else { return line }
        let cut = line.prefix(60)
        return (cut.lastIndex(of: " ").map { String(cut[..<$0]) } ?? String(cut)) + "…"
    }
    private func instructions(for draft: ComposerDraft?) async -> String {
        guard let draft else { return "" }
        var lines = draft.context.isEmpty ? [] : [draft.context]
        if draft.text.hasPrefix("/"), let name = draft.text.dropFirst().split(whereSeparator: \.isWhitespace).first, let text = await core.services.skills.instructions(for: String(name)) { lines.append(text) }
        // Names chosen by the person, with the ids that Aster's own tools accept.
        for mention in draft.mentions { lines.append("The person refers to the \(mention.kind.rawValue) \"\(mention.title)\" (id \(mention.id)).") }
        return lines.joined(separator: "\n\n")
    }

    // MARK: The turn

    private func handle(_ event: AgentEvent) {
        switch event {
        case .started(let message, let model):
            closeLive()
            live.begin(message)
            builder.live = message; builder.liveHasText = false; builder.liveHasReasoning = false
            if !messages.contains(where: { $0.id == message }) { messages.append(ChatMessage(id: message, role: .assistant, parts: [], model: model)) }
        case .text(_, let piece):
            live.append(piece)
            guard !builder.liveHasText else { return }
            builder.liveHasText = true; activity = nil
        case .reasoning(_, let piece):
            live.think(piece)
            guard !builder.liveHasReasoning else { return }
            builder.liveHasReasoning = true; activity = nil
        case .toolStarted(let call, let title):
            builder.traces[call.id] = ToolTrace(title: title, started: Date())
            activity = nil
            if !messages.contains(where: { $0.toolCalls.contains { $0.id == call.id } }), let index = messages.lastIndex(where: { $0.role == .assistant }) { messages[index].parts.append(.toolCall(call)) }
        case .toolProgress(let id, let text): builder.traces[id]?.progress = text
        case .toolFinished(let result, let summary):
            builder.traces[result.callID]?.ended = Date(); builder.traces[result.callID]?.summary = summary
            if !messages.contains(where: { $0.toolResults.contains { $0.callID == result.callID } }) { messages.append(ChatMessage(role: .tool, parts: [.toolResult(result)])) }
        case .activity(let text): activity = text
        case .waiting: activity = nil
        case .resumed: activity = L("Pensando…")
        case .saved(let message): merge(message)
        case .usage(_, let cost): if let cost { plan?.cost = costBefore + cost }; return
        case .finished(let status): if status == .stopped { stopping = true }
        }
        rebuild()
    }
    private func merge(_ message: ChatMessage) {
        if message.id == live.message { live.end(); builder.live = nil }
        if let waiting = queued.firstIndex(where: { $0.id == message.id }) {
            queued.remove(at: waiting)
            // Its place is where the agent took it, before the answer it may already be writing.
            messages.insert(message, at: messages.firstIndex { $0.date > message.date && $0.id != message.id } ?? messages.count)
            return
        }
        if message.role == .tool {
            // Results shown one by one while they arrived now come together in their saved message.
            let ids = Set(message.toolResults.map(\.callID))
            messages.removeAll { $0.role == .tool && $0.id != message.id && $0.toolResults.allSatisfy { ids.contains($0.callID) } }
        }
        if let index = messages.firstIndex(where: { $0.id == message.id }) { messages[index] = message } else { messages.append(message) }
    }
    /// Keeps the text already written when a message ends without being saved.
    private func closeLive() {
        guard let id = live.message else { return }
        let text = live.end()
        builder.live = nil
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        if messages[index].text.isEmpty, !text.isEmpty { messages[index].parts.append(.text(text)) }
    }
    private func finish() {
        closeLive()
        messages.removeAll { $0.role == .assistant && $0.parts.isEmpty }
        // What nobody took goes back to the composer instead of being lost.
        let left = queued.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n\n")
        queued = []
        if !left.isEmpty, composer.draft.isEmpty { composer.replaceText(left) }
        isRunning = false; stopping = false; activity = nil
        rebuild()
        Task {
            guard var fresh = try? await core.services.store.conversation(id) else { return }
            if fresh.status == .running { fresh.status = failure == nil ? .completed : .failed }
            let watching = core.destination == .conversation(id)
            fresh.unread = !watching
            conversation = fresh
            do { try await core.services.store.save(fresh) } catch { core.library.report(error) }
        }
    }
    func stop() {
        // Work that another window or the background started has no turn here, only its conversation.
        guard isRunning else { Task { [agent = core.services.agent, id] in await agent.stop(conversation: id) }; return }
        guard !stopping else { return }
        stopping = true
        let runs = Array(runs.values)
        Task {
            for request in core.approvals.pending(in: id) { core.approvals.decide(request.id, .deny) }
            await core.services.agent.stop(conversation: id)
            // The agent saves what it wrote and ends the stream; if it cannot, the turn is cancelled anyway.
            try? await Task.sleep(for: .seconds(2))
            for run in runs { run.cancel() }
        }
    }

    // MARK: Messages

    func message(_ id: UUID) -> ChatMessage? { messages.first { $0.id == id } }
    func blob(_ file: TranscriptRow.File, in message: UUID) -> Blob? {
        guard let part = self.message(message)?.parts, part.indices.contains(file.id) else { return nil }
        switch part[file.id] { case .image(let blob), .file(let blob): return blob; default: return nil }
    }
    /// Everything Aster said in one turn.
    func answer(turn: UUID) -> String {
        guard let start = messages.firstIndex(where: { $0.id == turn }) else { return "" }
        return messages[(start + 1)...].prefix { !$0.isFromPerson }.filter { $0.role == .assistant }.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
    func edit(_ id: UUID) {
        guard !isRunning, let message = message(id) else { return }
        let files = message.parts.compactMap { part -> Attachment? in switch part { case .image(let blob), .file(let blob): Attachment(blob: blob); default: nil } }
        composer.draft = ComposerDraft(text: message.text, attachments: files, editing: id)
        core.focusComposer()
    }
    func editLast() { if let last = messages.last(where: \.isFromPerson) { edit(last.id) } }
    /// A new conversation with everything up to the end of that turn.
    func branch(turn: UUID) {
        guard let start = messages.firstIndex(where: { $0.id == turn }) else { return }
        let end = messages[(start + 1)...].firstIndex(where: \.isFromPerson) ?? messages.count
        let store = core.services.store, first = messages[start].date
        var copy = conversation
        copy.id = UUID(); copy.title = LF("%@ (rama)", title); copy.status = .completed; copy.pinned = false; copy.created = Date(); copy.updated = Date()
        let recent = Array(messages[..<end])
        Task {
            do {
                try await store.save(copy)
                // Pages not loaded on screen belong to the branch too.
                var older: [ChatMessage] = [], before = messages.first?.date ?? first
                while hasOlder {
                    let page = try await store.messages(in: id, limit: 500, before: before)
                    older = page + older
                    guard page.count == 500, let next = page.first?.date else { break }
                    before = next
                }
                for var message in older + recent { message.id = UUID(); try await store.save(message, in: copy.id) }
                try await store.save(copy)
                core.destination = .conversation(copy.id)
            } catch { core.library.report(error) }
        }
    }

    // MARK: Mission

    private func followPlan() {
        guard following == nil else { return }
        let missions = core.services.missions, id = id
        following = Task { [weak self] in
            self?.plan = await missions.plan(of: id)
            for await _ in missions.changes(of: id) {
                let plan = await missions.plan(of: id)
                guard let self else { return }
                self.plan = plan
            }
        }
    }
    func togglePause() {
        guard let plan else { return }
        Task { [missions = core.services.missions, id] in if plan.paused { await missions.resume(id) } else { await missions.pause(id) } }
    }
    func limit(to budget: Double?) { Task { [missions = core.services.missions, id] in await missions.limit(id, to: budget) } }
}
