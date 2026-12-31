import AsterKit
import Foundation
import Testing
@testable import AsterPolicy

@Suite struct MDMPolicyTests {
    @Test func readsWhatConsolesSend() {
        let policy = MDMPolicy.read(from: ["organization": "Acme", "hubURL": "https://hub.acme.example", "AllowMacControl": "false", "localOnly": 1, "allowedProviders": "anthropic, hub", "blockedApps": ["com.x.*"], "maximumAutonomy": "Prepare", "monthlyBudgetUSD": "25,5", "retentionDays": 90, "otra": 3])
        var expected = ManagedPolicy()
        expected.organization = "Acme"; expected.hubURL = "https://hub.acme.example"; expected.allowMacControl = false; expected.localOnly = true; expected.allowedProviders = ["anthropic", "hub"]
        expected.blockedApps = ["com.x.*"]; expected.maximumAutonomy = .prepare; expected.monthlyBudgetUSD = 25.5; expected.retentionDays = 90
        #expect(policy == expected)
        #expect(MDMPolicy.read(from: [:]) == ManagedPolicy())
    }

    @Test func mistakesTightenAndNeverEraseData() {
        let reading = MDMPolicy.parse(["allowLumi": "quizás", "alwaysAskForWrites": 7, "allowedWebHosts": 3, "blockedApps": [1, 2], "maximumAutonomy": "todo", "monthlyBudgetUSD": "mucho", "retentionDays": 0, "hubURL": "http://hub.example"])
        let p = reading.policy
        #expect(p.allowLumi == false && p.alwaysAskForWrites == true && p.allowedWebHosts == [] && p.blockedApps == ["*"] && p.maximumAutonomy == .observe && p.monthlyBudgetUSD == 0)
        #expect(p.retentionDays == nil && p.hubURL == nil)
        #expect(reading.problems.count == 8)
    }

    /// The files we give administrators must work as they are and describe every setting.
    @Test func theExamplesInTheDocumentationAreValid() throws {
        let folder = URL(filePath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent().appending(path: "../../docs/mdm").standardizedFileURL
        func plist(_ name: String) throws -> [String: Any] { try #require(try PropertyListSerialization.propertyList(from: Data(contentsOf: folder.appending(path: name)), format: nil) as? [String: Any]) }
        let payloads = try #require(try plist("aster-ejemplo.mobileconfig")["PayloadContent"] as? [[String: Any]])
        let settings = try #require(payloads.first { $0["PayloadType"] as? String == MDMPolicy.domain }).filter { !$0.key.hasPrefix("Payload") }
        let reading = MDMPolicy.parse(settings)
        #expect(reading.problems.isEmpty)

        var every = ManagedPolicy()
        every.organization = "x"; every.allowedProviders = []; every.allowedModels = []; every.blockedModels = []; every.allowPersonalKeys = true; every.allowPlans = true; every.localOnly = true; every.allowMacControl = true
        every.allowedApps = []; every.blockedApps = []; every.allowedWebHosts = []; every.blockedWebHosts = []; every.allowMCPServers = true; every.allowedMCPServers = []; every.allowLumi = true; every.maximumAutonomy = .ask
        every.alwaysAskForWrites = true; every.redactPersonalData = true; every.monthlyBudgetUSD = 1; every.retentionDays = 1; every.allowRemote = true; every.hubURL = "x"
        let names = Set(try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(every)) as? [String: Any]).keys)
        #expect(names.count == Mirror(reflecting: every).children.count, "A new setting must be added here and in the manifest")
        #expect(Set(settings.keys).isSubset(of: names))
        let described = try #require(try plist("com.aster.desktop.plist")["pfm_subkeys"] as? [[String: Any]]).filter { !(($0["pfm_name"] as? String) ?? "").hasPrefix("Payload") }
        #expect(Set(described.compactMap { $0["pfm_name"] as? String }) == names)
        #expect(described.allSatisfy { !(($0["pfm_description"] as? String) ?? "").isEmpty && $0["pfm_type"] is String })
    }
}
