import AsterKit
import Foundation
import Testing
@testable import AsterFlow

@Suite struct RecipeTests {
    private static func note(_ text: String) -> String { #"{"do":"press","target":"Nueva nota"}"# + "\n" + #"{"do":"type","text":"\#(text)"}"# + "\n" + #"{"do":"done","text":"Apuntado."}"# }
    private func recipe(_ pattern: String, app: String = "com.apple.Notes", state: Recipe.State = .active, _ steps: (FlowStep, Anchor?)...) -> Recipe {
        Recipe(pattern: pattern, title: pattern, steps: steps.map { RecipeStep(step: $0.0, app: app, anchor: $0.1) }, state: state)
    }

    /// Twice with a model, then never again: what was said is a slot, not a constant.
    @Test func learnsFromTwoSuccessesAndStopsAsking() async throws {
        let router = ScriptedRouter(Self.note("Llevar pan"), Self.note("Llevar leche"))
        let stage = await Stage(router: router)
        let first = await stage.run("recuérdame llevar pan entre mis cosas")
        #expect(first.sources == [.model])
        #expect(await stage.recipes.recipes().map(\.state) == [.learning])
        let second = await stage.run("recuérdame llevar leche entre mis cosas")
        let learned = try #require(await stage.recipes.recipes().first)
        #expect(await stage.recipes.recipes().count == 1 && learned.state == .active)
        #expect(learned.pattern == "recuerdame {1} entre mis cosas")
        #expect(!"\(learned.steps)".contains("pan") && !"\(learned.steps)".contains("leche"))
        #expect(second.events.contains(.learned(learned)))
        let third = await stage.run("Recuérdame llevar «huevos frescos» entre mis cosas, por favor")
        #expect(third.sources == [.recipe] && third.status == .completed && router.requests.current.count == 2)
        #expect(third.state.notes.last == "Llevar «huevos frescos»")
    }

    /// Everything that reaches the disk without the person saving it, the title included.
    @Test func nothingPersonalIsWrittenDown() async throws {
        let stage = await Stage(router: ScriptedRouter(Self.note("Llevar pan")))
        await stage.run("recuérdame llevar pan entre mis cosas")
        let learned = try #require(await stage.recipes.recipes().first)
        #expect(learned.title == "recuérdame … entre mis cosas")
        #expect(!String(decoding: try JSONEncoder().encode(learned), as: UTF8.self).contains("pan"))
        for command in ["recuérdame llevar pan para Ana", "recuérdame llevar pan al 600123123", "recuérdame llevar pan a ana@example.com"] {
            let stage = await Stage(router: ScriptedRouter(Self.note("Llevar pan")))
            #expect(await stage.run(command).status == .completed)
            #expect(await stage.recipes.recipes().isEmpty, "\(command)")
        }
    }
    @Test(arguments: [("https://www.youtube.com", true), ("https://www.youtube.com/results?search_query=gatos", true), ("https://www.youtube.com/results?search_query=perros", false),
                      ("https://red.example/in/ana-lopez", false), ("https://chat.example/34600123123?text=gatos", false), ("mailto:ana@example.com", false), ("https://red.example/#ana", false)])
    func onlyPlainAddressesAreLearned(url: String, kept: Bool) {
        let report = StepReport(number: 1, step: .openURL(url), title: "", outcome: .verified, timing: StepTiming())
        let done = [StepResult(report: report, app: nil, anchor: nil, acted: true)]
        #expect((RecipeBook.learn("quiero ver gatos", done) != nil) == kept)
        #expect(RecipeBook.learn("quiero ver gatos", done, constants: true) != nil)
    }
    /// What a model writes later is reviewed as its own, even under a phrase the person saved.
    @Test func aModelDoesNotInheritTheTrustOfASavedRecipe() {
        let saved = Recipe(pattern: "abre lo mio", title: "Abre lo mío", steps: [RecipeStep(step: .openURL("https://uno.example"), app: "")], state: .active, saved: true)
        let other = Recipe(pattern: "abre lo mio", title: "abre lo mío", steps: [RecipeStep(step: .openURL("https://dos.example"), app: "")])
        #expect(!RecipeBook.merge(other, into: saved).saved)
        var same = saved; same.saved = false
        #expect(RecipeBook.merge(same, into: saved).saved)
    }

    @Test func whatTheModelComposedIsNotKept() async {
        let stage = await Stage(router: ScriptedRouter(Self.note("Querida Ana: te debo una cena.")))
        #expect(await stage.run("escríbele algo bonito a Ana").status == .completed)
        #expect(await stage.recipes.recipes().isEmpty)
    }
    @Test func contentsAreOnlyKeptWhenTheyWereNamed() async {
        for (command, kept) in [("enséñame lo último del presupuesto de mayo", true), ("enséñame lo más urgente", false)] {
            let stage = await Stage(front: "Mail", router: ScriptedRouter(#"{"do":"press","target":"Presupuesto de mayo"}"# + "\n" + #"{"do":"done"}"#))
            let run = await stage.run(command)
            #expect(run.state.openMessage == 0)
            let recipes = await stage.recipes.recipes()
            #expect(recipes.isEmpty != kept)
            if kept { #expect(recipes[0].pattern == "ensename lo ultimo del {1}" && recipes[0].steps[0].anchor == nil) }
        }
    }

    @Test func aSlotNeverSwallowsAnotherCommand() {
        let known = [recipe("avisa a {1}", (.type("{1}", enter: false), nil))]
        #expect(RecipeBook.match("avisa a Ana López", in: known, front: "com.apple.Notes")?.slots == ["Ana López"])
        #expect(RecipeBook.match("avisa a Ana y pulsa borrar cuenta", in: known, front: "com.apple.Notes") == nil)
        #expect(RecipeBook.match("avisa ya a Ana", in: known, front: "com.apple.Notes") == nil)
        #expect(RecipeBook.match("avisa a Ana", in: known, front: "com.apple.mail") == nil, "learned in another app")
        #expect(RecipeBook.match("avisa a Ana", in: [recipe("avisa a {1}", state: .learning, (.closeWindow, nil))], front: "com.apple.Notes") == nil)
    }
    @Test func searchesInAddressesHaveSlots() throws {
        let step = RecipeStep(step: .openURL("https://www.youtube.com/results?search_query=%7B1%7D"), app: "")
        #expect(step.filled(with: ["gatos & perros"]) == .openURL("https://www.youtube.com/results?search_query=gatos%20%26%20perros"))
    }

    @Test func anAnchorNeedsExactlyOneControl() async throws {
        let shop = SimulatedDesktop(); await shop.visit("https://tienda.example")
        let index = ElementIndex(try await shop.snapshot(of: nil, options: .init()))
        #expect(Anchor(role: .button, name: "Añadir al carrito").find(in: index) == nil)
        #expect(Anchor(role: .button, name: "Añadir al carrito", section: "Teclado").find(in: index)?.section == "Teclado")
        #expect(Anchor(role: .textField, identifier: "WEB_BROWSER_ADDRESS_AND_SEARCH_FIELD", name: "Otro nombre").find(in: index) != nil)
        #expect(Anchor(role: .link, name: "Pagar").find(in: index) == nil)
    }
    /// The control has another name today: the model finds the way once and the recipe learns it.
    @Test func aMovedControlIsRelearned() async throws {
        let old = recipe("recuerdame {1} entre mis cosas", (.press(Target("Crear"), .single), Anchor(role: .button, identifier: "create", name: "Crear")), (.type("{1^}", enter: false), nil))
        let router = ScriptedRouter(Self.note("Llevar pan"))
        let stage = await Stage(router: router, recipes: MemoryRecipeStore([old]))
        let first = await stage.run("recuérdame llevar pan entre mis cosas")
        #expect(first.sources == [.recipe, .model] && first.state.notes.last == "Llevar pan")
        let healed = try #require(await stage.recipes.recipes().first)
        #expect(healed.id == old.id && healed.state == .active && healed.failures == 0 && healed.steps[0].anchor?.identifier == "newNote")
        #expect(await stage.run("recuérdame comprar té entre mis cosas").sources == [.recipe])
        #expect(router.requests.current.count == 1)
    }
    @Test func whatKeepsFailingIsRetired() async {
        let stage = await Stage(recipes: MemoryRecipeStore([recipe("haz lo mio", (.press(Target("Crear"), .single), Anchor(role: .button, name: "Crear")))]))
        for _ in 0..<3 { #expect(await stage.run("haz lo mío").status == .failed) }
        #expect(await stage.recipes.recipes().first?.state == .retired)
        #expect(await stage.run("haz lo mío").sources.isEmpty)
    }
    @Test func aRecipeStillAsksBeforeWhatMatters() async {
        let delete = recipe("limpia lo mio", app: "com.apple.Safari", (.press(Target("Borrar cuenta"), .single), Anchor(role: .button, name: "Borrar cuenta")))
        let stage = await Stage(visit: "https://noticias.example", gate: OpenGate(), recipes: MemoryRecipeStore([delete]))
        let run = await stage.run("limpia lo mío")
        #expect(run.sources == [.recipe] && run.status == .stopped && !run.state.accountDeleted && stage.approver.requests.current.count == 1)
        #expect(await stage.recipes.recipes().first?.failures == 0, "saying no is not a failure of the recipe")
    }

    @Test func thePersonCanSaveATask() async throws {
        let stage = await Stage()
        await #expect(throws: AsterError.self) { try await stage.engine.saveLastTask() }
        await stage.run("pulsa nueva nota y escribe comprar pan")
        let saved = try await stage.engine.saveLastTask()
        #expect(saved.saved && saved.state == .active && saved.steps.count == 2)
        #expect(await stage.recipes.recipes() == [saved])
        let bank = await Stage(visit: "https://banco.example")
        await bank.run("escribe 1234 en contraseña") { event, engine in if case .handOff = event { engine.resume() } }
        await #expect(throws: AsterError.self) { try await bank.engine.saveLastTask() }
    }
    @Test func filesSurviveADamagedNeighbour() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let one = Recipe(pattern: "haz {1}", title: "Haz", steps: [RecipeStep(step: .set(Target("Para"), "{1}", enter: true), app: "a", anchor: Anchor(role: .textField, name: "Para"))], created: Date(timeIntervalSince1970: 1), updated: Date(timeIntervalSince1970: 2))
        try await FileRecipeStore(folder: folder).save(one)
        try Data("{".utf8).write(to: folder.appendingPathComponent("roto.json"))
        let again = FileRecipeStore(folder: folder)
        #expect(try await again.recipes() == [one])
        try await again.delete(one.id)
        #expect(try await FileRecipeStore(folder: folder).recipes().isEmpty)
    }
}
