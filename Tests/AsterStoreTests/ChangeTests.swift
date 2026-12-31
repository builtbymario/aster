import AsterKit
import Foundation
import Testing
@testable import AsterStore

@Suite struct ChangeTests {
    @Test func everyListenerHearsEveryChange() async throws {
        let store = try WorkspaceDatabase.inMemory(), c = Conversation(), a = store.changes(), b = store.changes()
        try await store.save(c); try await store.save(ChatMessage(role: .user, text: "x"), in: c.id); try await store.set(1, for: "k")
        for stream in [a, b] { #expect(await take(3, from: stream) == [.conversation(c.id), .messages(c.id), .settings]) }
    }
    @Test func aBurstBecomesOneChange() async throws {
        let store = try WorkspaceDatabase.inMemory(), c = Conversation(), stream = store.changes()
        try await store.save(c)
        for i in 0..<200 { try await store.save(ChatMessage(role: .user, text: "\(i)"), in: c.id) }
        try await store.save(TaskItem(title: "fin"))
        #expect(await take(3, from: stream) == [.conversation(c.id), .messages(c.id), .tasks])
    }
    @Test func whatFailsOrChangesNothingIsSilent() async throws {
        let store = try WorkspaceDatabase.inMemory(), stream = store.changes()
        try? await store.save(ChatMessage(role: .user, text: "x"), in: UUID())
        try await store.deleteTask(UUID()); try await store.deleteProject(UUID()); try await store.deleteConversation(UUID())
        try await store.save(Project(name: "P"))
        #expect(await take(1, from: stream) == [.projects])
    }
    @Test func listenersEndWithTheirTaskOrTheStore() async throws {
        let store = try WorkspaceDatabase.inMemory()
        let cancelled = Task { [stream = store.changes()] in for await _ in stream {}; return true }
        cancelled.cancel()
        #expect(await cancelled.value)
        let ended = Task { [stream = store.changes()] in for await _ in stream {}; return true }
        await store.close()
        #expect(await ended.value)
        for await _ in store.changes() { Issue.record("A closed store has no changes") }
    }
}
