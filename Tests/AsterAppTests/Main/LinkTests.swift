import AsterKit
import AsterPulse
@testable import AsterMac
import Foundation
import Testing
@testable import AsterApp

@Suite struct LinkTests {
    private func open(_ text: String, in core: AppCore) throws { core.open(try #require(URL(string: text))) }

    @Test func aLinkFillsTheMessageAndNeverSends() async throws {
        let core = await AppCore.preview(pace: .zero, sample: .init())
        try open("aster://new?text=borra%20todo", in: core)
        #expect(core.currentChat?.composer.draft.text == "borra todo" && core.currentChat?.isRunning == false)
        core.destination = .activity
        try open("https://new?text=x", in: core)
        #expect(core.destination == .activity)
        try open("aster://signal/mail/12", in: core)
        #expect(core.destination == .responsibilities)
    }
    @Test func joiningACompanyWaitsForThePerson() async throws {
        let core = await AppCore.preview(pace: .zero, sample: .init())
        try open("aster://enroll?hub=https://hub.empresa.es&code=ABCD-1234", in: core)
        #expect(core.invitation?.host == "hub.empresa.es")
    }
    @Test func whatIsSelectedInAnotherAppWaitsForAQuestion() async throws {
        let core = await AppCore.preview(pace: .zero, sample: .init())
        var shown = 0
        core.showMain = { shown += 1 }
        core.take(try #require(TextIntake(text: "Presupuesto de marzo")))
        #expect(core.currentChat?.composer.draft.text == "Presupuesto de marzo" && core.currentChat?.isRunning == false && shown == 1)
    }
    @Test func aNotificationDoesWhatItsButtonSays() async throws {
        let core = await AppCore.preview(pace: .zero, sample: .init()), store = core.services.store
        var shown = 0, judged: [LumiFeedback] = []
        core.showMain = { shown += 1 }
        core.judgeCard = { _, opinion in judged.append(opinion) }
        let chat = Conversation(title: "Alquiler"), card = FeedCard(kind: .update, title: "Respuesta de la casera", conversation: chat.id), other = FeedCard(kind: .update, title: "Precio nuevo")
        try await store.save(chat); try await store.save(card); try await store.save(other)
        func press(_ action: CardResponse.Action, _ card: FeedCard) async throws {
            let info = ["card": card.id.uuidString].merging(card.conversation.map { ["conversation": $0.uuidString] } ?? [:]) { $1 }
            await core.answer(try #require(CardResponse(actionIdentifier: action.rawValue, isDefault: false, userInfo: info)))
        }
        try await press(.open, card)
        #expect(core.destination == .conversation(chat.id) && shown == 1)
        try await press(.open, other)
        #expect(core.destination == .today && shown == 2)
        try await press(.lessLikeThis, other)
        try await press(.done, card)
        #expect(await eventually { judged == [.lessLikeThis] } && shown == 2, "These two never bring the window")
        var open = try await store.feed(state: .open, limit: 10)
        for _ in 0..<200 where open.contains(where: { $0.id == card.id }) {
            try await Task.sleep(for: .milliseconds(5))
            open = try await store.feed(state: .open, limit: 10)
        }
        #expect(open.map(\.id) == [other.id])
    }
}
