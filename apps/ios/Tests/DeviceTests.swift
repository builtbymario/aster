import Foundation
import Testing
@testable import Aster

/// What needs the system: the Keychain, the texts in the app and the look of a link.
@Suite(.serialized) struct DeviceTests {
    @Test func theKeychainKeepsOnePairing() throws {
        defer { try? Vault.keychain.save(nil) }
        try Vault.keychain.save(nil); #expect(try Vault.keychain.pairing() == nil)
        let first = try RemotePairing(relay: "wss://relay.example", name: "Uno"), second = try RemotePairing(relay: "wss://relay.example", name: "Dos")
        try Vault.keychain.save(first); #expect(try Vault.keychain.pairing() == first)
        try Vault.keychain.save(second); #expect(try Vault.keychain.pairing() == second)
        try Vault.keychain.write(Data("roto".utf8)); #expect(throws: (any Error).self) { try Vault.keychain.pairing() }
    }
    @Test func onlySafeLinksOpen() {
        let runs = ["https://example.com", "mailto:a@example.com", "javascript:alert(1)", "tel:112", "aster://pair#x", "/relativo"].map { InlineRun(text: "x", link: $0) }
        #expect(runs.map { [$0].attributed.runs.contains { $0.link != nil } } == [true, true, false, false, false, false])
    }
    @Test func bothLanguagesAreInTheApp() throws {
        #expect(Set(Bundle.main.localizations).isSuperset(of: ["es", "en"]))
        #expect(Bundle.main.url(forResource: "en", withExtension: "json") != nil)
    }
}
