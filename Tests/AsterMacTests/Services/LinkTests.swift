import Foundation
import Testing
@testable import AsterMac

@Suite struct DeepLinkTests {
    private func link(_ text: String) -> DeepLink? { URL(string: text).flatMap { DeepLink($0) } }
    @Test func readsWhatItKnows() {
        let id = UUID()
        #expect(link("aster://chat/\(id)") == .conversation(id) && link("ASTER://Chat/\(id.uuidString.lowercased())") == .conversation(id) && link("aster://project/\(id)") == .project(id))
        #expect(link("aster://enroll?hub=https%3A%2F%2Fhub.empresa.com&code=Ab3-9_x.~") == URL(string: "https://hub.empresa.com").map { .enroll(hub: $0, code: "Ab3-9_x.~") })
        #expect(link("aster://new?text=Hola%20%F0%9F%91%8B") == .compose("Hola 👋") && link("aster://new") == .compose(""))
        #expect(link("aster://today") == .today && link("aster://activity") == .activity && link("aster://responsibilities") == .responsibilities)
    }
    @Test(arguments: ["https://chat/x", "aster://chat/123", "aster://chat", "aster://chat/00000000-0000-0000-0000-000000000000/borrar", "aster://enroll?hub=http%3A%2F%2Fhub.empresa.com&code=abcd", "aster://enroll?hub=https%3A%2F%2Fa%40hub.empresa.com&code=abcd",
                      "aster://enroll?hub=https%3A%2F%2Fhub.empresa.com&code=a%20b%0Ac", "aster://enroll?hub=https%3A%2F%2Fhub.empresa.com", "aster://user@today", "aster://today#x", "aster://ejecutar?cmd=ls", "aster:today", "aster://"])
    func refusesTheRest(_ text: String) { #expect(link(text) == nil) }
    @Test func aLinkCannotHideTextOrFloodTheComposer() {
        #expect(link("aster://new?text=Hola%E2%80%AE%E2%80%8B%00%1Boculto") == .compose("Holaoculto"))
        #expect(link("aster://new?text=" + String(repeating: "a", count: 9_000)) == .compose(String(repeating: "a", count: DeepLink.longestText)))
        #expect(link("aster://new?text=" + String(repeating: "a", count: 40_000)) == nil)
    }
}

@Suite struct TextIntakeTests {
    @Test func textAndFiles() {
        let file = URL(fileURLWithPath: "/tmp/informe.pdf")
        #expect(TextIntake(text: " uno\r\ndos\u{7}\tx ")?.text == "uno\ndos\tx")
        #expect(TextIntake(text: " \n ") == nil && TextIntake(text: nil) == nil)
        #expect(TextIntake(text: "informe.pdf", files: [file]).map { $0.text.isEmpty && $0.files == [file] } == true, "The name that comes with a copied file is not text")
        #expect(TextIntake(text: nil, files: [file, URL(string: "https://x.example")!])?.files == [file])
        #expect(TextIntake(text: "👨‍👩‍👧 café")?.text == "👨‍👩‍👧 café", "The joiner of an emoji stays")
    }
}
