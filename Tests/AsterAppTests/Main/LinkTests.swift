import AsterKit
import AsterMac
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
}
