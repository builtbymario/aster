import AsterKit
import Foundation
import Security
import Testing
@testable import AsterMac

/// A keychain in memory. `refusesProtected` behaves like a build without entitlements.
private final class FakeKeychain: KeychainBackend {
    struct State { var items: [String: Data] = [:]; var reads = 0; var failure: OSStatus? }
    let state = Protected(State())
    let refusesProtected: Bool
    init(refusesProtected: Bool = false) { self.refusesProtected = refusesProtected }
    private func key(_ service: String, _ account: String, _ area: KeychainArea) -> String { "\(area)/\(service)/\(account)" }
    private func use<T>(_ area: KeychainArea, _ refused: (OSStatus) -> T, _ body: (inout State) -> T) -> T {
        if area == .protected, refusesProtected { return refused(errSecMissingEntitlement) }
        return state.withLock { state in if let failure = state.failure { return refused(failure) }; return body(&state) }
    }
    func read(service: String, account: String, in area: KeychainArea) -> (OSStatus, Data?) {
        use(area, { ($0, nil) }) { state in
            state.reads += 1
            let data = state.items[key(service, account, area)]
            return (data == nil ? errSecItemNotFound : errSecSuccess, data)
        }
    }
    func exists(service: String, account: String, in area: KeychainArea) -> OSStatus {
        use(area, { $0 }) { $0.items[key(service, account, area)] == nil ? errSecItemNotFound : errSecSuccess }
    }
    func add(_ data: Data, service: String, account: String, in area: KeychainArea) -> OSStatus { use(area, { $0 }) { $0.items[key(service, account, area)] = data; return errSecSuccess } }
    func update(_ data: Data, service: String, account: String, in area: KeychainArea) -> OSStatus {
        use(area, { $0 }) { state in
            guard state.items[key(service, account, area)] != nil else { return errSecItemNotFound }
            state.items[key(service, account, area)] = data; return errSecSuccess
        }
    }
    func delete(service: String, account: String, in area: KeychainArea) -> OSStatus {
        use(area, { $0 }) { $0.items.removeValue(forKey: key(service, account, area)) == nil ? errSecItemNotFound : errSecSuccess }
    }
}

@Suite struct KeychainTests {
    @Test func savesReadsReplacesAndDeletes() async throws {
        let fake = FakeKeychain(), secrets = KeychainSecrets(service: "t", keychain: fake)
        #expect(try await secrets.secret("a") == nil)
        try await secrets.setSecret("uno", for: "a"); try await secrets.setSecret("dos ñ", for: "a")
        #expect(try await secrets.secret("a") == "dos ñ")
        #expect(fake.state.withLock { $0.items.keys.sorted() } == ["protected/t/a"])
        #expect(await secrets.contains("a"))
        try await secrets.setSecret(nil, for: "a"); try await secrets.setSecret(nil, for: "a")
        #expect(try await secrets.secret("a") == nil)
        #expect(await !secrets.contains("a"))
    }
    @Test func anUnsignedBuildUsesTheLoginKeychain() async throws {
        let fake = FakeKeychain(refusesProtected: true), secrets = KeychainSecrets(service: "t", keychain: fake)
        #expect(await !secrets.contains("a"))
        try await secrets.setSecret("x", for: "a")
        #expect(fake.state.withLock { $0.items.keys.sorted() } == ["login/t/a"])
        #expect(try await KeychainSecrets(service: "t", keychain: fake).secret("a") == "x")
        try await secrets.setSecret(nil, for: "a")
        #expect(fake.state.withLock { $0.items.isEmpty })
    }
    @Test func aSignedBuildStillFindsWhatADevelopmentBuildSaved() async throws {
        let fake = FakeKeychain()
        fake.state.withLock { $0.items["login/t/a"] = Data("viejo".utf8) }
        let secrets = KeychainSecrets(service: "t", keychain: fake)
        #expect(try await secrets.secret("a") == "viejo")
        try await secrets.setSecret(nil, for: "a")
        #expect(fake.state.withLock { $0.items.isEmpty })
    }
    @Test func asksMacOSOnlyOncePerItem() async throws {
        let fake = FakeKeychain()
        fake.state.withLock { $0.items["protected/t/a"] = Data("x".utf8) }
        let secrets = KeychainSecrets(service: "t", keychain: fake)
        for _ in 0..<3 { #expect(try await secrets.secret("a") == "x") }
        #expect(fake.state.withLock { $0.reads } == 1)
    }
    @Test func failuresExplainThemselves() async {
        let fake = FakeKeychain(), secrets = KeychainSecrets(service: "t", keychain: fake)
        for (status, code) in [(errSecUserCanceled, AsterError.Code.denied), (errSecInteractionNotAllowed, .storage), (errSecIO, .storage)] {
            fake.state.withLock { $0.failure = status }
            await #expect { try await secrets.secret("a") } throws: { ($0 as? AsterError)?.code == code }
            await #expect { try await secrets.setSecret("x", for: "a") } throws: { ($0 as? AsterError)?.code == code }
        }
    }
    @Test func worksWithTheRealKeychainOfThisMac() async throws {
        let secrets = KeychainSecrets(service: "com.aster.tests." + UUID().uuidString)
        do { try await secrets.setSecret("valor", for: "prueba") } catch let error as AsterError where error.code == .storage {
            return // A session without an unlocked keychain, as on some build machines.
        }
        #expect(await secrets.contains("prueba"))
        try await secrets.setSecret(nil, for: "prueba")
        #expect(try await secrets.secret("prueba") == nil)
    }
}

@Suite struct ManagedPreferencesTests {
    @Test func readsForcedValuesOneByOne() {
        let values: [String: JSONValue] = ["organization": "Acme", "allowedProviders": ["hub"], "allowLumi": false, "maximumAutonomy": "ask", "monthlyBudgetUSD": 20, "blockedModels": "no es una lista", "retentionDays": "treinta"]
        let reading = ManagedPreferences.reading { values[$0] }
        #expect(reading.invalidKeys == ["blockedModels", "retentionDays"])
        #expect(reading.policy?.organization == "Acme" && reading.policy?.allowedProviders == ["hub"] && reading.policy?.allowLumi == false)
        #expect(reading.policy?.maximumAutonomy == .ask && reading.policy?.monthlyBudgetUSD == 20 && reading.policy?.blockedModels == nil)
        #expect(ManagedPreferences.reading { _ in nil } == .init())
        #expect(ManagedPreferences.reading { $0 == "allowLumi" ? "sí" : nil } == .init(policy: nil, invalidKeys: ["allowLumi"]))
    }
    @Test func everyFieldOfThePolicyIsRead() throws {
        var fields: [String: JSONValue] = [:]
        for child in Mirror(reflecting: ManagedPolicy()).children { fields[child.label ?? ""] = .null }
        #expect(Set(ManagedPreferences.keys) == Set(fields.keys))
    }
    @Test func convertsPropertyListValues() {
        #expect(ManagedPreferences.json(["a": true, "b": 3, "c": 2.5, "d": ["x"], "e": Date()] as [String: Any]) == ["a": true, "b": 3, "c": 2.5, "d": ["x"], "e": nil])
        #expect(ManagedPreferences.json(NSNumber(value: false)) == false && ManagedPreferences.json(NSNumber(value: 0)) == 0)
    }
    @Test func aMacWithoutProfilesHasNoPolicy() { #expect(ManagedPreferences(domain: "com.aster.tests.none").read() == .init()) }
}
