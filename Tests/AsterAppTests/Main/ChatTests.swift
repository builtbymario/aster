import AsterKit
import Foundation
import Testing
@testable import AsterApp

/// Runs the frames by hand.
private final class ManualFrames {
    var pending: [@MainActor () -> Void] = []
    func tick() { let work = pending; pending = []; for run in work { run() } }
}

@Suite struct StreamTests {
    @Test func deliversOncePerFrameAndNothingIsLost() {
        let frames = ManualFrames()
        var pieces: [String] = []
        let coalescer = StreamCoalescer(schedule: { frames.pending.append($0) }) { pieces.append($0) }
        for character in "hola" { coalescer.append(String(character)) }
        #expect(frames.pending.count == 1 && pieces.isEmpty)
        frames.tick()
        #expect(pieces == ["hola"])
        coalescer.append(" adiós"); coalescer.flush(); frames.tick()
        #expect(pieces == ["hola", " adiós"])
    }
    @Test func liveTextKeepsWhatWasPending() {
        let frames = ManualFrames(), live = LiveText(schedule: { frames.pending.append($0) })
        live.begin(UUID()); live.append("uno "); frames.tick(); live.append("dos")
        #expect(live.end() == "uno dos")
        frames.tick()
        #expect(live.text.isEmpty && live.message == nil)
    }
}

@Suite struct TranscriptLayoutTests {
    private func layout(_ ids: Range<Int>, estimate: CGFloat = 50) -> TranscriptLayout<Int> {
        var layout = TranscriptLayout<Int>()
        layout.set(ids.map { ($0, 10, estimate) })
        return layout
    }
    @Test func findsWhatIsVisible() {
        let layout = layout(0..<1000)
        #expect(layout.height == 59_990)
        #expect(layout.rows(from: 0, to: 100) == 0..<2)
        #expect(layout.rows(from: 600, to: 655) == 10..<11)
        #expect(layout.rows(from: layout.height + 1, to: layout.height + 2).isEmpty)
        #expect(TranscriptLayout<Int>().anchor(at: 0) == nil)
    }
    @Test func pagingUpwardKeepsTheRowBeingRead() throws {
        var layout = layout(100..<160)
        layout.setHeight(200, at: 3)
        let y: CGFloat = 400, anchor = try #require(layout.anchor(at: y))
        let distance = layout.top(try #require(layout.position(of: anchor.id))) - y
        layout.set((40..<160).map { ($0, 10, 77) })
        // Older rows are measured as they appear, above what the person reads.
        layout.setHeight(300, at: 5)
        let moved = try #require(layout.offset(for: anchor))
        #expect(layout.top(try #require(layout.position(of: anchor.id))) - moved == distance)
        #expect(layout.height(try #require(layout.position(of: 103))) == 200)
    }
    @Test func aRemovedAnchorIsReported() {
        var layout = layout(0..<3)
        let anchor = layout.anchor(at: 0)
        layout.set([(5, 0, 10)])
        #expect(anchor.flatMap(layout.offset) == nil && layout.height == 10)
    }
    @Test func followsOnlyAtTheEnd() {
        var follower = ScrollFollower()
        follower.personScrolled(offset: 100, viewport: 500, content: 1000)
        #expect(!follower.following)
        follower.personScrolled(offset: 490, viewport: 500, content: 1000)
        #expect(follower.following)
        #expect(ScrollFollower.bottom(viewport: 500, content: 200) == 0)
    }
}

@Suite struct TranscriptBuilderTests {
    private let builder = TranscriptBuilder(describe: { $0.name })
    @Test func groupsToolsAndClosesTurns() {
        let call = ToolCall(id: "1", name: "leer", arguments: [:]), other = ToolCall(id: "2", name: "buscar", arguments: [:]), now = Date()
        let messages = [ChatMessage(role: .user, text: "hola", date: now), ChatMessage(role: .assistant, parts: [.toolCall(call)], date: now),
                        ChatMessage(role: .tool, parts: [.toolResult(.init(callID: "1", name: "leer", output: "ok"))], date: now.addingTimeInterval(1)),
                        ChatMessage(role: .assistant, parts: [.toolCall(other)], date: now), ChatMessage(role: .assistant, parts: [.text("fin"), .citation(.init(title: "a", url: "u")), .citation(.init(title: "b", url: "u"))], date: now),
                        ChatMessage(role: .user, text: "otra", date: now)]
        let rows = builder.rows(messages, running: false)
        #expect(rows.map(\.id.part) == [.user, .tools, .answer, .sources, .footer, .user])
        guard case .tools(let lines) = rows[1].content, case .sources(let sources) = rows[3].content else { Issue.record("wrong rows"); return }
        #expect(lines.map(\.status) == [.completed, .stopped] && lines[0].milliseconds == 1000)
        #expect(sources.count == 1)
        #expect(rows[..<5].allSatisfy { $0.turn == messages[0].id })
        #expect(Set(rows.map(\.id)).count == rows.count)
    }
    @Test func theLiveAnswerDoesNotCarryItsText() {
        var builder = builder
        let id = UUID()
        builder.live = id; builder.liveHasText = true
        let rows = builder.rows([ChatMessage(role: .user, text: "a"), ChatMessage(id: id, role: .assistant, parts: [])], running: true)
        #expect(rows.last?.content == .answer(text: "", live: true))
    }
    @Test func failuresSayWhatToDo() {
        #expect(TurnFailure(AsterError(.unauthorized, "x")).remedy == .connections)
        #expect(TurnFailure(AsterError(.quotaExceeded, "x")).remedy == .model)
        #expect(TurnFailure(AsterError(.budgetExceeded, "x")).remedy == .usage)
        #expect(TurnFailure(AsterError(.network, "x")).remedy == .retry)
    }
}

/// Waits for something that other tasks will make true, without a fixed pause.
func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<20_000 { if condition() { return true }; await Task.yield(); }
    for _ in 0..<200 { if condition() { return true }; try? await Task.sleep(for: .milliseconds(5)) }
    return condition()
}

@Suite struct ChatModelTests {
    private func core(_ sample: PreviewData.Workspace = .init()) async -> AppCore {
        let core = await AppCore.preview(pace: .zero, sample: sample)
        core.start()
        _ = await eventually { core.library.loaded }
        return core
    }
    @Test func aTurnIsShownAndSaved() async throws {
        let core = await core()
        let chat = core.chat(core.newChat())
        #expect(chat.isEmpty)
        chat.composer.edited("Prepara el plan\nde marzo", caret: 5)
        chat.send()
        #expect(chat.isRunning && chat.composer.draft.isEmpty)
        #expect(await eventually { !chat.isRunning })
        #expect(chat.rows.map(\.id.part) == [.user, .reasoning, .tools, .answer, .footer])
        #expect(chat.answer(turn: chat.rows[0].turn) == PreviewData.reply)
        #expect(chat.conversation.title == "Prepara el plan")
        #expect(try await core.services.store.messages(in: chat.id, limit: 50, before: nil).count == 4)
        #expect(await eventually { core.library.recent.first?.status == .completed })
    }
    @Test func aRefusedPermissionIsRespected() async {
        let core = await core()
        let chat = core.chat(core.newChat(draft: ComposerDraft(text: "Envía el correo"), send: true))
        #expect(await eventually { core.approvals.pending(in: chat.id).count == 1 })
        #expect(core.needsYou == 1)
        core.approvals.decide(core.approvals.pending[0].id, .deny)
        #expect(await eventually { !chat.isRunning })
        #expect(chat.answer(turn: chat.rows[0].turn) == PreviewData.refusal)
        #expect(core.approvals.pending.isEmpty)
    }
    @Test func aMessageSentMeanwhileWaitsItsTurn() async {
        let core = await core()
        let chat = core.chat(core.newChat(draft: ComposerDraft(text: "Envía el correo"), send: true))
        #expect(await eventually { core.approvals.pending(in: chat.id).count == 1 })
        chat.composer.edited("y dime cuándo", caret: 3); chat.send()
        guard case .user(_, _, _, let waiting) = chat.rows.last?.content else { Issue.record("not shown"); return }
        #expect(waiting && chat.composer.draft.isEmpty)
        core.approvals.decide(core.approvals.pending[0].id, .allowOnce)
        #expect(await eventually { !chat.isRunning })
        #expect(chat.messages.filter(\.isFromPerson).map(\.text) == ["Envía el correo", "y dime cuándo"])
        #expect(chat.rows.count { if case .user(_, _, _, true) = $0.content { true } else { false } } == 0)
    }
    @Test func aFailureKeepsTheQuestionAndCanBeRetried() async {
        let core = await core()
        let chat = core.chat(core.newChat(draft: ComposerDraft(text: "falla"), send: true))
        #expect(await eventually { !chat.isRunning })
        #expect(chat.rows.map(\.id.part) == [.user, .failure])
        chat.retry()
        #expect(await eventually { !chat.isRunning })
        #expect(chat.rows.last?.id.part == .footer)
    }
    @Test func editingReplacesWhatCameAfter() async {
        let core = await core()
        let chat = core.chat(core.newChat(draft: ComposerDraft(text: "uno"), send: true))
        #expect(await eventually { !chat.isRunning })
        let first = chat.rows[0].id.message
        chat.edit(first)
        #expect(chat.composer.draft.text == "uno" && chat.composer.draft.editing == first)
        chat.composer.edited("dos", caret: 3); chat.send()
        #expect(await eventually { !chat.isRunning })
        #expect(chat.messages.filter { $0.role == .user }.map(\.text) == ["dos"])
        #expect(chat.message(first) == nil)
    }
    @Test func longConversationsLoadInPages() async {
        let sample = PreviewData.long(150), core = await core(sample), chat = core.chat(sample.report)
        await chat.load()
        #expect(chat.messages.count == 60 && chat.hasOlder)
        await chat.loadOlder(); await chat.loadOlder()
        #expect(chat.messages.count == 150)
        await chat.loadOlder()
        #expect(!chat.hasOlder && Set(chat.messages.map(\.id)).count == 150)
        #expect(chat.messages.map(\.date) == chat.messages.map(\.date).sorted())
    }
    @Test func aBranchCopiesUpToTheTurn() async throws {
        let sample = PreviewData.long(10), core = await core(sample), chat = core.chat(sample.report)
        await chat.load()
        chat.branch(turn: chat.messages[2].id)
        #expect(await eventually { core.destination != .conversation(sample.report) && core.destination != .today })
        guard case .conversation(let id) = core.destination else { Issue.record("no branch"); return }
        let copied = try await core.services.store.messages(in: id, limit: 50, before: nil).map(\.text), original = chat.messages.prefix(4).map(\.text)
        #expect(copied == original)
    }
    @Test func deletingCanBeUndone() async throws {
        let sample = PreviewData.long(4), core = await core(sample)
        core.delete(sample.report)
        #expect(core.library.visible.isEmpty && core.notice?.undo == .deletion(sample.report))
        core.undo(.deletion(sample.report))
        #expect(core.library.visible.count == 1)
        #expect(try await core.services.store.conversation(sample.report) != nil)
    }
    @Test func archivingCanBeUndone() async throws {
        let sample = PreviewData.long(4), core = await core(sample)
        core.archive(sample.report)
        #expect(await eventually { core.library.visible.isEmpty })
        #expect(core.notice?.undo == .archive(sample.report))
        core.undo(.archive(sample.report))
        #expect(await eventually { core.library.visible.count == 1 } && core.notice == nil)
    }
    @Test func aQuestionCancelledCountsAsNo() async {
        let desk = ApprovalDesk()
        let request = ApprovalRequest(title: "a", detail: "", tool: "t", effect: .irreversible, reason: "", canRemember: false)
        let task = Task { await desk.ask(request) }
        #expect(await eventually { desk.pending.count == 1 })
        task.cancel()
        #expect(await task.value == .deny)
        #expect(desk.pending.isEmpty)
    }
}
