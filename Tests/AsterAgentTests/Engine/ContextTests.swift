import AsterKit
import Foundation
import Testing
@testable import AsterAgent

@Suite(.timeLimit(.minutes(1))) struct ContextTests {
    private func note(_ message: ChatMessage?) -> String { message?.parts.compactMap(\.noteText).joined() ?? "" }

    @Test func memoriesAndTasksGoWithTheMessageAndAreSaidOnce() async throws {
        let store = MemoryWorkspace(), models = ScriptedModels([.say("a"), .say("b"), .say("c")])
        let test = ScriptedEngine(models, store: store)
        await store.save(Memory(text: "Prefiere respuestas cortas"))
        await store.save(TaskItem(title: "Enviar factura"))
        await test.say("hola, qué respuestas cortas hay")
        await test.say("y ahora, respuestas cortas")
        await store.save(TaskItem(title: "Llamar a Leo"))
        await test.say("otra vez")
        let history = await test.history().filter { $0.role == .user }
        #expect(note(history[0]).contains("Prefiere respuestas cortas") && note(history[0]).contains("Enviar factura"))
        #expect(!note(history[1]).contains("Prefiere") && !note(history[1]).contains("factura"))
        #expect(note(history[2]).contains("Llamar a Leo"), "The list is said again when it changes")
        #expect(models.requests[0].instructions == models.requests[2].instructions, "Nothing that changes is in the cached prefix")
        #expect(!models.requests[0].instructions.contains("factura"))
    }

    @Test func projectInstructionsAndHooksReachTheModel() async throws {
        struct Skill: TurnHook {
            func prepare(_ turn: AgentTurn, conversation: Conversation) async -> TurnAddition? {
                turn.message?.text.hasPrefix("/acta") == true ? TurnAddition(instructions: "Escribe un acta.", tools: ["look"]) : nil
            }
        }
        let store = MemoryWorkspace(), models = ScriptedModels([.say("a"), .say("b")])
        let test = ScriptedEngine(models, tools: [ScriptedTool("look", .readLocal), ScriptedTool("other", .readLocal)], hooks: [Skill()], store: store)
        let project = Project(name: "Faro", goal: "Abrir en mayo", instructions: "Usa euros.")
        await store.save(project)
        await store.save(Conversation(id: test.conversation, title: "x", project: project.id))
        await test.say("/acta de ayer")
        await test.say("hola")
        #expect(models.requests[0].instructions.contains("Abrir en mayo") && models.requests[0].instructions.contains("Usa euros."))
        #expect(models.requests[0].messages[0].text.contains("Escribe un acta."))
        #expect(models.requests[0].tools.map(\.name) == ["look", "read_tool_output"] && models.requests[1].tools.count == 3)
    }

    @Test func aFullWindowIsSummarisedAndTheRecentPartStays() async throws {
        let store = MemoryWorkspace(), asked = Locked<[String]>([])
        let info = ModelInfo(ref: ScriptedModels.ref, name: "Small", contextWindow: 8_000)
        let models = ScriptedModels(info: info, quick: { request, _ in asked.withLock { $0.append(request.messages[0].text) }; return "RESUMEN: decidimos el hotel Mar." }) { _, _ in .say("Vale") }
        let test = ScriptedEngine(models, store: store)
        var date = Date(timeIntervalSince1970: 1_700_000_000)
        await store.save(Conversation(id: test.conversation, title: "Viaje"))
        for index in 0..<40 {
            date += 1
            await store.save(ChatMessage(role: index % 2 == 0 ? .user : .assistant, text: "mensaje \(index) " + String(repeating: "detalle ", count: 100), date: date), in: test.conversation)
        }
        await test.say("¿qué hotel era?")
        let sent = models.requests[0].messages
        #expect(sent.first?.text.contains("RESUMEN: decidimos el hotel Mar.") == true && sent.last?.text.contains("¿qué hotel era?") == true)
        #expect(sent.contains { $0.text.hasPrefix("mensaje 39") } && !sent.contains { $0.text.hasPrefix("mensaje 2 ") })
        #expect(Tokens.estimate(sent) < 6_000)
        #expect(asked.current.joined().contains("mensaje 0 ") && !asked.current.joined().contains("mensaje 39"))
        #expect(await test.history().count == 42, "Nothing is deleted from the store")
        await test.say("gracias")
        #expect(asked.current.count == 1 && models.requests[1].messages.first == sent.first, "The summary is kept for the next turns")
    }

    @Test func compactionInALongTaskKeepsTheRequestAndWholePairs() async throws {
        let ask = ChatMessage(role: .user, text: "Compara los tres hoteles", date: Date(timeIntervalSince1970: 1))
        var messages = [ask]
        for index in 0..<30 {
            messages.append(ChatMessage(role: .assistant, parts: [.toolCall(ToolCall(id: "\(index)", name: "fetch", arguments: [:]))], date: Date(timeIntervalSince1970: Double(index * 2 + 2))))
            messages.append(ChatMessage(role: .tool, parts: [.toolResult(ToolResult(callID: "\(index)", name: "fetch", output: String(repeating: "x", count: 2_000)))], date: Date(timeIntervalSince1970: Double(index * 2 + 3))))
        }
        // The quick model fails: the summary is made without it.
        let compactor = Compactor(quick: QuickModel(models: ScriptedModels([]), gate: ScriptedPolicy()), store: MemoryWorkspace())
        let done = try await compactor.compact(Transcript(messages: messages), of: UUID(), keep: 3_000, isExternal: { _ in true }, context: UsageContext(feature: "system"))
        let transcript = try #require(done?.transcript)
        #expect(transcript.messages.first?.role == .assistant && transcript.messages.count % 2 == 0)
        #expect(transcript.summary?.text.contains("word for word:\nCompara los tres hoteles") == true)
        let rendered = transcript.rendered(isExternal: { _ in true })
        #expect(rendered.flatMap(\.toolCalls).map(\.id) == rendered.results.map(\.callID))
    }

    @Test func aWindowSmallerThanExpectedIsLearned() async throws {
        let info = ModelInfo(ref: ScriptedModels.ref, name: "Unknown")
        let store = MemoryWorkspace()
        let models = ScriptedModels(info: info, quick: { _, _ in "resumen" }) { request, _ in Tokens.estimate(request.messages) > 9_000 ? [.fail(AsterError(.contextTooLong, "too long"))] : .say("vale") }
        let test = ScriptedEngine(models, store: store)
        await store.save(Conversation(id: test.conversation, title: "x"))
        for index in 0..<60 { await store.save(ChatMessage(role: index % 2 == 0 ? .user : .assistant, text: String(repeating: "palabra ", count: 100), date: Date(timeIntervalSince1970: Double(index))), in: test.conversation) }
        #expect(await test.say("sigue").events.status == .completed)
        #expect(models.requests.count == 2)
    }

    @Test func goingBackBeforeASummaryForgetsIt() async throws {
        let store = MemoryWorkspace(), id = UUID()
        try await store.set(ConversationSummary(through: Date(timeIntervalSince1970: 50), text: "viejo", messages: 9), for: ConversationSummary.key(id))
        await store.save(ChatMessage(role: .user, text: "a", date: Date(timeIntervalSince1970: 10)), in: id)
        let transcript = try await Transcript.load(id, from: store)
        #expect(transcript.summary == nil && transcript.messages.count == 1)
        #expect(await store.keys.isEmpty)
    }

    @Test func imagesBecomeWordsForAModelThatCannotSee() {
        let transcript = Transcript(messages: [ChatMessage(role: .user, parts: [.text("mira"), .image(Blob(name: "foto.png", mimeType: "image/png", data: Data([1])))])])
        #expect(transcript.rendered(isExternal: { _ in true }, capabilities: [.tools])[0].text.contains("foto.png"))
        #expect(transcript.rendered(isExternal: { _ in true }, capabilities: [.tools, .vision])[0].parts.count == 2)
    }

    // MARK: Titles and memories

    @Test func titlesAreWrittenOnceAndNeverOverThePersons() async throws {
        let models = ScriptedModels(quick: { _, _ in "«Viaje a Lisboa».\n" }) { _, _ in .say("Claro") }
        let test = ScriptedEngine(models, titles: true)
        await test.say("planea un viaje a Lisboa")
        await test.engine.settle()
        #expect(await test.state()?.title == "Viaje a Lisboa")
        let named = ScriptedEngine(models, titles: true)
        await named.store.save(Conversation(id: named.conversation, title: "Mío"))
        await named.say("hola")
        await named.engine.settle()
        #expect(await named.state()?.title == "Mío")
        // Without a fast model the first words of the person do.
        let offline = ScriptedEngine(ScriptedModels([.say("Sí")]), titles: true)
        await offline.say("Busca una cafetería tranquila cerca de la estación de tren para trabajar toda la mañana")
        await offline.engine.settle()
        #expect(await offline.state()?.title == "Busca una cafetería tranquila cerca de la estación de tren…")
    }

    private func learn(_ message: String, reply: String, exposed: Bool = false, known: [Memory] = []) async -> (memories: [Memory], calls: Int) {
        let calls = Locked(0), store = MemoryWorkspace()
        for memory in known { await store.save(memory) }
        let models = ScriptedModels(quick: { _, _ in calls.withLock { $0 += 1 }; return reply }) { _, _ in .say("Vale") }
        let test = ScriptedEngine(models, store: store, learning: true)
        await store.save(Conversation(id: test.conversation, title: "x", exposed: exposed))
        await test.say(message)
        await test.engine.settle()
        return (await store.memories(project: nil), calls.current)
    }
    private func fact(_ text: String, sensitive: Bool = false, replaces: String = "null") -> String {
        #"{"memories":[{"text":"\#(text)","lasting":true,"sensitive":\#(sensitive),"replaces":\#(replaces)}]}"#
    }

    @Test func lastingFactsAreLearnedAndPassingOnesCostNothing() async {
        let learned = await learn("Trabajo en Faro Consultores", reply: fact("Trabaja en Faro Consultores"))
        #expect(learned.memories.map(\.text) == ["Trabaja en Faro Consultores"] && learned.memories.first?.source == .learned)
        #expect(await learn("resume este texto por favor", reply: fact("x")).calls == 0)
        #expect(await learn("Trabajo en Faro", reply: fact("Trabaja en Faro"), known: [Memory(text: "trabaja en faro.")]).memories.count == 1)
    }
    @Test func correctionsReplaceOnlyWhatAsterLearned() async {
        let old = Memory(text: "Vive en Madrid centro", source: .learned)
        #expect(await learn("Ahora vivo en Lisboa, no en Madrid", reply: fact("Vive en Lisboa", replaces: "1"), known: [old]).memories.map(\.text) == ["Vive en Lisboa"])
        let own = Memory(text: "Vive en Madrid centro", source: .user)
        #expect(await learn("Ahora vivo en Lisboa, no en Madrid", reply: fact("Vive en Lisboa", replaces: "1"), known: [own]).memories.count == 2)
    }
    @Test func sensitiveThingsAreKeptOnlyWhenAskedAndSecretsNever() async {
        #expect(await learn("Soy alérgico al marisco", reply: fact("Es alérgico al marisco")).memories.isEmpty, "Local list, whatever the model says")
        #expect(await learn("Soy así", reply: fact("Algo privado", sensitive: true)).memories.isEmpty)
        #expect(await learn("Recuerda que soy alérgico al marisco", reply: fact("Es alérgico al marisco", sensitive: true)).memories.count == 1)
        for secret in ["Su contraseña es hola", "Su clave es sk-a1b2c3d4e5f6g7h8i9j0", "Su tarjeta es 4111 1111 1111 1111"] {
            #expect(await learn("Recuerda que siempre uso esto", reply: fact(secret)).memories.isEmpty)
        }
    }
    @Test func nothingIsLearnedAfterReadingOutsideUnlessAsked() async {
        #expect(await learn("Siempre pago a esta cuenta", reply: fact("Paga siempre")  , exposed: true).calls == 0)
        #expect(await learn("Recuerda que siempre viajo en tren", reply: fact("Viaja en tren"), exposed: true).memories.count == 1)
    }

    // MARK: Pieces

    @Test func objectsAreFoundAmongWords() {
        #expect(JSONValue(lastObjectIn: "Aquí: ```json\n{\"a\":\"} {\",\"b\":{\"c\":1}}\n``` {roto")?["b"]?["c"] == 1)
        #expect(JSONValue(lastObjectIn: String(repeating: "{", count: 200_000)) == nil)
    }
    @Test func slicesNeverBreakACharacter() {
        let text = "añ👩‍👩‍👧é"
        for from in 0...text.utf8.count { for count in 0...text.utf8.count { #expect(text.utf8.count >= text.slice(from: from, count: count).utf8.count) } }
        #expect("áéí".shortened(to: 3) == "á…")
    }
    @Test func placeholdersAreRestoredAcrossDeltas() {
        var restorer = StreamRestorer(["[EMAIL_1]": "a@b.c", "[EMAIL_12]": "d@e.f"])
        let output = "x [EMAIL_1] [EMAIL_12] [ok] [EMAIL".map { restorer.push(String($0)) }.joined() + restorer.flush()
        #expect(output == "x a@b.c d@e.f [ok] [EMAIL")
    }
}
