import AsterKit
import CSQLite
import Foundation
import Testing
@testable import AsterStore

@Suite struct WorkspaceTests {
    private let clock = TestClock()
    private static let scope = ResponsibilityScope(signals: [.mail], people: ["ana@empresa.com"], from: 540, to: 1080, weekdays: [2, 3])
    private func store() throws -> WorkspaceDatabase { try WorkspaceDatabase.inMemory(now: { [clock] in clock.now }) }

    // MARK: Conversations

    @Test func conversationsRoundTripAndPage() async throws {
        let store = try store(), project = Project(name: "Atlas")
        try await store.save(project)
        var all: [Conversation] = []
        for i in 0..<12 {
            let c = Conversation(kind: i % 3 == 0 ? .mission : .chat, title: "C\(i)", project: i % 2 == 0 ? project.id : nil,
                                 route: i % 2 == 0 ? .exact(ModelRef(provider: "a/b", model: "m/1")) : .automatic(.deep), effort: .high, status: .waitingForUser,
                                 created: clock.now, updated: clock.now + Double(i), pinned: i == 1, archived: i == 11, unread: true)
            try await store.save(c); all.append(c)
        }
        let newest = try await store.conversations(kind: nil, project: nil, archived: false, limit: 5, before: nil)
        #expect(newest == Array(all[6...10].reversed()))
        #expect(try await store.conversations(kind: nil, project: nil, archived: false, limit: 50, before: newest.last?.updated) == Array(all[0...5].reversed()))
        #expect(try await store.conversations(kind: .mission, project: project.id, archived: false, limit: 50, before: nil).map(\.title) == ["C6", "C0"])
        #expect(try await store.conversations(kind: nil, project: nil, archived: true, limit: 50, before: nil) == [all[11]])
        #expect(try await store.pinnedConversations() == [all[1]])
        #expect(try await store.conversation(UUID()) == nil)
    }
    @Test func exposedNeverGoesBack() async throws {
        let store = try store()
        var c = Conversation(title: "Correo", exposed: true)
        try await store.save(c)
        c.exposed = false; c.title = "Otro"
        try await store.save(c)
        let saved = try #require(try await store.conversation(c.id))
        #expect(saved.exposed && saved.title == "Otro")
    }

    // MARK: Messages

    @Test func messagesKeepEveryPartAndTheirOrder() async throws {
        let store = try store(), c = Conversation(created: clock.now, updated: clock.now)
        try await store.save(c)
        let parts: [ContentPart] = [
            .reasoning("pienso"), .text("Hola «ñ» 👩‍👩‍👧"), .image(Blob(name: "a.png", mimeType: "image/png", data: Data([1, 2, 3]))), .text(""), .text(" y \u{0301}más\0"),
            .file(Blob(name: "grande.pdf", mimeType: "application/pdf", data: Data(repeating: 9, count: 100_000))),
            .toolCall(ToolCall(id: "1", name: "buscar", arguments: ["q": "x", "n": 3, "deep": [true, nil, 2.5]])),
            .toolResult(ToolResult(callID: "1", name: "buscar", output: "ok", images: [Blob(name: "b", mimeType: "image/png", data: Data(repeating: 7, count: 40_000))], isError: true)),
            .citation(Citation(title: "T", url: "https://a.b/c")), .opaque(provider: "p", ["signature": "abc"]), .opaque(provider: "p", nil),
        ]
        let messages = [ChatMessage(role: .user, text: "simple", date: clock.now), ChatMessage(role: .assistant, parts: parts, date: clock.now + 1, model: ModelRef(provider: "x", model: "y")),
                        ChatMessage(role: .tool, parts: [], date: clock.now + 2), ChatMessage(role: .user, text: "", date: clock.now + 3)]
        for message in messages.shuffled() { try await store.save(message, in: c.id) }
        #expect(try await store.messages(in: c.id, limit: 10, before: nil) == messages)
        #expect(try await store.messages(in: c.id, limit: 2, before: nil) == Array(messages.suffix(2)))
        #expect(try await store.messages(in: c.id, limit: 2, before: messages[2].date) == Array(messages.prefix(2)))
    }
    @Test func savingAMessageMovesItsConversationUp() async throws {
        let store = try store(), c = Conversation(created: clock.now, updated: clock.now)
        try await store.save(c)
        clock.advance(60)
        try await store.save(ChatMessage(role: .user, text: "a", date: clock.now), in: c.id)
        #expect(try await store.conversation(c.id)?.updated == clock.now)
        await #expect(throws: AsterError.self) { try await store.save(ChatMessage(role: .user, text: "a"), in: UUID()) }
    }
    @Test func largeAttachmentsAreStoredOnceAndRemovedWithTheirLastUse() async throws {
        let store = try store(), a = Conversation(), b = Conversation(), data = Data((0..<50_000).map { UInt8(truncatingIfNeeded: $0) })
        try await store.save(a); try await store.save(b)
        let blob = ContentPart.file(Blob(name: "f", mimeType: "x/y", data: data))
        var first = ChatMessage(role: .user, parts: [blob, blob]), second = ChatMessage(role: .user, parts: [blob])
        try await store.save(first, in: a.id); try await store.save(second, in: b.id)
        func blobs() async throws -> Int { try await store.database.read { try $0.integer("SELECT count(*) FROM blobs") } }
        #expect(try await blobs() == 1)
        second.parts = [.text("sin archivo")]
        try await store.save(second, in: b.id)
        #expect(try await blobs() == 1)
        first.parts.append(.text("editado"))
        try await store.save(first, in: a.id)
        #expect(try await store.messages(in: a.id, limit: 1, before: nil) == [first])
        try await store.deleteConversation(a.id)
        #expect(try await blobs() == 0)
        #expect(try await store.messages(in: b.id, limit: 5, before: nil) == [second])
    }
    @Test func deletesOnlyTheMessagesOfThatConversation() async throws {
        let store = try store(), a = Conversation(), b = Conversation(), m = ChatMessage(role: .user, text: "a"), n = ChatMessage(role: .user, text: "b")
        try await store.save([m], in: a); try await store.save([n], in: b)
        try await store.deleteMessages([m.id, n.id], in: a.id)
        #expect(try await store.messages(in: a.id, limit: 5, before: nil).isEmpty)
        #expect(try await store.messages(in: b.id, limit: 5, before: nil) == [n])
    }
    @Test func aTransactionIsAllOrNothing() async throws {
        let store = try store(), c = Conversation(title: "Uno")
        try await store.save(c)
        await #expect(throws: AsterError.self) {
            try await store.transaction { t in
                try t.updateConversation(c.id) { $0.title = "Dos" }
                try t.save(ChatMessage(role: .user, text: "x"), in: UUID())
            }
        }
        #expect(try await store.conversation(c.id)?.title == "Uno")
        try await store.transaction { try $0.updateConversation(c.id) { $0.status = .running } }
        #expect(try await store.conversation(c.id)?.status == .running)
    }

    // MARK: Projects, memories and tasks

    @Test func deletingAProjectKeepsItsConversations() async throws {
        let store = try store(), project = Project(name: "P", goal: "g", instructions: "i", symbol: "star"), c = Conversation(project: project.id)
        try await store.save(project); try await store.save(c)
        try await store.save(TaskItem(title: "t", project: project.id, conversation: c.id))
        try await store.save(Responsibility(title: "r", brief: "b", trigger: .interval(60), project: project.id))
        try await store.save(Memory(text: "solo del proyecto", project: project.id)); try await store.save(Memory(text: "general"))
        #expect(try await store.projects(archived: false) == [project])
        #expect(try await store.memories(project: project.id).count == 2)
        try await store.deleteProject(project.id)
        #expect(try await store.projects(archived: false).isEmpty)
        #expect(try await store.conversation(c.id)?.project == .some(nil))
        #expect(try await store.tasks(project: nil, includeDone: true).map(\.project) == [nil])
        #expect(try await store.responsibilities().map(\.project) == [nil])
        #expect(try await store.memories(project: nil).map(\.text) == ["general"], "A project's memory never becomes general")
        await #expect(throws: AsterError.self) { try await store.save(Memory(text: "tarde", project: project.id)) }
        // A stale copy cannot bring the link back.
        try await store.save(c)
        #expect(try await store.conversation(c.id)?.project == .some(nil))
        try await store.deleteConversation(c.id)
        #expect(try await store.tasks(project: nil, includeDone: true).map(\.conversation) == [nil])
    }
    @Test func tasksFilterByProjectAndState() async throws {
        let store = try store(), project = Project(name: "P")
        try await store.save(project)
        let open = TaskItem(title: "a", notes: "n", due: clock.now, project: project.id, created: clock.now), done = TaskItem(title: "b", done: true, created: clock.now + 1)
        try await store.save(open); try await store.save(done)
        #expect(try await store.tasks(project: nil, includeDone: true) == [done, open])
        #expect(try await store.tasks(project: nil, includeDone: false) == [open])
        #expect(try await store.tasks(project: project.id, includeDone: true) == [open])
        try await store.deleteTask(open.id)
        #expect(try await store.tasks(project: nil, includeDone: true) == [done])
    }

    // MARK: Lumi

    @Test func responsibilitiesRoundTrip() async throws {
        let store = try store()
        let triggers: [Trigger] = [.adaptive(minimum: 60, maximum: 3600), .schedule(hour: 9, minute: 30, weekdays: [2, 6], timeZone: "Europe/Madrid"), .interval(120), .signal([.mail, .web])]
        var saved: [Responsibility] = []
        for (i, trigger) in triggers.enumerated() {
            let r = Responsibility(title: "\(i)", brief: "b", trigger: trigger, autonomy: .ask, route: .automatic(.fast), enabled: i % 2 == 0, created: clock.now + Double(i), ends: clock.now, lastRun: nil, nextRun: clock.now, notes: "n", scope: i % 2 == 0 ? Self.scope : nil)
            try await store.save(r); saved.append(r)
        }
        #expect(try await store.responsibilities() == saved.reversed())
        try await store.deleteResponsibility(saved[0].id)
        #expect(try await store.responsibilities().count == 3)
    }
    @Test func anUnreadableTriggerNeverWakesUp() async throws {
        let store = try store(), r = Responsibility(title: "x", brief: "", trigger: .interval(1))
        try await store.save(r)
        try await store.database.write { try $0.execute("UPDATE responsibilities SET wakes = x'00', autonomy = 'root'") }
        let read = try #require(try await store.responsibilities().first)
        #expect(!read.enabled && read.autonomy == .observe)
    }
    @Test func equalCardsAreNotRepeated() async throws {
        let store = try store()
        func card(_ title: String = "Reunión") -> FeedCard { FeedCard(kind: .update, title: title, actions: [.init(title: "a", prompt: "p")], sources: [Citation(title: "t", url: "u")], created: clock.now, why: "porque sí") }
        var first = card()
        #expect(try await store.save(first))
        #expect(try await !store.save(card()), "One is open")
        first.state = .done
        #expect(try await store.save(first), "The same card can change")
        #expect(try await !store.save(card()), "Closed less than a day ago")
        #expect(try await store.save(card("Otra")))
        clock.advance(86_401)
        let later = card()
        #expect(try await store.save(later))
        #expect(try await store.feed(state: nil, limit: 10).count == 3)
        #expect(try await store.feed(state: .open, limit: 1) == [later])
        #expect(try await store.feed(state: .done, limit: 10) == [first])
    }

    // MARK: Activity, usage and settings

    @Test func runsRewriteOnlyWhatChanged() async throws {
        let store = try store()
        var run = RunRecord(feature: "mission", title: "R", started: clock.now, steps: (0..<50).map { RunStep(date: clock.now, title: "\($0)", milliseconds: Double($0)) })
        try await store.save(run)
        run.steps[3].status = .failed; run.steps.removeLast(); run.status = .completed; run.ended = clock.now
        let before = try await store.database.onWriter { try $0.integer("SELECT total_changes()") }
        try await store.save(run)
        let after = try await store.database.onWriter { try $0.integer("SELECT total_changes()") }
        #expect(after - before == 3, "The run, one step and the removed one")
        let other = RunRecord(feature: "flow", title: "F", started: clock.now + 1)
        try await store.save(other)
        #expect(try await store.runs(feature: nil, limit: 10, before: nil) == [other, run])
        #expect(try await store.runs(feature: "mission", limit: 10, before: nil) == [run])
        #expect(try await store.runs(feature: nil, limit: 10, before: other.started) == [run])
    }
    @Test func usageTotalsAddUpByEveryGrouping() async throws {
        let store = try store(), project = UUID(), calendar = Calendar.current, day = calendar.startOfDay(for: clock.now)
        func record(_ date: Date, _ model: String, _ feature: String, cost: Double?, project: UUID? = nil) async throws {
            try await store.record(UsageRecord(date: date, ref: ModelRef(provider: model == "local" ? "ollama" : "cloud", model: model), context: UsageContext(feature: feature, project: project),
                                               usage: TokenUsage(input: 100, output: 10, cachedInput: 40, cacheWrite: 5), cost: cost, totalMS: 5))
        }
        // One second before and at local midnight belong to different days.
        try await record(day - 1, "big", "chat", cost: 1); try await record(day, "big", "chat", cost: 2, project: project)
        try await record(day + 3600, "local", "lumi", cost: nil); try await record(day + 86_400 * 3, "big", "chat", cost: 50)
        let from = day - 86_400, to = day + 86_400
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyy-MM-dd"
        let days = try await store.usage(from: from, to: to, by: .day)
        #expect(days.map(\.key) == [formatter.string(from: day), formatter.string(from: day - 1)])
        #expect(days[0] == UsageTotal(key: days[0].key, requests: 2, usage: TokenUsage(input: 200, output: 20, cachedInput: 80, cacheWrite: 10), cost: 2))
        #expect(try await store.usage(from: from, to: to, by: .model).map(\.key) == ["cloud/big", "ollama/local"])
        #expect(try await store.usage(from: from, to: to, by: .provider).map(\.cost) == [3, 0])
        #expect(try await store.usage(from: from, to: to, by: .feature).map(\.requests) == [2, 1])
        #expect(try await store.usage(from: from, to: to, by: .project).map(\.key) == [project.uuidString, ""])
        #expect(try await store.usage(from: day, to: day, by: .day).isEmpty)
    }
    @Test func settingsKeepAnyCodableValue() async throws {
        let store = try store()
        try await store.set("texto", for: "a"); try await store.set(["x": clock.now], for: "b")
        #expect(try await store.value(String.self, for: "a") == "texto")
        #expect(try await store.value([String: Date].self, for: "b") == ["x": clock.now])
        await #expect(throws: AsterError.self) { try await store.value(Int.self, for: "a") }
        try await store.set(String?.none, for: "a")
        #expect(try await store.value(String.self, for: "a") == nil)
    }

    // MARK: On disk

    @Test func everythingSurvivesAnAbruptEnd() async throws {
        let folder = try TemporaryFolder(), url = folder.file("aster.sqlite"), store = try await WorkspaceDatabase.open(at: url), c = Conversation(title: "Persistente")
        try await store.save(c)
        for i in 0..<50 { try await store.save(ChatMessage(role: .user, text: "mensaje \(i)"), in: c.id) }
        // What a power cut leaves: the files as they are, with no clean close.
        let copy = folder.file("copy.sqlite")
        try FileManager.default.copyItem(at: url, to: copy)
        try FileManager.default.copyItem(at: folder.file("aster.sqlite-wal"), to: folder.file("copy.sqlite-wal"))
        let reopened = try await WorkspaceDatabase.open(at: copy)
        #expect(reopened.recovery == nil)
        #expect(try await reopened.messages(in: c.id, limit: 100, before: nil).count == 50)
        #expect(try await reopened.search("mensaje 49", limit: 5).first?.snippet.contains("«49»") == true)
        // A write cut in half only loses that write.
        let torn = folder.file("torn.sqlite"), log = try Data(contentsOf: folder.file("aster.sqlite-wal"))
        try FileManager.default.copyItem(at: url, to: torn)
        try log.dropLast(3000).write(to: folder.file("torn.sqlite-wal"))
        let cut = try await WorkspaceDatabase.open(at: torn)
        #expect(cut.recovery == nil)
        #expect(try await cut.messages(in: c.id, limit: 100, before: nil).count == 49)
    }
    @Test func aDamagedWorkspaceKeepsMostMessagesAndTheSearch() async throws {
        let folder = try TemporaryFolder(), url = folder.file("aster.sqlite")
        do {
            let store = try await WorkspaceDatabase.open(at: url), conversations = (0..<4).map { Conversation(title: "C\($0)") }
            try await store.transaction { t in
                for c in conversations { try t.save(c); for i in 0..<300 { try t.save(ChatMessage(role: .user, text: "palabra\(i) " + String(repeating: "relleno ", count: 40)), in: c.id) } }
            }
            await store.close()
        }
        var bytes = try Data(contentsOf: url)
        for page in stride(from: 130, to: bytes.count / 4096, by: 97) { bytes.replaceSubrange(page * 4096..<(page + 1) * 4096, with: Data(repeating: 0x5A, count: 4096)) }
        try bytes.write(to: url)
        DatabaseFile.requestCheck(url)
        let store = try await WorkspaceDatabase.open(at: url)
        #expect(try #require(store.recovery).recoveredRows > 600)
        #expect(try await store.database.read { try DatabaseFile.problems($0) }.isEmpty)
        let hit = try #require(try await store.search("relleno", limit: 1).first)
        #expect(try await store.conversation(#require(hit.conversation)) != nil)
    }
    @Test func aDamagedSearchIndexIsRebuiltInPlace() async throws {
        let folder = try TemporaryFolder(), url = folder.file("aster.sqlite"), c = Conversation()
        do {
            let store = try await WorkspaceDatabase.open(at: url)
            try await store.save([ChatMessage(role: .user, text: "pimiento")], in: c)
            await store.close()
        }
        do {
            // A plain connection, without the protections of the store's own.
            var raw: OpaquePointer?
            #expect(sqlite3_open(url.path, &raw) == SQLITE_OK)
            #expect(sqlite3_exec(raw, "UPDATE messages_fts_data SET block = x'FFFFFFFF' WHERE id > 10", nil, nil, nil) == SQLITE_OK)
            sqlite3_close(raw)
        }
        do {
            let damaged = try await WorkspaceDatabase.open(at: url)
            #expect(try await !damaged.verifyIntegrity().isEmpty)
            await damaged.close()
        }
        let store = try await WorkspaceDatabase.open(at: url)
        #expect(store.recovery == nil, "The messages were never in danger")
        #expect(try await store.search("pimiento", limit: 1).count == 1)
        #expect(try await store.verifyIntegrity().isEmpty)
    }
}
