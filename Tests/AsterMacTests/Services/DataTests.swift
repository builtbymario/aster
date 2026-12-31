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
    /// Without an account it removes one item, like the login keychain.
    func delete(service: String, account: String?, in area: KeychainArea) -> OSStatus {
        use(area, { $0 }) { state in
            let found = account.map { key(service, $0, area) } ?? state.items.keys.first { $0.hasPrefix(key(service, "", area)) }
            return found.flatMap { state.items.removeValue(forKey: $0) } == nil ? errSecItemNotFound : errSecSuccess
        }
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
    @Test func erasingLeavesNothingOfAsterAndNothingElseIsTouched() async throws {
        let fake = FakeKeychain(), secrets = KeychainSecrets(service: "t", keychain: fake)
        for account in ["a", "b", "c"] { try await secrets.setSecret("x", for: account) }
        fake.state.withLock { for key in ["login/t/viejo", "login/t/otro", "login/ajeno/a", "protected/ajeno/a"] { $0.items[key] = Data("x".utf8) } }
        try await secrets.deleteEverything(); try await secrets.deleteEverything()
        #expect(fake.state.withLock { $0.items.keys.sorted() } == ["login/ajeno/a", "protected/ajeno/a"])
        #expect(try await secrets.secret("a") == nil, "Not even from memory")
    }
    @Test func erasingWithoutEntitlementsAndWithAFailure() async throws {
        let fake = FakeKeychain(refusesProtected: true), secrets = KeychainSecrets(service: "t", keychain: fake)
        for account in ["a", "b"] { try await secrets.setSecret("x", for: account) }
        try await KeychainSecrets(service: "t", keychain: fake).deleteEverything()
        #expect(fake.state.withLock { $0.items.isEmpty })
        fake.state.withLock { $0.failure = errSecInteractionNotAllowed }
        await #expect { try await secrets.deleteEverything() } throws: { ($0 as? AsterError)?.code == .storage }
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
        for account in ["uno", "dos", "tres"] { try await secrets.setSecret("x", for: account) }
        try await secrets.deleteEverything()
        for account in ["uno", "dos", "tres"] { #expect(await !secrets.contains(account)) }
    }
}

@Suite struct ManagedPreferencesTests {
    @Test func aMistakeNeverRemovesALimit() {
        let reading = ManagedPreferences.reading(["organization": "Acme", "allowedProviders": ["hub"], "allowLumi": "quizás", "allowMacControl": Date(), "localOnly": Data(), "blockedApps": [1, 2],
                                                  "allowedWebHosts": 3, "maximumAutonomy": "todo", "monthlyBudgetUSD": "mucho", "retentionDays": "treinta"])
        #expect(reading.policy?.organization == "Acme" && reading.policy?.allowedProviders == ["hub"])
        #expect(reading.policy?.allowLumi == false && reading.policy?.allowMacControl == false && reading.policy?.localOnly == true)
        #expect(reading.policy?.blockedApps == ["*"] && reading.policy?.allowedWebHosts == [] && reading.policy?.maximumAutonomy == .observe && reading.policy?.monthlyBudgetUSD == 0)
        #expect(reading.policy?.retentionDays == nil, "A mistake here would erase conversations")
        #expect(Set(reading.problems.keys) == ["allowLumi", "allowMacControl", "localOnly", "blockedApps", "allowedWebHosts", "maximumAutonomy", "monthlyBudgetUSD", "retentionDays"])
    }
    @Test func onlyOneSettingAndItIsWrong() {
        let reading = ManagedPreferences.reading(["allowRemote": "quizás"])
        #expect(reading.policy?.allowRemote == false && Set(reading.problems.keys) == ["allowRemote"])
    }
    @Test func namesInAnyCaseAndMisspelledOnes() {
        let reading = ManagedPreferences.reading(["AllowLumi": 0, "alowRemote": false, "PayloadUUID": "x"])
        #expect(reading.policy?.allowLumi == false && Set(reading.problems.keys) == ["alowRemote"])
        #expect(ManagedPreferences.reading(["alowRemote": false]).policy == nil)
        #expect(ManagedPreferences.reading([:]) == .init())
    }
    @Test func everyFieldOfThePolicyIsKnown() {
        #expect(Set(ManagedPreferences.keys) == Set(Mirror(reflecting: ManagedPolicy()).children.compactMap(\.label)))
    }
    @Test func aMacWithoutProfilesHasNoPolicy() { #expect(ManagedPreferences(domain: "com.aster.tests.none").read() == .init()) }
}
