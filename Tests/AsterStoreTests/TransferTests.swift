import AsterKit
import Foundation
import Testing
@testable import AsterStore

@Suite struct TransferTests {
    private static let start = Date(timeIntervalSinceReferenceDate: 812_000_000)
    private func id(_ n: Int) throws -> UUID { try #require(UUID(uuidString: "00000000-0000-4000-8000-" + String(repeating: "0", count: 12 - String(n).count) + String(n))) }
    private func counts(_ s: ImportSummary) -> [Int] { [s.projects, s.conversations, s.messages, s.memories, s.tasks, s.responsibilities, s.cards] }
    /// Written by the real types of 0.6.
    private func fixture() throws -> URL { try #require(Bundle.module.url(forResource: "aster-0.6", withExtension: "json", subdirectory: "Fixtures")) }

    @Test func importsARealWorkspace() async throws {
        let store = try WorkspaceDatabase.inMemory(), url = try fixture(), original = try Data(contentsOf: url)
        let summary = try await store.importLegacy(from: url)
        #expect(try Data(contentsOf: url) == original)
        #expect(counts(summary) == [2, 3, 6, 2, 3, 3, 2])
        #expect(summary.profile == LegacyProfile(userName: "Alex", instructions: "Responde breve", tone: "warm", detail: "balanced", personalities: ["Marketing": "Directo y con humor"]))
        #expect(summary.skipped.reduce(0) { $0 + $1.count } == 3, "A Mac task, the health data and a past notice: \(summary.skipped)")

        let bakery = try #require(try await store.projects(archived: false).first)
        #expect(bakery == Project(id: try id(1), name: "Panadería Sol", goal: "Abrir la segunda tienda", instructions: "Presupuesto máximo 40.000 €", symbol: "building.2", created: Self.start))
        #expect(try await store.projects(archived: true).map(\.symbol) == ["graduationcap"])
        let plan = try #require(try await store.conversation(id(11))), chat = try #require(try await store.conversation(id(12))), old = try #require(try await store.conversation(id(13)))
        #expect(plan.kind == .mission && plan.status == .completed && plan.pinned && plan.project == bakery.id && plan.exposed && plan.updated == Self.start + 40)
        #expect(chat.kind == .chat && chat.status == .stopped)
        #expect(old.archived && old.status == .failed)
        #expect(try await store.messages(in: id(12), limit: 10, before: nil).map(\.text) == ["¿Qué horno compro?\n\n📎 catalogo.pdf", "Uno de convección.", "Gracias"], "In order, without the empty answer")
        #expect(try await store.memories(project: bakery.id).map(\.source) == [.learned, .user])
        let tasks = try await store.tasks(project: nil, includeDone: true)
        #expect(Set(tasks.map(\.title)) == ["Pedir licencia", "Medir el local", "Llamar al banco"])
        #expect(tasks.first { $0.title == "Pedir licencia" }?.conversation == plan.id)

        let work = try await store.responsibilities()
        let press = try #require(work.first { $0.title == "Resumen de prensa" })
        #expect(press.trigger == .schedule(hour: 8, minute: 30, weekdays: [2, 3, 4, 5, 6], timeZone: "Europe/Madrid") && press.enabled && press.autonomy == .prepare && press.lastRun == Self.start && press.nextRun == nil)
        #expect(work.first { $0.brief == "Busca proveedores de harina" }?.trigger == .interval(8 * 3600))
        #expect(work.first { $0.title == "Regar las plantas" }?.enabled == false)
        #expect(try await store.feed(state: .open, limit: 5).map(\.title) == ["Reunión mañana"])
        #expect(try await store.search("convección", limit: 5).count == 1)
    }
    @Test func importingAgainKeepsLaterChanges() async throws {
        let store = try WorkspaceDatabase.inMemory()
        _ = try await store.importLegacy(from: fixture())
        try await store.transaction { t in try t.updateConversation(UUID(uuidString: "00000000-0000-4000-8000-000000000011") ?? UUID()) { $0.title = "Mi título" } }
        let again = try await store.importLegacy(from: fixture())
        #expect(again.isEmpty && again.alreadyImported == 15)
        #expect(try await store.conversation(id(11))?.title == "Mi título")
        #expect(try await store.verifyIntegrity().isEmpty)
    }
    @Test func takesWhatItCanFromADamagedFile() async throws {
        let folder = try TemporaryFolder(), url = folder.file("state.json"), store = try WorkspaceDatabase.inMemory()
        try Data("""
        {"companies": [null, 7, {"id": "no-es-uuid", "name": "Con nombre"}, {}, {"id": "00000000-0000-4000-8000-000000000001", "name": 3}],
         "missions": [{"title": "Sin id", "messages": [{"role": "user", "text": "a"}, "roto", {"role": "robot", "text": "b"}, {"role": "assistant", "text": "c", "date": "ayer"}], "pinned": "sí"}, [], {"id": "x"}],
         "memories": [{"text": "suelta"}, {"text": "huérfana", "companyID": "00000000-0000-4000-8000-000000000099"}, {"text": "  "}, false],
         "tasks": {"no": "lista"}, "routines": [{"title": "sin instrucción"}, {"instruction": "hazlo", "hour": 99, "timeZone": "Marte/Base"}], "alerts": null, "preferences": 5}
        """.utf8).write(to: url)
        let summary = try await store.importLegacy(from: url)
        #expect(counts(summary) == [2, 1, 2, 1, 0, 1, 0], "\(summary)")
        #expect(summary.skipped.reduce(0) { $0 + $1.count } == 12, "\(summary.skipped)")
        let conversation = try #require(try await store.conversations(kind: nil, project: nil, archived: false, limit: 5, before: nil).first)
        #expect(try await store.messages(in: conversation.id, limit: 5, before: nil).map(\.text) == ["a", "c"])
        #expect(try await store.importLegacy(from: url).isEmpty, "Items without an id are recognised too")
    }
    @Test(arguments: ["", "{}", "[]", "{\"missions\": [", "no es json", "{\"otra\": \"app\"}"])
    func refusesOtherFiles(_ content: String) async throws {
        let folder = try TemporaryFolder(), store = try WorkspaceDatabase.inMemory()
        try Data(content.utf8).write(to: folder.file("x.json"))
        await #expect(throws: AsterError.self) { try await store.importLegacy(from: folder.file("x.json")) }
        await #expect(throws: AsterError.self) { try await store.importLegacy(from: folder.file("missing.json")) }
    }

    // MARK: Export and upkeep

    private func filled(_ url: URL) async throws -> (WorkspaceDatabase, Conversation) {
        let store = try await WorkspaceDatabase.open(at: url), c = Conversation(title: "Con archivos", updated: Date(timeIntervalSinceNow: -100 * 86400))
        let file = ContentPart.file(Blob(name: "../../etc/pass wd.txt", mimeType: "text/plain", data: Data(repeating: 65, count: 50_000)))
        try await store.save([ChatMessage(role: .user, parts: [.text("mira"), file, file]), ChatMessage(role: .assistant, text: "visto", model: ModelRef(provider: "p", model: "m"))], in: c)
        try await store.record(UsageRecord(ref: ModelRef(provider: "p", model: "m"), context: UsageContext(feature: "chat"), usage: TokenUsage(input: 1), totalMS: 1))
        try await store.set(["a": 1], for: "ajuste")
        return (store, c)
    }
    @Test func exportsEverythingToAPrivateFolder() async throws {
        let folder = try TemporaryFolder(), (store, c) = try await filled(folder.file("aster.sqlite")), out = folder.file("copia")
        #expect(try await store.exportEverything(to: out) == ExportSummary(conversations: 1, messages: 2, files: 1))
        let conversation = try JSONValue(parsing: Data(contentsOf: out.appendingPathComponent("conversations/\(c.id.uuidString).json")))
        let path = try #require(conversation.at("messages")?[0]?["content"]?[1]?["file"]?.string)
        #expect(path.hasPrefix("files/") && !path.contains(".."))
        #expect(try Data(contentsOf: out.appendingPathComponent(path)) == Data(repeating: 65, count: 50_000))
        #expect(try JSONValue(parsing: Data(contentsOf: out.appendingPathComponent("settings.json"))) == ["ajuste": ["a": 1]])
        #expect(try permissions(out.appendingPathComponent("manifest.json")) == 0o600 && permissions(out) == 0o700)
        await #expect(throws: AsterError.self) { try await store.exportEverything(to: out) }
        await #expect(throws: AsterError.self) { try await store.exportEverything(to: folder.file("aster.sqlite/dentro")) }
    }
    @Test func deletingEverythingLeavesNoTrace() async throws {
        let folder = try TemporaryFolder(), url = folder.file("aster.sqlite"), (store, _) = try await filled(url)
        try Data("viejo".utf8).write(to: folder.file("aster-damaged-1.sqlite"))
        try await store.save(Memory(text: "secretísimo"))
        try await store.deleteEverything()
        #expect(try await store.statistics().conversations == 0)
        #expect(try await store.search("secretisimo", limit: 1).isEmpty)
        await store.close()
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path) == ["aster.sqlite"])
        #expect(try Data(contentsOf: url).range(of: Data("secret".utf8)) == nil)
    }
    @Test func retentionDeletesOnlyWhatIsOldAndFinished() async throws {
        let clock = TestClock(), store = try WorkspaceDatabase.inMemory(now: { clock.now }), long = clock.now - 40 * 86400
        let old = Conversation(title: "vieja", updated: long), pinned = Conversation(title: "fija", updated: long, pinned: true), working = Conversation(title: "activa", status: .running, updated: long), recent = Conversation(title: "nueva", updated: clock.now)
        let lumi = Conversation(kind: .lumi, updated: long)
        try await store.transaction { t in
            for c in [old, pinned, working, recent, lumi] { try t.save(c) }
            for date in [long, clock.now] { try t.insert(ChatMessage(role: .user, text: "x", date: date), owner: 5) }
            try t.insert(ChatMessage(role: .user, text: "x", date: long), owner: 1)
            try t.save(TaskItem(title: "t", conversation: old.id))
            try t.save(RunRecord(feature: "flow", title: "r", status: .completed, started: long, conversation: old.id))
            try t.save(FeedCard(kind: .update, title: "a", state: .done, created: long)); try t.save(FeedCard(kind: .update, title: "b", created: long))
        }
        #expect(try await store.applyRetention(days: 30, keepPinned: true) == RetentionResult(conversations: 1, messages: 2, runs: 1, cards: 1))
        #expect(try await store.tasks(project: nil, includeDone: true).map(\.conversation) == [nil])
        #expect(try await store.applyRetention(days: 30).conversations == 1)
        #expect(Set(try await store.conversations(kind: nil, project: nil, archived: false, limit: 9, before: nil).map(\.title)) == ["activa", "nueva", ""])
        await #expect(throws: AsterError.self) { try await store.applyRetention(days: 0) }
    }
    @Test func compactingReturnsSpace() async throws {
        let folder = try TemporaryFolder(), (store, c) = try await filled(folder.file("aster.sqlite"))
        let before = try await store.statistics().bytes
        try await store.deleteConversation(c.id)
        try await store.compact()
        #expect(try await store.statistics().bytes < before - 40_000)
        #expect(try await store.verifyIntegrity().isEmpty)
    }
    @Test func theBenchmarkMeasuresEverything() async throws {
        let folder = try TemporaryFolder(), results = try await StoreBenchmark.run(messages: 400, samples: 20, in: folder.url)
        #expect(results.count == 9 && results.allSatisfy { $0.samples > 0 })
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path).isEmpty)
    }
}
