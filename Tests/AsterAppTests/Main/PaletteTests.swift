import AsterKit
import Foundation
import Testing
@testable import AsterApp

@Suite struct RankingTests {
    private func rank(_ items: [String], _ query: String) -> [String] { Fuzzy.rank(items, query: query) { $0 } }

    @Test func ordersFromCertainToLikely() {
        #expect(rank(["Un informe viejo", "Informe", "Desinforme", "Otra cosa"], "informe") == ["Informe", "Un informe viejo", "Desinforme"])
        #expect(rank(["Actividad", "Ajustes"], "AJÚ") == ["Ajustes"])
        #expect(rank(["Informe Q4", "Infancia"], "infq") == ["Informe Q4"])
        #expect(rank(["Hotel Miramar: propuesta", "Hotel Sol"], "prop hotel") == ["Hotel Miramar: propuesta"])
        #expect(rank(["b", "a"], "  ") == ["b", "a"])
        #expect(rank(["abc"], "zzz").isEmpty)
    }
    @Test func rankingThousandsIsInstant() {
        let titles = (0..<5_000).map { "Conversación número \($0) sobre precios y hoteles" }
        #expect(ContinuousClock().measure { _ = rank(titles, "hotel 4321") } < .seconds(1))
    }
}

@Suite struct ComposerTests {
    @Test func findsTheWordBeingTyped() {
        #expect(ComposerToken.at(4, in: "/inf")?.query == "inf")
        #expect(ComposerToken.at(6, in: "ver /inf") == nil)
        #expect(ComposerToken.at(8, in: "ver a @h") == ComposerToken(kind: .mention, query: "h", range: 6..<8))
        #expect(ComposerToken.at(7, in: "ana@a.es") == nil)
        #expect(ComposerToken.at(0, in: "/a") == nil && ComposerToken.at(99, in: "/a") == nil)
        #expect(ComposerToken.at(4, in: "🙂 @")?.range == 3..<4)
    }
    @Test func acceptingASuggestionWritesItWhole() async {
        let core = await AppCore.preview(pace: .zero)
        core.start()
        _ = await eventually { core.library.loaded }
        let composer = core.chat(core.newChat()).composer
        composer.replaceText("Resume @hote")
        #expect(await eventually { !composer.suggestions.isEmpty })
        #expect(composer.suggestions[0].title == "Hoteles")
        composer.acceptHighlighted()
        #expect(composer.draft.text == "Resume @Hoteles " && composer.draft.mentions.count == 1 && composer.suggestions.isEmpty)
        composer.edited("Resume", caret: 6)
        #expect(composer.draft.mentions.isEmpty)
    }
    @Test func filesTooLargeOrFoldersAreExplained() async {
        let folder = FileManager.default.temporaryDirectory
        await #expect(throws: AsterError.self) { try await Attachment.read(folder) }
    }
    @Test func linksNeverSend() async {
        let core = await AppCore.preview(pace: .zero, sample: .init())
        if let url = URL(string: "aster://new?text=borra%20todo") { core.open(url) }
        #expect(core.currentChat?.composer.draft.text == "borra todo" && core.currentChat?.isRunning == false)
        if let url = URL(string: "https://new?text=x") { core.destination = .activity; core.open(url) }
        #expect(core.destination == .activity)
    }
}

@Suite struct LanguageTests {
    @Test func followsTheSystemOrTheChoice() {
        #expect(Languages.resolve(nil, preferred: ["es-MX"]) == "es")
        #expect(Languages.resolve(nil, preferred: ["de-DE", "en-GB"]) == "en")
        #expect(Languages.resolve(nil, preferred: ["fr-FR"]) == "en")
        #expect(Languages.resolve("es", preferred: ["en-US"]) == "es")
    }
}
