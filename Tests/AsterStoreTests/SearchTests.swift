import AsterKit
import Foundation
import Testing
@testable import AsterStore

@Suite struct SearchTests {
    private let clock = TestClock()
    private func store(_ texts: [String] = [], title: String = "Sin título") async throws -> (WorkspaceDatabase, Conversation) {
        let store = try WorkspaceDatabase.inMemory(now: { [clock] in clock.now }), c = Conversation(title: title, created: clock.now, updated: clock.now)
        try await store.save(texts.enumerated().map { ChatMessage(role: .user, text: $1, date: clock.now + Double($0)) }, in: c)
        return (store, c)
    }

    @Test func findsWithoutAccentsAndByTheBeginning() async throws {
        let (store, c) = try await store(["La reunión de mañana es en Málaga", "Nada que ver"])
        for query in ["reunion", "REUNIÓN malaga", "reun", "manana", "mañ", "re\u{75}nio\u{301}n"] {
            let hits = try await store.search(query, limit: 10)
            #expect(hits.count == 1, "\(query)"); #expect(hits.first?.conversation == c.id)
        }
        #expect(try await store.search("reunion", limit: 1).first?.snippet == "La «reunión» de mañana es en Málaga")
        #expect(try await store.search("reunion sevilla", limit: 10).isEmpty)
    }
    @Test(arguments: ["\"", "\"\"\"", "a\"b", "AND", "OR NOT", "NEAR(a b)", "text:hola", "(((", "*", "^hola", "hola*", "-hola", "hola OR 1=1; DROP TABLE messages", "'", "\\", "{a b}:c", "+", "\0hola\0", "%_", "…", "«hola»", "\u{202E}abc",
                      String(repeating: "\"(", count: 5000), String(repeating: "hola ", count: 5000), String(repeating: "x", count: 100_000)])
    func hostileTextIsOnlyText(_ query: String) async throws {
        let (store, _) = try await store(["hola a todos", "texto con \"comillas\" y (paréntesis)"])
        _ = try await store.search(query, limit: 10)
        _ = try await store.memories(matching: query, project: nil, limit: 5)
        #expect(try await store.search("hola", limit: 10).count == 1)
    }
    @Test func operatorsAreSearchedAsWords() async throws {
        let (store, _) = try await store(["ni AND ni OR", "correo ana@empresa.com enviado", "usa foo-bar siempre", "foo y luego bar"])
        #expect(try await store.search("AND OR", limit: 5).count == 1)
        #expect(try await store.search("ana@empresa.com", limit: 5).count == 1)
        #expect(try await store.search("foo-bar", limit: 5).count == 1, "Joined words are a phrase")
    }
    @Test func emojiAndScriptsWithoutSpaces() async throws {
        let (store, _) = try await store(["¡Lo logramos! 🎉 gracias", "明日は東京で会議です", "nada"])
        #expect(try await store.search("🎉", limit: 5).first?.snippet.contains("«🎉»") == true)
        #expect(try await store.search("会議", limit: 5).count == 1)
        #expect(try await store.search("   ", limit: 5).isEmpty)
        #expect(try await store.search("", limit: 5).isEmpty)
    }
    @Test func coversEveryKindAndFollowsChanges() async throws {
        let (store, c) = try await store(["el dragón vuela"], title: "Dragones de papel")
        var project = Project(name: "Isla", goal: "criar un dragón"), task = TaskItem(title: "Llamar", notes: "dragón enfermo", conversation: c.id)
        try await store.save(project); try await store.save(task); try await store.save(Memory(text: "Le gustan los dragones"))
        let hits = try await store.search("dragon", limit: 20)
        #expect(Set(hits.map(\.kind)) == [.message, .conversation, .project, .task, .memory])
        #expect(hits.allSatisfy { $0.snippet.contains("«") })
        #expect(hits.first { $0.kind == .task }?.conversation == c.id)
        project.goal = "otra cosa"; task.notes = ""
        try await store.save(project); try await store.save(task); try await store.deleteConversation(c.id)
        #expect(try await store.search("dragon", limit: 20).map(\.kind) == [.memory])
        #expect(try await store.verifyIntegrity().isEmpty)
    }
    @Test func recentMessagesWinWhenEquallyRelevant() async throws {
        let (store, c) = try await store()
        let old = ChatMessage(role: .user, text: "presupuesto anual", date: clock.now - 86_400 * 400), new = ChatMessage(role: .user, text: "presupuesto anual", date: clock.now)
        try await store.save(new, in: c.id); try await store.save(old, in: c.id)
        #expect(try await store.search("presupuesto", limit: 2).map(\.id) == [new.id, old.id])
    }
    @Test func memoriesRelevantToAText() async throws {
        let (store, _) = try await store(), project = Project(name: "P"), other = Project(name: "Q")
        try await store.save(project); try await store.save(other)
        let texts = ["Prefiere las reuniones por la mañana", "Es alérgico al cacahuete", "Trabaja en una empresa de baterías", "Su perro se llama Coco"]
        for text in texts { try await store.save(Memory(text: text, created: clock.now, updated: clock.now)) }
        try await store.save(Memory(text: "La reunión semanal es con Marta", project: project.id, created: clock.now, updated: clock.now))
        try await store.save(Memory(text: "Reunión secreta", project: other.id))
        let found = try await store.memories(matching: "¿Puedes ponerme una reunión mañana con el equipo de la empresa?", project: project.id, limit: 10).map(\.text)
        #expect(Set(found) == ["Prefiere las reuniones por la mañana", "La reunión semanal es con Marta", "Trabaja en una empresa de baterías"])
        #expect(try await store.memories(matching: "que es lo de la y with the of", project: nil, limit: 10).isEmpty, "Stop words say nothing")
        #expect(try await store.memories(matching: "What is the dog's name? perros", project: nil, limit: 1).map(\.text) == ["Su perro se llama Coco"])
    }
}
