import AsterKit
import Foundation
import Testing
@testable import AsterApp

struct KeptThingsTests {
    private func core() async -> AppCore { await AppCore.preview(pace: .zero, sample: .init()) }

    @Test func memoriesAreSeenCorrectedAndForgotten() async throws {
        let store = await core().services.store
        let open = Project(name: "Tienda"), closed = Project(name: "Feria", archived: true)
        try await store.save(open); try await store.save(closed)
        for (text, project) in [("Sin IVA", nil), ("Abre en abril", open.id), ("El puesto es el 12", closed.id)] { try await store.save(Memory(text: text, project: project, source: .learned)) }
        let model = MemoriesModel(store: store)
        await model.load()
        #expect(Set(model.memories.map(\.text)) == ["Sin IVA", "Abre en abril", "El puesto es el 12"] && model.memories.count == 3, "Once each, those of archived projects too")
        model.query = "feria"
        #expect(model.shown.map(\.text) == ["El puesto es el 12"])
        model.query = ""
        let tax = try #require(model.memories.first { $0.text == "Sin IVA" })
        await model.correct(tax, to: "Con IVA")
        #expect(model.memories.first { $0.id == tax.id }.map { [$0.text, $0.source.rawValue] } == ["Con IVA", "user"])
        // What the field of a row says while it goes away must not bring the memory back.
        await model.forget(tax)
        await model.correct(tax, to: "Con IVA")
        #expect(model.memories.count == 2)
        await model.add("  ")
        await model.add(" Trato de tú ")
        #expect(model.memories.count == 3 && model.memories.first?.text == "Trato de tú" && model.problem == nil)
    }
    @Test func whatIsArchivedComesBackOrGoesForGood() async throws {
        let core = await core(), store = core.services.store
        let chat = Conversation(title: "Alquiler", archived: true), part = Conversation(kind: .part, title: "Agente", archived: true), watch = Conversation(kind: .lumi, title: "Ronda", archived: true)
        for conversation in [chat, part, watch] { try await store.save(conversation) }
        let project = Project(name: "Feria", archived: true), old = Conversation(title: "Vieja", archived: true)
        try await store.save(project)
        var forgotten: [UUID] = []
        core.forget = { forgotten.append($0) }
        let model = ArchiveModel(core: core)
        await model.load()
        #expect(model.conversations.map(\.id) == [chat.id] && model.projects.map(\.id) == [project.id], "What agents and Lumi keep for themselves is not the person's")
        await model.restore(chat)
        #expect(model.conversations.isEmpty)
        #expect(try await store.conversation(chat.id)?.archived == false)
        await model.delete(project)
        #expect(model.projects.isEmpty && forgotten.isEmpty)
        try await store.save(old)
        await model.delete(old)
        #expect(try await store.conversation(old.id) == nil)
        #expect(forgotten == [old.id] && model.problem == nil)
    }
}
