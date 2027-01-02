import Foundation
import Testing
@testable import AsterMac

@Suite struct RemoteProtocolTests {
    private func pair() throws -> (RemoteCipher, RemoteCipher) {
        let pairing = try RemotePairing(relay: "wss://relay.example", name: "Mac de prueba")
        return (RemoteCipher(pairing: pairing, role: .mac), RemoteCipher(pairing: pairing, role: .phone))
    }
    @Test func theCodeCarriesThePairing() throws {
        let pairing = try RemotePairing(relay: " wss://relay.example/ ", name: "Mac")
        #expect(try RemotePairing.parse(" " + pairing.code + "\n") == pairing)
        #expect(pairing.address()?.absoluteString == "wss://relay.example/v1/connect")
        #expect(pairing.relayToken.count == 43 && pairing.relayToken.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) }, "What the relay accepts")
        #expect(throws: RemoteError.self) { try RemotePairing.parse("aster://pair#e30") }
        #expect(throws: RemoteError.self) { try RemotePairing.parse("https://pair#abc") }
    }
    @Test(arguments: ["ws://relay.example", "https://relay.example", "wss://user:pass@relay.example", "wss://relay.example?token=x", "wss://relay.example#x", "wss://relay.example/otro", "file:///tmp/x", "ws://127.0.0.1:8787", ""])
    func refusesUnsafeRelays(_ relay: String) { #expect(throws: RemoteError.self) { try RemotePairing(relay: relay, name: "Mac") } }
    @Test func aLocalRelayIsOnlyForDevelopment() throws {
        let local = try RemotePairing(relay: "ws://127.0.0.1:8787", name: "Mac", allowLocal: true)
        #expect(throws: RemoteError.self) { try RemotePairing.parse(local.code) }
        #expect(throws: RemoteError.self) { try RemotePairing(relay: "ws://relay.example", name: "Mac", allowLocal: true) }
    }
    @Test func onlyTheOtherDeviceReadsIt() throws {
        var (mac, phone) = try pair()
        let sealed = try mac.seal(RemotePacket(.hello, "texto privado"))
        #expect(sealed.range(of: Data("privado".utf8)) == nil)
        #expect(try phone.open(sealed).decode(String.self) == "texto privado")
        #expect(throws: (any Error).self, "Sent back to its author") { try mac.open(sealed) }
        var (_, stranger) = try pair()
        #expect(throws: (any Error).self, "Another pairing") { try stranger.open(sealed) }
    }
    @Test func repeatedLateAndAlteredPacketsAreRefused() throws {
        var (mac, phone) = try pair()
        let sealed = try mac.seal(RemotePacket(.hello, "x"))
        _ = try phone.open(sealed)
        #expect(throws: RemoteError.self) { try phone.open(sealed) }
        #expect(throws: RemoteError.self, "Still remembered while its date is valid") { try phone.open(sealed, now: Date().addingTimeInterval(80)) }
        var altered = try mac.seal(RemotePacket(.hello, "y")); altered[altered.count - 1] ^= 1
        #expect(throws: (any Error).self) { try phone.open(altered) }
        #expect(throws: (any Error).self) { try phone.open(Data([1, 2, 3])) }
        for offset in [-91.0, 91] {
            var packet = try RemotePacket(.hello, "z"); packet.sentAt = Date().addingTimeInterval(offset)
            let late = try mac.seal(packet)
            #expect(throws: RemoteError.self) { try phone.open(late) }
        }
        #expect(throws: RemoteError.self) { try mac.seal(RemotePacket(.frame, Data(count: 2_000_000))) }
        mac = RemoteCipher(pairing: mac.pairing, role: .mac)
    }
    @Test func aCommandRunsOnceEvenAfterARestart() throws {
        let command = RemoteCommand(operation: .chat, text: "Hola")
        var ledger = RemoteLedger()
        #expect(try ledger.claim(command) == nil)
        ledger = try JSONDecoder().decode(RemoteLedger.self, from: JSONEncoder().encode(ledger))
        #expect(try ledger.claim(command)?.status == "received")
        ledger.finish(RemoteReceipt(id: command.id, status: "accepted", message: "ok"))
        #expect(try ledger.claim(command, now: Date().addingTimeInterval(3_600))?.status == "accepted")
        #expect(throws: RemoteError.self, "Too old to be new") { try ledger.claim(RemoteCommand(created: Date().addingTimeInterval(-61), operation: .chat, text: "x")) }
        #expect(throws: RemoteError.self) { try ledger.claim(RemoteCommand(operation: .chat, text: "  ")) }
    }
    /// What a phone with version 1 sends and expects, written as it goes on the wire.
    @Test func keepsTheFormatOfVersionOne() throws {
        let command = try JSONDecoder().decode(RemoteCommand.self, from: Data(#"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","created":700000000.5,"operation":"chat","text":"Hola","agentID":"aster"}"#.utf8))
        #expect(command.operation == .chat && command.created == Date(timeIntervalSinceReferenceDate: 700_000_000.5) && command.approvalID == nil)
        let packet = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(RemotePacket(.receipt, "x"))) as? [String: Any])
        #expect(Set(packet.keys) == ["version", "id", "sentAt", "kind", "payload"] && packet["kind"] as? String == "receipt" && packet["payload"] as? String == Data(#""x""#.utf8).base64EncodedString())
        let snapshot = RemoteSnapshot(name: "Mac", agents: [], missions: [], companies: [], connectionReady: true, screenAllowed: false, controlAllowed: false, canControlRemotely: false, computerActive: false, computerPaused: false,
                                      computerPhase: "", computerQuestion: "", computerResult: "")
        let keys = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as? [String: Any]).keys
        #expect(Set(keys) == ["name", "agents", "missions", "companies", "connectionReady", "screenAllowed", "controlAllowed", "canControlRemotely", "computerActive", "computerPaused", "computerPhase", "computerQuestion", "computerResult", "receipts", "time"])
    }
    @Test func waitsLongerAfterEachFailure() {
        let delays = (1...12).map { RemoteConnection.delay(after: $0, random: 0) }
        #expect(delays == delays.sorted() && delays[0] < .seconds(2) && delays[11] == .seconds(60))
        #expect(RemoteConnection.delay(after: 50, random: 1) <= .seconds(78))
    }
}
